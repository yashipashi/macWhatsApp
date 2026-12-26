#import "MWAnimated.h"
#import "MWLocalization.h"
#import <dlfcn.h>

// The offline demo has no Rust dependency. In the live app these symbols
// are exported by the same pinned library used by the linked account.
typedef void (*MWReceivePixels)(void *, void *, const uint8_t *, size_t, size_t, uint32_t);
static uint32_t (*MWRead)(const char *, bool, MWReceivePixels, void *);
static void (*MWFreePixels)(void *);
static NSOperationQueue *MWDecoders;
static NSNotificationName const MWSoundChanged = @"MWAnimatedStickerSoundChanged";

static BOOL MWHasDecoder(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        MWRead = dlsym(RTLD_DEFAULT, "mw_animated_read");
        MWFreePixels = dlsym(RTLD_DEFAULT, "mw_animated_free");
        MWDecoders = [NSOperationQueue new];
        MWDecoders.name = @"org.macWhatsApp.stickers";
        MWDecoders.maxConcurrentOperationCount = 2;
        MWDecoders.qualityOfService = NSQualityOfServiceUserInitiated;
    });
    return MWRead && MWFreePixels;
}

@interface MWStickerFrames : NSObject
@property (nonatomic, strong) NSMutableArray *images; // CGImages, no AppKit work off-main
@property (nonatomic, strong) NSMutableArray<NSNumber *> *ends;
@property (nonatomic) NSTimeInterval duration;
@property (nonatomic) BOOL moving, failed;
@property (nonatomic) NSUInteger bytes;
@end
@implementation MWStickerFrames
- (instancetype)init {
    if ((self = [super init])) {
        _images = [NSMutableArray new];
        _ends = [NSMutableArray new];
    }
    return self;
}
@end

static void MWReleaseFrame(void *owned, const void *data, size_t size) {
    MWFreePixels(owned);
}
static void MWReceiveFrame(void *context, void *owned, const uint8_t *rgba,
                           size_t w, size_t h, uint32_t ms) {
    MWStickerFrames *frames = (__bridge MWStickerFrames *)context;
    if (frames.failed || !rgba || !w || !h || w > 320 || h > 4096 ||
        frames.images.count >= 150 || frames.bytes + w*h*4 > 64*1024*1024) {
        frames.failed = YES;
        MWFreePixels(owned);
        return;
    }
    // ZapFast returns top-down, premultiplied sRGBA. The provider owns each
    // Rust allocation until Core Graphics no longer references the frame.
    CGDataProviderRef provider = CGDataProviderCreateWithData(owned, rgba, w*h*4, MWReleaseFrame);
    if (!provider) {
        MWFreePixels(owned);
        frames.failed = YES;
        return;
    }
    CGColorSpaceRef colors = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGImageRef image = CGImageCreate(w, h, 8, 32, w*4, colors,
                                      kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast,
                                      provider, NULL, true, kCGRenderingIntentDefault);
    CGColorSpaceRelease(colors);
    CGDataProviderRelease(provider);
    if (!image) { frames.failed = YES; return; }
    [frames.images addObject:CFBridgingRelease(image)];
    frames.bytes += w*h*4;
    frames.duration += MAX(ms, 20u) / 1000.0;
    [frames.ends addObject:@(frames.duration)];
}

static MWStickerFrames *MWDecode(NSString *path, BOOL play) {
    MWStickerFrames *frames = [MWStickerFrames new];
    uint32_t kind = MWRead(path.fileSystemRepresentation, play, MWReceiveFrame, (__bridge void *)frames);
    if (!kind || frames.failed || !frames.images.count) return nil;
    frames.moving = kind == 2;
    return frames;
}

// A transparent, hit-test-free child observes its own window and clipping
// changes. There is no timer for stills, hidden rows or paused animations.
// The host remains the image view or the button, including for VoiceOver.
@interface MWStickerPlayback : NSView
@property (nonatomic, copy) NSString *path;
@property (nonatomic) BOOL viewer, hovered, sounding, still, decodingMotion, failed;
@property (nonatomic, strong) NSOperation *operation;
@property (nonatomic, strong) NSImage *poster, *buttonImage;
@property (nonatomic, strong) MWStickerFrames *frames;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic) NSTimeInterval start;
@property (nonatomic, copy) void (^change)(BOOL playing);
@property (nonatomic) BOOL playingVideo;
- (void)refresh;
@end

@implementation MWStickerPlayback
- (BOOL)isAccessibilityElement { return NO; }
- (NSView *)hitTest:(NSPoint)point { return nil; }
- (void)dealloc {
    [_operation cancel];
    [_timer invalidate];
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:self];
}
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    NSNotificationCenter *workspace = NSWorkspace.sharedWorkspace.notificationCenter;
    [center removeObserver:self];
    [workspace removeObserver:self];
    [_operation cancel]; _operation = nil;
    [self stop];
    _hovered = NO; _sounding = NO;
    for (NSTrackingArea *area in self.trackingAreas.copy) [self removeTrackingArea:area];
    NSWindow *window = self.window;
    if (!window) {
        _poster = nil;
        _buttonImage = nil;
        _still = NO;
        _failed = NO;
        return;
    }
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
        options:NSTrackingMouseEnteredAndExited | NSTrackingInVisibleRect | NSTrackingActiveInKeyWindow
        owner:self userInfo:nil]];
    for (NSNotificationName name in @[NSWindowDidChangeOcclusionStateNotification,
                                    NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification,
                                    NSWindowDidDeminiaturizeNotification, NSWindowDidMiniaturizeNotification]) {
        [center addObserver:self selector:@selector(changed:) name:name object:window];
    }
    NSClipView *clip = self.enclosingScrollView.contentView;
    if (clip) {
        clip.postsBoundsChangedNotifications = YES;
        [center addObserver:self selector:@selector(changed:) name:NSViewBoundsDidChangeNotification object:clip];
    }
    [center addObserver:self selector:@selector(sound:) name:MWSoundChanged object:nil];
    [workspace addObserver:self selector:@selector(changed:)
                      name:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification object:nil];
    // Allow table layout to position the row before testing visibility.
    __weak MWStickerPlayback *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf refresh]; });
}
- (void)viewDidHide { [super viewDidHide]; [self refresh]; }
- (void)viewDidUnhide { [super viewDidUnhide]; [self refresh]; }
- (void)changed:(NSNotification *)note { [self refresh]; }
- (void)mouseEntered:(NSEvent *)event { _hovered = YES; [self refresh]; }
- (void)mouseExited:(NSEvent *)event { _hovered = NO; [self refresh]; }
- (void)sound:(NSNotification *)note {
    BOOL match = [_path isEqual:note.object];
    if (!_sounding && !match) return;
    _sounding = match;
    if (match) _start = NSProcessInfo.processInfo.systemUptime;
    [self refresh];
}
- (BOOL)visible {
    return self.window.visible && !self.window.miniaturized &&
        (self.window.occlusionState & NSWindowOcclusionStateVisible) &&
        !self.hiddenOrHasHiddenAncestor && !NSIsEmptyRect(self.visibleRect);
}
- (BOOL)wantsMotion {
    return !_still && (_viewer || _hovered || _sounding) && self.window.keyWindow &&
        !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
}
- (void)displayImage:(NSImage *)image {
    if (!image) return;
    if ([self.superview isKindOfClass:NSButton.class]) {
        NSButton *button = (NSButton *)self.superview;
        // Mutating NSButton.image on each tick enqueues AppKit image
        // transitions, retaining the previous frames until the next draw.
        // Keep its bezel, hit testing and accessibility and paint the
        // current sticker in this overlay.
        if (button.image) button.image = nil;
        if (!button.enabled) button.enabled = YES;
        _buttonImage = image;
        self.needsDisplay = YES;
    } else {
        ((NSImageView *)self.superview).image = image;
    }
}
- (void)drawRect:(NSRect)dirtyRect {
    if (!_buttonImage) return;
    NSSize size = _buttonImage.size;
    NSRect inner = NSInsetRect(self.bounds, 5, 5);
    if (NSIsEmptyRect(inner) || !size.width || !size.height) return;
    CGFloat scale = MIN(NSWidth(inner)/size.width, NSHeight(inner)/size.height);
    CGFloat width = size.width*scale, height = size.height*scale;
    NSRect dest = NSMakeRect(NSMidX(inner)-width*.5, NSMidY(inner)-height*.5, width, height);
    [_buttonImage drawInRect:dest fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1];
}
- (void)stop {
    if (_playingVideo) { _playingVideo = NO; _change(NO); }
    [_timer invalidate]; _timer = nil;
    if (_frames) [self displayImage:_poster];
    _frames = nil;
    _start = 0;
}
- (void)advance {
    [_timer invalidate]; _timer = nil;
    if (![self visible] || ![self wantsMotion] || !_frames.images.count) {
        [self stop]; return;
    }
    // A monotonic clock skips late frames instead of slowing an animation.
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (!_start) _start = now;
    NSTimeInterval position = fmod(MAX(now - _start, 0.0), _frames.duration);
    NSUInteger i = 0;
    while (i + 1 < _frames.images.count && position >= _frames.ends[i].doubleValue) ++i;
    CGImageRef frame = (__bridge CGImageRef)_frames.images[i];
    [self displayImage:[[NSImage alloc] initWithCGImage:frame size:NSZeroSize]];
    NSTimeInterval next = MAX(.010, _frames.ends[i].doubleValue - position);
    __weak MWStickerPlayback *weakSelf = self;
    _timer = [NSTimer timerWithTimeInterval:next repeats:NO block:^(NSTimer *timer) {
        [weakSelf advance];
    }];
    [NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes];
}
- (void)receive:(MWStickerFrames *)frames motion:(BOOL)play {
    _operation = nil;
    if (!frames) {
        // A bad animation may still have a usable poster.
        if (play && !_poster) { _still = YES; [self refresh]; return; }
        _failed = YES;
        if (!_poster) {
            self.superview.toolTip = MWL(@"No preview available. Use Save As… to save the file.");
            if ([self.superview isKindOfClass:NSImageView.class] && ![(NSImageView *)self.superview image]) {
                [self displayImage:[NSImage imageWithSystemSymbolName:@"photo.badge.exclamationmark"
                                              accessibilityDescription:MWL(@"Preview unavailable")]];
            }
        }
        return;
    }
    CGImageRef first = (__bridge CGImageRef)frames.images.firstObject;
    if (!_poster) _poster = [[NSImage alloc] initWithCGImage:first size:NSZeroSize];
    [self displayImage:_poster];
    if (!frames.moving || (play && frames.images.count < 2)) _still = YES;
    if (play && !_still) _frames = frames;
    [self refresh];
}
- (void)refresh {
    BOOL visible = [self visible];
    BOOL play = visible && [self wantsMotion];
    if (!play) [self stop];
    if (_change) {
        if (play && !_playingVideo) { _playingVideo = YES; _change(YES); }
        return;
    }
    if (_operation && (!visible || (_decodingMotion && !play))) {
        [_operation cancel]; _operation = nil;
    }
    if (!visible || _operation || _failed || (_still && _poster)) return;
    if (_frames) { if (!_timer) [self advance]; return; }
    if (_poster && !play) return;
    _decodingMotion = play;
    NSBlockOperation *op = [NSBlockOperation new];
    op.queuePriority = play ? NSOperationQueuePriorityHigh : NSOperationQueuePriorityNormal;
    __weak NSBlockOperation *weakOperation = op;
    __weak MWStickerPlayback *weakSelf = self;
    NSString *path = _path;
    [op addExecutionBlock:^{
        @autoreleasepool {
            if (!weakOperation || weakOperation.cancelled) return;
            MWStickerFrames *frames = MWDecode(path, play);
            if (!weakOperation || weakOperation.cancelled) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                MWStickerPlayback *owner = weakSelf;
                if (!owner.operation || owner.operation != weakOperation || weakOperation.cancelled) return;
                [owner receive:frames motion:play];
            });
        }
    }];
    _operation = op;
    [MWDecoders addOperation:op];
}
@end

static void MWRemovePlayback(NSView *view) {
    for (NSView *child in view.subviews.copy) {
        if ([child isKindOfClass:MWStickerPlayback.class]) [child removeFromSuperview];
    }
}

void MWAnimatedFollowHover(NSView *view, void (^change)(BOOL)) {
    MWRemovePlayback(view);
    if (!change) return;
    MWStickerPlayback *player = [[MWStickerPlayback alloc] initWithFrame:view.bounds];
    player.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    player.change = change;
    [view addSubview:player];
}

BOOL MWAnimatedAttach(NSView *view, NSString *path, BOOL viewer) {
    if (![view isKindOfClass:NSImageView.class] && ![view isKindOfClass:NSButton.class]) return NO;
    MWRemovePlayback(view);
    if (!path.isAbsolutePath || ![@[@"was", @"webp", @"gif"] containsObject:path.pathExtension.lowercaseString]
        || !MWHasDecoder()) return NO;
    if ([view isKindOfClass:NSImageView.class]) ((NSImageView *)view).animates = NO;
    MWStickerPlayback *player = [[MWStickerPlayback alloc] initWithFrame:view.bounds];
    player.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    player.path = path;
    player.viewer = viewer;
    [view addSubview:player];
    return YES;
}

void MWAnimatedRestart(NSString *path) {
    [NSNotificationCenter.defaultCenter postNotificationName:MWSoundChanged object:path];
}
