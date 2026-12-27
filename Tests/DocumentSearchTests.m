// Entirely synthetic files. Exercise the same background API as conversation search.
#import "MWDocumentSearch.h"
#import "MWAppleAttachment.h"
#import <AppKit/AppKit.h>
#import <CoreText/CoreText.h>
#import <assert.h>
#import <zlib.h>

static NSData *PDFSample(void) {
    NSMutableData *data=[NSMutableData data];
    CGDataConsumerRef consumer=CGDataConsumerCreateWithCFData((__bridge CFMutableDataRef)data);
    CGRect box=CGRectMake(0,0,400,400);
    CGContextRef ctx=CGPDFContextCreate(consumer,&box,NULL);
    for (NSString *line in @[@"First page", @"Second page with lobsters"]) {
        CGPDFContextBeginPage(ctx,NULL);
        CGContextSetTextPosition(ctx,40,250);
        NSAttributedString *s=[[NSAttributedString alloc] initWithString:line attributes:@{NSFontAttributeName:[NSFont systemFontOfSize:14]}];
        CTLineRef text=CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)s);
        CTLineDraw(text,ctx);
        CFRelease(text);
        CGPDFContextEndPage(ctx);
    }
    CGPDFContextClose(ctx);
    CGContextRelease(ctx);
    CGDataConsumerRelease(consumer);
    return data;
}

// A ZIP with a single local member and a central directory, no external tool.
static NSData *Package(NSString *name, NSString *xml, BOOL compress) {
    NSData *plain=[xml dataUsingEncoding:NSUTF8StringEncoding];
    NSData *path=[name dataUsingEncoding:NSUTF8StringEncoding];
    NSData *body=plain;
    if (compress) {
        NSMutableData *dst=[NSMutableData dataWithLength:compressBound(plain.length)];
        z_stream stream={.next_in=(Bytef *)plain.bytes,.avail_in=(uInt)plain.length,
            .next_out=dst.mutableBytes,.avail_out=(uInt)dst.length};
        assert(deflateInit2(&stream,6,Z_DEFLATED,-MAX_WBITS,8,Z_DEFAULT_STRATEGY)==Z_OK);
        assert(deflate(&stream,Z_FINISH)==Z_STREAM_END);
        dst.length=stream.total_out;
        deflateEnd(&stream);
        body=dst;
    }
    uint32_t crc=(uint32_t)crc32(0,plain.bytes,(uInt)plain.length);
    NSMutableData *out=[NSMutableData data];
    void (^word)(NSUInteger)=^(NSUInteger n){ uint16_t t=CFSwapInt16HostToLittle((uint16_t)n); [out appendBytes:&t length:2]; };
    void (^number)(NSUInteger)=^(NSUInteger n){ uint32_t t=CFSwapInt32HostToLittle((uint32_t)n); [out appendBytes:&t length:4]; };
    void (^common)(void)=^{
        word(20);word(0);word(compress ? 8 : 0);number(0);number(crc);
        number(body.length);number(plain.length);word(path.length);word(0);
    };
    number(0x04034b50);common();[out appendData:path];[out appendData:body];
    NSUInteger directory=out.length;
    number(0x02014b50);word(20);common();
    word(0);word(0);word(0);number(0);number(0);[out appendData:path];
    NSUInteger size=out.length-directory;
    number(0x06054b50);number(0);word(1);word(1);number(size);number(directory);word(0);
    return out;
}
static NSDictionary *File(NSURL *file, NSData *data) {
    if (data) assert([data writeToURL:file atomically:YES]);
    return @{@"content":@{@"kind":@"document",@"file_name":file.lastPathComponent,@"media":@{@"path":file.path}}};
}
static void verify(NSURL *dir) {
    BOOL missed=NO;
    NSURL *file=[dir URLByAppendingPathComponent:@"sample.txt"];
    NSDictionary *item=File(file,[@"Brûlée is here\n\t  שלום" dataUsingEncoding:NSUTF8StringEncoding]);
    assert(MWDocumentMatch(item,@"brulee is HERE שלום",nil,&missed) && !missed);
    assert(!MWDocumentMatch(item,@"absent",nil,&missed) && !missed);
    assert(!MWDocumentMatch(item,@"here",^BOOL{ return YES; },&missed) && !missed);
    assert(!MWDocumentMatch(@{@"view_once":@YES,@"content":item[@"content"]},@"here",nil,&missed) && !missed);
    assert(!MWDocumentMatch(@{@"id":@"apple:2",@"content":item[@"content"]},@"here",nil,&missed) && missed);
    assert(!MWDocumentMatch(@{@"content":@{@"kind":@"document"}},@"here",nil,&missed) && missed);
    assert(!MWDocumentMatch(File([dir URLByAppendingPathComponent:@"missing.pdf"],nil),@"needle",nil,&missed) && missed);
    NSURL *alias=[dir URLByAppendingPathComponent:@"alias.txt"];
    assert([NSFileManager.defaultManager createSymbolicLinkAtURL:alias withDestinationURL:file error:NULL]);
    assert(!MWDocumentMatch(File(alias,nil),@"here",nil,&missed) && missed);
    NSDictionary *utf=File(file,[@"שלום  hello" dataUsingEncoding:NSUTF16StringEncoding]);
    assert(MWDocumentMatch(utf,@"שלום",nil,&missed) && !missed);
    item=File(file,[@"{\\rtf1\\ansi Here is \\b bold\\b0  text}" dataUsingEncoding:NSASCIIStringEncoding]);
    assert(MWDocumentMatch(item,@"is bold text",nil,&missed) && !missed);
    item=File(file,[@"{\\rtf1\\ansi{\\object external}}" dataUsingEncoding:NSASCIIStringEncoding]);
    assert(!MWDocumentMatch(item,@"external",nil,&missed) && missed);
    NSString *longText=[[[@" " stringByPaddingToLength:32760 withString:@"a" startingAtIndex:0]
        stringByAppendingString:@" Search across     "] stringByAppendingString:
        [[@" " stringByPaddingToLength:65536 withString:@" " startingAtIndex:0] stringByAppendingString:@"a boundary"]];
    item=File(file,[longText dataUsingEncoding:NSUTF8StringEncoding]);
    assert([MWDocumentMatch(item,@"search across a boundary",nil,&missed) containsString:@"boundary"] && !missed);
    item=File(file,PDFSample());
    assert([MWDocumentMatch(item,@"lobsters",nil,&missed) containsString:@"Second page"] && !missed);
    assert(!MWDocumentMatch(item,@"absent",nil,&missed) && !missed);
    puts("PASS PDF second page, plain text, UTF-16, RTF, whitespace and accents, cancellation and unavailable files");
    NSDictionary *samples=@{
        @"word/document.xml":@"<w:p xmlns:w='urn:w'><w:r><w:t>Forest</w:t></w:r><w:r><w:t>ry &amp; trees</w:t></w:r></w:p>",
        @"xl/sharedStrings.xml":@"<sst><si><t>Forestry &amp; trees</t></si></sst>",
        @"xl/worksheets/sheet1.xml":@"<row><c t='inlineStr'><is><t>Forestry &amp; trees</t></is></c></row>",
        @"ppt/slides/slide2.xml":@"<a:p xmlns:a='urn:a'><a:t>Forestry &amp; trees</a:t></a:p>",
        @"content.xml":@"<text:p xmlns:text='urn:t'>Forest<text:span>ry &amp; trees</text:span></text:p>"
    };
    for (NSString *name in samples) for (int compressed=0;compressed<=1;compressed++) {
        item=File(file,Package(name,samples[name],compressed));
        assert(MWDocumentMatch(item,@"forestry & trees",nil,&missed) && !missed);
        assert(!MWDocumentMatch(item,@"missing",nil,&missed) && !missed);
    }
    for (NSData *bad in @[
        Package(@"word/document.xml",@"<!DOCTYPE root [<!ENTITY abc 'FOREST'>]><root><t>&abc;</t></root>",YES),
        Package(@"word/document.xml",@"<root><t>Forest",NO),
        Package(@"../word/document.xml",@"<t>Forest</t>",YES),
        Package(@"xl/vbaProject.bin",@"<t>Forest</t>",NO),
        [@"PK\003\004" dataUsingEncoding:NSASCIIStringEncoding]]) {
        assert(!MWDocumentMatch(File(file,bad),@"Forest",nil,&missed) && missed);
    }
    NSMutableData *bad=[Package(@"word/document.xml",@"<p><t>Forest</t></p>",NO) mutableCopy];
    ((uint8_t *)bad.mutableBytes)[30+@"word/document.xml".length+6]^=1;
    assert(!MWDocumentMatch(File(file,bad),@"Forest",nil,&missed) && missed);
    puts("PASS Office and OpenDocument XML runs, deflated/stored containers, corrupt ZIP, unsafe entities and ignored parts");
    NSURL *folder=[dir URLByAppendingPathComponent:@"Attachments" isDirectory:YES];
    assert([NSFileManager.defaultManager createDirectoryAtURL:folder withIntermediateDirectories:NO attributes:nil error:NULL]);
    NSURL *attachment=[folder URLByAppendingPathComponent:@"sample.txt"];
    assert([@"Oranges" writeToURL:attachment atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    NSDictionary *content=MWAppleAttachment(dir,attachment.path,@"Report.txt",nil,nil);
    assert(content);
    item=@{@"apple":@YES,@"content":content};
    assert(MWDocumentMatch(item,@"orange",nil,&missed) && !missed);
    assert([@"Other" writeToURL:attachment atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert(!MWDocumentMatch(item,@"Other",nil,&missed) && missed);
    puts("PASS verified Messages document and stale file identity rejection");
}
int main(void) {
    @autoreleasepool {
        NSFileManager *fm=NSFileManager.defaultManager;
        NSURL *dir=[fm.temporaryDirectory URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
        assert([fm createDirectoryAtURL:dir withIntermediateDirectories:NO attributes:nil error:NULL]);
        NSOperationQueue *queue=[NSOperationQueue new];
        [queue addOperationWithBlock:^{ @autoreleasepool { verify(dir); } }];
        [queue waitUntilAllOperationsAreFinished];
        assert([fm removeItemAtURL:dir error:NULL]);
    }
}
