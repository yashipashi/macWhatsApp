#import "MWAppleLocation.h"
#import "MWAppleAttachment.h"
#include <assert.h>
#include <math.h>

static void coordinates(NSDictionary *pin, double lat, double lon) {
    assert([pin[@"kind"] isEqual:@"location"]);
    assert([pin[@"url"] hasPrefix:@"https://maps.apple.com/"]);
    assert(pin[@"latitude"] && fabs([pin[@"latitude"] doubleValue]-lat)<1e-7);
    assert(pin[@"longitude"] && fabs([pin[@"longitude"] doubleValue]-lon)<1e-7);
}

static NSDictionary *fixture(NSURL *root, NSString *name, NSString *text) {
    NSString *path=[@"Attachments/" stringByAppendingString:name];
    NSURL *file=[root URLByAppendingPathComponent:path];
    assert([text writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    NSDictionary *doc=MWAppleAttachment(root,path,name,@"text/vcard",nil);
    assert(doc && MWAppleAttachmentIsCurrent(doc));
    return doc;
}

int main(void) {
    @autoreleasepool {
        NSDictionary *legacy=MWAppleLocation(@"Meet here: http://maps.apple.com/?ll=1.2%2C3.4&q=Main+Gate",nil);
        coordinates(legacy,1.2,3.4);
        assert([legacy[@"name"] isEqual:@"Main Gate"]);
        assert([legacy[@"caption"] isEqual:@"Meet here:"]);
        NSDictionary *two=MWAppleLocation(@"geo:1,2 Other https://example.invalid/link",nil);
        assert([two[@"caption"] isEqual:@"Other https://example.invalid/link"]);
        NSDictionary *place=MWAppleLocation(@"https://maps.apple.com/place?coordinate=51.42,-0.2&name=Park&address=A%20Street",nil);
        coordinates(place,51.42,-.2);
        assert([place[@"name"] isEqual:@"Park"] && [place[@"address"] isEqual:@"A Street"]);
        coordinates(MWAppleLocation(@"maps://?ll=0,0",nil),0,0);
        coordinates(MWAppleLocation(@"geo:-90,180;u=42",nil),-90,180);
        coordinates(MWAppleLocation(@"geo:0,0?q=32.1,34.8(Gate)",nil),32.1,34.8);
        NSDictionary *shortURL=MWAppleLocation(@"https://maps.apple.com/p/AbCdEf",nil);
        assert([shortURL[@"url"] isEqual:@"https://maps.apple.com/p/AbCdEf"] && !shortURL[@"latitude"]);
        for (NSString *bad in @[@"geo:91,2",@"geo:NaN,2",@"geo:21,-181",@"geo:1,2z",@"geo:1000",
                                @"https://maps.apple.com.evil.invalid/?ll=1,2", @"https://maps.apple.com@evil.invalid/?ll=1,2",
                                @"https://maps.apple.com/?ll=1,999&q=Park", @"https://other.invalid/?url=https://maps.apple.com/?ll=2,2",
                                @"mailto:maps.apple.com", @"42.12,20.5", @"Regular message"])
            assert(!MWAppleLocation(bad,nil));
        puts("PASS Apple Maps places, geo pins, URL-only links, coordinate bounds and domain checks");

        NSURL *root=[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString] isDirectory:YES];
        NSFileManager *fm=NSFileManager.defaultManager;
        assert([fm createDirectoryAtURL:[root URLByAppendingPathComponent:@"Attachments"] withIntermediateDirectories:YES attributes:nil error:NULL]);
        @try {
            NSString *locations=@"BEGIN:VCARD\r\nVERSION:3.0\r\nFN:הבית\r\nitem1.ADR;TYPE=HOME:;;Main;Town;;;US\r\nGEO:37.5;-122.1\r\nEND:VCARD\r\n";
            NSDictionary *doc=fixture(root,@"pin.loc.vcf",locations);
            NSDictionary *pin=MWAppleLocation(@"caption",doc);
            coordinates(pin,37.5,-122.1);
            assert([pin[@"name"] isEqual:@"הבית"] && [pin[@"address"] isEqual:@"Main, Town, US"]);
            NSDictionary *replacement=fixture(root,@"pin.loc.vcf",@"BEGIN:VCARD\nGEO:geo:23.7,-20\nEND:VCARD");
            assert(!MWAppleLocation(nil,doc));
            coordinates(MWAppleLocation(nil,replacement),23.7,-20);
            NSDictionary *folded=fixture(root,@"park.vcf",@"BEGIN:VCARD\nitem1.URL;type=pref:https://maps.apple.com/\n ?q=Park&ll=1.5\\,2.5\nEND:VCARD");
            coordinates(MWAppleLocation(nil,folded),1.5,2.5);
            assert(!MWAppleLocation(nil,fixture(root,@"person.vcf",@"BEGIN:VCARD\nFN:Friend\nADR:;;Street;;;;\nEND:VCARD")));
            assert(!MWAppleLocation(nil,fixture(root,@"two.vcf",[locations stringByAppendingString:locations])));
            assert(!MWAppleLocation(nil,fixture(root,@"large.vcf",[locations stringByPaddingToLength:262145 withString:@" " startingAtIndex:0])));
            puts("PASS local vCard coordinates, folded URLs, Hebrew names, replaced files, ordinary contacts and size limit");
        } @finally {
            assert([fm removeItemAtURL:root error:NULL]);
        }
    }
    return 0;
}
