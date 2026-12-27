#import "MWDocumentSearch.h"
#import "MWAppleAttachment.h"
#import <AppKit/AppKit.h>
#import <PDFKit/PDFKit.h>
#import <fcntl.h>
#import <sys/mount.h>
#import <sys/stat.h>
#import <unistd.h>
#import <zlib.h>

typedef BOOL (^MWDocCancelled)(void);
static const NSUInteger MaxFile=64*1024*1024, MaxXML=32*1024*1024;
static BOOL Stop(MWDocCancelled block) { return block && block(); }

// Never hand a path or URL to a document parser. Read the bytes from a
// verified regular file and compare its open identity before and after I/O.
static NSArray *FileID(struct stat s) {
    return @[@(s.st_dev),@(s.st_ino),@(s.st_size),@(s.st_mtimespec.tv_sec),
        @(s.st_mtimespec.tv_nsec),@(s.st_ctimespec.tv_sec),@(s.st_ctimespec.tv_nsec)];
}
static NSData *DocumentData(NSDictionary *content, BOOL apple, MWDocCancelled cancel) {
    NSDictionary *media=content[@"media"];
    NSString *path=media[@"path"];
    if (![path isKindOfClass:NSString.class] || !path.isAbsolutePath || path.length>=PATH_MAX ||
        [path containsString:@"//"] || [path.pathComponents containsObject:@".."] ||
        [path rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location!=NSNotFound) return nil;
    if (apple && !MWAppleAttachmentIsCurrent(content)) return nil;
    if ([path hasPrefix:@"/tmp/"] || [path hasPrefix:@"/var/"]) path=[@"/private" stringByAppendingString:path];
    struct stat before,after;
    struct statfs fs;
    const char *name=path.fileSystemRepresentation;
    if (!name || lstat(name,&before) || !S_ISREG(before.st_mode) || (before.st_flags&SF_DATALESS) ||
        before.st_size<=0 || before.st_size>MaxFile || (apple && ![FileID(before) isEqual:media[@"appleFile"]])) return nil;
    int fd=open(name,O_RDONLY|O_NOFOLLOW_ANY|O_CLOEXEC|O_NONBLOCK);
    if (fd<0) return nil;
    NSMutableData *data=nil;
    if (!fstat(fd,&after) && [FileID(before) isEqual:FileID(after)] &&
        !fstatfs(fd,&fs) && (fs.f_flags&MNT_LOCAL)) {
        data=[NSMutableData dataWithLength:before.st_size];
        for (NSUInteger offset=0;offset<data.length;) {
            if (Stop(cancel)) { data=nil; break; }
            ssize_t n=pread(fd,(uint8_t *)data.mutableBytes+offset,MIN(256*1024,data.length-offset),offset);
            if (n<=0) { data=nil; break; }
            offset+=n;
        }
        if (fstat(fd,&after) || ![FileID(before) isEqual:FileID(after)]) data=nil;
    }
    close(fd);
    return data;
}

static NSString *SingleLine(NSString *s) {
    static NSRegularExpression *whitespace;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        whitespace=[NSRegularExpression regularExpressionWithPattern:@"\\s+" options:0 error:NULL];
    });
    return [whitespace stringByReplacingMatchesInString:s options:0 range:NSMakeRange(0,s.length) withTemplate:@" "];
}
// Normalize and search in chunks so a long document cannot allocate a
// match object for every space at once. Carry a normalized suffix over each
// boundary, including when a run of whitespace spans multiple chunks.
static NSString *Excerpt(NSString *text, NSString *needle, MWDocCancelled cancel) {
    NSString *tail=@"";
    BOOL clipped=NO;
    for (NSUInteger offset=0;offset<text.length;) @autoreleasepool {
        if (Stop(cancel)) return nil;
        NSRange slice=[text rangeOfComposedCharacterSequencesForRange:
            NSMakeRange(offset,MIN(32768,text.length-offset))];
        NSString *line=SingleLine([tail stringByAppendingString:[text substringWithRange:slice]]);
        offset=NSMaxRange(slice);
        NSRange hit=[line rangeOfString:needle options:NSCaseInsensitiveSearch|NSDiacriticInsensitiveSearch|NSWidthInsensitiveSearch];
        if (hit.location!=NSNotFound) {
            NSUInteger start=hit.location-MIN(hit.location,60), end=MIN(line.length,MIN(start+240,NSMaxRange(hit)+100));
            NSRange range=[line rangeOfComposedCharacterSequencesForRange:NSMakeRange(start,end-start)];
            return [NSString stringWithFormat:@"%@%@%@",clipped || range.location ? @"…" : @"",
                [line substringWithRange:range], (NSMaxRange(range)<line.length || offset<text.length) ? @"…" : @""];
        }
        if (offset<text.length) {
            NSUInteger keep=MIN(line.length,2*needle.length+120);
            NSRange suffix=[line rangeOfComposedCharacterSequencesForRange:NSMakeRange(line.length-keep,keep)];
            tail=[line substringWithRange:suffix];
            clipped|=suffix.location>0;
        }
    }
    return nil;
}

static NSString *PDFMatch(NSData *data, NSString *query, MWDocCancelled cancel, BOOL *missed) {
    PDFDocument *pdf=[[PDFDocument alloc] initWithData:data];
    if (!pdf || pdf.isLocked || !pdf.allowsCopying || !pdf.pageCount) { *missed=YES; return nil; }
    NSUInteger count=pdf.pageCount;
    if (count>4096) { count=4096; *missed=YES; }
    for (NSUInteger i=0;i<count;i++) @autoreleasepool {
        if (Stop(cancel)) return nil;
        NSString *page=[pdf pageAtIndex:i].string;
        // A scan with no text layer is not a definitive negative.
        if (!page.length || page.length>MaxXML) { *missed=YES; continue; }
        NSString *hit=Excerpt(page,query,cancel);
        if (hit) return hit;
    }
    return nil;
}

// Read just the text nodes of supported document parts. In particular, leave
// relationships, executable content, external references and formulas alone.
@interface MWOfficeText : NSObject <NSXMLParserDelegate> {
    NSUInteger _depth, _capture;
    BOOL _sharedIndex;
}
@property (nonatomic) BOOL openDocument;
@property (nonatomic,copy) MWDocCancelled cancel;
@property (nonatomic) NSMutableString *text;
@end
@implementation MWOfficeText
- (void)parser:(NSXMLParser *)parser didStartElement:(NSString *)tag namespaceURI:(NSString *)uri
  qualifiedName:(NSString *)name attributes:(NSDictionary *)attributes {
    if (++_depth>256 || _text.length>MaxXML || Stop(_cancel)) { [parser abortParsing]; return; }
    if ([tag isEqual:@"c"]) _sharedIndex=[attributes[@"t"] isEqual:@"s"];
    if (!_capture && (_openDocument ? ([tag isEqual:@"p"] || [tag isEqual:@"h"]) :
        ([tag isEqual:@"t"] || ([tag isEqual:@"v"] && !_sharedIndex)))) _capture=_depth;
    if ([tag isEqual:@"br"] || [tag isEqual:@"tab"] || [tag isEqual:@"line-break"] ||
        (_openDocument && [tag isEqual:@"s"])) [_text appendString:@" "];
}
- (void)parser:(NSXMLParser *)parser didEndElement:(NSString *)tag namespaceURI:(NSString *)uri
 qualifiedName:(NSString *)name {
    if (_capture==_depth) _capture=0;
    _depth--;
    if ([tag isEqual:@"p"] || [tag isEqual:@"si"] || [tag isEqual:@"c"] || [tag isEqual:@"h"])
        [_text appendString:@" "];
}
- (void)parser:(NSXMLParser *)parser foundCharacters:(NSString *)value {
    if (_capture) [_text appendString:value];
}
- (void)parser:(NSXMLParser *)parser foundCDATA:(NSData *)value {
    NSString *s=[[NSString alloc] initWithData:value encoding:NSUTF8StringEncoding];
    if (_capture && s) [_text appendString:s];
}
@end

static NSString *OfficeText(NSData *xml, BOOL openDocument, MWDocCancelled cancel) {
    // Reject DTDs before processing. Require ordinary UTF-8 XML and prohibit
    // both external entity loading and alternate encodings with embedded NULs.
    NSData *doctype=[@"<!DOCTYPE" dataUsingEncoding:NSUTF8StringEncoding];
    if (!xml.length || memchr(xml.bytes,0,xml.length) ||
        [xml rangeOfData:doctype options:0 range:NSMakeRange(0,xml.length)].location!=NSNotFound) return nil;
    NSXMLParser *parser=[[NSXMLParser alloc] initWithData:xml];
    parser.shouldProcessNamespaces=YES;
    parser.shouldResolveExternalEntities=NO;
    parser.externalEntityResolvingPolicy=NSXMLParserResolveExternalEntitiesNever;
    MWOfficeText *reader=[MWOfficeText new];
    reader.text=[NSMutableString string];
    reader.cancel=cancel;
    reader.openDocument=openDocument;
    parser.delegate=reader;
    return [parser parse] && !parser.parserError ? reader.text : nil;
}

// Office Open XML and OpenDocument are ZIP containers. Work in memory from
// central directory offsets only. Entry names are never used as file paths.
// No extraction of embedded media, archives, macros or unrelated payloads.
static uint16_t U16(const uint8_t *b) { return (uint16_t)(b[0]|(b[1]<<8)); }
static uint32_t U32(const uint8_t *b) { return U16(b)|((uint32_t)U16(b+2)<<16); }

static NSData *XMLPart(const uint8_t *zip, NSUInteger end, const uint8_t *record, NSUInteger *budget) {
    NSUInteger offset=U32(record+42), packed=U32(record+20), size=U32(record+24);
    uint16_t method=U16(record+10);
    if (size>*budget || !size || !packed || packed>compressBound(size) || offset+30>end || (U16(record+8)&1) ||
        U32(zip+offset)!=0x04034b50 || U16(zip+offset+8)!=method) return nil;
    *budget-=size;
    NSUInteger nameLength=U16(zip+offset+26);
    NSUInteger begin=offset+30+nameLength+U16(zip+offset+28);
    if (begin+packed>end || nameLength!=U16(record+28) || memcmp(zip+offset+30,record+46,nameLength)) return nil;
    NSData *result=nil;
    if (!method && packed==size) result=[NSData dataWithBytes:zip+begin length:size];
    else if (method==8) {
        NSMutableData *raw=[NSMutableData dataWithLength:size];
        z_stream stream={.next_in=(Bytef *)zip+begin,.avail_in=(uInt)packed,
                         .next_out=raw.mutableBytes,.avail_out=(uInt)size};
        if (inflateInit2(&stream,-MAX_WBITS)!=Z_OK) return nil;
        int status=inflate(&stream,Z_FINISH);
        inflateEnd(&stream);
        if (status==Z_STREAM_END && stream.total_out==size && stream.total_in==packed) result=raw;
    }
    if (!result || crc32(0,result.bytes,(uInt)size)!=U32(record+16)) return nil;
    return result;
}

static BOOL SearchablePart(NSString *name) {
    static NSRegularExpression *parts;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        parts=[NSRegularExpression regularExpressionWithPattern:
            @"^(content|word/(document|header[0-9]+|footer[0-9]+|footnotes|endnotes|comments)|"
             "xl/(sharedStrings|worksheets/sheet[0-9]+)|ppt/(slides/slide|notesSlides/notesSlide)[0-9]+)\\.xml$"
             options:0 error:NULL];
    });
    return name && [parts firstMatchInString:name options:0 range:NSMakeRange(0,name.length)]!=nil;
}

static NSString *OfficeMatch(NSData *data, NSString *query, MWDocCancelled cancel, BOOL *missed) {
    *missed=YES;
    NSUInteger length=data.length;
    if (length<22) return nil;
    const uint8_t *b=data.bytes;
    NSUInteger eocd=length-22;
    while (U32(b+eocd)!=0x06054b50 || eocd+22+U16(b+eocd+20)!=length) {
        if (!eocd || length-eocd>65557) return nil;
        eocd--;
    }
    NSUInteger entries=U16(b+eocd+10), directory=U32(b+eocd+16);
    if (U32(b+eocd+4) || U16(b+eocd+8)!=entries || entries>16384 || directory+U32(b+eocd+12)!=eocd) return nil;
    NSUInteger cursor=directory, budget=MaxXML;
    BOOL read=NO, failed=NO;
    for (NSUInteger i=0;i<entries;i++) @autoreleasepool {
        if (Stop(cancel) || cursor+46>eocd || U32(b+cursor)!=0x02014b50) return nil;
        const uint8_t *record=b+cursor;
        NSUInteger nameLength=U16(record+28);
        cursor+=46+nameLength+U16(record+30)+U16(record+32);
        if (cursor>eocd) return nil;
        if (!nameLength || nameLength>256) continue;
        NSString *name=[[NSString alloc] initWithBytes:record+46 length:nameLength encoding:NSUTF8StringEncoding];
        if (!SearchablePart(name)) continue;
        NSData *xml=XMLPart(b,directory,record,&budget);
        NSString *text=xml ? OfficeText(xml,[name isEqual:@"content.xml"],cancel) : nil;
        if (!text) { failed=YES; continue; }
        read=YES;
        NSString *hit=Excerpt(text,query,cancel);
        if (hit) { *missed=NO; return hit; }
    }
    *missed=!read || failed || cursor!=eocd;
    return nil;
}

static BOOL TextFile(NSString *ext, NSString *mime) {
    static NSSet *extensions;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        extensions=[NSSet setWithArray:[@"txt text md markdown csv tsv log json jsonl xml html htm yaml yml ini srt vtt vcf ics tex"
            componentsSeparatedByString:@" "]];
    });
    return [extensions containsObject:ext] || [mime hasPrefix:@"text/"];
}
static NSString *SearchBytes(NSData *data, NSDictionary *content, NSString *query, MWDocCancelled cancel, BOOL *missed) {
    const uint8_t *bytes=data.bytes;
    if (data.length>=5 && !memcmp(bytes,"%PDF-",5)) return PDFMatch(data,query,cancel,missed);
    if (data.length>=4 && U32(bytes)==0x04034b50) return OfficeMatch(data,query,cancel,missed);
    NSString *text=nil;
    if (data.length>=5 && !memcmp(bytes,"{\\rtf",5)) {
        // No guessed document type, HTML renderer or external resource URL.
        if (data.length<=8*1024*1024) {
            NSString *raw=[[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
            // Embedded objects and external images have no place in a search.
            NSRange special=[raw rangeOfString:@"\\\\(?:object|NeXTGraphic|filetbl|INCLUDEPICTURE|INCLUDETEXT)\\b"
                options:NSRegularExpressionSearch|NSCaseInsensitiveSearch];
            if (special.location==NSNotFound)
                text=[[NSAttributedString alloc] initWithRTF:data documentAttributes:NULL].string;
        }
    } else {
        NSDictionary *media=content[@"media"];
        NSString *name=content[@"file_name"] ?: content[@"fileName"] ?: content[@"name"] ?: media[@"file_name"];
        if (TextFile(name.pathExtension.lowercaseString,[media[@"mime"] lowercaseString]) ||
            TextFile([media[@"path"] pathExtension].lowercaseString,nil)) {
            BOOL utf16=data.length>=2 && (U16(bytes)==0xfffe || U16(bytes)==0xfeff);
            if (utf16 || !memchr(bytes,0,data.length))
                text=[[NSString alloc] initWithData:data encoding:utf16 ? NSUTF16StringEncoding : NSUTF8StringEncoding];
        }
    }
    if (!text) *missed=YES;
    return Stop(cancel) ? nil : Excerpt(text,query,cancel);
}

NSString *MWDocumentMatch(NSDictionary *message, NSString *query, MWDocCancelled cancel, BOOL *unavailable) {
    if (unavailable) *unavailable=NO;
    NSDictionary *content=message[@"content"];
    if (![content isKindOfClass:NSDictionary.class] || ![content[@"kind"] isEqual:@"document"] ||
        [message[@"view_once"] boolValue] || [content[@"view_once"] boolValue] || Stop(cancel)) return nil;
    NSString *needle=SingleLine([query stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]);
    if (!needle.length) return nil;
    BOOL missed=NO;
    NSString *match=nil;
    @try {
        BOOL apple=[message[@"apple"] boolValue] || [message[@"id"] hasPrefix:@"apple:"] ||
            content[@"media"][@"appleFile"] || content[@"media"][@"appleRoot"];
        NSData *data=DocumentData(content,apple,cancel);
        if (!data) missed=YES;
        else if (!Stop(cancel)) match=SearchBytes(data,content,needle,cancel,&missed);
        if (apple && !MWAppleAttachmentIsCurrent(content)) { missed=YES; match=nil; }
    } @catch (__unused NSException *exception) {
        // A malformed attachment must not end the whole conversation search.
        missed=YES;
        match=nil;
    }
    if (Stop(cancel)) return nil;
    if (unavailable) *unavailable=missed && !match;
    return match;
}
