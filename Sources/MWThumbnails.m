#import "MWThumbnails.h"
#import "MWLocalization.h"
#import "MWAppleAttachment.h"
#import <ImageIO/ImageIO.h>
#import <AVFoundation/AVFoundation.h>

@interface MWThumbnailJob : NSObject
@property (nonatomic, strong) NSBlockOperation *work;
@property (nonatomic, strong) NSHashTable<NSImageView *> *views;
@property (nonatomic, copy) NSArray *key;
@end
@implementation MWThumbnailJob
@end

static NSArray *MWThumbnailKey(NSDictionary *message, BOOL warming) {
    NSDictionary *c=message[@"content"];
    NSString *kind=c[@"kind"], *path=c[@"media"][@"path"], *poster=message[@"poster"];
    if (warming && ([message[@"view_once"] boolValue] || [c[@"view_once"] boolValue])) return nil;
    // Isolate Messages from the WhatsApp cache. A replacement file at
    // the same path must not inherit the old image or any pending decode.
    if ([message[@"apple"] boolValue]) {
        if (!path.isAbsolutePath || !c[@"media"][@"appleRoot"] || !c[@"media"][@"appleFile"] ||
            [message[@"view_once"] boolValue] || [c[@"view_once"] boolValue]) return nil;
        if (![kind isEqual:@"image"] && ![kind isEqual:@"video"]) return nil;
        if ([c[@"media"][@"applePreview"] boolValue])
            return [kind isEqual:@"image"] ? @[@"preview",path,@{@"kind":kind,@"media":c[@"media"]}] : nil;
        return @[[kind isEqual:@"image"] ? @"photo" : @"video",path,@{@"media":c[@"media"]}];
    }
    if (path.isAbsolutePath && ([kind isEqual:@"image"] || [kind isEqual:@"sticker"])) {
        if (warming && [@[@"was",@"webp",@"gif"] containsObject:path.pathExtension.lowercaseString]) return nil;
        return @[@"photo",path];
    }
    // Link thumbnails use the same bounded, embedded JPEG as media posters.
    // A text message never authorizes a file read or a remote request.
    if ([kind isEqual:@"text"]) {
        if ([message[@"view_once"] boolValue] || [c[@"view_once"] boolValue]) return nil;
        return poster.length && poster.length<=128*1024 ? @[@"poster",poster] : nil;
    }
    if (![kind isEqual:@"video"] && ![kind isEqual:@"image"]) return nil;
    if (poster.length && poster.length<=128*1024) return @[@"poster",poster];
    return path.isAbsolutePath && [kind isEqual:@"video"] ? @[@"video",path] : nil;
}

static NSImage *MWReadThumbnail(NSArray *key, NSUInteger *cost) {
    NSString *kind=key[0], *value=key[1];
    BOOL embedded=[kind isEqual:@"poster"], preview=[kind isEqual:@"preview"];
    NSURL *url=embedded || preview ? nil : [NSURL fileURLWithPath:value];
    CGImageRef thumb=NULL;
    NSImage *image=nil;
    if (preview) {
        thumb=MWApplePreviewCreateImage(key[2],1024);
    } else if ([kind isEqual:@"video"]) {
        AVURLAsset *asset=[AVURLAsset URLAssetWithURL:url options:@{
            AVURLAssetReferenceRestrictionsKey:@(AVAssetReferenceRestrictionForbidAll),
            AVURLAssetShouldSupportAliasDataReferencesKey:@NO}];
        AVAssetImageGenerator *reader=[AVAssetImageGenerator assetImageGeneratorWithAsset:asset];
        reader.appliesPreferredTrackTransform=YES;
        reader.maximumSize=CGSizeMake(832,832);
        // Keep the synchronous call on the bounded worker queue so the
        // number of concurrent movie reads cannot grow during a fling.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        thumb=[reader copyCGImageAtTime:kCMTimeZero actualTime:NULL error:NULL];
#pragma clang diagnostic pop
    } else {
        NSData *bytes=embedded ? [[NSData alloc] initWithBase64EncodedString:value options:0] : nil;
        CGImageSourceRef source=embedded ?
            (bytes.length ? CGImageSourceCreateWithData((__bridge CFDataRef)bytes,NULL) : NULL) :
            CGImageSourceCreateWithURL((__bridge CFURLRef)url,NULL);
        if (!source) return nil;
        if (!embedded && CGImageSourceGetCount(source)>1) {
            NSDictionary *props=CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source,0,NULL));
            double pixels=[props[(__bridge id)kCGImagePropertyPixelWidth] doubleValue] *
                          [props[(__bridge id)kCGImagePropertyPixelHeight] doubleValue];
            if (pixels>0 && pixels*CGImageSourceGetCount(source)<=48000000)
                image=[[NSImage alloc] initWithContentsOfURL:url];
        }
        if (!image) {
            NSDictionary *options=@{(__bridge id)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
                                    (__bridge id)kCGImageSourceCreateThumbnailWithTransform:@YES,
                                    (__bridge id)kCGImageSourceShouldCacheImmediately:@YES,
                                    (__bridge id)kCGImageSourceThumbnailMaxPixelSize:embedded ? @384 : @768};
            thumb=CGImageSourceCreateThumbnailAtIndex(source,0,(__bridge CFDictionaryRef)options);
        }
        CFRelease(source);
    }
    if (thumb) {
        image=[[NSImage alloc] initWithCGImage:thumb size:NSZeroSize];
        *cost=CGImageGetHeight(thumb)*CGImageGetBytesPerRow(thumb);
        CGImageRelease(thumb);
    }
    return image;
}

@implementation MWThumbnails {
    NSCache<NSArray *,NSImage *> *_cache;
    NSOperationQueue *_queue;
    NSMutableDictionary<NSArray *,MWThumbnailJob *> *_jobs;
    NSMapTable<NSImageView *,MWThumbnailJob *> *_subscriptions;
    NSSet<NSArray *> *_wanted;
}
- (instancetype)init {
    if ((self=[super init])) {
        _cache=[NSCache new];
        _cache.totalCostLimit=48*1024*1024;
        _cache.countLimit=128;
        _jobs=[NSMutableDictionary new];
        _subscriptions=NSMapTable.weakToWeakObjectsMapTable;
        _queue=[NSOperationQueue new];
        _queue.name=@"org.macWhatsApp.thumbnails";
        _queue.maxConcurrentOperationCount=2;
        _queue.qualityOfService=NSQualityOfServiceUserInitiated;
    }
    return self;
}
- (void)dealloc { [_queue cancelAllOperations]; }
- (void)reset {
    [_queue cancelAllOperations];
    [_jobs removeAllObjects];
    [_subscriptions removeAllObjects];
    [_cache removeAllObjects];
    _wanted=nil;
}
- (void)invalidatePath:(NSString *)path {
    for (NSString *kind in @[@"photo",@"video"]) {
        NSArray *key=@[kind,path];
        [_jobs[key].work cancel];
        [_jobs removeObjectForKey:key];
        [_cache removeObjectForKey:key];
    }
}
- (void)enqueue:(NSArray *)key view:(NSImageView *)view {
    if (!key) return;
    NSImage *cached=[_cache objectForKey:key];
    NSDictionary *apple=key.count>2 ? key[2] : nil;
    // Validate even cached Messages thumbnails before revealing them. Keep
    // filesystem work off the main thread when scrolling through a chat.
    if (cached && (!apple || !view)) { view.image=cached; return; }
    MWThumbnailJob *job=_jobs[key];
    if (job) {
        if (view) {
            [job.views addObject:view];
            [_subscriptions setObject:job forKey:view];
            job.work.queuePriority=NSOperationQueuePriorityHigh;
        }
        return;
    }
    job=[MWThumbnailJob new];
    job.key=key;
    job.views=NSHashTable.weakObjectsHashTable;
    if (view) {
        [job.views addObject:view];
        [_subscriptions setObject:job forKey:view];
    }
    _jobs[key]=job;
    __weak MWThumbnails *weakSelf=self;
    __weak MWThumbnailJob *ticket=job;
    job.work=[NSBlockOperation blockOperationWithBlock:^{
        @autoreleasepool {
            if (!ticket || ticket.work.cancelled) return;
            NSUInteger cost=0;
            NSImage *image=nil;
            if (!apple || MWAppleAttachmentIsCurrent(apple)) {
                image=cached ?: MWReadThumbnail(key,&cost);
                // A long decode can outlive an attachment replacement.
                if (image && apple && !cached && !MWAppleAttachmentIsCurrent(apple)) image=nil;
            }
            if (!ticket || ticket.work.cancelled) return;
            dispatch_async(dispatch_get_main_queue(),^{
                MWThumbnails *loader=weakSelf;
                MWThumbnailJob *current=ticket;
                if (!loader || !current || loader->_jobs[key]!=current) return;
                [loader->_jobs removeObjectForKey:key];
                // Animation state belongs to the individual view.
                if (image && cost) [loader->_cache setObject:image forKey:key cost:cost];
                for (NSImageView *target in current.views) {
                    if (image) target.image=image;
                    else if (apple || [key[0] isEqual:@"photo"]) {
                        target.toolTip=apple ? MWL(@"No preview available. Check the original in Messages.")
                                             : MWL(@"No preview available. Use Save As… to save the file.");
                        target.image=[NSImage imageWithSystemSymbolName:@"photo.badge.exclamationmark"
                                             accessibilityDescription:MWL(@"Preview unavailable")];
                    }
                }
            });
        }
    }];
    job.work.queuePriority=view ? NSOperationQueuePriorityHigh : NSOperationQueuePriorityLow;
    [_queue addOperation:job.work];
}
- (void)load:(NSDictionary *)message into:(NSImageView *)view {
    if ([_subscriptions objectForKey:view]) [self detach:view];
    [self enqueue:MWThumbnailKey(message,NO) view:view];
}
- (void)pruneJob:(MWThumbnailJob *)job {
    if (job.views.count || _jobs[job.key]!=job) return;
    if ([_wanted containsObject:job.key]) job.work.queuePriority=NSOperationQueuePriorityLow;
    else {
        [job.work cancel];
        [_jobs removeObjectForKey:job.key];
    }
}
- (void)detach:(NSImageView *)view {
    // A recycled poster has at most one outstanding request. Avoid a scan
    // of all visible and prefetched jobs on every row removal and reuse.
    MWThumbnailJob *job=[_subscriptions objectForKey:view];
    if (!job) return;
    [_subscriptions removeObjectForKey:view];
    [job.views removeObject:view];
    [self pruneJob:job];
}
- (void)warm:(NSArray<NSDictionary *> *)nearby {
    NSMutableOrderedSet *keys=[NSMutableOrderedSet new];
    for (NSDictionary *message in nearby) {
        NSArray *key=MWThumbnailKey(message,YES);
        if (key) [keys addObject:key];
        if (keys.count==3) break;
    }
    _wanted=keys.set;
    for (MWThumbnailJob *job in _jobs.allValues) [self pruneJob:job];
    for (NSArray *key in keys) [self enqueue:key view:nil];
}
@end

@implementation MWPhotoPreviewPanel {
    __weak MWThumbnails *_loader;
}
- (instancetype)initWithMessage:(NSDictionary *)message loader:(MWThumbnails *)loader screen:(NSScreen *)screen {
    NSDictionary *media=message[@"content"][@"media"];
    if (![message[@"apple"] boolValue] || ![media[@"applePreview"] boolValue] || !MWThumbnailKey(message,NO)) return nil;
    CGFloat width=MAX(1,[media[@"width"] doubleValue]), height=MAX(1,[media[@"height"] doubleValue]);
    NSRect visible=screen.visibleFrame;
    CGFloat scale=MIN(1,MIN(NSWidth(visible)*.8/width,NSHeight(visible)*.8/height));
    NSRect frame=NSMakeRect(0,0,MAX(275,width*scale),MAX(245,height*scale));
    if (!(self=[super initWithContentRect:frame styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskResizable
        backing:NSBackingStoreBuffered defer:NO screen:screen])) return nil;
    self.releasedWhenClosed=NO;
    self.restorable=NO;
    NSImageView *photo=[[NSImageView alloc] initWithFrame:frame];
    photo.imageScaling=NSImageScaleProportionallyUpOrDown;
    self.contentView=photo;
    _loader=loader;
    [self displayImage:message];
    [self center];
    return self;
}
- (void)displayImage:(NSDictionary *)message {
    NSDictionary *media=message[@"content"][@"media"];
    BOOL still=[media[@"appleVideoPoster"] boolValue];
    self.title=still ? MWL(@"Video still") : MWL(@"Photo preview");
    self.subtitle=still ? MWL(@"Original video unavailable on this Mac") :
        [media[@"applePreview"] boolValue] ? MWL(@"Full-size photo unavailable on this Mac") : MWL(@"Full-size photo available");
    NSImageView *photo=(NSImageView *)self.contentView;
    photo.accessibilityLabel=self.title;
    _message=message.copy;
    [_loader load:message into:photo];
}
- (void)replaceMessage:(NSDictionary *)message {
    if (!_message || ![message[@"apple"] boolValue] || !MWThumbnailKey(message,NO)) return;
    if (![message[@"content"][@"kind"] isEqual:@"image"]) { [self close]; return; }
    [self displayImage:message];
}
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if (!(event.modifierFlags & (NSEventModifierFlagCommand|NSEventModifierFlagControl|NSEventModifierFlagOption|NSEventModifierFlagShift))) {
        void (^step)(NSInteger)=_step;
        switch (event.keyCode) {
            case 49: case 53: if (!event.isARepeat) [self close]; return YES;
            case 123: case 126: if (step) step(-1); return YES;
            case 124: case 125: if (step) step(1); return YES;
        }
    }
    return [super performKeyEquivalent:event];
}
- (void)close {
    NSImageView *photo=(NSImageView *)self.contentView;
    [_loader detach:photo];
    photo.image=nil;
    _message=nil;
    _step=nil;
    [super close];
}
@end
