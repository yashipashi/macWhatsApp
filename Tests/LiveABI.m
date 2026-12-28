#import <Foundation/Foundation.h>
#import "mw.h"
#import "MWCopy.h"
#import "MWTranscript.h"
#import "MWViews.h"
#import "MWAudioPlayback.inc"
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

static void verifyVoiceDisplay(void) {
    MWTranscript *view=[[MWTranscript alloc] initWithFrame:NSMakeRect(0,0,640,440)];
    NSTableView *table=[view valueForKey:@"table"];
    NSMutableDictionary *row=[@{@"id":@"voice",@"chat":@"chat",@"timestamp":@1000,@"sender":@"peer",
        @"content":@{@"kind":@"audio",@"voice_note":@YES,@"seconds":@10,@"caption":@"Original",
        @"media":@{@"path":@"/synthetic.ogg"}}} mutableCopy];
    NSString *literal=@"*Hello* שלום https://example.invalid/";
    row[@"voiceTranscript"]=literal;
    [view showMessages:@[row.copy] chat:@"voice"];
    NSView *cell=[table viewAtColumn:0 row:0 makeIfNecessary:YES];
    NSTextView *body=[cell valueForKey:@"body"];
    assert([body.string hasPrefix:@"Original\nAuto transcript\n"] && [body.string hasSuffix:literal]);
    assert(![body.textStorage attribute:NSLinkAttributeName atIndex:body.string.length-3 effectiveRange:nil]);
    NSString *languageAction=@"Transcribe in Another Language…";
    NSString *whisperAction=@"Transcribe with Whisper", *appleAction=@"Transcribe with Apple";
    assert(![[cell valueForKey:@"actions"] itemWithTitle:languageAction]);
    assert(![[cell valueForKey:@"actions"] itemWithTitle:whisperAction] && ![[cell valueForKey:@"actions"] itemWithTitle:appleAction]);
    row[@"voiceLocal"]=@YES;
    row[@"voiceLocale"]=@"he-IL";
    [view showMessages:@[row.copy] chat:@"voice"];
    cell=[table viewAtColumn:0 row:0 makeIfNecessary:YES];
    body=[cell valueForKey:@"body"];
    assert([body.string hasPrefix:@"Original\nAuto transcript · Apple on device · Hebrew\n"] && [body.string hasSuffix:literal]);
    assert([[cell valueForKey:@"actions"] itemWithTitle:languageAction]);
    assert([[cell valueForKey:@"actions"] itemWithTitle:whisperAction] && ![[cell valueForKey:@"actions"] itemWithTitle:appleAction]);
    row[@"voiceWhisper"]=@YES;
    row[@"voiceLocale"]=@"he";
    [view showMessages:@[row.copy] chat:@"voice"];
    cell=[table viewAtColumn:0 row:0 makeIfNecessary:YES];
    body=[cell valueForKey:@"body"];
    assert([body.string hasPrefix:@"Original\nAuto transcript · Whisper on device · Hebrew\n"] && [body.string hasSuffix:literal]);
    assert([[cell valueForKey:@"actions"] itemWithTitle:languageAction]);
    assert(![[cell valueForKey:@"actions"] itemWithTitle:whisperAction]);
    if (@available(macOS 26.0,*)) assert([[cell valueForKey:@"actions"] itemWithTitle:appleAction]);
    else assert(![[cell valueForKey:@"actions"] itemWithTitle:appleAction]);
    [row removeObjectForKey:@"voiceTranscript"];
    row[@"voiceError"]=@"Offline";
    row[@"linkedChat"]=@"chat";
    [view showMessages:@[row.copy] chat:@"voice"];
    cell=[table viewAtColumn:0 row:0 makeIfNecessary:YES];
    assert([[[cell valueForKey:@"body"] string] isEqual:@"Original\nWhisper on device · Hebrew\nOffline"]);
    __block NSNumber *chosen=nil;
    view.action=^(NSString *action, NSDictionary *message, id value) {
        if ([action isEqual:@"voiceEngine"] && [message[@"linkedChat"] isEqual:@"chat"]) chosen=value;
    };
    if (@available(macOS 26.0,*)) {
        NSMenuItem *apple=[[cell valueForKey:@"actions"] itemWithTitle:appleAction];
        assert(apple.action && [NSApp sendAction:apple.action to:apple.target from:apple] && [chosen isEqual:@NO]);
    }
    [row removeObjectForKey:@"voiceWhisper"];
    row[@"voiceLocale"]=@"he-IL";
    [view showMessages:@[row.copy] chat:@"voice"];
    cell=[table viewAtColumn:0 row:0 makeIfNecessary:YES];
    assert([[[cell valueForKey:@"body"] string] isEqual:@"Original\nApple on device · Hebrew\nOffline"]);
    NSMenuItem *whisper=[[cell valueForKey:@"actions"] itemWithTitle:whisperAction];
    assert(whisper.action && [NSApp sendAction:whisper.action to:whisper.target from:whisper] && [chosen isEqual:@YES]);
    NSMenuItem *language=[[cell valueForKey:@"actions"] itemWithTitle:languageAction];
    __block BOOL routed=NO;
    view.action=^(NSString *action, NSDictionary *message, id value) {
        if ([action isEqual:@"voiceLanguage"] && [message[@"linkedChat"] isEqual:@"chat"]) routed=YES;
    };
    assert(language.action && [NSApp sendAction:language.action to:language.target from:language] && routed);
    [row removeObjectForKey:@"linkedChat"];
    row[@"apple"]=@YES;
    [view showMessages:@[row.copy] chat:@"voice"];
    cell=[table viewAtColumn:0 row:0 makeIfNecessary:YES];
    assert(![[cell valueForKey:@"actions"] itemWithTitle:languageAction]);
    assert(![[cell valueForKey:@"actions"] itemWithTitle:whisperAction] && ![[cell valueForKey:@"actions"] itemWithTitle:appleAction]);
    [row removeObjectsForKeys:@[@"apple",@"voiceLocal",@"voiceLocale"]];
    [view showMessages:@[row.copy] chat:@"voice"];
    cell=[table viewAtColumn:0 row:0 makeIfNecessary:YES];
    assert([[[cell valueForKey:@"entry"] valueForKey:@"extraAction"] isEqual:@"retryVoice"]);
    assert([[[cell valueForKey:@"body"] string] isEqual:@"Original\nOffline"]);
    [row removeObjectForKey:@"voiceError"];
    [view showMessages:@[row.copy] chat:@"voice"];
    cell=[table viewAtColumn:0 row:0 makeIfNecessary:YES];
    assert([[[cell valueForKey:@"body"] string] isEqual:@"Original"]);
    puts("PASS inline voice transcript, Apple and Whisper labels, linked voice menu, preserved caption, literal mixed-direction text, retry and opt-out");
}

// Only these doubles receive prepare/play. No output device is required.
@interface MWPlaybackStub : NSObject
@property (nonatomic) BOOL failPrepare, failPlay, stopped;
@property (nonatomic) NSUInteger plays, rateWrites;
@property (nonatomic) NSTimeInterval currentTime;
@end
@implementation MWPlaybackStub
- (void)setEnableRate:(BOOL)enabled { assert(enabled); _rateWrites++; }
- (void)setRate:(float)rate { assert(rate == 1.5f); _rateWrites++; }
- (NSTimeInterval)duration { return 10; }
- (BOOL)prepareToPlay { return !_failPrepare; }
- (BOOL)play { _plays++; return !_failPlay; }
- (void)stop { _stopped = YES; }
@end

static void verifyAudio(NSString *fixture, size_t count) {
    NSString *scratch = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSFileManager *files = NSFileManager.defaultManager;
    BOOL unreadable = NO;
    assert(!MWOpenAudio(scratch, &unreadable) && unreadable);
    assert([NSData.data writeToFile:scratch atomically:YES]);
    assert(!MWOpenAudio(scratch, &unreadable) && unreadable);
    assert([@"broken" writeToFile:scratch atomically:YES encoding:NSUTF8StringEncoding error:nil]);
    assert(!MWOpenAudio(scratch, &unreadable) && !unreadable);
    // The archive may store voice notes without a useful extension.
    assert([[NSData dataWithContentsOfFile:fixture] writeToFile:scratch atomically:YES]);
    AVAudioPlayer *decoded = MWOpenAudio(scratch, &unreadable);
    assert(decoded && !unreadable && decoded.data.length == 44 + count * 2);
    assert(fabs(decoded.duration - count / 48000.0) < 0.001);
    assert([files removeItemAtPath:scratch error:nil]);
    AVAudioPlayer *fresh = MWFreshAudio(decoded);
    assert(fresh && fresh != decoded && !fresh.enableRate && fresh.duration == decoded.duration);

    for (int mode = 0; mode < 4; mode++) {
        MWPlaybackStub *first = [MWPlaybackStub new], *plain = [MWPlaybackStub new];
        first.failPrepare = mode == 1;
        first.failPlay = mode >= 2;
        plain.failPlay = mode == 3;
        __block int retries = 0;
        AVAudioPlayer *started = MWStartAudio((id)first, 1.5f, 3, ^AVAudioPlayer *{
            assert(first.stopped);
            retries++;
            return (id)plain;
        });
        assert(first.rateWrites == 2 && first.currentTime == 3 && first.plays == (mode != 1));
        assert(retries == (mode != 0) && plain.plays == retries && !plain.rateWrites);
        if (mode) assert(plain.currentTime == 3);
        if (mode == 3) assert(!started && plain.stopped);
        else assert(started == (id)(mode ? plain : first));
    }
    puts("PASS voice-note file validation and PCM players, simulated start, retry, and output failure");
}

// Link to the exact dylib in the release app. No account or microphone is used.
int main(void) {
    @autoreleasepool {
        verifyTranscript();
        verifyVoiceDisplay();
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
        NSData *encoded=[NSData dataWithContentsOfFile:fixture];
        size_t frames=42;
        assert(encoded.length && dlsym(RTLD_DEFAULT,"mw_decode_voice_bytes"));
        assert(!mw_decode_voice_bytes(NULL,encoded.length,&frames) && !frames);
        assert(!mw_decode_voice_bytes(encoded.bytes,0,&frames) && !frames);
        assert(!mw_decode_voice_bytes(encoded.bytes,SIZE_MAX,&frames) && !frames);
        assert(!mw_decode_voice_bytes(encoded.bytes,encoded.length,NULL));
        assert(!mw_decode_voice_bytes(encoded.bytes,4,&frames) && !frames);
        float *memory=mw_decode_voice_bytes(encoded.bytes,encoded.length,&frames);
        assert(memory && frames==count && !memcmp(memory,samples,count*sizeof(float)));
        mw_free_voice(memory,frames);
        mw_free_voice(samples,count);
        verifyAudio(fixture, count);
        printf("PASS release library, exported ABI, guards and %zu identical file and memory Opus samples\n",count);
    }
    return 0;
}
