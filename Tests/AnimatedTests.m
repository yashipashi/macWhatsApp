// Hidden test window and synthetic source only. The live version exercises
// the signed app's Rust library without starting a WhatsApp worker.
#import "../Sources/MWAnimated.m"
#import <assert.h>
#import <stdatomic.h>

#if MW_TEST_LIVE_ANIMATED
extern void mw_animated_free(void *);
#else
static atomic_uint allocations;
static void releaseTestPixels(void *owned) {
    free(owned);
    atomic_fetch_sub(&allocations, 1);
}
static uint32_t readTestPixels(const char *path, bool play, MWReceivePixels receive, void *context) {
    if (!path || ![[@(path) pathExtension] isEqual:@"was"]) return 0;
    for (unsigned i=0; i < (play ? 12 : 1); ++i) {
        uint8_t *data = calloc(60*64, 4);
        atomic_fetch_add(&allocations, 1);
        data[0] = i*15; data[3] = 255;
        receive(context, data, data, 60, 64, 83);
    }
    return 2;
}
#endif

// Do not order this window onto a user's desktop. Supply a synthetic key
// state to test focus and occlusion changes in a headless test process.
@interface MWStickerWindow : NSWindow
@property (nonatomic) BOOL showing, focused;
@end
@implementation MWStickerWindow
- (BOOL)isVisible { return _showing; }
- (BOOL)isKeyWindow { return _focused; }
- (NSWindowOcclusionState)occlusionState { return _showing ? NSWindowOcclusionStateVisible : 0; }
@end

#define waitFor(test) pollFor(__LINE__, test)
static void pollFor(int line, BOOL (^done)(void)) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:5];
    while (!done() && end.timeIntervalSinceNow > 0) {
        @autoreleasepool {
            [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.005]];
        }
    }
    if (!done()) { fprintf(stderr,"Timeout on line %d\n",line); exit(1); }
}

static void exercisePlayback(NSString *path) {
    MWStickerFrames *frames = MWDecode(path, YES);
    assert(frames.images.count == 12 && frames.moving);
    assert(fabs(frames.duration - .996) < .001);
    CGImageRef first = (__bridge CGImageRef)frames.images.firstObject;
    assert(CGImageGetWidth(first)==60 && CGImageGetHeight(first)==64);
    assert(CGImageGetAlphaInfo(first)==kCGImageAlphaPremultipliedLast);
    assert(MWDecode(path, NO).images.count == 1);
    assert(!MWDecode([path stringByAppendingString:@".mov"], YES));

    NSRect frame = NSMakeRect(0,0,160,170);
    MWStickerWindow *window = [[MWStickerWindow alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    NSImageView *photo = [[NSImageView alloc] initWithFrame:frame];
    window.contentView = photo;
    assert(!MWAnimatedAttach(photo, @"relative.was", NO));
    assert(!MWAnimatedAttach(photo, @"/synthetic/ordinary.jpg", NO));
    assert(MWAnimatedAttach(photo, path, NO));
    MWStickerPlayback *player = (id)photo.subviews.lastObject;
    assert([player isKindOfClass:MWStickerPlayback.class]);
    assert(![player hitTest:NSMakePoint(1,1)]);
    [player refresh];
    assert(!player.operation && !photo.image && !player.timer);
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    window.showing = YES;
    window.focused = YES;
    [center postNotificationName:NSWindowDidBecomeKeyNotification object:window];
    waitFor(^BOOL{ return photo.image != nil; });
    assert(player.poster == photo.image && !player.timer && !player.frames);
    NSEvent *entered = [NSEvent enterExitEventWithType:NSEventTypeMouseEntered location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:window.windowNumber context:nil eventNumber:1 trackingNumber:1 userData:NULL];
    NSEvent *exited = [NSEvent enterExitEventWithType:NSEventTypeMouseExited location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:window.windowNumber context:nil eventNumber:2 trackingNumber:1 userData:NULL];
    BOOL reduce = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
    [player mouseEntered:entered];
    if (!reduce) {
        waitFor(^BOOL{ return player.timer != nil; });
        assert(player.frames.images.count == 12);
        NSImage *shown = photo.image;
        waitFor(^BOOL{ return shown != photo.image; });
    } else assert(!player.frames && !player.timer);
    [player mouseExited:exited];
    assert(player.poster == photo.image && !player.timer && !player.frames);
    MWAnimatedRestart(path);
    if (!reduce) waitFor(^BOOL{ return player.timer != nil; });
    MWAnimatedRestart(nil);
    assert(player.poster == photo.image && !player.timer && !player.frames);
    [player mouseEntered:entered];
    window.focused = NO;
    [center postNotificationName:NSWindowDidResignKeyNotification object:window];
    assert(!player.operation && !player.timer);
    [player mouseExited:exited];
    window.focused = YES;
    assert(MWAnimatedAttach(photo, path, YES));
    assert(!player.superview && !player.operation && !player.timer);
    MWStickerPlayback *viewer = (id)photo.subviews.lastObject;
    waitFor(^BOOL{ return reduce ? viewer.poster != nil : viewer.timer != nil; });
    window.showing = NO;
    [center postNotificationName:NSWindowDidChangeOcclusionStateNotification object:window];
    assert(!viewer.operation && !viewer.timer && !viewer.frames);

    // Exercise repeated picker reuse. The button cell never owns the
    // sequence, while the playback view paints only the current frame.
    for (NSUInteger i=0; i<4; ++i) {
        NSButton *button = [[NSButton alloc] initWithFrame:frame];
        button.enabled = NO;
        window.contentView = button;
        window.showing = YES;
        assert(MWAnimatedAttach(button, path, NO));
        MWStickerPlayback *tile = (id)button.subviews.lastObject;
        waitFor(^BOOL{ return button.enabled && tile.buttonImage; });
        assert(!button.image && !tile.timer);
        assert(!MWAnimatedAttach(button, @"/invalid.mp4", NO));
        assert(!tile.buttonImage && !tile.window);
    }
    NSView *movie = [[NSView alloc] initWithFrame:frame];
    window.contentView = movie;
    __block NSUInteger changes = 0;
    __block BOOL playing = NO;
    MWAnimatedFollowHover(movie, ^(BOOL play){ changes++; playing = play; });
    MWStickerPlayback *tracker = (id)movie.subviews.lastObject;
    [tracker mouseEntered:entered];
    [tracker refresh];
    if (!reduce) assert(changes == 1 && playing);
    [tracker mouseExited:exited];
    assert(!playing && changes == (reduce ? 0 : 2));
    [tracker mouseEntered:entered];
    MWAnimatedFollowHover(movie, nil);
    assert(!playing && !tracker.window && changes == (reduce ? 0 : 4));
    photo.image = nil;
    window.showing = NO;
    window.focused = NO;
    window.contentView = nil;
}

int main(void) {
    @autoreleasepool {
        [NSApplication.sharedApplication setActivationPolicy:NSApplicationActivationPolicyProhibited];
#if MW_TEST_LIVE_ANIMATED
        mw_animated_free(NULL);
        assert(MWHasDecoder());
#else
        assert(!MWHasDecoder());
        MWRead = readTestPixels;
        MWFreePixels = releaseTestPixels;
#endif
        NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"was"]];
        // ZIP of {"v":"5.7.6","fr":12,"ip":0,"op":12,"w":60,"h":64,"layers":[]}.
        NSData *fixture = [[NSData alloc] initWithBase64EncodedString:@"UEsDBBQAAAAIALeUmV3muLn0OQAAAD4AAAAOAAAAYW5pbWF0aW9uLmpzb26rVipTslIy1TPXM1PSUUorUrIyNNJRyixQsjLQUcovgHDLlazMgNwMIGWio5STWJlaVKxkFR1bCwBQSwECFAMUAAAACAC3lJld5ri59DkAAAA+AAAADgAAAAAAAAAAAAAAgAEAAAAAYW5pbWF0aW9uLmpzb25QSwUGAAAAAAEAAQA8AAAAZQAAAAAA" options:0];
        assert([fixture writeToFile:path options:NSDataWritingWithoutOverwriting error:NULL]);
        @autoreleasepool { exercisePlayback(path); }
        [MWDecoders waitUntilAllOperationsAreFinished];
        assert([NSFileManager.defaultManager removeItemAtPath:path error:NULL]);
#if MW_TEST_LIVE_ANIMATED
        puts("PASS pinned Rust .was decoder into AppKit, 12 frames and poster, hover, focus, audio, viewer, picker");
#else
        waitFor(^BOOL{ return atomic_load(&allocations) == 0; });
        puts("PASS animated sticker timing, ownership, visibility, pause, viewer and picker");
#endif
    }
    return 0;
}
