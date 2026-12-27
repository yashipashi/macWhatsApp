#pragma once
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import <assert.h>
#import "MWAppleAttachment.h"

// Make a Messages-style texture from two opaque swatches, in memory.
static NSData *MWTestPhotoPreview(void) {
    CGColorSpaceRef space=CGColorSpaceCreateDeviceRGB();
    CGContextRef context=CGBitmapContextCreate(NULL,120,160,8,0,space,(CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGContextSetRGBFillColor(context,0.1,0.5,0.9,1);
    CGContextFillRect(context,CGRectMake(0,0,120,160));
    CGContextSetRGBFillColor(context,0.8,0.3,0.1,1);
    CGContextFillRect(context,CGRectMake(0,0,60,160));
    CGImageRef image=CGBitmapContextCreateImage(context);
    NSMutableData *bytes=[NSMutableData data];
    CGImageDestinationRef dst=CGImageDestinationCreateWithData((__bridge CFMutableDataRef)bytes,CFSTR("com.apple.atx"),1,NULL);
    assert(dst);
    CGImageDestinationAddImage(dst,image,NULL);
    assert(CGImageDestinationFinalize(dst));
    CFRelease(dst);
    CGImageRelease(image);
    CGContextRelease(context);
    CGColorSpaceRelease(space);
    return bytes;
}

static inline NSDictionary *MWTestPreviewContent(NSURL *root) {
    NSString *shard=[@"ab/01/" stringByAppendingString:NSUUID.UUID.UUIDString];
    NSURL *folder=[[root URLByAppendingPathComponent:@"Caches/Previews/Attachments"] URLByAppendingPathComponent:shard];
    assert([NSFileManager.defaultManager createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:NULL]);
    assert([MWTestPhotoPreview() writeToURL:[folder URLByAppendingPathComponent:@"Sample-preview.ktx"] atomically:YES]);
    NSString *original=[NSString stringWithFormat:@"~/Library/Messages/Attachments/%@/Sample.heic",shard];
    NSDictionary *content=MWAppleAttachment(root,original,@"Sample.heic",@"image/heic",@"public.heic");
    assert([content[@"media"][@"applePreview"] boolValue] && MWAppleAttachmentIsCurrent(content));
    return content;
}
