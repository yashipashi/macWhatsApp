#import "MWAppleLocation.h"
#import "MWAppleAttachment.h"
#include <math.h>

static NSString *Clean(NSString *value) {
    value=[value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!value.length || value.length>512 ||
        [value rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location!=NSNotFound) return nil;
    return value;
}

static NSArray<NSNumber *> *Pair(NSString *value) {
    if (!value.length || value.length>96) return nil;
    if ([value.lowercaseString hasPrefix:@"geo:"]) value=[value substringFromIndex:4];
    NSArray *fields=[value componentsSeparatedByString:[value containsString:@","] ? @"," : @";"];
    if (fields.count!=2) return nil;
    static NSRegularExpression *decimal;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        decimal=[NSRegularExpression regularExpressionWithPattern:@"^[+-]?(?:[0-9]{1,3}(?:\\.[0-9]+)?|\\.[0-9]+)$"
                                                          options:0 error:NULL];
    });
    double xy[2];
    for (NSUInteger i=0;i<2;i++) {
        NSString *s=Clean(fields[i]);
        if (!s || ![decimal firstMatchInString:s options:0 range:NSMakeRange(0,s.length)]) return nil;
        xy[i]=s.doubleValue;
        if (!isfinite(xy[i]) || fabs(xy[i])>(i ? 180 : 90)) return nil;
    }
    return @[@(xy[0]),@(xy[1])];
}

static NSDictionary *Pin(NSArray<NSNumber *> *pair, NSString *name, NSString *address, NSString *url) {
    NSMutableDictionary *content=[@{@"kind":@"location"} mutableCopy];
    content[@"name"]=Clean(name);
    content[@"address"]=Clean(address);
    if (pair) {
        content[@"latitude"]=pair[0];
        content[@"longitude"]=pair[1];
        if (!url) url=[NSString stringWithFormat:@"https://maps.apple.com/?ll=%.8f,%.8f",
                       pair[0].doubleValue,pair[1].doubleValue];
    }
    if (!url && content[@"address"]) {
        NSURLComponents *map=[NSURLComponents componentsWithString:@"https://maps.apple.com/"];
        map.queryItems=@[[NSURLQueryItem queryItemWithName:@"address" value:content[@"address"]]];
        url=map.string;
    }
    if (!url.length) return nil;
    content[@"url"]=url;
    return content.copy;
}

static NSDictionary *Link(NSString *value) {
    if (!value.length || value.length>8192 || [value containsString:@"\\"]) return nil;
    NSURLComponents *url=[NSURLComponents componentsWithString:value];
    if (!url || url.user || url.password || url.port) return nil;
    NSString *scheme=url.scheme.lowercaseString;
    if ([scheme isEqual:@"geo"]) {
        if (url.host || url.fragment) return nil;
        NSString *location=[url.path componentsSeparatedByString:@";"].firstObject;
        NSArray *coords=Pair(location);
        for (NSURLQueryItem *item in url.queryItems) {
            if (![item.name isEqual:@"q"]) continue;
            NSString *query=item.value;
            NSRange label=[query rangeOfString:@"("];
            NSString *point=label.location==NSNotFound ? query : [query substringToIndex:label.location];
            if (Pair(point)) {
                NSString *name=[query hasSuffix:@")"] && label.location!=NSNotFound ?
                    [query substringWithRange:NSMakeRange(NSMaxRange(label),query.length-NSMaxRange(label)-1)] : nil;
                return Pin(Pair(point),name,nil,nil);
            }
            if (Clean(query)) return Pin(nil,nil,query,nil);
        }
        return coords ? Pin(coords,nil,nil,nil) : nil;
    }
    if ([scheme isEqual:@"maps"] && !url.host.length && [value hasPrefix:@"maps://?"]) url.host=@"maps.apple.com";
    if (![@[@"http",@"https",@"maps"] containsObject:scheme] || ![url.host.lowercaseString isEqual:@"maps.apple.com"])
        return nil;
    url.scheme=@"https";
    url.host=@"maps.apple.com";
    if (!url.path.length) url.path=@"/";
    if (url.percentEncodedQuery) url.percentEncodedQuery=[url.percentEncodedQuery stringByReplacingOccurrencesOfString:@"+" withString:@"%20"];
    NSMutableDictionary *args=[NSMutableDictionary dictionary];
    for (NSURLQueryItem *item in url.queryItems) {
        NSString *key=item.name.lowercaseString;
        if (item.value.length && !args[key]) args[key]=item.value;
    }
    NSString *q=args[@"q"] ?: args[@"query"], *target=args[@"coordinate"] ?: args[@"ll"];
    if (!target && [url.path isEqual:@"/frame"]) target=args[@"center"];
    NSArray *pair=Pair(target);
    if (target && !pair) return nil;
    NSString *address=args[@"address"] ?: args[@"daddr"];
    if (!pair && Pair(address)) { pair=Pair(address); address=nil; }
    if (Pair(q)) { pair=pair ?: Pair(q); q=nil; }
    if (!pair && !q && !address && !args[@"place-id"] && !args[@"auid"] && url.path.length<=1) return nil;
    if (!url.URL) return nil;
    return Pin(pair,args[@"name"] ?: q,address,url.URL.absoluteString);
}

static NSDictionary *CardLocation(NSDictionary *attachment) {
    NSString *file=attachment[@"file_name"] ?: attachment[@"name"] ?: @"";
    NSString *path=attachment[@"media"][@"path"];
    if (![file.lowercaseString hasSuffix:@".vcf"] && ![path.lowercaseString hasSuffix:@".vcf"]) return nil;
    BOOL location=[file.lowercaseString hasSuffix:@".loc.vcf"] || [path.lowercaseString hasSuffix:@".loc.vcf"];
    NSData *data=MWAppleAttachmentPrefix(attachment,256*1024);
    if (!data) return nil;
    NSString *card=[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!card.length) return nil;
    card=[card stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
    card=[card stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    card=[card stringByReplacingOccurrencesOfString:@"\n " withString:@""];
    card=[card stringByReplacingOccurrencesOfString:@"\n\t" withString:@""];
    NSString *name=nil, *address=nil;
    NSDictionary *map=nil;
    NSArray *coords=nil;
    BOOL began=NO, ended=NO;
    for (NSString *line in [card componentsSeparatedByString:@"\n"]) @autoreleasepool {
        NSRange colon=[line rangeOfString:@":"];
        if (colon.location==NSNotFound || colon.location>256 || line.length>8192) continue;
        NSString *field=[[line substringToIndex:colon.location] componentsSeparatedByString:@";"].firstObject;
        field=[field componentsSeparatedByString:@"."].lastObject.uppercaseString;
        NSString *value=[line substringFromIndex:NSMaxRange(colon)];
        value=[value stringByReplacingOccurrencesOfString:@"\\," withString:@","];
        value=[value stringByReplacingOccurrencesOfString:@"\\;" withString:@";"];
        value=[value stringByReplacingOccurrencesOfString:@"\\n" withString:@" "];
        if ([field isEqual:@"BEGIN"] && [value.uppercaseString isEqual:@"VCARD"]) {
            if (began) return nil; // A contacts export is not a single map pin.
            began=YES;
        } else if (!began || ended) continue;
        else if ([field isEqual:@"END"] && [value.uppercaseString isEqual:@"VCARD"]) ended=YES;
        else if ([field isEqual:@"FN"]) name=Clean(value);
        else if ([field isEqual:@"GEO"]) coords=Pair(value) ?: coords;
        else if ([field isEqual:@"URL"]) map=map ?: Link(value);
        else if ([field isEqual:@"ADR"]) {
            NSMutableArray *parts=[NSMutableArray array];
            for (NSString *part in [value componentsSeparatedByString:@";"]) if (Clean(part)) [parts addObject:Clean(part)];
            address=Clean([parts componentsJoinedByString:@", "]);
        }
    }
    if (!ended || (!coords && !map && !location)) return nil;
    if (map[@"latitude"]) coords=@[map[@"latitude"],map[@"longitude"]];
    return Pin(coords,name ?: map[@"name"],address ?: map[@"address"],map[@"url"]);
}

NSDictionary *MWAppleLocation(NSString *text, NSDictionary *attachment) {
    NSDictionary *card=CardLocation(attachment);
    if (card || !text.length || text.length>65536) return card;
    static NSRegularExpression *links;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        links=[NSRegularExpression regularExpressionWithPattern:
            @"(?i)(?:^|[\\s<(\\uFFFC])((?:https?://maps\\.apple\\.com(?=[/?])|maps://|geo:)[^\\s<>\"]+)"
                                                        options:0 error:NULL];
    });
    NSTextCheckingResult *match=[links firstMatchInString:text options:0 range:NSMakeRange(0,text.length)];
    if (!match || [match rangeAtIndex:1].length>8192) return nil;
    NSString *value=[text substringWithRange:[match rangeAtIndex:1]];
    NSCharacterSet *end=[NSCharacterSet characterSetWithCharactersInString:[value containsString:@"("] ? @".,!" : @".,!)"];
    NSUInteger length=value.length;
    while (length && [end characterIsMember:[value characterAtIndex:length-1]]) length--;
    NSDictionary *pin=Link([value substringToIndex:length]);
    if (!pin) return nil;
    NSRange removed=NSMakeRange([match rangeAtIndex:1].location,length);
    NSString *caption=[[text stringByReplacingCharactersInRange:removed withString:@""]
                       stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!caption.length) return pin;
    NSMutableDictionary *result=pin.mutableCopy;
    result[@"caption"]=caption;
    return result.copy;
}
