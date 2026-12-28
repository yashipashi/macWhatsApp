#import "MWThumbnails.h"
#import <AVFoundation/AVFoundation.h>
#import <VideoToolbox/VTErrors.h>
#include <assert.h>

// Every assignment, including the asynchronous error image, belongs on AppKit's thread.
@interface TestImageView : NSImageView
@end
@implementation TestImageView
- (void)setImage:(NSImage *)image {
    assert(NSThread.isMainThread);
    [super setImage:image];
}
@end

static NSData *jpeg(NSInteger width, NSInteger height) {
    NSBitmapImageRep *rep=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
        pixelsWide:width pixelsHigh:height bitsPerSample:8 samplesPerPixel:3 hasAlpha:NO
        isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    memset(rep.bitmapData,0x80,rep.bytesPerRow*height);
    return [rep representationUsingType:NSBitmapImageFileTypeJPEG properties:@{}];
}

static NSDictionary *photo(NSString *path) {
    return @{@"content":@{@"kind":@"image",@"media":@{@"path":path}}};
}

static TestImageView *load(MWThumbnails *loader, NSDictionary *message) {
    TestImageView *view=[TestImageView new];
    [loader load:message into:view];
    return view;
}

// Jobs are registered and retired on the main thread. Pump the run loop until
// publication so a synchronous cache hit cannot race the end of a decode.
static NSUInteger jobCount(MWThumbnails *loader) {
    return [[loader valueForKey:@"jobs"] count];
}
static void drain(MWThumbnails *loader) {
    NSDate *limit=[NSDate dateWithTimeIntervalSinceNow:10];
    NSOperationQueue *queue=[loader valueForKey:@"queue"];
    while (jobCount(loader) || queue.operationCount) {
        assert(limit.timeIntervalSinceNow>0);
        CFRunLoopRunInMode(kCFRunLoopDefaultMode,0.01,true);
    }
}

static void testPreloading(NSString *directory) {
    MWThumbnails *loader=[MWThumbnails new];
    NSData *data=jpeg(1024,512);
    NSMutableArray *photos=[NSMutableArray array];
    for (NSString *file in @[@"a.jpg",@"b.jpg",@"c.jpg",@"private.jpg",@"nested.jpg"]) {
        NSString *path=[directory stringByAppendingPathComponent:file];
        assert([data writeToFile:path atomically:YES]);
        [photos addObject:photo(path)];
    }
    NSDictionary *poster=@{@"content":@{@"kind":@"video"},@"poster":[data base64EncodedStringWithOptions:0]};
    NSDictionary *once=@{@"content":photos[3][@"content"],@"view_once":@YES};
    NSDictionary *nested=@{@"content":@{@"kind":@"image",@"media":photos[4][@"content"][@"media"],@"view_once":@YES}};
    [loader warm:@[once,nested,photos[0],photos[0],poster,photos[1],photos[2]]];
    assert(jobCount(loader)==3);
    drain(loader);
    // No run loop between load and the assertions. These three hits must be immediate.
    NSImage *image=load(loader,photos[0]).image, *frame=load(loader,poster).image;
    assert(image.representations.firstObject.pixelsWide==768);
    assert(frame.representations.firstObject.pixelsWide==384);
    assert(load(loader,photos[1]).image);
    for (NSDictionary *cold in @[photos[2],photos[3],photos[4]]) {
        TestImageView *view=load(loader,cold);
        assert(!view.image);
        [loader detach:view];
    }
    assert(!jobCount(loader));
    drain(loader);
    [loader reset];
    TestImageView *after=load(loader,photos[0]);
    assert(!after.image);
    drain(loader);
    assert(after.image);
}

static void testLinkPosters(NSString *directory) {
    MWThumbnails *loader=[MWThumbnails new];
    NSOperationQueue *queue=[loader valueForKey:@"queue"];
    NSString *path=[directory stringByAppendingPathComponent:@"unrelated.jpg"];
    assert([jpeg(20,80) writeToFile:path atomically:YES]);
    NSString *url=@"https://example.invalid/reel/demo/";
    NSDictionary *content=@{@"kind":@"text", @"text":url, @"preview":@{@"url":url},
                            @"media":@{@"path":path}};
    NSString *poster=[jpeg(640,320) base64EncodedStringWithOptions:0];
    NSDictionary *link=@{@"content":content, @"poster":poster};
    NSMutableDictionary *once=content.mutableCopy;
    once[@"view_once"]=@YES;
    NSString *oversized=[@"" stringByPaddingToLength:128*1024+1 withString:@"A" startingAtIndex:0];
    NSArray *excluded=@[@{@"content":content},
                        @{@"content":content, @"poster":oversized},
                        @{@"content":content, @"poster":poster, @"apple":@YES},
                        @{@"content":content, @"poster":poster, @"view_once":@YES},
                        @{@"content":once, @"poster":poster}];

    // Neither the preview URL nor a valid file path may start a job for text.
    queue.suspended=YES;
    [loader warm:excluded];
    for (NSDictionary *message in excluded) assert(!load(loader,message).image);
    assert(!jobCount(loader) && !queue.operationCount);
    [loader warm:@[link]];
    TestImageView *visible=load(loader,link), *reused=load(loader,link);
    [loader load:excluded.firstObject into:reused];
    assert(jobCount(loader)==1 && queue.operationCount==1);
    queue.suspended=NO;
    drain(loader);
    NSImageRep *rep=visible.image.representations.firstObject;
    assert(rep.pixelsWide==384 && rep.pixelsHigh==192 && !reused.image);
    assert(load(loader,link).image==visible.image);
    for (NSDictionary *message in excluded) assert(!load(loader,message).image);
    assert(!jobCount(loader));
    puts("PASS embedded link posters, URL and path isolation, privacy and cell reuse");
}

static void testReuseAndCancellation(NSString *path) {
    MWThumbnails *loader=[MWThumbnails new];
    NSOperationQueue *queue=[loader valueForKey:@"queue"];
    NSDictionary *message=photo(path);
    queue.suspended=YES;
    [loader warm:@[message]];
    TestImageView *a=load(loader,message), *b=load(loader,message), *reused=load(loader,message);
    assert(jobCount(loader)==1 && queue.operationCount==1);
    [loader detach:reused];
    [loader warm:@[]]; // Scrolling past a prefetch must preserve visible subscribers.
    assert(jobCount(loader)==1);
    queue.suspended=NO;
    drain(loader);
    assert(a.image && a.image==b.image && !reused.image);

    [loader reset];
    queue.suspended=YES;
    [loader warm:@[message]];
    [loader load:message into:reused];
    [loader detach:reused];
    assert(jobCount(loader)==1); // Still near the viewport.
    [loader warm:@[]];
    assert(!jobCount(loader));
    [loader load:message into:reused];
    [loader detach:reused];
    assert(!jobCount(loader));
    [loader load:message into:reused];
    [loader reset];
    assert(!jobCount(loader));
    TestImageView *current=load(loader,message);
    assert(!current.image);
    queue.suspended=NO;
    drain(loader);
    assert(!reused.image && current.image);

    // A second download can replace the bytes at the same path.
    assert([jpeg(128,256) writeToFile:path atomically:YES]);
    [loader invalidatePath:path];
    TestImageView *replacement=load(loader,message);
    assert(!replacement.image);
    drain(loader);
    assert(replacement.image && replacement.image!=current.image);
    assert(replacement.image.size.height>replacement.image.size.width);
    assert(current.image.size.height<current.image.size.width);

    // Complete an old decode, keeping its main-thread callback queued. A
    // subsequent request with the same key must own its own publication.
    [loader reset];
    TestImageView *stale=load(loader,message);
    dispatch_semaphore_t ready=dispatch_semaphore_create(0);
    [queue addBarrierBlock:^{ dispatch_semaphore_signal(ready); }];
    assert(dispatch_semaphore_wait(ready,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC))==0);
    assert(!stale.image && jobCount(loader)==1);
    [loader invalidatePath:path];
    assert([jpeg(128,64) writeToFile:path atomically:YES]);
    TestImageView *fresh=load(loader,message);
    drain(loader);
    assert(!stale.image && fresh.image.size.width>fresh.image.size.height);
}

static void testInvalidData(NSString *path) {
    MWThumbnails *loader=[MWThumbnails new];
    assert([@"not a JPEG" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil]);
    TestImageView *bad=load(loader,photo(path));
    TestImageView *poster=load(loader,@{@"content":@{@"kind":@"video"},@"poster":@"%%%"});
    drain(loader);
    assert(bad.toolTip.length && bad.image && !poster.image);
    // A failed read must not poison the cache when a valid file appears.
    assert([jpeg(64,64) writeToFile:path atomically:YES]);
    TestImageView *retry=load(loader,photo(path));
    drain(loader);
    assert(retry.image && !retry.toolTip.length);
}

// Wrap a generated JPEG in a silent QuickTime track. No video encoder is needed.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
static void testMovie(NSString *path) {
    AVAssetWriter *writer=[AVAssetWriter assetWriterWithURL:[NSURL fileURLWithPath:path]
        fileType:AVFileTypeQuickTimeMovie error:nil];
    CMVideoFormatDescriptionRef format=NULL;
    assert(CMVideoFormatDescriptionCreate(NULL,kCMVideoCodecType_JPEG,160,96,NULL,&format)==noErr);
    AVAssetWriterInput *input=[AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo
        outputSettings:nil sourceFormatHint:format];
    [writer addInput:input];
    assert([writer startWriting]);
    [writer startSessionAtSourceTime:kCMTimeZero];
    NSData *data=jpeg(160,96);
    size_t length=data.length;
    CMBlockBufferRef bytes=NULL;
    assert(CMBlockBufferCreateWithMemoryBlock(NULL,NULL,length,NULL,NULL,0,length,0,&bytes)==noErr);
    assert(CMBlockBufferReplaceDataBytes(data.bytes,bytes,0,length)==noErr);
    CMSampleTimingInfo timing={CMTimeMake(1,2),kCMTimeZero,kCMTimeInvalid};
    CMSampleBufferRef sample=NULL;
    assert(CMSampleBufferCreateReady(NULL,bytes,format,1,1,&timing,1,&length,&sample)==noErr);
    assert([input appendSampleBuffer:sample]);
    CFRelease(sample);
    CFRelease(bytes);
    CFRelease(format);
    [input markAsFinished];
    [writer endSessionAtSourceTime:CMTimeMake(1,2)];
    dispatch_semaphore_t done=dispatch_semaphore_create(0);
    [writer finishWritingWithCompletionHandler:^{ dispatch_semaphore_signal(done); }];
    assert(dispatch_semaphore_wait(done,dispatch_time(DISPATCH_TIME_NOW,10*NSEC_PER_SEC))==0);
    assert(writer.status==AVAssetWriterStatusCompleted);
    MWThumbnails *loader=[MWThumbnails new];
    NSDictionary *movie=@{@"content":@{@"kind":@"video",@"media":@{@"path":path}}};
    [loader warm:@[movie]];
    assert(jobCount(loader)==1);
    drain(loader);
    TestImageView *view=load(loader,movie);
    if (!view.image) {
        [loader detach:view];
        drain(loader);
        // Some test sandboxes deny VideoToolbox. Only skip if the independent
        // system reader fails on the same sample with that specific error.
        AVURLAsset *asset=[AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:path] options:nil];
        AVAssetImageGenerator *reader=[AVAssetImageGenerator assetImageGeneratorWithAsset:asset];
        NSError *error=nil;
        CGImageRef thumb=[reader copyCGImageAtTime:kCMTimeZero actualTime:NULL error:&error];
        NSError *cause=error.userInfo[NSUnderlyingErrorKey];
        if (thumb) CGImageRelease(thumb);
        else if (error.code==AVErrorDecodeFailed && [cause.domain isEqual:NSOSStatusErrorDomain] &&
                 cause.code==kVTVideoDecoderMalfunctionErr) {
            puts("SKIP local video frame decode (system VideoToolbox decoder unavailable)");
            return;
        }
    }
    assert(view.image.size.width==160 && view.image.size.height==96);
    puts("PASS cached local video frame");
}
#pragma clang diagnostic pop

int main(void) { @autoreleasepool {
    [NSApplication.sharedApplication setActivationPolicy:NSApplicationActivationPolicyProhibited];
    NSString *directory=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    assert([NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:NO attributes:nil error:nil]);
    testPreloading(directory);
    testLinkPosters(directory);
    testReuseAndCancellation([directory stringByAppendingPathComponent:@"a.jpg"]);
    testInvalidData([directory stringByAppendingPathComponent:@"broken.jpg"]);
    testMovie([directory stringByAppendingPathComponent:@"video.mov"]);
    assert([NSFileManager.defaultManager removeItemAtPath:directory error:nil]);
    puts("PASS bounded thumbnail preloading, posters, privacy, deduplication, reuse, invalidation and errors");
    return 0;
}}
