// Offline AppKit tests. All files are synthetic. Never open Maps, Messages,
// Quick Look or a playback device. Codec fixtures live in AppleAttachmentTests.
#import "MWTranscript.h"
#import "MWThumbnails.h"
#import "MWAppleAttachment.h"
#import "ApplePreviewFixture.h"
#import <assert.h>

@interface MWTranscript (MediaTests)
- (NSArray *)previewItemsForRow:(NSUInteger)row;
- (id)previewPanel:(id)panel previewItemAtIndex:(NSInteger)index;
@end

static NSDictionary *row(NSString *mid, NSDictionary *content) {
    return @{@"apple":@YES,@"medium":@"iMessage",@"chat":@"test",@"timestamp":@4,
             @"id":mid,@"content":content,@"sender":@"a"};
}

static void waitForThumbnails(MWThumbnails *loader) {
    NSDate *limit=[NSDate dateWithTimeIntervalSinceNow:10];
    while ([[loader valueForKey:@"jobs"] count]) {
        assert(limit.timeIntervalSinceNow>0);
        CFRunLoopRunInMode(kCFRunLoopDefaultMode,0.01,true);
    }
}

int main(void) { @autoreleasepool {
    [NSApplication.sharedApplication setActivationPolicy:NSApplicationActivationPolicyProhibited];
    NSFileManager *fm=NSFileManager.defaultManager;
    NSURL *root=[[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSURL *base=[root URLByAppendingPathComponent:@"Attachments"];
    assert([fm createDirectoryAtURL:base withIntermediateDirectories:YES attributes:nil error:NULL]);
    NSURL *file=[base URLByAppendingPathComponent:@"portrait.jpg"];
    NSBitmapImageRep *rep=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
        pixelsWide:600 pixelsHigh:800 bitsPerSample:8 samplesPerPixel:3 hasAlpha:NO
        isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    memset(rep.bitmapData,0x80,rep.bytesPerRow*800);
    NSData *data=[rep representationUsingType:NSBitmapImageFileTypeJPEG properties:@{}];
    assert([data writeToURL:file atomically:YES]);
    NSDictionary *picture=MWAppleAttachment(root,file.path,nil,nil,nil);
    assert([picture[@"kind"] isEqual:@"image"]);
    NSURL *doc=[base URLByAppendingPathComponent:@"readme.txt"];
    assert([@"Hello" writeToURL:doc atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    NSDictionary *document=MWAppleAttachment(root,doc.path,nil,nil,nil);
    assert([document[@"kind"] isEqual:@"document"]);
    // Exercise view routing independently from codec availability.
    NSDictionary *voice=@{@"kind":@"audio",@"name":@"Memo.caf",@"media":document[@"media"],@"seconds":@1};
    NSDictionary *clip=@{@"kind":@"video",@"name":@"Movie.mov",@"media":document[@"media"]};
    NSDictionary *map=@{@"kind":@"location",@"name":@"Park",@"url":@"https://maps.apple.com/?ll=40,-72"};
    NSDictionary *bad=@{@"kind":@"location",@"url":@"https://maps.apple.com@example.invalid/"};
    NSMutableDictionary *missing=row(@"gone",@{@"kind":@"text",@"text":@"Photo unavailable"}).mutableCopy;
    missing[@"appleUnavailable"]=@YES;
    NSArray *messages=@[row(@"photo",picture),row(@"audio",voice),row(@"document",document),row(@"video",clip),
                        row(@"pin",map),row(@"bad",bad),missing.copy];
    NSRect frame=NSMakeRect(0,0,796,1632);
    NSWindow *window=[[NSWindow alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless
        backing:NSBackingStoreBuffered defer:NO];
    MWTranscript *view=[[MWTranscript alloc] initWithFrame:frame];
    window.contentView=view;
    [view showMessages:messages chat:@"account/test"];
    [view layoutSubtreeIfNeeded];
    NSTableView *table=[view valueForKey:@"table"];
    NSView *(^cell)(NSInteger)=^NSView *(NSInteger i){ return [table viewAtColumn:0 row:i makeIfNecessary:YES]; };
    NSImageView *photo=[cell(0) valueForKey:@"poster"];
    assert(photo && NSHeight(photo.frame)>350 && NSWidth(photo.frame)<NSHeight(photo.frame));
    assert([[photo valueForKey:@"previewMessage"] isEqual:messages.firstObject]);
    assert([cell(1) valueForKey:@"audioBar"] && [cell(3) valueForKey:@"playButton"]);
    assert([[[cell(4) valueForKey:@"entry"] valueForKey:@"extraAction"] isEqual:@"openMaps"]);
    assert(![[cell(5) valueForKey:@"entry"] valueForKey:@"extraAction"]);
    assert([[[cell(6) valueForKey:@"entry"] valueForKey:@"extraAction"] isEqual:@"openMessages"]);
    for (NSInteger i=0;i<7;i++) {
        NSMenu *menu=[cell(i) valueForKey:@"actions"];
        NSArray *actions=[menu.itemArray valueForKeyPath:@"representedObject.action"];
        assert([actions containsObject:@"copy"]);
        assert([actions containsObject:@"quickLook"]==(i<4));
        assert(actions.count==(i==5 ? 1 : 2) && ![cell(i) valueForKey:@"transferButton"]);
    }
    NSArray *gallery=[view previewItemsForRow:0];
    assert(([[gallery valueForKey:@"messageID"] isEqual:@[@"photo",@"video"]]));
    assert([view previewItemsForRow:1].count==1);
    assert([[[view previewItemsForRow:2].firstObject valueForKey:@"previewItemTitle"] isEqual:@"readme.txt"]);
    [view setValue:gallery forKey:@"previewItems"];
    assert([view previewPanel:nil previewItemAtIndex:0]);
    MWThumbnails *loader=[view valueForKey:@"thumbnails"];
    waitForThumbnails(loader);
    assert(photo.image && photo.image.size.height>photo.image.size.width);
    assert([data writeToURL:file atomically:YES]);
    assert(![view previewPanel:nil previewItemAtIndex:0]);
    NSImageView *changed=[NSImageView new];
    [loader load:messages[0] into:changed];
    waitForThumbnails(loader);
    assert(changed.toolTip.length && changed.image!=photo.image);
    [view setValue:@"audio" forKey:@"audioMessage"];
    [view setValue:voice forKey:@"appleAudio"];
    [view showMessages:@[] chat:@"account/test"];
    assert(![view valueForKey:@"previewItems"] && ![view valueForKey:@"audioMessage"]);

    // Rendering a cached image must never expose the internal texture as a
    // regular file, either directly or when browsing the adjacent original.
    NSMutableDictionary *content=MWTestPreviewContent(root).mutableCopy;
    content[@"caption"]=@"Sample caption";
    NSMutableDictionary *preview=row(@"cached",content.copy).mutableCopy;
    NSString *uuid=NSUUID.UUID.UUIDString;
    preview[@"appleGUID"]=uuid;
    assert([MWMessagesURL(preview).absoluteString isEqual:[@"sms://open?message-guid=" stringByAppendingString:uuid]]);
    assert(!MWMessagesURL(@{@"appleGUID":uuid}));
    assert(!MWMessagesURL(@{@"apple":@YES,@"appleGUID":@"bad&body=bad"}));
    [view showMessages:@[preview,row(@"other",MWAppleAttachment(root,file.path,nil,nil,nil))] chat:@"account/test"];
    [view layoutSubtreeIfNeeded];
    NSView *cached=cell(0);
    NSImageView *thumbnail=[cached valueForKey:@"poster"];
    waitForThumbnails(loader);
    assert(thumbnail.image.size.width==120 && thumbnail.image.size.height==160);
    assert([cached.accessibilityLabel containsString:@"Preview only"] && [cached.accessibilityLabel containsString:@"Sample caption"]);
    assert([[[cached valueForKey:@"entry"] valueForKey:@"extraTitle"] isEqual:@"Open in Messages"]);
    NSArray *options=[[cached valueForKey:@"actions"] itemArray];
    assert(([[options valueForKeyPath:@"representedObject.action"] isEqual:@[@"copy",@"quickLook",@"openMessages"]]));
    assert(![view previewItemsForRow:0].count && [view previewItemsForRow:1].count==1);
    MWPhotoPreviewPanel *panel=[[MWPhotoPreviewPanel alloc] initWithMessage:preview loader:loader screen:window.screen];
    [view setValue:panel forKey:@"viewer"];
    waitForThumbnails(loader);
    NSImageView *full=(NSImageView *)panel.contentView;
    assert(full.image==thumbnail.image);
    [view showMessages:@[] chat:@"account/test"];
    assert(!full.image && ![view valueForKey:@"viewer"]);
    puts("PASS Messages preview thumbnail, caption, original-only gallery, in-memory viewer and disconnect");

    // A cached video still is an image until the actual movie arrives.
    NSMutableDictionary *stillMedia=[content[@"media"] mutableCopy];
    stillMedia[@"appleVideoPoster"]=@YES;
    content[@"media"]=stillMedia.copy;
    NSDictionary *still=row(@"movie",content.copy);
    [view showMessages:@[still] chat:@"account/test"];
    [view layoutSubtreeIfNeeded];
    NSView *stillCell=cell(0);
    NSImageView *poster=[stillCell valueForKey:@"poster"];
    assert([stillCell.accessibilityLabel containsString:@"Video still"] && [poster.accessibilityLabel isEqual:@"Video still"]);
    assert(![stillCell valueForKey:@"playButton"] && ![view previewItemsForRow:0].count);
    panel=[[MWPhotoPreviewPanel alloc] initWithMessage:still loader:loader screen:window.screen];
    [view setValue:panel forKey:@"viewer"];
    waitForThumbnails(loader);
    assert([panel.title isEqual:@"Video still"] && [panel.subtitle containsString:@"video"]);
    assert(((NSImageView *)panel.contentView).image && ![poster valueForKey:@"path"]);
    [view showMessages:@[row(@"movie",clip)] chat:@"account/test"];
    [view layoutSubtreeIfNeeded];
    assert(!panel.message && ![view valueForKey:@"viewer"]);
    assert([cell(0) valueForKey:@"playButton"] && ![cell(0) valueForKey:@"movie"] && [view previewItemsForRow:0].count==1);
    waitForThumbnails(loader);
    [view showMessages:@[] chat:@"account/test"];
    puts("PASS Messages video still, preview-only panel and restored movie without autoplay");
    [loader reset];
    assert([fm removeItemAtURL:root error:NULL]);
    puts("PASS Messages portrait thumbnail, read-only controls, Maps, unavailable file, gallery, stale file and disconnect");
} return 0; }
