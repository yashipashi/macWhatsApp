#import "MWLocalization.h"
#import "MWApp.h"
#import "MWFormatting.h"
#import "MWAnimated.h"
#import "MWMediaEditor.h"
#import <objc/runtime.h>
#import <ImageIO/ImageIO.h>
#import <Quartz/Quartz.h>
#import <AVKit/AVKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <CommonCrypto/CommonDigest.h>
#include <unistd.h>

static NSString *Trim(NSString *s) {
    return [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}
static NSAlert *Prompt(NSString *title, NSString *details, NSString *action) {
    NSAlert *a = [NSAlert new];
    a.messageText = title;
    a.informativeText = details;
    [a addButtonWithTitle:action];
    [a addButtonWithTitle:MWL(@"Cancel")];
    return a;
}
static NSTextField *Field(NSView *view, CGFloat y, NSString *placeholder) {
    NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0,y,view.bounds.size.width,26)];
    field.placeholderString = placeholder;
    [field setAccessibilityLabel:placeholder];
    [view addSubview:field];
    return field;
}
static BOOL IsStagedImage(NSURL *url) {
    NSString *staging = [NSTemporaryDirectory() stringByAppendingPathComponent:@"org.macWhatsApp.native.Paste"];
    return url.isFileURL && [url.URLByDeletingLastPathComponent.path isEqualToString:staging] &&
        [url.pathExtension isEqual:@"png"] && [[NSUUID alloc] initWithUUIDString:url.lastPathComponent.stringByDeletingPathExtension];
}
static void RemoveStagedPastes(NSArray<NSURL *> *files) {
    // Never recursively remove a directory if the path has changed.
    for (NSURL *url in files) if (IsStagedImage(url)) unlink(url.fileSystemRepresentation);
}
static NSData *ImageBytes(NSURL *url) {
    NSNumber *size=nil, *regular=nil, *link=nil;
    [url getResourceValue:&size forKey:NSURLFileSizeKey error:NULL];
    [url getResourceValue:&regular forKey:NSURLIsRegularFileKey error:NULL];
    [url getResourceValue:&link forKey:NSURLIsSymbolicLinkKey error:NULL];
    if (!regular.boolValue || link.boolValue || !size || size.unsignedLongLongValue>64*1024*1024) return nil;
    return [NSData dataWithContentsOfURL:url options:NSDataReadingUncached error:NULL];
}
static NSURL *StagePhoto(NSData *png) {
    if (!png.length) return nil;
    NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:@"org.macWhatsApp.native.Paste"];
    if (![NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES
                                                  attributes:@{NSFilePosixPermissions:@0700} error:NULL]) return nil;
    NSURL *url=[NSURL fileURLWithPath:[dir stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingString:@".png"]]];
    return [png writeToURL:url options:NSDataWritingWithoutOverwriting error:NULL] ? url : nil;
}
static BOOL CanEdit(NSURL *url) {
    return [@[@"jpg",@"jpeg",@"png",@"heic",@"heif",@"webp",@"tiff",@"tif",@"gif",@"bmp",@"avif"]
             containsObject:url.pathExtension.lowercaseString];
}
static BOOL SupportsOnce(NSArray<NSURL *> *files) {
    return files.count==1 && [@[@"jpg",@"jpeg",@"png",@"webp"] containsObject:files.firstObject.pathExtension.lowercaseString];
}
static NSImage *Thumbnail(NSString *path, NSInteger size, NSSize *original) {
    if (!path.isAbsolutePath) return nil;
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
    if (!source) return nil;
    if (original) {
        NSDictionary *props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
        *original = NSMakeSize([props[(__bridge NSString *)kCGImagePropertyPixelWidth] doubleValue],
                               [props[(__bridge NSString *)kCGImagePropertyPixelHeight] doubleValue]);
    }
    NSDictionary *opts = @{(__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
                            (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize:@(size),
                            (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform:@YES};
    CGImageRef image = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)opts);
    CFRelease(source);
    if (!image) return nil;
    NSImage *result = [[NSImage alloc] initWithCGImage:image size:NSZeroSize];
    CGImageRelease(image);
    return result;
}

// The worker names favorites and local pack copies by their SHA-256 digest.
// Resolve membership lazily on the context click, never for a whole shelf.
static NSString *StickerFilename(NSString *path) {
    NSURL *file=[NSURL fileURLWithPath:path];
    NSNumber *bytes=nil;
    [file getResourceValue:&bytes forKey:NSURLFileSizeKey error:NULL];
    if (!bytes || bytes.unsignedLongLongValue>8*1024*1024) return nil;
    NSData *data=ImageBytes(file);
    if (!data.length) return nil;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes,(CC_LONG)data.length,digest);
    NSMutableString *name=[NSMutableString stringWithCapacity:69];
    for (NSUInteger i=0;i<sizeof(digest);i++) [name appendFormat:@"%02x",digest[i]];
    return [name stringByAppendingPathExtension:@"webp"];
}
static NSString *StickerCopy(NSArray<NSString *> *paths, NSString *path, NSString *filename) {
    for (NSString *p in paths) if ([p isEqual:path] || [p.lastPathComponent isEqual:filename]) return p;
    return nil;
}
@interface MWStickerButton : NSButton
@property (copy) NSMenu *(^choices)(NSString *);
@property (copy) NSString *path;
@end
@implementation MWStickerButton
- (NSMenu *)menuForEvent:(NSEvent *)event {
    return _choices ? _choices(_path) : [super menuForEvent:event];
}
@end

// Thumbnails are local. Only selecting a GIPHY result fetches its animated
// rendition, and sending remains a separate explicit action.
@interface MWMediaGrid : NSObject
@property (nonatomic) NSInteger selected;
@property (nonatomic, strong) NSButton *send;
@property (nonatomic, strong) NSButton *chosen;
@property (nonatomic, copy) NSString *verb, *chat, *pendingGIF;
@property (nonatomic) NSUInteger request;
@property (nonatomic, copy) NSArray<MWRow *> *gifs;
@property (nonatomic, copy) void (^fetchAnimation)(NSString *);
@property (nonatomic, copy) NSMenu *(^choices)(NSString *);
@property (nonatomic, strong) NSImageView *preview;
@property (nonatomic, strong) AVPlayerView *movie;
@property (nonatomic, strong) AVPlayerLooper *looper;
@end
@implementation MWMediaGrid
- (void)stopPreview {
    _pendingGIF = nil;
    [_movie.player pause];
    [_looper disableLooping]; _looper = nil;
    _movie.player = nil; _movie.hidden = YES;
    _preview.image = nil;
}
- (void)animatePath:(NSString *)path {
    if (!path.isAbsolutePath || ![NSFileManager.defaultManager isReadableFileAtPath:path]) return;
    NSURL *url = [NSURL fileURLWithPath:path];
    BOOL motion = !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
    if ([path.pathExtension.lowercaseString isEqual:@"mp4"]) {
        AVURLAsset *asset = [AVURLAsset URLAssetWithURL:url options:@{AVURLAssetReferenceRestrictionsKey:@(AVAssetReferenceRestrictionForbidAll)}];
        AVQueuePlayer *player = [AVQueuePlayer new]; player.muted = YES;
        _looper = [AVPlayerLooper playerLooperWithPlayer:player templateItem:[AVPlayerItem playerItemWithAsset:asset]];
        _movie.player = player; _movie.hidden = NO;
        if (motion) [player play];
        return;
    }
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    if (!source) return;
    size_t count = CGImageSourceGetCount(source);
    NSDictionary *props = count ? CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL)) : nil;
    double pixels = [props[(__bridge NSString *)kCGImagePropertyPixelWidth] doubleValue] *
                    [props[(__bridge NSString *)kCGImagePropertyPixelHeight] doubleValue];
    CFRelease(source);
    if (pixels > 0 && pixels * count <= 24000000) {
        _preview.animates = motion;
        _preview.image = [[NSImage alloc] initWithContentsOfURL:url] ?: _chosen.image;
    }
}
- (void)pick:(NSButton *)button {
    _chosen.state = NSControlStateValueOff;
    _chosen = button;
    _chosen.state = NSControlStateValueOn;
    _selected = button.tag;
    // Lottie can play locally, but WhatsApp requires separate send support.
    _send.enabled = _gifs || ![((MWStickerButton *)button).path.pathExtension.lowercaseString isEqual:@"was"];
    if (_gifs && (NSUInteger)_selected < _gifs.count) {
        [self stopPreview];
        _preview.image = button.image;
        MWRow *gif = _gifs[_selected];
        NSString *cached = gif[@"animated"];
        if (cached.isAbsolutePath && [NSFileManager.defaultManager isReadableFileAtPath:cached])
            [self animatePath:cached];
        else if (_fetchAnimation) {
            _pendingGIF = gif[@"id"];
            _fetchAnimation(_pendingGIF);
        }
    }
}
- (NSAlert *)picker:(NSArray<NSString *> *)paths title:(NSString *)title recipient:(NSString *)recipient more:(BOOL)more {
    _selected = -1;
    NSAlert *a = Prompt(title, _verb ? recipient : [MWL(@"Send to ") stringByAppendingString:recipient], _verb ?: MWL(@"Send"));
    if (more) [a addButtonWithTitle:MWL(@"More…")];
    _send = a.buttons.firstObject;
    _send.enabled = NO;
    NSUInteger rows = (paths.count + 3) / 4;
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0,0,405,MIN(_gifs ? 232 : 360,96*rows))];
    scroll.hasVerticalScroller = YES;
    scroll.drawsBackground = NO;
    MWPane *content = [[MWPane alloc] initWithFrame:NSMakeRect(0,0,384,96*rows)];
    scroll.documentView = content;
    for (NSUInteger i=0; i<paths.count; ++i) {
        NSImage *image = Thumbnail(paths[i], 180, NULL);
        MWStickerButton *b=[MWStickerButton new];
        b.path=paths[i];
        b.choices=_choices;
        b.image=image ?: MWSymbol(@"photo",MWL(@"Preview unavailable"),20);
        b.imagePosition=NSImageOnly; b.title=@"";
        b.target=self; b.action=@selector(pick:);
        if (!_gifs && [b.path.pathExtension.lowercaseString isEqual:@"was"]) b.toolTip=MWL(@"Animated sticker · Preview only");
        b.frame = NSMakeRect(96*(i%4),96*(i/4),94,94);
        b.bezelStyle = NSBezelStyleFlexiblePush;
        b.imageScaling = NSImageScaleProportionallyUpOrDown;
        [b setButtonType:NSButtonTypePushOnPushOff];
        b.tag = i;
        b.enabled = image != nil || (_gifs && [paths[i].pathExtension.lowercaseString isEqual:@"mp4"]);
        [b setAccessibilityLabel:[NSString stringWithFormat:@"%@ %lu",title,i+1]];
        if (!_gifs) MWAnimatedAttach(b, paths[i], NO);
        [content addSubview:b];
    }
    if (_gifs) {
        CGFloat h = NSHeight(scroll.frame);
        NSView *form = [[NSView alloc] initWithFrame:NSMakeRect(0,0,405,h+144)];
        _preview = [[NSImageView alloc] initWithFrame:NSMakeRect(0,h+6,405,138)];
        _preview.imageScaling = NSImageScaleProportionallyUpOrDown;
        _movie = [[AVPlayerView alloc] initWithFrame:_preview.frame];
        _movie.controlsStyle = AVPlayerViewControlsStyleNone; _movie.hidden = YES;
        [form addSubview:scroll]; [form addSubview:_preview]; [form addSubview:_movie];
        a.accessoryView = form;
    } else a.accessoryView = scroll;
    return a;
}
- (NSInteger)choose:(NSArray<NSString *> *)paths title:(NSString *)title recipient:(NSString *)recipient more:(BOOL)more {
    NSAlert *a = [self picker:paths title:title recipient:recipient more:more];
    NSModalResponse response = a.runModal;
    return response == NSAlertThirdButtonReturn ? -2 : response == NSAlertFirstButtonReturn ? _selected : -1;
}
@end

// The preview covers the transcript but leaves the native composer in place.
// The worker receives only URLs after an explicit send. Large images are
// downsampled off the main thread, with stale previews discarded on arrival.
@interface MWAttachmentReview : MWPane
@property (copy) NSArray<NSURL *> *files;
@property (copy) void (^action)(NSString *, NSURL *);
@property BOOL documents;
@property (readonly) NSURL *selected;
- (void)show:(NSArray<NSURL *> *)files documents:(BOOL)documents once:(BOOL)once;
@end
@implementation MWAttachmentReview {
    NSImageView *_photo;
    NSScrollView *_strip;
    MWPane *_tiles;
    NSTextField *_name;
    NSButton *_edit, *_once, *_add, *_preview, *_close;
    NSArray<NSButton *> *_buttons;
    NSOperationQueue *_queue;
    NSUInteger _index;
}
- (instancetype)initWithFrame:(NSRect)rect {
    if (!(self=[super initWithFrame:rect])) return nil;
    self.identifier=@"attachmentReview";
    self.fill=MWAdaptive(0xf2f5f4,0x191e20);
    self.autoresizingMask=NSViewWidthSizable|NSViewHeightSizable;
    self.clipsToBounds=YES;
    _queue=[NSOperationQueue new]; _queue.maxConcurrentOperationCount=2;
    _queue.qualityOfService=NSQualityOfServiceUserInitiated;
    _name=MWLabel(@"",13,NSFontWeightMedium);
    _name.lineBreakMode=NSLineBreakByTruncatingMiddle;
    _name.alignment=NSTextAlignmentCenter;
    _photo=[NSImageView new]; _photo.imageScaling=NSImageScaleProportionallyUpOrDown;
    _edit=[NSButton buttonWithTitle:MWL(@"Edit picture") target:self action:@selector(edit:)];
    _edit.image=MWSymbol(@"pencil.tip",MWL(@"Edit picture"),13); _edit.imagePosition=NSImageLeading;
    _once=MWButton(@"1.circle",@"View once",self,@selector(toggle:)); _once.identifier=@"viewOnce";
    _close=MWButton(@"xmark",@"Cancel",self,@selector(close:));
    _preview=MWButton(@"eye",@"Preview attachment…",self,@selector(preview:));
    _add=MWButton(@"plus",@"Add",self,@selector(add:));
    _strip=[NSScrollView new];
    _strip.hasHorizontalScroller=YES; _strip.autohidesScrollers=YES; _strip.drawsBackground=NO;
    _tiles=[MWPane new]; _strip.documentView=_tiles;
    for (NSView *child in @[_photo,_name,_edit,_once,_close,_preview,_strip,_add]) [self addSubview:child];
    return self;
}
- (void)dealloc { [_queue cancelAllOperations]; }
- (void)layout {
    [super layout];
    CGFloat w=NSWidth(self.bounds), h=NSHeight(self.bounds);
    BOOL rtl=MWRightToLeft();
    CGFloat editWidth=MIN(MAX(116,_edit.intrinsicContentSize.width+8),MAX(116,w*.34));
    _close.frame=NSMakeRect(rtl?w-48:12,10,36,36);
    _edit.frame=NSMakeRect(rtl?16:w-editWidth-16,12,editWidth,32);
    _preview.frame=NSMakeRect(rtl?w-84:48,10,36,36);
    _name.frame=NSMakeRect(rtl?editWidth+24:92,17,MAX(1,w-editWidth-116),22);
    _photo.frame=NSMakeRect(18,56,MAX(1,w-36),MAX(1,h-150));
    _strip.frame=NSMakeRect(64,MAX(56,h-83),MAX(1,w-128),80);
    _add.frame=NSMakeRect(rtl?w-54:14,h-70,40,40);
    _once.frame=NSMakeRect(rtl?14:w-54,h-70,40,40);
}
- (NSURL *)selected { return _index<_files.count ? _files[_index] : nil; }
- (void)showPreview {
    NSURL *url=self.selected;
    if (!url) return;
    for (NSButton *b in _buttons) {
        BOOL selected=b.tag==(NSInteger)_index;
        b.layer.borderWidth=selected ? 2 : 0;
        b.layer.borderColor=MWAccent().CGColor;
    }
    [_tiles scrollRectToVisible:NSInsetRect(_buttons[_index].frame,-4,-2)];
    NSNumber *bytes=nil;
    [url getResourceValue:&bytes forKey:NSURLFileSizeKey error:NULL];
    NSString *size=[NSByteCountFormatter stringFromByteCount:bytes.longLongValue countStyle:NSByteCountFormatterCountStyleFile];
    _name.stringValue=[NSString stringWithFormat:@"%@  ·  %@",url.lastPathComponent,size];
    _name.toolTip=_name.stringValue;
    _photo.accessibilityLabel=url.lastPathComponent;
    _edit.hidden=_documents || !CanEdit(url);
    _photo.image=_buttons[_index].image;
    _photo.imageScaling=_edit.hidden?NSImageScaleProportionallyDown:NSImageScaleProportionallyUpOrDown;
    if (_edit.hidden) return;
    __weak MWAttachmentReview *weak=self;
    NSBlockOperation *job=[NSBlockOperation new];
    job.queuePriority=NSOperationQueuePriorityVeryHigh;
    [job addExecutionBlock:^{
        if (!weak) return;
        NSImage *image=Thumbnail(url.path,1900,NULL);
        dispatch_async(dispatch_get_main_queue(), ^{
            MWAttachmentReview *view=weak;
            if (image && [view.selected isEqual:url] && !view.documents) view->_photo.image=image;
        });
    }];
    [_queue addOperation:job];
}
- (void)show:(NSArray<NSURL *> *)files documents:(BOOL)documents once:(BOOL)once {
    _once.hidden=!once && (documents || !SupportsOnce(files));
    _once.tag=once?901:0; _once.contentTintColor=once ? MWAccent() : NSColor.secondaryLabelColor;
    _once.state=once ? NSControlStateValueOn : NSControlStateValueOff;
    [_once setAccessibilityValue:@(once)];
    if (_files==files && documents==_documents) return;
    [_queue cancelAllOperations];
    _documents=documents;
    _index=_files.count && _files.count==files.count ? MIN(_index,files.count-1) : files.count-1;
    _files=files.copy;
    _tiles.subviews=@[];
    _tiles.frame=NSMakeRect(0,0,files.count*74,66);
    NSMutableArray *buttons=[NSMutableArray array];
    for (NSUInteger i=0;i<files.count;i++) {
        NSURL *url=files[i];
        NSImage *icon=MWSymbol(@"doc.fill",url.lastPathComponent,42);
        NSButton *b=[NSButton buttonWithImage:icon target:self action:@selector(select:)];
        NSUInteger slot=MWRightToLeft() ? files.count-1-i : i;
        b.frame=NSMakeRect(slot*74+4,4,61,59);
        b.imageScaling=NSImageScaleProportionallyUpOrDown; b.bordered=NO;
        b.tag=i; b.toolTip=url.lastPathComponent; b.accessibilityLabel=b.toolTip;
        b.wantsLayer=YES; b.layer.cornerRadius=8; b.layer.masksToBounds=YES;
        [buttons addObject:b]; [_tiles addSubview:b];
        NSButton *remove=MWButton(@"xmark.circle.fill",@"Remove",self,@selector(remove:));
        remove.tag=i; remove.frame=NSMakeRect(NSMaxX(b.frame)-13,0,22,22);
        remove.accessibilityLabel=[NSString stringWithFormat:@"%@ %@",MWL(@"Remove"),url.lastPathComponent];
        [_tiles addSubview:remove];
        if (!documents && CanEdit(url)) {
            __weak NSButton *weak=b;
            [_queue addOperationWithBlock:^{
                NSImage *image=Thumbnail(url.path,140,NULL);
                if (image) dispatch_async(dispatch_get_main_queue(),^{ weak.image=image; });
            }];
        }
    }
    _buttons=buttons.copy;
    [self layoutSubtreeIfNeeded];
    [self showPreview];
}
- (void)select:(NSButton *)button { _index=button.tag; [self showPreview]; }
- (void)edit:(id)sender { _action(@"edit",self.selected); }
- (void)toggle:(id)sender { _action(@"once",self.selected); }
- (void)preview:(id)sender { _action(@"preview",self.selected); }
- (void)close:(id)sender { _action(@"close",self.selected); }
- (void)add:(id)sender { _action(@"add",self.selected); }
- (void)remove:(NSButton *)sender { if ((NSUInteger)sender.tag<_files.count) _action(@"remove",_files[sender.tag]); }
@end

// The worker opens staged PNGs asynchronously. On logout keep only temporary
// file references and numeric upload IDs until UploadEnded or engine teardown.
@interface MWUploadCleanup : NSObject
@property NSMutableDictionary<NSString *, NSURL *> *files;
@property NSMutableDictionary<NSNumber *, NSString *> *names;
@end
@implementation MWUploadCleanup
- (instancetype)init {
    if ((self = [super init])) {
        _files = [NSMutableDictionary dictionary];
        _names = [NSMutableDictionary dictionary];
    }
    return self;
}
- (void)dealloc { RemoveStagedPastes(_files.allValues); }
@end

@interface MWAttachmentDraft : NSObject
@property (copy) NSArray<NSURL *> *files;
@property MWRow *reply;
@property BOOL documents, once;
@end
@implementation MWAttachmentDraft
@end

static char compositionKey, cleanupKey;

// Only transient state lives here. The archive is the sole persistent store
// for drafts, including when the composer temporarily displays an edit.
@interface MWComposition : NSObject
@property (nonatomic, copy) NSString *previewURL, *gifKey, *query;
@property (nonatomic, copy) NSString *packMessage, *motionMessage;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *pendingDownloads, *motionPaths;
@property (nonatomic, strong) MWRow *preview;
@property (nonatomic, strong) AVAudioPlayer *monitor;
@property (nonatomic, weak) NSWindow *dialog;
@property (nonatomic, weak) MWMediaGrid *gifGrid;
@property (nonatomic, weak) MWAttachmentReview *review;
@property (nonatomic, strong) NSNumber *displayedUpload;
@property (nonatomic) NSUInteger request;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, MWRow *> *uploads;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSURL *> *staged;
@property (nonatomic, strong) NSMutableDictionary<NSURL *, MWPictureEdit *> *edits;
@property (nonatomic, strong) NSMutableDictionary<NSString *, MWAttachmentDraft *> *attachments;
@end
@implementation MWComposition
- (instancetype)init {
    if ((self = [super init])) {
        _uploads = [NSMutableDictionary dictionary];
        _pendingDownloads = [NSMutableDictionary dictionary];
        _motionPaths = [NSMutableDictionary dictionary];
        _staged = [NSMutableDictionary dictionary];
        _edits = [NSMutableDictionary dictionary];
        _attachments = [NSMutableDictionary dictionary];
    }
    return self;
}
- (void)dealloc {
    RemoveStagedPastes(_staged.allValues);
    for (MWAttachmentDraft *draft in _attachments.allValues) RemoveStagedPastes(draft.files);
}
@end

static MWComposition *State(MWAccount *a) {
    if (!a) return nil;
    MWComposition *s = objc_getAssociatedObject(a, &compositionKey);
    if (!s) {
        s = [MWComposition new];
        objc_setAssociatedObject(a,&compositionKey,s,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return s;
}

@implementation MWApp (Composer)
- (void)clearCompositionForAccount:(MWAccount *)account {
    if (!account) return;
    if (account == _active) [self resetComposer];
    MWComposition *s = objc_getAssociatedObject(account, &compositionKey);
    if (!s) return;
    [s.monitor stop];
    if (s.dialog && NSApp.modalWindow == s.dialog) [NSApp abortModal];
    s.gifKey = s.query = s.previewURL = nil;
    s.preview = nil;
    if (s.staged.count || s.uploads.count) {
        MWUploadCleanup *cleanup = objc_getAssociatedObject(account, &cleanupKey);
        if (!cleanup) {
            cleanup = [MWUploadCleanup new];
            objc_setAssociatedObject(account,&cleanupKey,cleanup,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        for (NSURL *url in s.staged.allValues)
            if (IsStagedImage(url)) cleanup.files[url.lastPathComponent] = url;
        for (NSNumber *identifier in s.uploads) {
            NSString *name = s.uploads[identifier][@"name"];
            cleanup.names[identifier] = name && cleanup.files[name] ? name : @"";
        }
        [s.staged removeAllObjects];
        [s.uploads removeAllObjects];
    }
    objc_setAssociatedObject(account,&compositionKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
- (BOOL)canWrite {
    NSString *chat = _store.selection;
    MWRow *row = chat ? _store.chats[chat] : nil;
    return !_locked && _cover.hidden && row && ![row[@"read_only"] boolValue] && ![row[@"left"] boolValue];
}
- (BOOL)target:(MWAccount *)account chat:(NSString *)chat {
    if (account != _active || ![chat isEqual:_store.selection] || ![self canWrite]) return NO;
    if (!_demo && ![_store.link[@"state"] isEqual:@"Connected"]) {
        [self toast:MWL(@"Wait for a connection before sending.")];
        return NO;
    }
    return YES;
}
- (void)updateReview:(MWComposition *)state {
    if (!_files.count || _locked || !_cover.hidden) {
        [state.review removeFromSuperview];
        state.review=nil;
        return;
    }
    MWAttachmentReview *review=state.review;
    if (!review) {
        [_transcript stopPlayback];
        review=[[MWAttachmentReview alloc] initWithFrame:_transcript.bounds];
        [_transcript addSubview:review];
        state.review=review;
        __weak MWApp *weak=self;
        __weak MWComposition *session=state;
        __weak MWAttachmentReview *owner=review;
        review.action=^(NSString *action,NSURL *url) {
            MWApp *app=weak;
            if (!app || app->_locked || !app->_cover.hidden || ![app->_files containsObject:url] ||
                !session || State(app->_active)!=session || session.review!=owner) return;
            if ([action isEqual:@"close"]) [app cancelComposer:nil];
            else if ([action isEqual:@"remove"]) [app removeAttachment:url];
            else if ([action isEqual:@"edit"]) [app choosePicture:url];
            else if ([action isEqual:@"preview"]) [app previewAttachment:url];
            else if ([action isEqual:@"add"]) [app browse:app->_documents];
            else if ([action isEqual:@"once"] && (app->_once || (!app->_documents && SupportsOnce(app->_files)))) {
                app->_once=!app->_once;
                [app composeLayout];
            }
            if (app->_input.editable && !app->_window.attachedSheet) [app->_window makeFirstResponder:app->_input];
        };
    }
    [review show:_files documents:_documents once:_once];
}
- (void)composeLayout {
    BOOL recording = _recorder != nil;
    BOOL writable = [self canWrite];
    BOOL ready = recording || _files.count || Trim(_input.string).length || _editing;
    NSString *summary = nil;
    MWComposition *state = State(_active);
    if (recording) {
        NSInteger seconds = _recorder.currentTime;
        summary = [NSString stringWithFormat:@"%@  ·  %ld:%02ld", _recorder.recording ? MWL(@"Recording") : MWL(@"Paused"), seconds/60, seconds%60];
        if (_reply) summary = [summary stringByAppendingFormat:@"  ·  %@", MWLFill(@"Reply to {name}",@{@"name":[_store authorForMessage:_reply]})];
    } else if (_files.count) {
        NSString *label = _documents ? MWL(@"Document") : _once ? MWL(@"View once") : MWL(@"Attachment");
        summary = _files.count == 1 ? [NSString stringWithFormat:@"%@  ·  %@", label, _files.firstObject.lastPathComponent] :
            [NSString stringWithFormat:@"%lu %@  ·  %@", _files.count, _documents ? MWL(@"documents") : MWL(@"attachments"), [_files.lastObject lastPathComponent]];
        if (_reply) summary = [summary stringByAppendingFormat:@"  ·  %@", MWLFill(@"Reply to {name}",@{@"name":[_store authorForMessage:_reply]})];
    } else if (_editing) summary = [MWL(@"Editing  ·  ") stringByAppendingString:MWText(_editing)];
    else if (_reply) summary = [NSString stringWithFormat:@"%@  ·  %@", MWLFill(@"Reply to {name}",@{@"name":[_store authorForMessage:_reply]}), MWText(_reply)];
    else if (state.previewURL.length) summary = [NSString stringWithFormat:@"%@  ·  %@", state.preview ? MWL(@"Link preview") : MWL(@"Loading preview"), state.preview[@"preview"][@"title"] ?: state.previewURL];
    [self updateReview:state];
    state.displayedUpload=nil;
    if (!summary && state.uploads.count) {
        for (MWRow *upload in state.uploads.allValues) {
            if (![upload[@"chat"] isEqual:_store.selection]) continue;
            state.displayedUpload=upload[@"id"];
            NSNumber *left=upload[@"seconds_left"];
            NSString *eta=left?[NSString stringWithFormat:@"  ·  %ld:%02ld",left.integerValue/60,left.integerValue%60]:@"";
            summary=[NSString stringWithFormat:@"%@  ·  %@%%%@",upload[@"name"],upload[@"percent"],eta];
            break;
        }
    }
    _cancel.toolTip=state.displayedUpload ? MWL(@"Cancel upload") : MWL(@"Cancel");
    _cancel.accessibilityLabel=_cancel.toolTip;
    _replyLabel.stringValue = summary ?: @"";
    _replyLabel.toolTip = summary;
    _replyLabel.hidden = _cancel.hidden = summary == nil;
    _record.hidden = ready;
    _record.enabled = writable;
    _send.hidden = !ready;
    _send.enabled = writable && ready;
    _send.toolTip = recording ? MWL(@"Send voice message") : _editing ? MWL(@"Save edit") : MWL(@"Send");
    [_send setAccessibilityLabel:_send.toolTip];
    _input.editable = writable && !recording;
    _entry.hidden = recording;
    _placeholder.hidden = !recording && _input.string.length != 0;
    _placeholder.stringValue = !writable ? MWL(@"This chat is read-only") :
        recording ? (_recorder.recording ? MWL(@"Pause to preview your voice message") : MWL(@"Play, resume or send")) :
        _files.count ? MWL(@"Add a caption") : @"WhatsApp";
    _emoji.enabled = writable;
    _plus.enabled = writable && !_editing && (!recording || !_recorder.recording);
    NSString *emojiIcon = !recording ? @"face.smiling" : _recorder.recording ? @"pause.fill" : @"mic.fill";
    NSString *plusIcon = !recording ? @"plus" : state.monitor.playing ? @"stop.fill" : @"play.fill";
    if (![_emoji.identifier isEqual:emojiIcon]) {
        _emoji.identifier = emojiIcon;
        _emoji.toolTip = !recording ? MWL(@"Emoji and symbols") : _recorder.recording ? MWL(@"Pause recording") : MWL(@"Resume recording");
        _emoji.image = MWSymbol(emojiIcon,_emoji.toolTip,17);
        [_emoji setAccessibilityLabel:_emoji.toolTip];
    }
    if (![_plus.identifier isEqual:plusIcon]) {
        _plus.identifier = plusIcon;
        _plus.toolTip = !recording ? MWL(@"Attach or share") : state.monitor.playing ? MWL(@"Stop preview") : MWL(@"Preview recording");
        _plus.image = MWSymbol(plusIcon,_plus.toolTip,17);
        [_plus setAccessibilityLabel:_plus.toolTip];
    }
    _root.needsLayout = YES;
}
- (void)setComposerText:(NSString *)text {
    _input.string = text ?: @"";
    _input.selectedRange = NSMakeRange(_input.string.length, 0);
    [_input scrollRangeToVisible:_input.selectedRange];
    [self composeLayout];
}
- (void)saveDraft {
    [_draftTimer invalidate];
    _draftTimer = nil;
    NSString *chat = _store.selection;
    if (!chat || ![chat isEqual:_shownChat] || _editing || _locked) return;
    NSString *text = _input.string.copy ?: @"";
    if ([_store.drafts[chat] ?: @"" isEqual:text]) return;
    _store.drafts[chat] = text;
    [self send:@{@"type":@"SaveDraft",@"chat":chat,@"text":text}];
    [self refreshList];
}
- (void)stopTyping {
    if (_typingTimer.valid) [_typingTimer fire];
    [_typingTimer invalidate];
    _typingTimer = nil;
}
- (void)textDidChange:(NSNotification *)note {
    if (note.object != _input || ![self canWrite]) return;
    MWComposition *state = State(_active);
    if (state.previewURL && ![_input.string containsString:state.previewURL]) { state.preview = nil; state.previewURL = nil; }
    [self composeLayout];
    if (_editing) return;
    [_draftTimer invalidate];
    _draftTimer = [NSTimer scheduledTimerWithTimeInterval:.45 repeats:NO block:^(NSTimer *timer) { [self saveDraft]; }];
    if (!_input.string.length) { [self stopTyping]; return; }
    MWAccount *account = _active;
    NSString *chat = _store.selection;
    if (!_typingTimer.valid) [self send:@{@"type":@"Composing", @"chat":chat, @"composing":@YES}];
    [_typingTimer invalidate];
    _typingTimer = [NSTimer scheduledTimerWithTimeInterval:3 repeats:NO block:^(NSTimer *timer) {
        [account send:@{@"type":@"Composing", @"chat":chat, @"composing":@NO}];
    }];
}
- (void)resetComposer {
    if (State(_active).dialog && NSApp.modalWindow == State(_active).dialog) [NSApp abortModal];
    [State(_active).gifGrid stopPreview];
    State(_active).gifGrid = nil;
    [self stopTyping];
    [_draftTimer invalidate]; _draftTimer = nil;
    [self cancelRecord];
    _reply = nil;
    BOOL editing = _editing != nil;
    _editing = nil;
    if (_files.count) [State(_active).edits removeObjectsForKeys:_files];
    RemoveStagedPastes(_files);
    _files = nil;
    _documents = _once = NO;
    _waitingForGIF = nil;
    MWComposition *s = State(_active);
    s.preview = nil;
    s.previewURL = nil;
    s.packMessage = s.motionMessage = nil;
    [s.pendingDownloads removeAllObjects]; [s.motionPaths removeAllObjects];
    if (editing) [self setComposerText:_store.selection ? _store.drafts[_store.selection] : @""];
    [self composeLayout];
}
- (void)cancelComposer:(id)sender {
    MWComposition *s=State(_active);
    if (s.displayedUpload && [s.uploads[s.displayedUpload][@"chat"] isEqual:_store.selection]) {
        [self send:@{@"type":@"CancelUpload",@"id":s.displayedUpload}];
        return;
    }
    if (_files.count) {
        [s.edits removeObjectsForKeys:_files];
        RemoveStagedPastes(_files);
        _files=nil;
        _once=_documents=NO;
        [self composeLayout];
    } else [self resetComposer];
    [_window makeFirstResponder:_input];
}
- (void)addQuote:(NSMutableDictionary *)cmd {
    if (_reply[@"id"]) {
        cmd[@"quoting"] = _reply[@"id"];
        if (_reply[@"chat"] && ![_reply[@"chat"] isEqual:_store.selection]) cmd[@"quote_chat"] = _reply[@"chat"];
    }
}
- (NSArray *)mentions:(NSString *)text {
    NSDictionary *chat = _store.chats[_store.selection];
    if (![chat[@"kind"] isEqual:@"group"] || ![text containsString:@"@"]) return @[];
    NSMutableSet *tokens = [NSMutableSet set];
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"(?<![\\p{L}\\p{N}])@([[:alnum:]]+)(?![\\p{L}\\p{N}])" options:0 error:NULL];
    for (NSTextCheckingResult *match in [re matchesInString:text options:0 range:NSMakeRange(0,text.length)]) {
        [tokens addObject:[text substringWithRange:[match rangeAtIndex:1]]];
    }
    NSMutableArray *ids = [NSMutableArray array];
    for (NSString *jid in chat[@"participants"]) if ([tokens containsObject:MWShortID(jid)]) [ids addObject:jid];
    if ([tokens containsObject:@"all"] && ([chat[@"admin"] boolValue] || [chat[@"participants"] count] <= 32)) [ids addObject:@"mention-all"];
    return ids;
}
- (void)submit:(id)sender {
    NSString *chat = _store.selection;
    if (![self target:_active chat:chat]) return;
    if (_recorder) { [self submitVoice]; return; }
    NSString *text = _input.string.copy;
    if (!Trim(text).length && !_files.count) return;
    NSMutableDictionary *cmd = [@{@"chat":chat,@"mentions":[self mentions:text]} mutableCopy];
    if (_editing) {
        if (![_editing[@"chat"] isEqual:chat] || !_editing[@"id"]) return;
        cmd[@"type"] = @"EditText";
        cmd[@"id"] = _editing[@"id"];
        cmd[@"text"] = text;
    } else if (_files.count) {
        if (_once && (_documents || !SupportsOnce(_files))) {
            [self toast:MWL(@"View once requires a single photo. Remove the other files or turn off View once.")];
            return;
        }
        for (NSURL *file in _files) {
            if (![NSFileManager.defaultManager isReadableFileAtPath:file.path]) {
                [self toast:MWL(@"An attachment is missing. Remove it or choose it again.")];
                return;
            }
        }
        cmd[@"type"] = @"SendFiles";
        cmd[@"paths"] = [_files valueForKey:@"path"];
        cmd[@"documents"] = MWBool(_documents);
        cmd[@"view_once"] = MWBool(_once);
        if (text.length) cmd[@"caption"] = text;
        [self addQuote:cmd];
    } else {
        cmd[@"type"] = @"SendText";
        cmd[@"text"] = text;
        MWComposition *state = State(_active);
        if (!_active.linkPreviewsDisabled && state.preview && state.previewURL && [text containsString:state.previewURL]) cmd[@"preview"] = state.preview;
        [self addQuote:cmd];
    }
    [self send:cmd];
    BOOL editing = _editing != nil;
    // The worker opens attachments later. Retain app-created images until the
    // matching upload ends. User-selected files never enter the cleanup list.
    if (!_demo) {
        for (NSURL *url in _files) if (IsStagedImage(url)) State(_active).staged[url.lastPathComponent] = url;
        _files = nil;
    }
    [self resetComposer];
    if (!editing) { [self setComposerText:@""]; [self saveDraft]; }
    [_window makeFirstResponder:_input];
    [_transcript scrollToBottom];
}

#pragma mark - Attachments
// Staged files and replies are in memory only, and are scoped to their
// account AND chat. Transfer ownership before the normal composer reset.
- (BOOL)hasPendingAttachments:(MWAccount *)account {
    MWComposition *state=objc_getAssociatedObject(account,&compositionKey);
    return state.attachments.count || state.uploads.count || state.staged.count;
}
- (void)parkAttachments {
    if (!_active || !_shownChat || !_files.count) return;
    MWComposition *s=State(_active);
    MWAttachmentDraft *draft=s.attachments[_shownChat] ?: [MWAttachmentDraft new];
    draft.files=draft.files.count ? [draft.files arrayByAddingObjectsFromArray:_files] : _files;
    draft.reply=_reply ?: draft.reply;
    draft.documents |= _documents;
    draft.once |= _once;
    s.attachments[_shownChat]=draft;
    _files=nil;
}
- (void)restoreAttachments {
    if (!_active || !_shownChat || _locked || ![_shownChat isEqual:_store.selection] || _editing || _recorder) return;
    MWComposition *s=State(_active);
    MWAttachmentDraft *draft=s.attachments[_shownChat];
    if (!draft.files.count) return;
    _files=_files.count ? [draft.files arrayByAddingObjectsFromArray:_files] : draft.files;
    _documents |= draft.documents;
    _once |= draft.once;
    _reply=_reply ?: draft.reply;
    [s.attachments removeObjectForKey:_shownChat];
    [self composeLayout];
}
- (void)restoreRefusedFiles:(MWRow *)event account:(MWAccount *)account {
    NSString *chat=event[@"chat"];
    if (!chat.length || !account.store.chats[chat]) return;
    MWComposition *s=State(account);
    NSMutableArray *files=[NSMutableArray array];
    for (NSString *path in event[@"paths"]) {
        if (![path isKindOfClass:NSString.class] || !path.isAbsolutePath) continue;
        NSURL *url=[NSURL fileURLWithPath:path];
        if (IsStagedImage(url)) {
            if (![s.staged[url.lastPathComponent] isEqual:url]) continue;
            [s.staged removeObjectForKey:url.lastPathComponent];
        }
        [files addObject:url];
    }
    if (!files.count) return;
    MWAttachmentDraft *draft=s.attachments[chat] ?: [MWAttachmentDraft new];
    draft.files=draft.files.count ? [files arrayByAddingObjectsFromArray:draft.files] : files;
    draft.documents |= [event[@"documents"] boolValue];
    draft.once |= [event[@"view_once"] boolValue];
    if (event[@"quoting"] && !draft.reply) {
        MWRow *message=[account.store message:event[@"quoting"]];
        if ([message[@"chat"] isEqual:chat]) draft.reply=message;
    }
    s.attachments[chat]=draft;
    if (_active==account && [chat isEqual:_shownChat]) [self restoreAttachments];
}
- (void)uploadEvent:(MWRow *)event account:(MWAccount *)account {
    NSNumber *identifier = event[@"id"];
    if (!identifier) return;
    MWUploadCleanup *cleanup = objc_getAssociatedObject(account, &cleanupKey);
    if (cleanup) {
        NSString *name = event[@"name"];
        if (name && cleanup.files[name]) cleanup.names[identifier] = name;
        NSString *retired = cleanup.names[identifier];
        if (retired) {
            if ([event[@"type"] isEqual:@"UploadEnded"]) {
                if (cleanup.files[retired]) RemoveStagedPastes(@[cleanup.files[retired]]);
                [cleanup.files removeObjectForKey:retired];
                [cleanup.names removeObjectForKey:identifier];
                if (!cleanup.files.count && !cleanup.names.count)
                    objc_setAssociatedObject(account,&cleanupKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            return;
        }
    }
    MWComposition *s = State(account);
    if ([event[@"type"] isEqual:@"UploadProgress"]) s.uploads[identifier] = event;
    if ([event[@"type"] isEqual:@"UploadEnded"]) {
        NSString *name = s.uploads[identifier][@"name"];
        [s.uploads removeObjectForKey:identifier];
        if (name && s.staged[name]) {
            [s.edits removeObjectForKey:s.staged[name]];
            RemoveStagedPastes(@[s.staged[name]]);
            [s.staged removeObjectForKey:name];
        }
    }
    if (account==_active && !_locked) [self composeLayout];
}
- (void)attach:(NSArray<NSURL *> *)files documents:(BOOL)documents {
    if (![self canWrite] || _recorder || _editing) { RemoveStagedPastes(files); return; }
    NSMutableOrderedSet *valid = [NSMutableOrderedSet orderedSet];
    for (NSURL *file in files) {
        NSNumber *regular = nil, *symlink = nil;
        if (!file.fileURL) continue;
        [file getResourceValue:&regular forKey:NSURLIsRegularFileKey error:NULL];
        [file getResourceValue:&symlink forKey:NSURLIsSymbolicLinkKey error:NULL];
        if (regular.boolValue && !symlink.boolValue && [NSFileManager.defaultManager isReadableFileAtPath:file.path]) [valid addObject:file];
    }
    if (!valid.count || valid.count != files.count) {
        [self toast:MWL(@"Choose readable files. Folders and aliases are unavailable.")];
        RemoveStagedPastes(files);
        return;
    }
    _files = _files.count ? [_files arrayByAddingObjectsFromArray:valid.array] : valid.array;
    // Never silently relax a view-once restriction by adding another file.
    _documents |= documents;
    [self composeLayout];
    [_window makeFirstResponder:_input];
}
// Applying an edit always stages a new file before replacing the old URL.
// A failed save stays in the editor. Never fall back to sending the source.
- (void)choosePicture:(NSURL *)original {
    MWAccount *account=_active;
    MWComposition *session=State(account);
    NSString *chat=_store.selection;
    if (![self canWrite] || _editing || _recorder || ![_files containsObject:original] || _documents) return;
    MWPictureEdit *edit=[session.edits[original] copy] ?: [[MWPictureEdit alloc] initWithData:ImageBytes(original) sticker:NO];
    MWMediaEditor *editor=[[MWMediaEditor alloc] initWithEdit:edit recipient:MWName(_store.chats[chat])];
    if (!editor) {
        [self toast:MWL(@"Choose a readable image up to 32 megapixels and 64 MB.")];
        return;
    }
    NSString *warning=nil;
    for (;;) {
        session.dialog=editor.window;
        NSModalResponse response=[editor run:warning];
        session.dialog=nil;
        if (response!=NSModalResponseOK || account!=_active || ![chat isEqual:_store.selection] ||
            ![self canWrite] || objc_getAssociatedObject(account,&compositionKey)!=session || ![_files containsObject:original]) return;
        NSURL *url=StagePhoto(edit.PNG);
        if (!url) { warning=MWL(@"Could not save your changes. Try again or cancel to discard the edits."); continue; }
        [edit discardPreview];
        [session.edits removeObjectForKey:original];
        session.edits[url]=edit;
        NSMutableArray *edited=_files.mutableCopy;
        edited[[edited indexOfObject:original]]=url;
        _files=edited.copy;
        RemoveStagedPastes(@[original]);
        [self composeLayout];
        [_window makeFirstResponder:_input];
        return;
    }
}
// Only the explicit camera action asks macOS for capture access.
- (void)capturePicture {
    MWAccount *account=_active;
    NSString *chat=_store.selection;
    MWComposition *session=State(account);
    if (![self canWrite] || _editing || _recorder) return;
    IKPictureTaker *picker=IKPictureTaker.pictureTaker;
    [picker setValue:@YES forKey:IKPictureTakerAllowsVideoCaptureKey];
    [picker setValue:@NO forKey:IKPictureTakerAllowsFileChoosingKey];
    [picker setValue:@NO forKey:IKPictureTakerShowRecentPictureKey];
    [picker setValue:@NO forKey:IKPictureTakerUpdateRecentPictureKey];
    [picker setValue:@NO forKey:IKPictureTakerShowAddressBookPictureKey];
    [picker setValue:@NO forKey:IKPictureTakerAllowsEditingKey];
    [picker setValue:[NSValue valueWithSize:NSMakeSize(4096,4096)] forKey:IKPictureTakerOutputImageMaxSizeKey];
    [picker setValue:MWL(@"Take a photo to attach") forKey:IKPictureTakerInformationalTextKey];
    [picker setInputImage:nil];
    session.dialog=picker;
    NSModalResponse result=[picker runModal];
    session.dialog=nil;
    NSImage *image=result==NSModalResponseOK ? [picker outputImage] : nil;
    [picker setInputImage:nil];
    if (!image || account!=_active || ![chat isEqual:_store.selection] || ![self canWrite] ||
        objc_getAssociatedObject(account,&compositionKey)!=session) return;
    NSBitmapImageRep *bitmap=[NSBitmapImageRep imageRepWithData:image.TIFFRepresentation];
    NSURL *url=StagePhoto([bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}]);
    if (!url) { [self toast:MWL(@"Could not stage the photo.")]; return; }
    [self attach:@[url] documents:NO];
    [self choosePicture:url];
}
- (void)takePhoto {
    MWAccount *account = _active;
    MWComposition *session = State(account);
    NSString *chat = _store.selection;
    if (![self canWrite] || _editing || _recorder) return;
    [AVCaptureDevice requestAccessForMediaType:AVMediaTypeVideo completionHandler:^(BOOL allowed) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (account != self->_active || objc_getAssociatedObject(account,&compositionKey) != session ||
                ![chat isEqual:self->_store.selection] || !self->_window.visible || self->_locked) return;
            if (!allowed) { [self toast:MWL(@"Allow camera access in System Settings to take a photo.")]; return; }
            [self capturePicture];
        });
    }];
}
- (void)previewAttachment:(NSURL *)url {
    if (![_files containsObject:url] || ![self canWrite]) return;
    MWAccount *account = _active;
    NSString *chat = _store.selection;
    NSAlert *a = [NSAlert new];
    a.messageText = url.lastPathComponent;
    NSNumber *size = nil;
    [url getResourceValue:&size forKey:NSURLFileSizeKey error:NULL];
    a.informativeText = [NSString stringWithFormat:@"%@  ·  %@", [NSByteCountFormatter stringFromByteCount:size.longLongValue countStyle:NSByteCountFormatterCountStyleFile], MWLFill(@"Draft for {name}",@{@"name":MWName(_store.chats[chat])})];
    [a addButtonWithTitle:MWL(@"Done")];
    [a addButtonWithTitle:MWL(@"Remove")];
    if (!_documents && CanEdit(url))
        [a addButtonWithTitle:MWL(@"Edit picture")];
    QLPreviewView *preview = [[QLPreviewView alloc] initWithFrame:NSMakeRect(0,0,430,320) style:QLPreviewViewStyleCompact];
    preview.shouldCloseWithWindow = NO;
    preview.previewItem = url;
    a.accessoryView = preview;
    State(account).dialog = a.window;
    NSModalResponse result = a.runModal;
    State(account).dialog = nil;
    [preview close];
    if (account!=_active || ![chat isEqual:_store.selection] || ![self canWrite] || ![_files containsObject:url]) return;
    if (result == NSAlertThirdButtonReturn) [self choosePicture:url];
    else if (result == NSAlertSecondButtonReturn) [self removeAttachment:url];
}
- (void)removeAttachment:(NSURL *)file {
    NSMutableArray *left = _files.mutableCopy;
    [State(_active).edits removeObjectForKey:file];
    [left removeObject:file]; RemoveStagedPastes(@[file]);
    _files = left.count ? left : nil;
    if (!_files.count) _documents=_once=NO;
    [self composeLayout];
}
- (void)browse:(BOOL)documents {
    MWAccount *account = _active;
    NSString *chat = _store.selection;
    NSOpenPanel *panel = NSOpenPanel.openPanel;
    panel.allowsMultipleSelection = YES;
    panel.canChooseDirectories = NO;
    panel.prompt = MWL(@"Attach");
    [panel beginSheetModalForWindow:_window completionHandler:^(NSModalResponse response) {
        if (response == NSModalResponseOK && account == self->_active && [chat isEqual:self->_store.selection]) [self attach:panel.URLs documents:documents];
    }];
}
- (void)insertMention {
    MWRow *group = _store.chats[_store.selection];
    NSMutableArray *jids = [NSMutableArray array], *names = [NSMutableArray array];
    if ([group[@"admin"] boolValue] || [group[@"participants"] count] <= 32) {
        [jids addObject:@"all"]; [names addObject:MWL(@"Everyone")];
    }
    for (NSString *jid in group[@"participants"]) {
        if ([jid isEqual:_store.me[@"id"]]) continue;
        [jids addObject:MWShortID(jid)];
        [names addObject:[_store authorForMessage:@{@"sender":jid}]];
    }
    NSInteger i = MWChoose(MWL(@"Mention a participant"),names,MWL(@"Insert"));
    if (i < 0 || ![_store.selection isEqual:group[@"id"]]) return;
    [_window makeFirstResponder:_input];
    NSRange r = _input.selectedRange;
    NSString *prefix = r.location && ![NSCharacterSet.whitespaceAndNewlineCharacterSet characterIsMember:[_input.string characterAtIndex:r.location-1]] ? @" " : @"";
    [_input insertText:[NSString stringWithFormat:@"%@@%@ ", prefix, jids[i]] replacementRange:r];
}
- (void)poll {
    MWAccount *account = _active;
    NSString *chat = _store.selection;
    NSAlert *a = Prompt(MWL(@"Create a poll"), MWLFill(@"Ask {name}. Enter one option per line.",@{@"name":MWName(_store.chats[chat])}), MWL(@"Send Poll"));
    NSView *form = [[NSView alloc] initWithFrame:NSMakeRect(0,0,340,220)];
    NSTextField *question = Field(form,194,MWL(@"Question"));
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0,34,340,150)];
    scroll.borderType = NSBezelBorder;
    scroll.hasVerticalScroller = YES;
    NSTextView *options = [[NSTextView alloc] initWithFrame:NSMakeRect(0,0,scroll.contentSize.width,150)];
    options.richText = NO;
    options.font = [NSFont systemFontOfSize:14];
    options.textContainerInset = NSMakeSize(4,5);
    options.autoresizingMask = NSViewWidthSizable;
    [options setAccessibilityLabel:MWL(@"Poll options, one per line")];
    scroll.documentView = options;
    [form addSubview:scroll];
    NSButton *multiple = [NSButton checkboxWithTitle:MWL(@"Allow multiple answers") target:nil action:NULL];
    multiple.state = NSControlStateValueOn;
    multiple.frame = NSMakeRect(0,0,330,25);
    [form addSubview:multiple];
    a.accessoryView = form;
    a.window.initialFirstResponder = question;
    while (a.runModal == NSAlertFirstButtonReturn && [self target:account chat:chat]) {
        NSString *q = Trim(question.stringValue);
        NSMutableArray *answers = [NSMutableArray array];
        NSMutableSet *seen = [NSMutableSet set];
        BOOL valid = q.length && q.length<=255;
        for (NSString *line in [options.string componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
            NSString *answer = Trim(line);
            if (!answer.length) continue;
            if (answer.length>100 || [seen containsObject:answer.lowercaseString]) valid = NO;
            [seen addObject:answer.lowercaseString];
            [answers addObject:answer];
        }
        if (valid && answers.count>=2 && answers.count<=12) {
            [self send:@{@"type":@"CreatePoll",@"chat":chat,@"question":q,@"options":answers,@"multiple":MWBool(multiple.state==NSControlStateValueOn)}];
            [_transcript scrollToBottom];
            return;
        }
        a.informativeText = MWL(@"Use a question of up to 255 characters and 2–12 distinct answers of up to 100 characters each.");
    }
}
- (void)shareContact {
    MWAccount *account = _active;
    NSString *chat = _store.selection;
    NSMutableArray *names = [NSMutableArray array], *ids = [NSMutableArray array];
    for (MWRow *contact in _store.contacts) {
        if (!contact[@"id"] || ![contact[@"saved"] boolValue]) continue;
        [ids addObject:contact[@"id"]];
        [names addObject:contact[@"full_name"] ?: contact[@"first_name"] ?: contact[@"push_name"] ?: MWShortID(contact[@"id"])];
    }
    NSInteger i = MWChoose(MWL(@"Share a contact"),names,MWL(@"Continue"));
    if (i<0 || ![self target:account chat:chat]) return;
    NSString *prompt = MWLFill(@"Share {contact} with {name}?",@{@"contact":names[i],@"name":MWName(_store.chats[chat])});
    if (MWConfirm(prompt,MWL(@"This sends their contact card, including the phone number."),MWL(@"Share")) && [self target:account chat:chat])
        [self send:@{@"type":@"SendContact",@"chat":chat,@"contact":ids[i],@"name":names[i]}];
}
- (void)shareLocation {
    MWAccount *account = _active;
    NSString *chat = _store.selection;
    NSAlert *a = Prompt(MWL(@"Send a location"), MWLFill(@"Share these coordinates with {name}.",@{@"name":MWName(_store.chats[chat])}), MWL(@"Send Location"));
    NSView *form = [[NSView alloc] initWithFrame:NSMakeRect(0,0,310,62)];
    NSTextField *lat = Field(form,36,MWL(@"Latitude in decimal degrees")), *lon = Field(form,0,MWL(@"Longitude in decimal degrees"));
    a.accessoryView = form;
    a.window.initialFirstResponder = lat;
    while (a.runModal == NSAlertFirstButtonReturn && [self target:account chat:chat]) {
        NSScanner *x = [NSScanner scannerWithString:Trim(lat.stringValue)], *y = [NSScanner scannerWithString:Trim(lon.stringValue)];
        double latitude, longitude;
        if ([x scanDouble:&latitude] && x.atEnd && fabs(latitude)<=90 && [y scanDouble:&longitude] && y.atEnd && fabs(longitude)<=180) {
            NSMutableDictionary *cmd = [@{@"type":@"SendLocation",@"chat":chat,@"latitude":@(latitude),@"longitude":@(longitude)} mutableCopy];
            [self addQuote:cmd];
            [self send:cmd]; _reply = nil; [self composeLayout];
            return;
        }
        a.informativeText = MWL(@"Use a latitude from −90 to 90 and a longitude from −180 to 180.");
    }
}
- (void)dropPreviewForAccount:(MWAccount *)account {
    MWComposition *state=objc_getAssociatedObject(account,&compositionKey);
    state.preview=nil;
    state.previewURL=nil;
    if (account==_active && !_locked) [self composeLayout];
}
- (void)previewLink {
    if (_active.linkPreviewsDisabled) { [self toast:MWL(@"Link previews are disabled in WhatsApp.")]; return; }
    NSDataDetector *detector = [NSDataDetector dataDetectorWithTypes:NSTextCheckingTypeLink error:NULL];
    NSURL *url = [detector firstMatchInString:_input.string options:0 range:NSMakeRange(0,_input.string.length)].URL;
    if (!url.host || ![@[@"http",@"https"] containsObject:url.scheme.lowercaseString] || ![_input.string containsString:url.absoluteString]) {
        [self toast:MWL(@"Enter a full web address in your message first.")];
        return;
    }
    if (!MWConfirm(MWL(@"Fetch a link preview?"), MWLFill(@"Your Mac will contact {host} directly.",@{@"host":url.host}), MWL(@"Fetch Preview"))) return;
    MWComposition *s = State(_active);
    s.previewURL = url.absoluteString; s.preview = nil;
    [self send:@{@"type":@"FetchLinkPreview",@"url":s.previewURL}];
    [self composeLayout];
}
- (void)receivePreview:(MWRow *)event {
    MWComposition *s = State(_active);
    if (_active.linkPreviewsDisabled || ![s.previewURL isEqual:event[@"url"]]) return;
    s.preview = event[@"preview"];
    if (!s.preview) { s.previewURL = nil; [self toast:MWL(@"No link preview available.")]; }
    [self composeLayout];
}
- (void)attachments:(id)sender {
    if (![self canWrite] || _editing) return;
    if (_recorder) { [self monitorVoice]; return; }
    NSMenu *menu = [NSMenu new];
    MWAccount *owner = _active;
    for (MWRow *upload in State(owner).uploads.allValues) {
        if (![upload[@"chat"] isEqual:_store.selection]) continue;
        NSString *title = [NSString stringWithFormat:@"%@  ·  %@  (%@%%)", MWL(@"Cancel upload"),upload[@"name"], upload[@"percent"]];
        [menu addItem:MWItem(title, ^{
            if (self->_active == owner && State(owner).uploads[upload[@"id"]])
                [self send:@{@"type":@"CancelUpload", @"id":upload[@"id"]}];
        })];
    }
    if (menu.numberOfItems) [menu addItem:NSMenuItem.separatorItem];
    [menu addItem:MWItem(MWL(@"Photos, videos or files…"), ^{ [self browse:NO]; })];
    [menu addItem:MWItem(MWL(@"Documents in original quality…"), ^{ [self browse:YES]; })];
    if (!_demo) [menu addItem:MWItem(MWL(@"Take Photo…"), ^{ [self takePhoto]; })];
    if (_files.count) {
        [menu addItem:MWCheck(MWL(@"Send as documents"),_documents,^{ self->_documents = !self->_documents; self->_once = NO; [self composeLayout]; })];
        if (_once || SupportsOnce(_files)) {
            [menu addItem:MWCheck(MWL(@"View once"),_once,^{ self->_once = !self->_once; self->_documents = NO; [self composeLayout]; })];
        }
        NSMenu *remove = [NSMenu new], *preview = [NSMenu new];
        NSMenu *edit=[NSMenu new];
        for (NSURL *file in _files) {
            if (!_documents && CanEdit(file)) [edit addItem:MWItem(file.lastPathComponent,^{ [self choosePicture:file]; })];
            [remove addItem:MWItem(file.lastPathComponent,^{ [self removeAttachment:file]; })];
            [preview addItem:MWItem(file.lastPathComponent,^{ [self previewAttachment:file]; })];
        }
        if (_files.count==1 && edit.numberOfItems) {
            NSURL *file=_files.firstObject;
            [menu addItem:MWItem(MWL(@"Edit picture"),^{ [self choosePicture:file]; })];
        } else if (edit.numberOfItems) [menu addItem:MWSubmenu(MWL(@"Edit picture"),edit)];
        if (_files.count==1) [menu addItem:MWItem(MWL(@"Preview attachment…"),^{ [self previewAttachment:self->_files.firstObject]; })];
        else [menu addItem:MWSubmenu(MWL(@"Preview attachments"),preview)];
        [menu addItem:MWSubmenu(MWL(@"Remove attachment"),remove)];
    } else {
        [menu addItem:NSMenuItem.separatorItem];
        [menu addItem:MWItem(MWL(@"Poll…"), ^{ [self poll]; })];
        [menu addItem:MWItem(MWL(@"Contact…"), ^{ [self shareContact]; })];
        [menu addItem:MWItem(MWL(@"Location…"), ^{ [self shareLocation]; })];
        [menu addItem:MWSubmenu(MWL(@"Stickers"), [self stickerMenu])];
        [menu addItem:MWItem(MWL(@"Search GIFs…"), ^{ [self searchGIFs]; })];
        if (!_demo && _input.string.length) [menu addItem:MWItem(MWL(@"Add link preview…"), ^{ [self previewLink]; })];
    }
    if ([_store.chats[_store.selection][@"participants"] count]) [menu addItem:MWItem(MWL(@"Mention a participant…"), ^{ [self insertMention]; })];
    MWPop(menu,_plus);
}
- (void)emoji:(id)sender {
    if (![self canWrite]) return;
    if (_recorder) {
        AVAudioPlayer *monitor = State(_active).monitor;
        [monitor stop]; State(_active).monitor = nil;
        if (_recorder.recording) [_recorder pause];
        else if (![_recorder record]) [self toast:MWL(@"Could not resume the microphone.")];
        [self composeLayout];
        return;
    }
    [_window makeFirstResponder:_input];
    [NSApp orderFrontCharacterPalette:nil];
}

#pragma mark - Attachment actions and delayed downloads
- (BOOL)attachmentAction:(NSString *)action message:(MWRow *)message {
    NSString *chat = _store.selection, *mid = message[@"id"];
    if (!chat || !mid || ![chat isEqual:message[@"chat"]] || _locked || !_cover.hidden) return NO;
    MWComposition *s = State(_active);
    MWRow *content = message[@"content"];
    NSString *path = content[@"media"][@"path"];
    if ([action isEqual:@"save"] || [action isEqual:@"sticker"]) {
        if (!path.isAbsolutePath || ![NSFileManager.defaultManager isReadableFileAtPath:path]) {
            s.pendingDownloads[mid] = action;
            if (path.isAbsolutePath) [self send:@{@"type":@"AttachmentMissing",@"chat":chat,@"message":mid,@"path":path}];
            [self send:@{@"type":@"Download",@"chat":chat,@"message":mid}];
        } else if ([action isEqual:@"sticker"]) {
            if ([path.pathExtension.lowercaseString isEqual:@"was"]) {
                [self toast:MWL(@"Animated sticker · Preview only")];
                return YES;
            }
            [self send:@{@"type":@"SaveSticker",@"path":path}];
        } else {
            NSString *name = [content[@"file_name"] lastPathComponent];
            if (!name.length || [name isEqual:@"."] || [name isEqual:@".."]) name = path.lastPathComponent;
            [self send:@{@"type":@"SaveAttachmentAs",@"source":path,@"name":name}];
        }
    } else if ([action isEqual:@"voiceSpeed"]) {
        [self send:@{@"type":@"SetChatVoiceSpeed",@"chat":chat,@"speed":@(_transcript.voiceSpeed)}];
    } else if ([action isEqual:@"viewPack"]) {
        if (s.packMessage) { [self toast:MWL(@"Loading sticker pack…")]; return YES; }
        s.packMessage = mid;
        [self send:@{@"type":@"ViewStickerPack",@"chat":chat,@"message":mid}];
        [self toast:MWL(@"Loading sticker pack…")];
    } else if ([action isEqual:@"refreshPoll"]) {
        [self send:@{@"type":@"RefreshPoll",@"chat":chat,@"message":mid}];
    } else if ([action isEqual:@"motion"]) {
        if (_recorder) { [self toast:MWL(@"Finish your recording before playing a clip.")]; return YES; }
        NSString *clip = content[@"motion"][@"path"] ?: content[@"audio"][@"path"] ?: s.motionPaths[mid];
        if (clip.isAbsolutePath && [NSFileManager.defaultManager isReadableFileAtPath:clip]) {
            [_transcript playCompanion:clip messageID:mid];
        } else {
            s.motionMessage = mid;
            [self send:@{@"type":@"DownloadMotion",@"chat":chat,@"message":mid}];
        }
    } else return NO;
    return YES;
}
- (void)attachmentEvent:(MWRow *)event {
    MWComposition *s = State(_active);
    NSString *chat = _store.selection;
    if (!chat || _locked || !_cover.hidden) return;
    if ([event[@"type"] isEqual:@"GifAnimated"]) {
        MWMediaGrid *grid = s.gifGrid;
        if (grid && grid.request == s.request && [grid.chat isEqual:chat] &&
            [grid.pendingGIF isEqual:event[@"id"]] && grid.preview.window == _window.attachedSheet) {
            grid.pendingGIF = nil;
            [grid animatePath:event[@"path"]];
        }
        return;
    }
    if ([event[@"type"] isEqual:@"StickerPackPreview"]) {
        NSString *pending = s.packMessage;
        s.packMessage = nil;
        if (!pending || event[@"error"]) return;
        MWRow *source = [_store message:pending][@"content"];
        MWRow *pack = event[@"item"];
        if (![source[@"kind"] isEqual:@"sticker_pack"] || ![pack[@"dir"] isAbsolutePath] ||
            ([source[@"name"] length] && ![source[@"name"] isEqual:pack[@"name"]])) return;
        NSArray *paths = pack[@"stickers"];
        if (!paths.count) { [self toast:MWL(@"No stickers in this pack.")]; return; }
        NSString *name = [pack[@"name"] length] ? pack[@"name"] : MWL(@"Sticker pack");
        NSString *details = [NSString stringWithFormat:@"%lu %@  ·  %@",paths.count,MWL(@"stickers"),event[@"publisher"] ?: @""];
        NSAlert *alert = Prompt(name,details,MWL(@"Add Pack"));
        NSUInteger count = MIN(paths.count, 100UL);
        NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0,0,381,MIN(335,90*((count+3)/4)))];
        scroll.drawsBackground = NO;
        scroll.hasVerticalScroller = YES;
        MWPane *tiles = [[MWPane alloc] initWithFrame:NSMakeRect(0,0,360,90*((count+3)/4))];
        scroll.documentView = tiles;
        for (NSUInteger i=0; i<count; ++i) {
            NSImageView *tile = [[NSImageView alloc] initWithFrame:NSMakeRect(90*(i%4)+4,90*(i/4)+4,82,82)];
            tile.image = Thumbnail(paths[i],164,NULL) ?: MWSymbol(@"photo",MWL(@"Preview unavailable"),18);
            MWAnimatedAttach(tile, paths[i], NO);
            [tiles addSubview:tile];
        }
        alert.accessoryView = scroll;
        s.dialog = alert.window;
        NSModalResponse answer = alert.runModal;
        s.dialog = nil;
        if (answer == NSAlertFirstButtonReturn && !_locked && State(_active) == s && [chat isEqual:_store.selection])
            [self send:@{@"type":@"AddStickerPack",@"dir":pack[@"dir"],@"name":name}];
        return;
    }
    NSString *mid = event[@"message"];
    if (![event[@"chat"] isEqual:chat] || !mid) return;
    MWRow *message = [_store message:mid];
    NSString *path = event[@"path"];
    if ([event[@"type"] isEqual:@"Motion"] && [s.motionMessage isEqual:mid]) {
        s.motionMessage = nil;
        if (message && path.isAbsolutePath && !_recorder && _window.visible) {
            s.motionPaths[mid] = path;
            [_transcript playCompanion:path messageID:mid];
        }
    } else if ([event[@"type"] isEqual:@"Media"] && s.pendingDownloads[mid]) {
        NSString *action = s.pendingDownloads[mid];
        [s.pendingDownloads removeObjectForKey:mid];
        if ([message[@"content"][@"media"][@"path"] isEqual:path] && [NSFileManager.defaultManager isReadableFileAtPath:path])
            [self attachmentAction:action message:message];
    }
}

#pragma mark - Sticker packs and GIFs
- (NSMenu *)actionsForSticker:(NSString *)path {
    if (![path.pathExtension.lowercaseString isEqual:@"webp"] || !path.isAbsolutePath || ![self canWrite]) return nil;
    MWAccount *account=_active;
    MWComposition *session=State(account);
    NSString *chat=_store.selection;
    MWRow *shelf=_store.stickers;
    NSString *filename=StickerFilename(path);
    if (!filename.length) return nil;
    BOOL (^live)(void)=^BOOL{
        return objc_getAssociatedObject(account,&compositionKey)==session && [self target:account chat:chat]
            && [NSFileManager.defaultManager isReadableFileAtPath:path];
    };
    NSMenu *menu=[NSMenu new];
    NSString *favorite=StickerCopy(shelf[@"favorites"],path,filename);
    [menu addItem:MWItem(favorite ? MWL(@"Remove from favorites") : MWL(@"Add to favorites"), ^{
        if (live()) [self send:@{@"type":favorite ? @"ForgetSticker" : @"SaveSticker", @"path":favorite ?: path}];
    })];
    NSString *recent=StickerCopy(shelf[@"recent"],path,filename);
    if (recent) [menu addItem:MWItem(MWL(@"Remove from recent"), ^{
        if (live()) [self send:@{@"type":@"RemoveRecentSticker",@"path":recent}];
    })];
    NSMenu *packs=[NSMenu new];
    for (MWRow *pack in shelf[@"packs"]) {
        NSString *dir=pack[@"dir"];
        if (![pack[@"local"] boolValue] || !dir.isAbsolutePath) continue;
        BOOL member=StickerCopy(pack[@"stickers"],path,filename)!=nil;
        [packs addItem:MWCheck(pack[@"name"] ?: MWL(@"Sticker pack"),member,^{
            if (!live()) return;
            for (MWRow *current in self->_store.stickers[@"packs"]) {
                if ([current[@"dir"] isEqual:dir] && [current[@"local"] boolValue]) {
                    [self send:@{@"type":@"SetStickerPack",@"pack":dir,@"sticker":path,@"member":MWBool(!member)}];
                    return;
                }
            }
        })];
    }
    if (packs.numberOfItems) [menu addItem:MWSubmenu(MWL(@"Sticker packs"),packs)];
    return menu;
}
- (void)searchStickers {
    MWAccount *account=_active;
    MWComposition *session=State(account);
    NSString *chat=_store.selection;
    NSAlert *prompt=Prompt(MWL(@"Search stickers"),MWL(@"Search by emoji, keyword or pack name."),MWL(@"Search"));
    NSSearchField *search=[[NSSearchField alloc] initWithFrame:NSMakeRect(0,0,300,28)];
    search.placeholderString=MWL(@"Search stickers");
    prompt.accessoryView=search;
    prompt.window.initialFirstResponder=search;
    session.dialog=prompt.window;
    NSModalResponse answer=prompt.runModal;
    session.dialog=nil;
    if (answer!=NSAlertFirstButtonReturn || objc_getAssociatedObject(account,&compositionKey)!=session || ![self target:account chat:chat]) return;
    NSArray *results=MWStickerSearch(_store.stickers,search.stringValue);
    if (!results.count) { [self toast:MWL(@"No stickers found")]; return; }
    [self chooseSticker:results title:search.stringValue removeFrom:nil];
}
- (void)chooseSticker:(NSArray *)paths title:(NSString *)title removeFrom:(NSString *)shelf {
    MWAccount *account = _active;
    NSString *chat = _store.selection;
    if (!paths.count || !chat) return;
    MWComposition *session = State(account);
    NSUInteger start = 0;
    while ([self target:account chat:chat] && State(account) == session) {
        NSArray *page = [paths subarrayWithRange:NSMakeRange(start,MIN(32UL,paths.count-start))];
        MWMediaGrid *grid = [MWMediaGrid new];
        if (shelf) grid.verb = MWL(@"Remove…");
        else grid.choices=^NSMenu *(NSString *path) {
            if (objc_getAssociatedObject(account,&compositionKey)!=session || account!=self->_active ||
                ![chat isEqual:self->_store.selection]) return nil;
            return [self actionsForSticker:path];
        };
        NSAlert *picker = [grid picker:page title:title recipient:shelf ? MWL(@"Select a sticker to remove.") : MWName(_store.chats[chat]) more:start+page.count<paths.count];
        session.dialog = picker.window;
        NSModalResponse response = picker.runModal;
        session.dialog = nil;
        if (objc_getAssociatedObject(account,&compositionKey) != session || ![self target:account chat:chat]) return;
        NSInteger choice = response == NSAlertThirdButtonReturn ? -2 : response == NSAlertFirstButtonReturn ? grid.selected : -1;
        if (choice == -2) { start += page.count; continue; }
        if (choice >= 0 && (NSUInteger)choice < page.count) {
            if (shelf) {
                BOOL saved = [shelf isEqual:@"favorites"];
                if (!saved && ![shelf isEqual:@"recent"]) return;
                NSString *path = page[choice];
                NSAlert *confirmation = Prompt(saved ? MWL(@"Remove from Favorites?") : MWL(@"Remove from Recent?"),
                    MWL(@"This changes the sticker list on this Mac and syncs to your phone. Existing messages are kept."),MWL(@"Remove"));
                confirmation.icon = grid.chosen.image;
                confirmation.buttons.firstObject.hasDestructiveAction = YES;
                confirmation.buttons.firstObject.keyEquivalent = @"";
                confirmation.buttons.lastObject.keyEquivalent = @"\r";
                session.dialog = confirmation.window;
                NSModalResponse answer = confirmation.runModal;
                session.dialog = nil;
                if (answer == NSAlertFirstButtonReturn && objc_getAssociatedObject(account,&compositionKey) == session &&
                    [self target:account chat:chat] && [_store.stickers[shelf] containsObject:path]) {
                    [self send:@{@"type":saved ? @"ForgetSticker" : @"RemoveRecentSticker", @"path":path}];
                }
                return;
            }
            if ([[(NSString *)page[choice] pathExtension].lowercaseString isEqual:@"was"]) return;
            NSMutableDictionary *cmd = [@{@"type":@"SendSticker",@"chat":chat,@"path":page[choice]} mutableCopy];
            [self addQuote:cmd]; [self send:cmd];
            _reply = nil; [self composeLayout];
        }
        return;
    }
}
- (void)makeSticker {
    MWAccount *account=_active;
    MWComposition *session=State(account);
    NSString *chat=_store.selection;
    NSOpenPanel *picker=NSOpenPanel.openPanel;
    picker.allowedContentTypes=@[UTTypePNG,UTTypeJPEG,UTTypeWebP,UTTypeGIF];
    picker.prompt=MWL(@"Choose Image");
    session.dialog=picker;
    NSModalResponse response=picker.runModal;
    session.dialog=nil;
    if (response!=NSModalResponseOK || objc_getAssociatedObject(account,&compositionKey)!=session || ![self target:account chat:chat]) return;
    NSURL *url=picker.URL;
    NSData *source=ImageBytes(url);
    MWPictureEdit *edit=[[MWPictureEdit alloc] initWithData:source sticker:YES];
    MWMediaEditor *editor=[[MWMediaEditor alloc] initWithEdit:edit recipient:MWName(_store.chats[chat])];
    if (!editor) { [self toast:MWL(@"Choose a readable image up to 32 megapixels and 64 MB.")]; return; }
    session.dialog=editor.window;
    response=[editor run:nil];
    session.dialog=nil;
    if ((response!=NSModalResponseOK && response!=MWStickerFavorite) ||
        objc_getAssociatedObject(account,&compositionKey)!=session || ![self target:account chat:chat]) return;
    if (![source isEqual:ImageBytes(url)]) { [self toast:MWL(@"The image changed. Choose it again.")]; return; }
    NSMutableDictionary *cmd=editor.stickerFields.mutableCopy;
    cmd[@"type"]=@"MakeSticker"; cmd[@"source"]=url.path;
    if (response==NSModalResponseOK) { cmd[@"chat"]=chat; [self addQuote:cmd]; }
    [self send:cmd];
    if (response==NSModalResponseOK) { _reply=nil; [self composeLayout]; }
}
- (NSMenu *)stickerMenu {
    NSMenu *menu = [NSMenu new];
    if (_demo) {
        [menu addItem:MWItem(MWL(@"Sticker packs require a linked account"),nil)];
        return menu;
    }
    MWRow *shelf = _store.stickers;
    if ([shelf[@"recent"] count] || [shelf[@"favorites"] count] || [shelf[@"received"] count] || [shelf[@"packs"] count]) {
        [menu addItem:MWItem(MWL(@"Search stickers"), ^{ [self searchStickers]; })];
        [menu addItem:NSMenuItem.separatorItem];
    }
    for (NSString *key in @[@"recent",@"favorites",@"received"]) {
        NSArray *paths = shelf[key];
        if (paths.count) [menu addItem:MWItem(MWL(key.capitalizedString),^{ [self chooseSticker:paths title:MWL(key.capitalizedString) removeFrom:nil]; })];
    }
    for (NSString *key in @[@"recent",@"favorites"]) {
        NSString *title = [key isEqual:@"recent"] ? MWL(@"Remove from recent") : MWL(@"Remove from favorites");
        if ([shelf[key] count]) [menu addItem:MWItem([title stringByAppendingString:@"…"],^{
            [self chooseSticker:self->_store.stickers[key] title:title removeFrom:key];
        })];
    }
    for (MWRow *pack in shelf[@"packs"]) {
        NSMenu *sub = [NSMenu new];
        NSArray *stickers = pack[@"stickers"];
        NSString *name = pack[@"name"] ?: MWL(@"Sticker pack");
        if (stickers.count) [sub addItem:MWItem(MWL(@"Choose a sticker…"), ^{ [self chooseSticker:stickers title:name removeFrom:nil]; })];
        if ([pack[@"local"] boolValue] && [shelf[@"favorites"] count]) {
            [sub addItem:MWItem(MWL(@"Add from favorites…"),^{
                NSArray *paths = shelf[@"favorites"];
                MWAccount *account=self->_active;
                NSString *chat=self->_store.selection;
                MWComposition *session=State(account);
                MWMediaGrid *grid=[MWMediaGrid new];
                grid.verb=MWL(@"Add");
                NSAlert *picker=[grid picker:paths title:MWL(@"Choose a favorite") recipient:name more:NO];
                session.dialog=picker.window;
                NSModalResponse result=picker.runModal;
                session.dialog=nil;
                NSInteger i=grid.selected;
                if (result==NSAlertFirstButtonReturn && i>=0 && objc_getAssociatedObject(account,&compositionKey)==session &&
                    [self target:account chat:chat] && [self->_store.stickers[@"favorites"] containsObject:paths[i]]) [self send:@{@"type":@"SetStickerPack",@"pack":pack[@"dir"],@"sticker":paths[i],@"member":@YES}];
            })];
        }
        if (stickers.count) [sub addItem:MWItem(MWL(@"Share pack…"),^{
            NSString *chat = self->_store.selection;
            MWAccount *account = self->_active;
            if (chat && MWConfirm(MWL(@"Send sticker pack?"), [NSString stringWithFormat:@"%@ to %@", name, MWName(self->_store.chats[chat])],MWL(@"Send")) && [self target:account chat:chat])
                [self send:@{@"type":@"SendStickerPack", @"dir":pack[@"dir"], @"chat":chat}];
        })];
        [sub addItem:MWItem(MWL(@"Delete pack…"), ^{
            if (MWConfirm(MWL(@"Delete this sticker pack?"),name,MWL(@"Delete"))) [self send:@{@"type":@"DeleteStickerPack",@"dir":pack[@"dir"]}];
        })];
        [menu addItem:MWSubmenu(name,sub)];
    }
    if (menu.numberOfItems) [menu addItem:NSMenuItem.separatorItem];
    [menu addItem:MWItem(MWL(@"Make sticker from photo…"),^{ [self makeSticker]; })];
    [menu addItem:MWItem(MWL(@"Create sticker pack…"),^{
        NSString *name = MWAsk(MWL(@"Create sticker pack"),MWL(@"Name the new pack."),@"",MWL(@"Create"));
        if (name.length) [self send:@{@"type":@"CreateStickerPack", @"name":name}];
    })];
    [menu addItem:MWItem(MWL(@"Import pack from file…"),^{ [self send:@{@"type":@"PickStickerArchive"}]; })];
    [menu addItem:MWItem(MWL(@"Import pack from link…"),^{
        NSString *link = MWAsk(MWL(@"Import sticker pack"),MWL(@"Paste a sticker pack link."),@"",MWL(@"Import"));
        if (link.length) [self send:@{@"type":@"ImportStickerUrl",@"url":link}];
    })];
    return menu;
}
- (void)requestGIFPage:(NSNumber *)offset {
    MWComposition *s = State(_active);
    s.request++;
    _waitingForGIF = _store.selection;
    [self send:@{@"type":@"SearchGifs",@"query":s.query,@"key":s.gifKey,@"offset":offset,@"request":@(s.request)}];
    [self toast:MWL(@"Searching GIPHY…")];
}
- (void)searchGIFs {
    if (_demo) { [self toast:MWL(@"GIF search requires a linked account.")]; return; }
    MWAccount *account = _active;
    NSString *chat = _store.selection;
    MWComposition *s = State(account);
    NSAlert *a = Prompt(MWL(@"Search GIPHY"),MWL(@"Your query goes to GIPHY. Leave it blank for trending GIFs. Your API key stays in memory for this session."),MWL(@"Search"));
    NSView *form = [[NSView alloc] initWithFrame:NSMakeRect(0,0,325,62)];
    NSTextField *query = Field(form,36,MWL(@"Search GIFs"));
    query.stringValue = s.query ?: @"";
    NSSecureTextField *key = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(0,0,325,26)];
    key.placeholderString = MWL(@"GIPHY API key");
    key.stringValue = s.gifKey ?: NSProcessInfo.processInfo.environment[@"ZAPFAST_GIPHY_KEY"] ?: @"";
    [form addSubview:key];
    a.accessoryView = form;
    a.window.initialFirstResponder = query;
    s.dialog = a.window;
    NSModalResponse answer = a.runModal;
    s.dialog = nil;
    if (answer != NSAlertFirstButtonReturn || objc_getAssociatedObject(account,&compositionKey) != s || ![self target:account chat:chat]) return;
    if (!Trim(key.stringValue).length) { [self toast:MWL(@"Enter a GIPHY API key to search.")]; return; }
    s.gifKey = Trim(key.stringValue); s.query = Trim(query.stringValue);
    [self requestGIFPage:@0];
}
- (void)showGIFs:(MWRow *)event {
    MWAccount *account = _active;
    MWComposition *s = State(account);
    NSString *chat = _store.selection;
    if (![chat isEqual:_waitingForGIF] || s.request != [event[@"request"] unsignedIntegerValue]) return;
    _waitingForGIF = nil;
    if (event[@"error"]) { [self toast:event[@"error"]]; return; }
    if (_window.attachedSheet || ![self target:account chat:chat]) return;
    NSMutableArray *paths = [NSMutableArray array], *items = [NSMutableArray array];
    for (MWRow *item in event[@"items"]) {
        NSString *path = item[@"still"] ?: item[@"animated"];
        if (path.isAbsolutePath && [item[@"id"] length]) { [paths addObject:path]; [items addObject:item]; }
    }
    if (!paths.count) { [self toast:MWL(@"No GIF previews available.")]; return; }
    MWMediaGrid *grid = [MWMediaGrid new];
    grid.gifs = items; grid.chat = chat; grid.request = s.request;
    s.gifGrid = grid;
    __weak MWMediaGrid *weakGrid = grid;
    grid.fetchAnimation = ^(NSString *identifier) {
        if (s.gifGrid != weakGrid || s.request != weakGrid.request || objc_getAssociatedObject(account,&compositionKey) != s ||
            ![self target:account chat:chat]) return;
        [self send:@{@"type":@"FetchGifAnimation", @"id":identifier}];
    };
    NSNumber *next = event[@"next_offset"];
    NSAlert *picker = [grid picker:paths title:@"GIPHY" recipient:MWName(_store.chats[chat]) more:next != nil];
    [picker beginSheetModalForWindow:_window completionHandler:^(NSModalResponse response) {
        [grid stopPreview];
        if (s.gifGrid != grid || objc_getAssociatedObject(account,&compositionKey) != s || grid.request != s.request) return;
        s.gifGrid = nil;
        if (![self target:account chat:chat]) return;
        if (response == NSAlertThirdButtonReturn && next) [self requestGIFPage:next];
        else if (response == NSAlertFirstButtonReturn && (NSUInteger)grid.selected < grid.gifs.count) {
            NSString *identifier = grid.gifs[grid.selected][@"id"];
            NSMutableDictionary *cmd = [@{@"type":@"SendGif",@"id":identifier,@"chat":chat} mutableCopy];
            [self addQuote:cmd]; [self send:cmd];
            self->_reply = nil; [self composeLayout];
        }
    }];
}

#pragma mark - Native microphone, playback and conversion
- (void)record:(id)sender {
    MWAccount *account = _active;
    MWComposition *session = State(account);
    NSString *chat = _store.selection;
    if (_demo) { [self toast:MWL(@"Voice recording requires a linked account.")]; return; }
    if (![self target:account chat:chat] || _recorder || _editing || _files.count || Trim(_input.string).length) return;
    [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:^(BOOL allowed) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (objc_getAssociatedObject(account,&compositionKey) != session || ![self target:account chat:chat] ||
                !self->_window.visible || self->_recorder || self->_editing || self->_files.count || Trim(self->_input.string).length) return;
            if (!allowed) { [self toast:MWL(@"Allow microphone access in System Settings to record.")]; return; }
            NSURL *file = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingString:@".caf"]]];
            NSDictionary *format = @{AVFormatIDKey:@(kAudioFormatLinearPCM),AVSampleRateKey:@48000,AVNumberOfChannelsKey:@1,
                                     AVLinearPCMBitDepthKey:@32,AVLinearPCMIsFloatKey:@YES,AVLinearPCMIsBigEndianKey:@NO};
            AVAudioRecorder *recorder = [[AVAudioRecorder alloc] initWithURL:file settings:format error:NULL];
            if (![recorder record]) {
                [NSFileManager.defaultManager removeItemAtURL:file error:NULL];
                [self toast:MWL(@"The microphone could not start.")]; return;
            }
            [self->_transcript stopPlayback];
            self->_recorder = recorder;
            self->_voiceTimer = [NSTimer scheduledTimerWithTimeInterval:.4 repeats:YES block:^(NSTimer *timer) {
                if (recorder.currentTime >= 3599 && recorder.recording) [recorder pause];
                [self composeLayout];
            }];
            [self composeLayout];
        });
    }];
}
- (void)monitorVoice {
    MWComposition *s = State(_active);
    if (!_recorder || _recorder.recording) return;
    if (s.monitor.playing) [s.monitor stop];
    else {
        s.monitor = [[AVAudioPlayer alloc] initWithContentsOfURL:_recorder.url error:NULL];
        if (![s.monitor play]) [self toast:MWL(@"This recording cannot be previewed.")];
    }
    [self composeLayout];
}
- (void)cancelRecord {
    [_voiceTimer invalidate]; _voiceTimer = nil;
    [State(_active).monitor stop]; State(_active).monitor = nil;
    if (!_recorder) return;
    NSURL *file = _recorder.url;
    [_recorder stop]; _recorder = nil;
    [NSFileManager.defaultManager removeItemAtURL:file error:NULL];
    [self composeLayout];
}
- (void)submitVoice {
    MWAccount *account = _active;
    MWComposition *session = State(account);
    NSString *chat = _store.selection;
    if (!_recorder || ![self target:account chat:chat]) return;
    if (_recorder.currentTime < .3) { [self toast:MWL(@"Record a longer voice message.")]; return; }
    [State(account).monitor stop]; State(account).monitor = nil;
    [_voiceTimer invalidate]; _voiceTimer = nil;
    NSURL *file = _recorder.url;
    [_recorder stop]; _recorder = nil;
    NSURL *raw = [file.URLByDeletingPathExtension URLByAppendingPathExtension:@"f32"];
    NSMutableDictionary *command = [@{@"type":@"SendVoice",@"chat":chat,@"path":raw.path} mutableCopy];
    [self addQuote:command];
    _reply = nil; [self composeLayout];
    // AVAudioRecorder writes a CAF file. Stream just the samples off the main
    // thread. The worker accepts little-endian f32 mono at exactly 48 kHz.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        AVAudioFile *input = [[AVAudioFile alloc] initForReading:file commonFormat:AVAudioPCMFormatFloat32 interleaved:NO error:NULL];
        BOOL ok = input && input.processingFormat.channelCount == 1 && input.processingFormat.sampleRate == 48000 && input.length > 0;
        NSOutputStream *stream = [NSOutputStream outputStreamWithURL:raw append:NO];
        [stream open];
        AVAudioPCMBuffer *chunk = ok ? [[AVAudioPCMBuffer alloc] initWithPCMFormat:input.processingFormat frameCapacity:16384] : nil;
        while (ok && input.framePosition < input.length) {
            if (![input readIntoBuffer:chunk error:NULL] || !chunk.frameLength) { ok = NO; break; }
            const uint8_t *bytes = (const uint8_t *)chunk.floatChannelData[0];
            NSInteger left = chunk.frameLength * sizeof(float);
            while (left) {
                NSInteger n = [stream write:bytes maxLength:left];
                if (n <= 0) { ok = NO; break; }
                left -= n; bytes += n;
            }
        }
        [stream close];
        [NSFileManager.defaultManager removeItemAtURL:file error:NULL];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (ok && objc_getAssociatedObject(account,&compositionKey) == session && [self target:account chat:chat]) {
                [self send:command];
                [account.engine removeVoiceFileWhenSent:raw];
            } else {
                [NSFileManager.defaultManager removeItemAtURL:raw error:NULL];
                if (self->_active == account && objc_getAssociatedObject(account,&compositionKey) == session)
                    [self toast:MWL(@"The recording could not be sent.")];
            }
        });
    });
}
@end
