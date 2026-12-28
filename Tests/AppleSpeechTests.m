// Smoke-test the actual Swift selectors + Rust bridge using only test data.
// This must never request a language model download or microphone access.
#import "MWAppleSpeech.h"
#import <assert.h>

@interface VoiceInputTests : NSObject
+ (BOOL)convertFixtureAndReturnError:(NSError **)error;
@end

static void waitFor(BOOL (^done)(void)) {
    NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:35];
    while (!done() && deadline.timeIntervalSinceNow>0)
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
    assert(done());
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc==2) {
            NSData *recording=[NSData dataWithContentsOfFile:@(argv[1])];
            assert(recording.length);
            __block BOOL complete=NO;
            __attribute__((objc_precise_lifetime)) MWAppleSpeech *job=[MWAppleSpeech
                transcribe:recording locale:@"he-IL" contextLanguage:@"he" useWhisper:YES modelPath:nil
                allowDownload:NO tryOtherLanguages:YES
                completion:^(NSString *text, NSString *error, NSString *recognizedLocale) {
                    if (error) fprintf(stderr,"Whisper failure: %s\n",error.UTF8String);
                    assert(NSThread.isMainThread && !error && [recognizedLocale hasPrefix:@"en"]);
                    assert([text.lowercaseString containsString:@"country"]);
                    complete=YES;
                }];
            assert(job);
            waitFor(^BOOL{ return complete; });
            puts("PASS Ogg to Whisper via Swift, English audio wins over Hebrew context and fallback");
        }
        if (@available(macOS 26, *)) {
            NSError *conversionError=nil;
            if (![VoiceInputTests convertFixtureAndReturnError:&conversionError]) {
                fprintf(stderr,"Audio conversion test failed: %s\n",conversionError.localizedDescription.UTF8String);
                return 1;
            }
            __block BOOL finished=NO;
            NSData *silence=[NSData dataWithContentsOfFile:@"Tests/Silence.ogg"];
            assert(silence.length);
            MWAppleSpeech *cancelled=[MWAppleSpeech transcribe:silence locale:@"en-US" contextLanguage:nil useWhisper:NO modelPath:nil allowDownload:NO tryOtherLanguages:YES
                completion:^(NSString *text, NSString *error, NSString *recognizedLocale) { assert(0 && "cancelled job completed"); }];
            [cancelled cancel];
            __attribute__((objc_precise_lifetime)) MWAppleSpeech *broken=[MWAppleSpeech
                transcribe:[NSData data] locale:@"en-US" contextLanguage:nil useWhisper:NO modelPath:nil allowDownload:NO tryOtherLanguages:YES
                completion:^(NSString *text, NSString *error, NSString *recognizedLocale) {
                    assert(NSThread.isMainThread && !text && [error containsString:@"decode"]);
                    assert([recognizedLocale isEqualToString:@"en-US"]);
                    finished=YES;
                }];
            assert(broken);
            waitFor(^BOOL{ return finished; });
            puts("PASS Swift speech bridge, malformed audio and cancellation");
            finished=NO;
            [MWAppleSpeech locales:^(NSArray<NSString *> *languages) {
                assert(NSThread.isMainThread && languages);
                assert([NSSet setWithArray:languages].count==languages.count);
                printf("On-device speech locales reported by macOS: %lu\n",(unsigned long)languages.count);
                finished=YES;
            }];
            waitFor(^BOOL{ return finished; });
            finished=NO;
            __attribute__((objc_precise_lifetime)) MWAppleSpeech *valid=[MWAppleSpeech
                transcribe:silence locale:@"en-US" contextLanguage:@"he" useWhisper:NO modelPath:nil allowDownload:NO tryOtherLanguages:YES
                completion:^(NSString *text, NSString *error, NSString *recognizedLocale) {
                    assert(NSThread.isMainThread && (text.length || error.length) && ![error containsString:@"decode"]);
                    assert([recognizedLocale hasPrefix:@"he"]);
                    printf("Silent Ogg fixture: %s\n",error.UTF8String ?: "recognized");
                    finished=YES;
                }];
            assert(valid);
            waitFor(^BOOL{ return finished; });
        }
    }
    return 0;
}
