#import "MWAppleAttachment.h"
#import <unistd.h>
#import <AudioToolbox/AudioToolbox.h>
#import <AVFoundation/AVFoundation.h>
#import <ImageIO/ImageIO.h>
#import <sys/stat.h>
#import <assert.h>

static NSData *jpeg(NSInteger width, NSInteger height) {
    CGColorSpaceRef space=CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx=CGBitmapContextCreate(NULL,width,height,8,0,space,(CGBitmapInfo)kCGImageAlphaNoneSkipLast);
    CGImageRef image=CGBitmapContextCreateImage(ctx);
    NSMutableData *data=[NSMutableData data];
    CGImageDestinationRef dest=CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data,CFSTR("public.jpeg"),1,NULL);
    CGImageDestinationAddImage(dest,image,NULL);
    assert(CGImageDestinationFinalize(dest));
    CFRelease(dest); CGImageRelease(image); CGContextRelease(ctx); CGColorSpaceRelease(space);
    return data;
}

// Self-contained fixtures avoid relying on hardware encoders in test sessions.
// A single 192x128 teal HEVC frame from FFmpeg's color filter in a HEIF file.
static void testHEIC(NSURL *dir, NSURL *base) {
    NSData *bytes=[[NSData alloc] initWithBase64EncodedString:
        @"AAAAGGZ0eXBoZWljAAAAAG1pZjFoZWljAAABOm1ldGEAAAAAAAAAIWhkbHIAAAAAAAAAAHBpY3QAAAAAAAAAAAAAAAAAAAAA"
         "DnBpdG0AAAAAAAEAAAAeaWxvYwAAAABEAAABAAEAAAABAAABWgAAACYAAAAjaWluZgAAAAAAAQAAABVpbmZlAgAAAAABAABo"
         "dmMxAAAAAL5pcHJwAAAAoGlwY28AAAB0aHZjQwEECAAAAJ+oAAAAADzwAPz9+PgAAA8DoAABABdAAQwB//8ECAAAAwCfqAAA"
         "AwAAPLoCQKEAAQAoQgEBBAgAAAMAn6gAAAMAADygGCAgWW6kkyvAWgIAAAMAAgAAAwAyEKIAAQAHRAHBcrBiQAAAABRpc3Bl"
         "AAAAAAAAAMAAAACAAAAAEHBpeGkAAAAAAwgICAAAABZpcG1hAAAAAAAAAAEAAQOBAgMAAAAubWRhdAAAACIoAa90WkDrAgH/"
         "5qvoLH8/2qZUVGEe5JbuAxylvRWQFuEv" options:0];
    CGImageSourceRef source=CGImageSourceCreateWithData((__bridge CFDataRef)bytes,NULL);
    assert(source && CFEqual(CGImageSourceGetType(source),CFSTR("public.heic")));
    CFRelease(source);
    for (NSString *suffix in @[@"HEIC",@"heif"]) {
        NSURL *url=[base URLByAppendingPathComponent:[@"IMG_1001" stringByAppendingPathExtension:suffix]];
        assert([bytes writeToURL:url atomically:YES]);
        NSDictionary *content=MWAppleAttachment(dir,url.path,nil,nil,nil);
        assert([content[@"kind"] isEqual:@"image"] && MWAppleAttachmentIsCurrent(content));
        assert([content[@"media"][@"width"] integerValue]==192 && [content[@"media"][@"height"] integerValue]==128);
    }
    puts("PASS iPhone HEIC and HEIF extensions, encoded image and dimensions");
}

static void caf(NSURL *url) {
    AVAudioFormat *format=[[AVAudioFormat alloc] initStandardFormatWithSampleRate:16000 channels:1];
    AVAudioFile *file=[[AVAudioFile alloc] initForWriting:url settings:format.settings error:NULL];
    AVAudioPCMBuffer *buf=[[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:16000];
    buf.frameLength=16000;
    memset(buf.floatChannelData[0],0,16000*sizeof(float));
    assert([file writeFromBuffer:buf error:NULL]);
}

// 250 ms of synthetic mono silence from FFmpeg anullsrc at 44.1 kHz,
// encoded as AAC in an M4A container and in the standalone ADTS format.
static void testAAC(NSURL *dir,NSURL *base) {
    NSData *m4a=[[NSData alloc] initWithBase64EncodedString:
        @"AAAAIGZ0eXBNNEEgAAACAE00QSBpc282aXNvbWlzbzIAAAKpbW9vdgAAAGxtdmhkAAAAAAAAAAAAAAAAAACsRAAAAAAAAQAA"
         "AQAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
         "AAAAAgAAAat0cmFrAAAAXHRraGQAAAADAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAEBAAAAAAEAAAAAAAAAAAAA"
         "AAAAAAABAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAFHbWRpYQAAACBtZGhkAAAAAAAAAAAAAAAAAACsRAAAAABVxAAA"
         "AAAALWhkbHIAAAAAAAAAAHNvdW4AAAAAAAAAAAAAAABTb3VuZEhhbmRsZXIAAAAA8m1pbmYAAAAQc21oZAAAAAAAAAAAAAAA"
         "JGRpbmYAAAAcZHJlZgAAAAAAAAABAAAADHVybCAAAAABAAAAtnN0YmwAAABqc3RzZAAAAAAAAAABAAAAWm1wNGEAAAAAAAAA"
         "AQAAAAAAAAAAAAEAEAAAAACsRAAAAAAANmVzZHMAAAAAA4CAgCUAAQAEgICAF0AVAAAAAAD6AAAA+gAFgICABRIIVuUABoCA"
         "gAECAAAAEHN0dHMAAAAAAAAAAAAAABBzdHNjAAAAAAAAAAAAAAAUc3RzegAAAAAAAAAAAAAAAAAAABBzdGNvAAAAAAAAAAAA"
         "AAAobXZleAAAACB0cmV4AAAAAAAAAAEAAAABAAAAAAAAAAAAAAAAAAAAYnVkdGEAAABabWV0YQAAAAAAAAAhaGRscgAAAAAA"
         "AAAAbWRpcmFwcGwAAAAAAAAAAAAAAAAtaWxzdAAAACWpdG9vAAAAHWRhdGEAAAABAAAAAExhdmY2My4xNi4xMDAAAADMbW9v"
         "ZgAAABBtZmhkAAAAAAAAAAEAAAC0dHJhZgAAACR0ZmhkAAAAOQAAAAEAAAAAAAACyQAABAAAAAAVAgAAAAAAABR0ZmR0AQAA"
         "AAAAAAAAAAAAAAAAdHRydW4AAAMBAAAADAAAANQAAAQAAAAAFQAABAAAAAAEAAAEAAAAAAQAAAQAAAAABAAABAAAAAAEAAAE"
         "AAAAAAQAAAQAAAAABAAABAAAAAAEAAAEAAAAAAQAAAQAAAAABAAABAAAAAAEAAADEQAAAAQAAABJbWRhdN4CAExhdmM2My4y"
         "NC4xMDAAAABADgAAIAcAACAHAAAgBwAAIAcAACAHAAAgBwAAIAcAACAHAAAgBwAAIAcAACAHAAAAQ21mcmEAAAArdGZyYQEA"
         "AAAAAAABAAAAAAAAAAEAAAAAAAAAAAAAAAAAAALJAQEBAAAAEG1mcm8AAAAAAAAAQw==" options:0];
    NSData *aac=[[NSData alloc] initWithBase64EncodedString:
        @"//FQQAOf/N4CAExhdmM2My4yNC4xMDAAAABADv/xUEABf/wAACAH//FQQAF//AAAIAf/8VBAAX/8AAAgB//xUEABf/wAACAH"
         "//FQQAF//AAAIAf/8VBAAX/8AAAgB//xUEABf/wAACAH//FQQAF//AAAIAf/8VBAAX/8AAAgB//xUEABf/wAACAH//FQQAF/"
         "/AAAIAc=" options:0];
    for (NSString *ext in @[@"m4a",@"aac"]) {
        NSURL *url=[base URLByAppendingPathComponent:[@"voice" stringByAppendingPathExtension:ext]];
        NSData *bytes=[ext isEqual:@"m4a"] ? m4a : aac;
        assert([bytes writeToURL:url atomically:YES]);
        NSDictionary *content=MWAppleAttachment(dir,url.path,nil,nil,nil);
        // Some macOS sessions support AAC in MP4 but lack an ADTS parser.
        // Verify the host limitation independently before skipping raw AAC.
        if (!content && [ext isEqual:@"aac"]) {
            AudioFileID file=NULL;
            OSStatus status=AudioFileOpenURL((__bridge CFURLRef)url,kAudioFileReadPermission,kAudioFileAAC_ADTSType,&file);
            if (file) AudioFileClose(file);
            if (status==kAudioFileUnsupportedDataFormatError || status==kAudioFileUnsupportedFileTypeError) {
                printf("SKIP standalone ADTS .aac unsupported by Core Audio (OSStatus %d)\n",status);
                continue;
            }
        }
        assert([content[@"kind"] isEqual:@"audio"] && [content[@"seconds"] integerValue]==1);
        assert(MWAppleAttachmentIsCurrent(content));
        printf("PASS AAC in .%s, actual audio track and duration\n",ext.UTF8String);
    }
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
}
#pragma clang diagnostic pop

int main(void) {
    @autoreleasepool {
        NSFileManager *fm=NSFileManager.defaultManager;
        NSURL *dir=[[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
        NSURL *base=[dir URLByAppendingPathComponent:@"Attachments/ab" isDirectory:YES];
        assert([fm createDirectoryAtURL:base withIntermediateDirectories:YES attributes:nil error:NULL]);
        NSURL *photo=[base URLByAppendingPathComponent:@"My photo.jpg"];
        NSData *bytes=jpeg(95,61);
        assert([bytes writeToURL:photo atomically:YES]);
        NSDictionary *image=nil;
        for (NSString *address in @[@"Attachments/ab/My photo.jpg",@"~/Library/Messages/Attachments/ab/My photo.jpg",
              @"/Users/synthetic/Library/Messages/Attachments/ab/My photo.jpg",
              @"/System/Volumes/Data/Users/synthetic/Library/Messages/Attachments/ab/My photo.jpg",
              @"/private/var/mobile/Library/SMS/Attachments/ab/My photo.jpg",
              @"Library/Messages/Attachments/ab/My photo.jpg",
              @"file:///Users/synthetic/Library/Messages/Attachments/ab/My%20photo.jpg",photo.path,photo.absoluteString]) {
            image=MWAppleAttachment(dir,address,@"../bad",nil,nil);
            assert([image[@"kind"] isEqual:@"image"] && [image[@"name"] isEqual:@"My photo.jpg"]);
            assert([image[@"media"][@"width"] integerValue]==95 && [image[@"media"][@"height"] integerValue]==61);
            assert([image[@"media"][@"size"] integerValue]==(NSInteger)bytes.length);
            assert(MWAppleAttachmentIsCurrent(image));
            assert([MWAppleAttachmentPrefix(image,bytes.length) isEqual:bytes]);
            assert(!MWAppleAttachmentPrefix(image,bytes.length-1));
        }
        NSString *reason=nil;
        NSString *escaped=@"~/Library/Messages/Attachments/ab/My%20photo.jpg";
        assert(!MWAppleResolveAttachment(dir,escaped,@"Other.jpg",nil,nil,&reason));
        assert([reason containsString:@"missing"]);
        assert(MWAppleResolveAttachment(dir,escaped,@"My photo.jpg",nil,nil,&reason) && !reason);
        assert(!MWAppleResolveAttachment(dir,@"Attachments/ab/..%2FMy%20photo.jpg",@"../My photo.jpg",nil,nil,&reason));
        assert(!MWAppleResolveAttachment(dir,nil,@"My photo.jpg",nil,nil,&reason));
        assert([reason containsString:@"no local file path"]);
        NSURL *pending=[base URLByAppendingPathComponent:@"pending.jpg"];
        assert([NSData.data writeToURL:pending atomically:YES]);
        assert(!MWAppleResolveAttachment(dir,pending.path,nil,nil,nil,&reason));
        assert([reason containsString:@"Not downloaded"]);
        assert(chmod(photo.fileSystemRepresentation,0000)==0);
        if (getuid()!=0) {
            assert(!MWAppleResolveAttachment(dir,photo.path,nil,nil,nil,&reason));
            assert([reason containsString:@"denied"]);
        }
        assert(chmod(photo.fileSystemRepresentation,0600)==0);
        image=MWAppleResolveAttachment(dir,photo.path,nil,nil,nil,&reason);
        assert(image && !reason);
        assert((MWAppleAttachmentNeedsRefresh(@{@"apple":@YES,@"appleUnavailable":@YES})));
        assert((!MWAppleAttachmentNeedsRefresh(@{@"apple":@YES,@"content":image})));
        assert(!MWAppleAttachmentIsCurrent(@{@"media":@{@"path":photo.path}}));
        NSURL *voice=[base URLByAppendingPathComponent:@"Audio Message.caf"];
        @autoreleasepool { caf(voice); }
        NSDictionary *audio=MWAppleAttachment(dir,voice.path,nil,nil,nil);
        assert([audio[@"kind"] isEqual:@"audio"] && [audio[@"seconds"] integerValue]==1);
        testHEIC(dir,base);
        testAAC(dir,base);
        NSURL *clip=[base URLByAppendingPathComponent:@"movie.MOV"];
        testMovie(clip.path);
        NSDictionary *video=MWAppleAttachment(dir,clip.path,nil,@"video/quicktime",nil);
        assert([video[@"kind"] isEqual:@"video"]);
        assert([video[@"media"][@"width"] integerValue]==160 && [video[@"media"][@"height"] integerValue]==96);
        NSURL *doc=[base URLByAppendingPathComponent:@"Meeting.loc.vcf"];
        assert([@"BEGIN:VCARD" writeToURL:doc atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
        assert([MWAppleAttachment(dir,doc.path,nil,@"text/vcard",nil)[@"kind"] isEqual:@"document"]);
        assert(!MWAppleAttachment(dir,doc.path,nil,@"image/heic",nil));
        assert(!MWAppleAttachment(dir,doc.path,nil,@"audio/aac",nil));
        NSURL *outside=[dir URLByAppendingPathComponent:@"private.vcf"];
        assert([fm copyItemAtURL:doc toURL:outside error:NULL]);
        assert([fm createSymbolicLinkAtURL:[base URLByAppendingPathComponent:@"link"] withDestinationURL:outside error:NULL]);
        assert([fm createSymbolicLinkAtURL:[base URLByAppendingPathComponent:@"linked"] withDestinationURL:dir error:NULL]);
        assert([fm linkItemAtURL:outside toURL:[base URLByAppendingPathComponent:@"hard"] error:NULL]);
        assert(mkfifo([base URLByAppendingPathComponent:@"pipe"].fileSystemRepresentation,0600)==0);
        for (NSString *unsafe in @[outside.path,@"Attachments/ab/link",@"Attachments/ab/hard",@"Attachments/ab/pipe",
            @"Attachments/ab/linked/private.vcf",@"Attachments/ab/../../private.vcf",@"Attachments/ab",
            @"file://remote/Users/synthetic/Library/Messages/Attachments/ab/My%20photo.jpg",
            @"https://remote/Attachments/ab/My%20photo.jpg",@"/other/Attachments/ab/My photo.jpg",
            @"file:///Users/test/Library/Messages/Attachments/ab/%2e%2e/%2e%2e/private.vcf"])
            assert(!MWAppleAttachment(dir,unsafe,nil,nil,nil));
        assert([jpeg(30,20) writeToURL:photo atomically:YES]);
        assert(!MWAppleAttachmentIsCurrent(image) && !MWAppleAttachmentPrefix(image,bytes.length));
        assert((MWAppleAttachmentNeedsRefresh(@{@"apple":@YES,@"content":image})));
        NSDictionary *fresh=MWAppleAttachment(dir,photo.path,nil,nil,nil);
        assert([fresh[@"media"][@"width"] integerValue]==30 && [fresh[@"media"][@"height"] integerValue]==20);
        assert([fm removeItemAtURL:photo error:NULL]);
        assert([fm createSymbolicLinkAtURL:photo withDestinationURL:outside error:NULL]);
        assert(!MWAppleAttachmentIsCurrent(fresh));
        assert([fm removeItemAtURL:dir error:NULL]);
        puts("PASS local Messages JPEG, MOV, CAF, vCard, copied paths, confinement, descriptor reads and replacement rejection");
    }
    return 0;
}
