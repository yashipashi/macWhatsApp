#import <Foundation/Foundation.h>
#import "mw.h"
#import "MWCopy.h"
#import "MWTranscript.h"
#import "MWViews.h"
#include <assert.h>
#include <math.h>
#include <dlfcn.h>

@interface MWTestBoard : NSObject
@property (copy) NSString *text;
@end
@implementation MWTestBoard
- (NSString *)stringForType:(NSString *)type { return [type isEqual:NSPasteboardTypeString] ? _text : nil; }
@end
@interface MWTranscript (TestSelection)
- (void)selectFromRow:(NSUInteger)first offset:(NSUInteger)start toRow:(NSUInteger)last offset:(NSUInteger)end;
- (NSString *)textForSelection;
@end
@interface MWInput (TestPlain)
- (BOOL)mwPasteFrom:(NSPasteboard *)board plain:(BOOL)plain;
@end
static CGFloat glyphX(MWInput *input, NSUInteger index) {
    NSLayoutManager *lm=input.layoutManager;
    [lm ensureLayoutForTextContainer:input.textContainer];
    NSUInteger glyph=[lm glyphIndexForCharacterAtIndex:index];
    return NSMinX([lm boundingRectForGlyphRange:NSMakeRange(glyph,1) inTextContainer:input.textContainer]);
}
static void verifyTranscript(void) {
    // A complete live DTO with process-local synthetic input. No account is created.
    NSCalendar *calendar=[[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    calendar.timeZone=NSTimeZone.localTimeZone;
    NSDate *date=[calendar dateWithEra:1 year:2026 month:8 day:18 hour:9 minute:8 second:0 nanosecond:0];
    NSDictionary *m=@{@"id":@"test", @"chat":@"test@g.us", @"sender":@"me", @"from_me":@YES,
        @"timestamp":@((long long)date.timeIntervalSince1970), @"edited":@NO, @"status":@"read",
        @"content":@{@"kind":@"text",@"text":@"*Hello* @12345\nשלום"},
        @"mentions":@[@{@"user":@"12345",@"id":@"n"}],
        @"quoted":@{@"id":@"old",@"sender":@"n",@"summary":@"_Plan_"},
        @"reactions":@[@{@"sender":@"n",@"from_me":@NO,@"emoji":@"🧡"}]};
    NSString *expected=@"[9:08, 8/18/2026] Jamie: (replying to Noa: \"Plan\") Hello @Noa\nשלום (🧡 Noa)";
    NSDictionary *envelope=@{@"message":m,@"names":@{@"n":@"Noa"},@"mentions":@{@"me":@"Jamie",@"n":@"Noa"}};
    NSData *data=[NSJSONSerialization dataWithJSONObject:envelope options:0 error:NULL];
    NSString *raw=[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    char *line=mw_copy_line(raw.UTF8String);
    assert(line && [[NSString stringWithUTF8String:line] isEqual:expected]);
    mw_free(line);
    MWCopyResolver resolve=^NSString *(NSString *sender,NSString *hint,BOOL own) { return own ? @"Jamie" : @"Noa"; };
    assert([MWCopyLine(m,nil,resolve) isEqual:expected]);
    assert([MWCopyLine(m,@"שלום",resolve) isEqual:@"[9:08, 8/18/2026] Jamie: (replying to Noa: \"Plan\") שלום (🧡 Noa)"]);
    [NSApplication.sharedApplication setActivationPolicy:NSApplicationActivationPolicyProhibited];
    MWStore *store=[MWStore new];
    [store apply:@{@"type":@"Me",@"id":@"me",@"name":@"Jamie"}];
    [store apply:@{@"type":@"Contacts",@"items":@[@{@"id":@"n",@"full_name":@"Noa"}]}];
    MWTranscript *view=[[MWTranscript alloc] initWithFrame:NSMakeRect(0,0,620,470)];
    view.resolveName=^NSString *(NSString *sender,NSString *hint,BOOL own) {
        return [store copyNameForSender:sender hint:hint outgoing:own];
    };
    NSDictionary *incoming=@{@"id":@"next", @"chat":@"test@g.us", @"sender":@"n", @"from_me":@NO,
        @"timestamp":@((long long)date.timeIntervalSince1970+60), @"edited":@NO, @"status":@"none",
        @"content":@{@"kind":@"text",@"text":@"Line one\nשורה שנייה"}, @"reactions":@[]};
    [view showMessages:@[m,incoming] chat:@"sample/test@g.us"];
    [view selectFromRow:1 offset:1000 toRow:0 offset:0];
    NSString *log=[expected stringByAppendingString:@"\n[9:09, 8/18/2026] Noa: Line one\nשורה שנייה"];
    MWTestBoard *board=[MWTestBoard new];
    board.text=view.textForSelection;
    assert([board.text isEqual:log]);
    MWInput *input=[[MWInput alloc] initWithFrame:NSMakeRect(0,0,540,200)];
    input.richText=NO;
    __block BOOL submitted=NO;
    input.submit=^{submitted=YES;};
    assert([input mwPasteFrom:(id)board plain:NO] && [input.string isEqual:log] && !submitted);
    puts("PASS two-message selection through release formatter into native composer, exact text, no send");
    view.resolveName=^NSString *(NSString *sender,NSString *hint,BOOL own) { return own?@"אורי":@"נועה"; };
    NSMutableDictionary *first=m.mutableCopy, *second=incoming.mutableCopy;
    [first removeObjectsForKeys:@[@"mentions",@"quoted"]];
    first[@"reactions"]=@[];
    first[@"content"]=@{@"kind":@"text",@"text":@"מחר?"};
    second[@"content"]=@{@"kind":@"text",@"text":@"ניפגש בשעה 10\nשורה שנייה"};
    [view showMessages:@[first,second] chat:@"sample/he"];
    [view selectFromRow:0 offset:0 toRow:1 offset:1000];
    board.text=view.textForSelection;
    NSString *hebrew=@"[9:08, 8/18/2026] אורי: מחר?\n[9:09, 8/18/2026] נועה: ניפגש בשעה 10\nשורה שנייה";
    assert([board.text isEqual:hebrew]);
    input.string=@"";
    assert([input mwPasteFrom:(id)board plain:NO] && [input.string isEqual:hebrew] && !submitted);
    for (NSString *prefix in @[@"[9:08, 8/18/2026]",@"[9:09, 8/18/2026]"]) {
        NSRange stamp=[hebrew rangeOfString:prefix];
        for (NSUInteger i=stamp.location+1;i<NSMaxRange(stamp);i++)
            assert(glyphX(input,i)>glyphX(input,i-1));
        assert(glyphX(input,NSMaxRange(stamp)-1)>NSWidth(input.bounds)-24);
        assert(glyphX(input,NSMaxRange(stamp)+1)<glyphX(input,stamp.location));
    }
    puts("PASS release Rust formatter to composer, two Hebrew authors, exact text and RTL timestamp geometry");
    assert(!mw_copy_line(NULL) && !mw_copy_line("bad json"));
    puts("PASS live ZapFast transcript rows, author, local date and time, partial text, Hebrew, mention, quote and reaction");
}

// Link to the exact dylib in the release app. No account or microphone is used.
int main(void) {
    @autoreleasepool {
        verifyTranscript();
        Dl_info library = {0};
        assert(dladdr((void *)mw_start, &library));
        NSString *path=[NSString stringWithUTF8String:library.dli_fname];
        assert([path.lastPathComponent isEqual:@"live-abi"]);
        assert(dlsym(RTLD_DEFAULT, "mw_set_archive_reader"));
        assert(!dlsym(RTLD_DEFAULT, "mw_fixture"));
        assert(!mw_start(NULL) && !mw_start("invalid-root"));
        assert(!mw_poll(NULL));
        mw_send(NULL, "{}");
        mw_stop(NULL);
        mw_free(NULL);
        assert(!mw_remove_account(NULL));
        size_t w=0, h=0;
        assert(!mw_frame(NULL, false, &w, &h));
        assert(!mw_peer_frame(NULL, "peer", &w, &h));
        mw_free_frame(NULL, 0, 0);
        assert(!mw_lock_create(NULL) && !mw_lock_create("tiny"));
        char *verifier=mw_lock_create("synthetic-בדיקה");
        assert(verifier && !mw_lock_verify(verifier,"other") && mw_lock_verify(verifier,"synthetic-בדיקה"));
        assert(mw_lock_wait(8)>mw_lock_wait(0));
        mw_free(verifier);
        if (!mw_update_enabled()) {
            assert(!mw_update_fetch(false) && !mw_update_install());
            puts("PASS unconfigured native update channel remains offline");
        }
        puts("PASS release lock verifier and wait times, invalid group frame handle");
        size_t count=42;
        assert(!mw_decode_voice("relative", &count) && count==0);
        NSString *fixture=[NSFileManager.defaultManager.currentDirectoryPath stringByAppendingPathComponent:@"Tests/Silence.ogg"];
        float *samples=mw_decode_voice(fixture.fileSystemRepresentation, &count);
        // 100 ms of synthetic mono Opus silence at 48 kHz, including any encoder padding.
        assert(samples && count>=4800 && count<5761);
        for (size_t i=0;i<count;i++) assert(isfinite(samples[i]) && fabsf(samples[i])<0.01f);
        mw_free_voice(samples,count);
        printf("PASS release library, exported ABI, guards and %zu decoded Opus samples\n",count);
    }
    return 0;
}
