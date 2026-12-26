#import "MWActivity.h"
#include <assert.h>

// No visible windows, audio devices, account or worker. Exercise the same
// activity state transitions and record outgoing commands in memory.
@interface MWActivity (TestActions)
- (void)answer:(id)sender;
- (void)endCall:(id)sender;
@end
@interface MWTestActivity : MWActivity
@end
@implementation MWTestActivity
- (void)buildCallWindow {}
- (void)tick {}
- (BOOL)allowDirectCall { return YES; }
@end

static NSDictionary *event(NSUInteger generation, NSString *phase) {
    return @{@"type":@"Call", @"item":@{@"chat":@"local", @"generation":@(generation),
             @"phase":phase, @"video":@YES, @"camera_on":@([phase isEqual:@"Active"])}};
}

static void checkPrivate(NSArray *out) {
    assert(out.count == 3);
    assert([out[0][@"type"] isEqual:@"SetCallMuted"] && [out[0][@"value"] boolValue]);
    assert([out[1][@"type"] isEqual:@"SetCallSpeakerMuted"] && [out[1][@"value"] boolValue]);
    assert([out[2][@"type"] isEqual:@"SetCallCamera"] && ![out[2][@"value"] boolValue]);
}

// Test the real tile views separately from the worker, including the
// centered last row of a nonsquare grid, integer rounding and resize.
@interface MWCallGrid : NSView
@property (nonatomic,copy) NSArray<NSString *> *order;
@property (nonatomic,strong) NSMutableDictionary<NSString *,NSImageView *> *tiles;
- (void)sync:(NSArray<NSString *> *)order names:(NSDictionary *)names;
@end

@interface MWCallTestWindow : NSWindow
@end
@implementation MWCallTestWindow
- (BOOL)isVisible { return YES; }
- (void)makeKeyAndOrderFront:(id)sender {}
- (void)orderFront:(id)sender {}
- (void)orderOut:(id)sender {}
@end

static void checkGeometry(MWCallGrid *grid) {
    [grid layoutSubtreeIfNeeded];
    NSUInteger count = grid.order.count;
    assert(count == grid.tiles.count && count == grid.subviews.count);
    assert(grid.hidden == (count == 0));
    if (!count) return;
    CGFloat lowest = CGFLOAT_MAX;
    NSRect last = NSZeroRect;
    for (NSUInteger i=0; i<count; i++) {
        NSImageView *tile = grid.tiles[grid.order[i]];
        assert(tile && tile.superview == grid);
        assert(!NSIsEmptyRect(tile.frame) && NSContainsRect(grid.bounds, tile.frame));
        NSTextField *caption = (id)tile.subviews.lastObject;
        assert([caption isKindOfClass:NSTextField.class] && caption.stringValue.length);
        assert([tile.accessibilityLabel isEqual:caption.stringValue]);
        assert(NSContainsRect(tile.bounds,caption.frame));
        for (NSUInteger j=0; j<i; j++) {
            assert(!NSIntersectsRect(tile.frame, grid.tiles[grid.order[j]].frame));
        }
        if (NSMinY(tile.frame) < lowest) {
            lowest = NSMinY(tile.frame);
            last = tile.frame;
        } else if (NSMinY(tile.frame) == lowest) last = NSUnionRect(last, tile.frame);
    }
    assert(fabs(NSMidX(last) - NSMidX(grid.bounds)) <= 1.0);
}

static NSImage *sampleFrame(uint8_t color) {
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:3 pixelsHigh:2
        bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:12 bitsPerPixel:32];
    for (NSUInteger i=0; i<6; ++i) {
        uint8_t *pixel = rep.bitmapData + 4*i;
        pixel[0]=color; pixel[1]=0; pixel[2]=255-color; pixel[3]=255;
    }
    NSImage *image = [[NSImage alloc] initWithSize:NSMakeSize(3,2)];
    [image addRepresentation:rep];
    return image;
}

static void checkGroupVideo(void) {
    NSRect frame = NSMakeRect(0,0,624,290);
    MWCallGrid *grid = [[MWCallGrid alloc] initWithFrame:frame];
    NSMutableArray *participants = [NSMutableArray new];
    NSMutableDictionary *labels = [NSMutableDictionary new];
    for (NSUInteger n=1; n<=32; ++n) {
        NSString *key = @(n).stringValue;
        [participants addObject:key];
        labels[key] = [@"אור " stringByAppendingString:key];
        [grid sync:participants names:labels];
        for (NSValue *size in @[[NSValue valueWithSize:frame.size],[NSValue valueWithSize:NSMakeSize(1253,531)]]) {
            [grid setFrameSize:size.sizeValue];
            checkGeometry(grid);
        }
    }
    [grid sync:@[] names:@{}];
    checkGeometry(grid);

    // Drive the real event handler without exposing any camera or account.
    MWCallTestWindow *window = [[MWCallTestWindow alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    window.contentView = grid;
    MWTestActivity *activity = [MWTestActivity new];
    [activity setValue:window forKey:@"call"];
    [activity setValue:grid forKey:@"grid"];
    NSImageView *local = [NSImageView new];
    [activity setValue:local forKey:@"local"];
    NSMutableDictionary *frames = [@{@"a":sampleFrame(25), @"b":sampleFrame(115), @"c":sampleFrame(250)} mutableCopy];
    NSImage *camera = sampleFrame(189);
    activity.nextFrame = ^NSImage *(BOOL mine){ return mine ? camera : nil; };
    activity.peerFrame = ^NSImage *(NSString *peer){ return frames[peer]; };
    activity.nameForChat = ^NSString *(NSString *chat){ return [@"User " stringByAppendingString:chat]; };
    activity.isPrivate = ^BOOL(NSString *peer){ return [peer isEqual:@"private"]; };
    NSDictionary *(^person)(NSString *) = ^NSDictionary *(NSString *peer){
        return @{@"id":peer,@"joined":@YES,@"video":@YES};
    };
    __block BOOL cameraOn = NO;
    void (^roster)(NSArray *) = ^(NSArray *people){
        [activity handleEvent:@{@"type":@"Call", @"item":@{@"phase":@"Active", @"chat":@"group", @"generation":@8,
            @"video":@YES, @"camera_on":@(cameraOn), @"group":@{@"participants":people}}}];
    };
    void (^video)(NSArray *) = ^(NSArray *peers){
        [activity handleEvent:@{@"type":@"CallVideo", @"remote":@YES, @"peers":peers}];
    };
    roster(@[person(@"a"),person(@"b"),person(@"private"),person(@"a"),
        @{@"id":@"invited",@"joined":@NO,@"video":@YES},@{@"id":@"audio",@"joined":@YES,@"video":@NO}]);
    checkGeometry(grid);
    assert(([grid.order isEqual:@[@"a",@"b"]]));
    video(@[@"b",@"private",@"a",@"missing"]);
    NSImageView *a = grid.tiles[@"a"], *b = grid.tiles[@"b"];
    assert(a.image == frames[@"a"] && b.image == frames[@"b"] && a.image != b.image);
    frames[@"a"] = sampleFrame(35);
    video(@[@"a"]);
    assert(a.image == frames[@"a"] && b.image == frames[@"b"]);
    roster(@[person(@"b"),person(@"c")]);
    assert(!a.superview && grid.tiles[@"b"] == b && b.image == frames[@"b"]);
    assert(!grid.tiles[@"c"].image);
    video(@[@"a",@"c"]);
    assert(!grid.tiles[@"a"] && grid.tiles[@"c"].image == frames[@"c"]);
    cameraOn = YES;
    roster(@[person(@"b"), person(@"c")]);
    [activity handleEvent:@{@"type":@"CallVideo", @"local":@YES}];
    checkGeometry(grid);
    assert(local.hidden && !local.image && grid.order.count == 3);
    assert(grid.tiles[grid.order.lastObject].image == camera && grid.tiles[@"b"] == b);
    assert(grid.tiles[@"b"].image == frames[@"b"] && grid.tiles[@"c"].image == frames[@"c"]);
    roster(@[]);
    assert(!local.hidden && local.image == camera && grid.hidden);
    roster(@[person(@"b"), person(@"c")]);
    assert(local.hidden && !local.image && grid.tiles[grid.order.lastObject].image == camera);
    cameraOn = NO;
    roster(@[person(@"b"), person(@"c")]);
    [activity handleEvent:@{@"type":@"CallVideo", @"local":@YES}];
    assert(!local.hidden && !local.image && grid.order.count == 2);
    [activity hide];
    video(@[@"a",@"b",@"c"]);
    checkGeometry(grid);
    assert(!grid.tiles.count && !b.superview);
    [activity resume];
    checkGeometry(grid);
    assert(!grid.tiles[@"b"].image && !grid.tiles[@"c"].image);
    [activity handleEvent:event(8,@"Ended")];
    checkGeometry(grid);
    assert(!grid.tiles.count && !activity.inCall);
    puts("PASS group video layout at 1–32 streams, camera tile, frame routing, private and inactive participants, departures and lock");
}

int main(void) {
    @autoreleasepool {
        [NSApplication.sharedApplication setActivationPolicy:NSApplicationActivationPolicyProhibited];
        checkGroupVideo();
        MWTestActivity *a=[MWTestActivity new], *b=[MWTestActivity new];
        NSMutableArray *out=[NSMutableArray array];
        a.send=b.send=^(NSDictionary *command) { [out addObject:command]; };
        __weak MWTestActivity *first=a, *second=b;
        a.canStartCall=^BOOL { return !second.inCall; };
        b.canStartCall=^BOOL { return !first.inCall; };
        [a handleEvent:event(1,@"Active")];
        [out removeAllObjects];
        [a hide];
        [a hide];
        [a handleEvent:event(1,@"Active")];
        checkPrivate(out);
        [out removeAllObjects];
        [b startCall:@"local" video:YES];
        [b handleEvent:event(2,@"Incoming")];
        [b answer:nil];
        assert(!b.inCall && !out.count);
        [a resume];
        for (NSDictionary *row in out) assert([row[@"type"] isEqual:@"RefreshCallDevices"]);
        [a handleEvent:event(1,@"Ended")];
        [b handleEvent:event(2,@"Incoming")];
        assert(!a.inCall && !b.inCall);
        [b handleEvent:event(3,@"Incoming")];
        [out removeAllObjects];
        [b answer:nil];
        [b answer:nil];
        assert(out.count == 1 && [out[0][@"type"] isEqual:@"AnswerCall"]);
        [out removeAllObjects];
        [b hide];
        checkPrivate(out);
        [out removeAllObjects];
        [b handleEvent:event(3,@"Active")];
        checkPrivate(out);
        [b resume];
        [out removeAllObjects];
        b.isPrivate=^BOOL(NSString *chat) { return [chat isEqual:@"local"]; };
        [b refreshPrivacy];
        [b refreshPrivacy];
        checkPrivate(out);
        [b handleEvent:event(3,@"Ended")];
        [a hide]; [b hide];
        puts("PASS call ownership, lock, answer race, relocking and no automatic unmute");
    }
    return 0;
}
