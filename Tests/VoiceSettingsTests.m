// In-memory fixtures only. No Keychain, user defaults or network access.
#define MW_VOICE_SETTINGS_TEST 1
#import "MWLinkedChats.h"
#include <assert.h>
@interface MWVoiceFixture : NSObject
@property NSMutableDictionary *states;
@end
@implementation MWVoiceFixture
- (NSDictionary *)dictionaryForKey:(NSString *)key { return _states[key]; }
- (void)setObject:(id)value forKey:(NSString *)key { _states[key]=value; }
- (void)removeObjectForKey:(NSString *)key { [_states removeObjectForKey:key]; }
@end
static MWVoiceFixture *fixture;
#undef Prefs
#define Prefs fixture
#import "../Sources/MWVoiceSettings.m"

NSString *MWLinkID(NSString *owner, NSString *uid) {
    return [NSString stringWithFormat:@"%@-%lu",uid,(unsigned long)owner.hash];
}

static NSMutableDictionary *keys;
static NSUInteger accesses;
static BOOL deny;
static OSStatus Credential(MWVoiceOperation op, NSString *uid, NSString *owner, NSString **key, BOOL interactive) {
    accesses++;
    if (deny) return errSecInteractionNotAllowed;
    if (op==WriteKey) {
        assert(interactive);
        keys[uid]=@{owner:*key};
    } else if (op==DeleteKey) {
        [keys removeObjectForKey:uid];
    } else {
        assert(interactive!=CloudEnabled(fixture.states[Preference(uid)]));
        *key=keys[uid][owner];
        if (!*key) return errSecItemNotFound;
    }
    return errSecSuccess;
}

int main(void) {
    @autoreleasepool {
        fixture=[MWVoiceFixture new];
        fixture.states=[NSMutableDictionary dictionary];
        keys=[NSMutableDictionary dictionary];
        __block NSUInteger changes=0;
        __block BOOL localChange=NO;
        id observer=[NSNotificationCenter.defaultCenter addObserverForName:MWVoiceSettingsChanged object:nil
            queue:nil usingBlock:^(NSNotification *notification) {
                assert(NSThread.isMainThread && [notification.object isEqual:@"slot"]);
                localChange=[notification.userInfo[@"localPreferencesOnly"] boolValue];
                changes++;
            }];
        assert(!MWVoiceEnabled(@"slot",@"one") && !MWVoiceAPIKey(@"slot",@"one"));
        MWVoiceMode standard=MWVoiceModeForAccount(@"slot",@"one");
        assert(standard==(SupportsApple() ? MWVoiceOpenAIThenApple : MWVoiceOpenAIOnly));
        assert(!MWSaveVoiceSettings(@"slot",@"one",YES,standard,nil,NO,@"",nil));
        assert(!MWSaveVoiceSettings(@"slot",@"one",YES,standard,nil,NO,@"bad\nheader",nil));
        assert(!accesses && !changes);
        assert(MWSaveVoiceSettings(@"slot",@"one",YES,standard,nil,NO,@"  fixture-key  ",nil));
        assert(![fixture.states.description containsString:@"fixture-key"]);
        assert([MWVoiceAPIKey(@"slot",@"one") isEqual:@"fixture-key"]);
        assert(MWSaveVoiceSettings(@"slot",@"one",YES,standard,nil,NO,@"",nil) && changes==1);
        assert(!MWVoiceAPIKey(@"other",@"one") && !MWVoiceAPIKey(@"slot",@"two"));
        assert(!MWSaveVoiceSettings(@"slot",@"two",YES,standard,nil,NO,@"",nil));
        assert(accesses==2);
        MWDisableVoice(@"slot");
        assert(MWVoiceHasSavedKey(@"slot",@"one") && !MWVoiceHasSavedKey(@"slot",@"two"));
        assert(!MWVoiceAPIKey(@"slot",@"one") && accesses==2);
        assert(MWSaveVoiceSettings(@"slot",@"one",YES,standard,nil,NO,@"",nil));
        assert([MWVoiceAPIKey(@"slot",@"one") isEqual:@"fixture-key"]);
        deny=YES;
        assert(!MWVoiceAPIKey(@"slot",@"one") && !MWForgetVoiceKey(@"slot"));
        assert(!MWVoiceEnabled(@"slot",@"one") && MWVoiceHasSavedKey(@"slot",@"one"));
        deny=NO;
        assert(MWForgetVoiceKey(@"slot") && !keys.count && !fixture.states.count);
        // The previous version persisted no key flag, mode or model consent.
        fixture.states[Preference(@"slot")]=@{@"owner":MWLinkID(@"one",@"slot"),@"enabled":@YES};
        keys[@"slot"]=@{MWLinkID(@"one",@"slot"):@"legacy-key"};
        assert(MWVoiceModeForAccount(@"slot",@"one")==standard);
        assert(MWVoiceHasSavedKey(@"slot",@"one") && !MWVoiceAllowsModelDownload(@"slot",@"one"));
        assert([MWVoiceAPIKey(@"slot",@"one") isEqual:@"legacy-key"]);
        assert(MWVoiceLocale(@"slot",@"one").length);
        NSUInteger legacyChanges=changes;
        assert(MWSaveVoiceSettings(@"slot",@"one",YES,standard,MWVoiceLocale(@"slot",@"one"),NO,nil,nil));
        assert(changes==legacyChanges);
        if (SupportsApple()) {
            deny=YES;
            NSUInteger before=accesses;
            assert(MWSaveVoiceSettings(@"slot",@"one",YES,MWVoiceAppleOnly,@"he_IL",YES,@"ignored",nil));
            assert(!localChange);
            assert(MWVoiceModeForAccount(@"slot",@"one")==MWVoiceAppleOnly);
            assert([MWVoiceLocale(@"slot",@"one") isEqual:@"he-IL"]);
            assert(MWVoiceEnabled(@"slot",@"one") && MWVoiceAllowsModelDownload(@"slot",@"one"));
            assert(!MWVoiceAllowsModelDownload(@"slot",@"two") && !MWVoiceEnabled(@"slot",@"two"));
            assert(!MWVoiceAPIKey(@"slot",@"one") && MWVoiceHasSavedKey(@"slot",@"one") && accesses==before);
            assert(MWSaveVoiceSettings(@"slot",@"one",YES,MWVoiceAppleOnly,@"he-IL",NO,nil,nil));
            assert(localChange);
            MWDisableVoice(@"slot");
            assert(!localChange);
            assert(!MWVoiceEnabled(@"slot",@"one") && MWVoiceModeForAccount(@"slot",@"one")==MWVoiceAppleOnly);
            assert(MWSaveVoiceSettings(@"slot",@"one",YES,MWVoiceAppleOnly,@"he-IL",YES,nil,nil));
            assert(accesses==before);
            assert(!MWSaveVoiceSettings(@"slot",@"one",YES,MWVoiceOpenAIOnly,nil,YES,nil,nil));
            assert(MWVoiceModeForAccount(@"slot",@"one")==MWVoiceAppleOnly);
            deny=NO;
            assert(MWSaveVoiceSettings(@"slot",@"one",YES,MWVoiceOpenAIOnly,nil,YES,nil,nil));
            assert(!MWVoiceAllowsModelDownload(@"slot",@"one"));
            assert([MWVoiceAPIKey(@"slot",@"one") isEqual:@"legacy-key"]);
            assert(MWForgetVoiceKey(@"slot"));
            before=accesses;
            assert(MWSaveVoiceSettings(@"slot",@"one",YES,MWVoiceAppleOnly,@"de-DE",NO,nil,nil));
            assert(!MWVoiceHasSavedKey(@"slot",@"one") && MWVoiceEnabled(@"slot",@"one"));
            assert(!MWVoiceAPIKey(@"slot",@"one") && accesses==before);
            assert(!MWSaveVoiceSettings(@"slot",@"one",YES,standard,@"de-DE",NO,nil,nil));
            assert(MWVoiceModeForAccount(@"slot",@"one")==MWVoiceAppleOnly);
            assert(MWSaveVoiceSettings(@"slot",@"one",YES,standard,@"de-DE",YES,@"new-key",nil));
            assert(!localChange);
            assert(MWVoiceAllowsModelDownload(@"slot",@"one"));
            assert([MWVoiceAPIKey(@"slot",@"one") isEqual:@"new-key"]);
            assert(MWSaveVoiceSettings(@"slot",@"one",YES,standard,@"en-US",YES,nil,nil));
            assert(localChange && [MWVoiceLocale(@"slot",@"one") isEqual:@"en-US"]);
            assert(MWSaveVoiceSettings(@"slot",@"one",YES,standard,@"en-US",NO,@"other-key",nil));
            assert(!localChange && [MWVoiceAPIKey(@"slot",@"one") isEqual:@"other-key"]);
        } else {
            assert(!MWSaveVoiceSettings(@"slot",@"one",YES,MWVoiceAppleOnly,@"de-DE",NO,nil,nil));
        }
        // Both local engines must work even when a saved cloud key is inaccessible.
        NSString *model=@"/Models/ggml-base.bin";
        deny=YES;
        NSUInteger reads=accesses;
        assert(!MWVoiceWhisperModel(@"slot",@"one"));
        assert(MWSaveVoiceSettings(@"slot",@"one",YES,MWVoiceWhisperOnly,@"he-IL",YES,@"ignored",model));
        assert(!localChange && MWVoiceModeForAccount(@"slot",@"one")==MWVoiceWhisperOnly);
        assert(MWVoiceEnabled(@"slot",@"one") && !MWVoiceAllowsModelDownload(@"slot",@"one"));
        assert(MWVoiceHasSavedKey(@"slot",@"one") && !MWVoiceAPIKey(@"slot",@"one") && accesses==reads);
        assert([MWVoiceWhisperModel(@"slot",@"one") isEqual:model] && !MWVoiceWhisperModel(@"slot",@"two"));
        NSUInteger prior=changes;
        assert(MWSaveVoiceSettings(@"slot",@"one",YES,MWVoiceWhisperOnly,@"he-IL",NO,nil,model));
        assert(changes==prior);
        assert(!MWSaveVoiceSettings(@"slot",@"one",YES,MWVoiceWhisperOnly,@"he-IL",NO,nil,@"relative.bin"));
        assert(!MWSaveVoiceSettings(@"slot",@"one",YES,MWVoiceWhisperOnly,@"he-IL",NO,nil,@"/Models/wrong.txt"));
        assert(MWSaveVoiceSettings(@"slot",@"one",YES,MWVoiceWhisperOnly,@"he-IL",NO,nil,nil));
        assert(localChange && changes==prior+1 && !MWVoiceWhisperModel(@"slot",@"one"));
        assert(!MWSaveVoiceSettings(@"slot",@"one",YES,(MWVoiceMode)4,@"he-IL",NO,nil,nil));
        assert(!MWVoiceAPIKey(@"slot",@"one") && accesses==reads);
        deny=NO;
        assert(MWForgetVoiceKey(@"slot"));
        reads=accesses;
        assert(MWSaveVoiceSettings(@"slot",@"one",YES,MWVoiceWhisperOnly,@"en",NO,nil,nil));
        assert(!MWVoiceHasSavedKey(@"slot",@"one") && !MWVoiceAPIKey(@"slot",@"one") && accesses==reads);
        assert(!MWSaveVoiceSettings(@"slot",@"one",YES,MWVoiceOpenAIOnly,@"en",NO,nil,nil));
        assert(MWVoiceModeForAccount(@"slot",@"one")==MWVoiceWhisperOnly);
        puts("PASS Whisper local-only consent, per-account model selection, automatic reset and no Keychain reads");
        [NSNotificationCenter.defaultCenter removeObserver:observer];
        puts("PASS transcription consent, local-only isolation, saved-key migration, language and model preferences");
    }
}
