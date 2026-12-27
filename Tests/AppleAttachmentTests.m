#import "MWAppleAttachment.h"
#import "ApplePreviewFixture.h"
#import <unistd.h>
#import <AudioToolbox/AudioToolbox.h>
#import <AVFoundation/AVFoundation.h>
#import <ImageIO/ImageIO.h>
#import <sys/stat.h>
#import <assert.h>

static NSData *encodedImage(NSInteger width, NSInteger height, CFStringRef type) {
    CGColorSpaceRef space=CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx=CGBitmapContextCreate(NULL,width,height,8,0,space,(CGBitmapInfo)kCGImageAlphaNoneSkipLast);
    CGImageRef image=CGBitmapContextCreateImage(ctx);
    NSMutableData *data=[NSMutableData data];
    CGImageDestinationRef dest=CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data,type,1,NULL);
    CGImageDestinationAddImage(dest,image,NULL);
    assert(CGImageDestinationFinalize(dest));
    CFRelease(dest); CGImageRelease(image); CGContextRelease(ctx); CGColorSpaceRelease(space);
    return data;
}

static NSData *jpeg(NSInteger width, NSInteger height) {
    return encodedImage(width,height,CFSTR("public.jpeg"));
}

static void testNumberedPhoto(NSURL *dir) {
    NSFileManager *fm=NSFileManager.defaultManager;
    NSString *uuid=NSUUID.UUID.UUIDString;
    NSString *identifier=[@"at_12_" stringByAppendingString:uuid];
    NSString *folder=[@"Attachments/af/00" stringByAppendingPathComponent:identifier];
    NSString *raw=[folder stringByAppendingPathComponent:@"image.old.JPG"];
    NSURL *original=[dir URLByAppendingPathComponent:raw];
    NSURL *caches=[dir URLByAppendingPathComponent:@"Caches/Previews"];
    NSURL *search=[caches URLByAppendingPathComponent:@"Search"];
    NSURL *mirror=[caches URLByAppendingPathComponent:folder];
    for (NSURL *url in @[original.URLByDeletingLastPathComponent,mirror,search])
        assert([fm createDirectoryAtURL:url withIntermediateDirectories:YES attributes:nil error:NULL]);
    NSURL *png=[search URLByAppendingPathComponent:[NSString stringWithFormat:@"Photos-%@.png",identifier]];
    NSURL *preflight=[mirror URLByAppendingPathComponent:@"image.old-preflight.ktx"];
    NSURL *preview=[mirror URLByAppendingPathComponent:@"image.old-preview.ktx"];
    NSData *tiny=encodedImage(48,32,CFSTR("public.png"));
    assert([jpeg(6,4) writeToURL:png atomically:YES]);
    assert(!MWAppleAttachment(dir,raw,nil,nil,nil));
    assert([encodedImage(4097,4,CFSTR("public.png")) writeToURL:png atomically:YES]);
    assert(!MWAppleAttachment(dir,raw,nil,nil,nil));
    assert([tiny writeToURL:png atomically:YES]);
    assert(!MWAppleAttachment(dir,raw,nil,@"application/pdf",nil));
    assert(!MWAppleAttachment(dir,[raw stringByReplacingOccurrencesOfString:@"at_12_" withString:@"at_1_"],nil,nil,nil));
    assert(!MWAppleAttachment(dir,[raw stringByReplacingOccurrencesOfString:@"af/00" withString:@"af/zz"],nil,nil,nil));
    assert(!MWAppleAttachment(dir,[raw stringByReplacingOccurrencesOfString:uuid withString:NSUUID.UUID.UUIDString],nil,nil,nil));
    for (NSString *invalid in @[@"at__",@"at_+2_",@"at_1_2_",@"at_١٢_",@"at_0_0",@"at_1_{"]) {
        NSString *bad=[invalid stringByAppendingString:uuid];
        NSURL *wrong=[search URLByAppendingPathComponent:[NSString stringWithFormat:@"Photos-%@.png",bad]];
        assert([tiny writeToURL:wrong atomically:YES]);
        assert(!MWAppleAttachment(dir,[raw stringByReplacingOccurrencesOfString:identifier withString:bad],nil,nil,nil));
    }
    NSURL *alias=[search URLByAppendingPathComponent:@"other.png"];
    assert([fm linkItemAtURL:png toURL:alias error:NULL]);
    assert(!MWAppleAttachment(dir,raw,nil,nil,nil));
    assert([fm removeItemAtURL:png error:NULL]);
    assert([fm createSymbolicLinkAtURL:png withDestinationURL:alias error:NULL]);
    assert(!MWAppleAttachment(dir,raw,nil,nil,nil));
    assert([fm removeItemAtURL:png error:NULL]);
    assert([fm moveItemAtURL:alias toURL:png error:NULL]);
    assert([tiny writeToURL:preflight atomically:YES]); // a PNG mislabeled as a texture
    NSDictionary *photo=MWAppleAttachment(dir,raw,nil,nil,nil);
    assert([photo[@"media"][@"applePreview"] boolValue] && [photo[@"media"][@"path"] hasSuffix:png.lastPathComponent]);
    assert(!photo[@"media"][@"size"] && !MWAppleAttachmentPrefix(photo,8192));
    CGImageRef image=MWApplePreviewCreateImage(photo,512);
    assert(image && CGImageGetWidth(image)==48 && CGImageGetHeight(image)==32);
    CGImageRelease(image);
    NSDictionary *row=@{@"apple":@YES,@"content":photo};
    assert(!MWAppleAttachmentNeedsRefresh(row));
    NSData *texture=MWTestPhotoPreview();
    assert([texture writeToURL:preflight atomically:YES]);
    assert(MWAppleAttachmentNeedsRefresh(row));
    photo=MWAppleAttachment(dir,raw,nil,nil,nil);
    assert([photo[@"media"][@"path"] hasSuffix:@"-preflight.ktx"]);
    row=@{@"apple":@YES,@"content":photo};
    assert(!MWAppleAttachmentNeedsRefresh(row));
    assert([texture writeToURL:preview atomically:YES]);
    assert(MWAppleAttachmentNeedsRefresh(row));
    assert([@"partial" writeToURL:original atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    NSString *reason=nil;
    photo=MWAppleResolveAttachment(dir,raw,nil,nil,nil,&reason);
    assert(!reason && [photo[@"media"][@"path"] hasSuffix:@"-preview.ktx"]);
    row=@{@"apple":@YES,@"content":photo};
    assert(!MWAppleAttachmentNeedsRefresh(row));
    assert([jpeg(240,320) writeToURL:original atomically:YES]);
    assert(MWAppleAttachmentNeedsRefresh(row));
    photo=MWAppleAttachment(dir,raw,nil,nil,nil);
    assert(!photo[@"media"][@"applePreview"] && [photo[@"media"][@"width"] intValue]==240);
    puts("PASS numbered Messages photo, verified search PNG, preflight, preview, partial and restored originals");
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

static void testCachedPhoto(NSURL *dir) {
    NSFileManager *fm=NSFileManager.defaultManager;
    NSString *relative=[@"00/fa" stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSURL *folder=[[dir URLByAppendingPathComponent:@"Attachments"] URLByAppendingPathComponent:relative];
    NSURL *cache=[dir URLByAppendingPathComponent:@"Caches/Previews/Attachments"];
    NSURL *previews=[cache URLByAppendingPathComponent:relative];
    assert([fm createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:NULL]);
    assert([fm createDirectoryAtURL:previews withIntermediateDirectories:YES attributes:nil error:NULL]);
    NSURL *file=[folder URLByAppendingPathComponent:@"sample.jpg"];
    NSURL *preview=[previews URLByAppendingPathComponent:@"sample-preview.ktx"];
    NSURL *preflight=[previews URLByAppendingPathComponent:@"sample-preflight.ktx"];
    NSData *texture=MWTestPhotoPreview();
    NSString *raw=[@"~/Library/Messages/Attachments" stringByAppendingPathComponent:[relative stringByAppendingPathComponent:@"sample.jpg"]];
    NSString *reason=nil;
    assert([texture writeToURL:preflight atomically:YES]);
    // A renamed JPEG is not an Apple texture. Ignore it and try preflight.
    assert([jpeg(6,4) writeToURL:preview atomically:YES]);
    NSDictionary *first=MWAppleResolveAttachment(dir,raw,nil,@"image/jpeg",nil,&reason);
    assert(!reason && [first[@"media"][@"path"] hasSuffix:@"-preflight.ktx"]);
    assert([texture writeToURL:preview atomically:YES]);
    NSDictionary *photo=MWAppleAttachment(dir,raw,nil,@"image/jpeg",nil);
    assert([photo[@"media"][@"path"] hasSuffix:@"-preview.ktx"]);
    assert([photo[@"kind"] isEqual:@"image"] && [photo[@"file_name"] isEqual:@"sample.jpg"]);
    assert([photo[@"media"][@"applePreview"] boolValue] && !photo[@"media"][@"size"]);
    assert([photo[@"media"][@"width"] intValue]==120 && [photo[@"media"][@"height"] intValue]==160);
    assert(MWAppleAttachmentIsCurrent(photo) && !MWAppleAttachmentPrefix(photo,8*1024*1024));
    NSDictionary *row=@{@"apple":@YES,@"content":photo};
    assert(!MWAppleAttachmentNeedsRefresh(row));
    CGImageRef image=MWApplePreviewCreateImage(photo,80);
    assert(image && CGImageGetWidth(image)==60 && CGImageGetHeight(image)==80);
    CGImageRelease(image);
    assert(!MWAppleAttachment(dir,preview.path,nil,@"image/jpeg",nil));
    assert(!MWAppleAttachment(dir,raw,nil,@"video/mp4",nil));
    assert(!MWAppleAttachment(dir,[raw stringByReplacingOccurrencesOfString:@"sample" withString:@"other"],nil,@"image/jpeg",nil));
    assert(!MWAppleAttachment(dir,[raw stringByReplacingOccurrencesOfString:relative.lastPathComponent
        withString:NSUUID.UUID.UUIDString],nil,@"image/jpeg",nil));
    NSMutableDictionary *forged=[photo[@"media"] mutableCopy];
    forged[@"appleOriginal"]=@"00/fa/other/sample.jpg";
    assert(!MWApplePreviewCreateImage(@{@"media":forged},100));
    assert([fm createSymbolicLinkAtURL:file withDestinationURL:preflight error:NULL]);
    assert(!MWAppleAttachment(dir,raw,nil,@"image/jpeg",nil));
    assert([fm removeItemAtURL:file error:NULL]);
    assert([jpeg(96,130) writeToURL:file atomically:YES]);
    assert(MWAppleAttachmentNeedsRefresh(row));
    NSDictionary *original=MWAppleAttachment(dir,raw,nil,@"image/jpeg",nil);
    assert(!original[@"media"][@"applePreview"] && [original[@"media"][@"width"] intValue]==96);
    assert(!MWApplePreviewCreateImage(original,48));
    assert([fm removeItemAtURL:file error:NULL]);
    assert([fm removeItemAtURL:preflight error:NULL]);
    assert([texture writeToURL:preview atomically:YES]);
    assert(!MWAppleAttachmentIsCurrent(photo) && !MWApplePreviewCreateImage(photo,120));
    assert(MWAppleAttachmentNeedsRefresh(row));
    NSURL *other=[dir URLByAppendingPathComponent:@"unrelated.ktx"];
    assert([fm moveItemAtURL:preview toURL:other error:NULL]);
    assert([fm createSymbolicLinkAtURL:preview withDestinationURL:other error:NULL]);
    assert(!MWAppleAttachment(dir,raw,nil,@"image/jpeg",nil));
    assert([fm removeItemAtURL:preview error:NULL]);
    assert([fm linkItemAtURL:other toURL:preview error:NULL]);
    assert(!MWAppleAttachment(dir,raw,nil,@"image/jpeg",nil));
    assert([fm removeItemAtURL:preview error:NULL]);
    assert([fm moveItemAtURL:other toURL:preview error:NULL]);
    NSURL *parent=[dir URLByAppendingPathComponent:@"Caches"], *moved=[dir URLByAppendingPathComponent:@"moved"];
    assert([fm moveItemAtURL:parent toURL:moved error:NULL]);
    assert([fm createSymbolicLinkAtURL:parent withDestinationURL:moved error:NULL]);
    assert(!MWAppleAttachment(dir,raw,nil,@"image/jpeg",nil));
    puts("PASS verified Messages photo preview, preflight fallback, late original, stale cache, symlink and hard link rejection");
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
        testNumberedPhoto(dir);
        testCachedPhoto(dir);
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
