#import <Foundation/Foundation.h>

// Consent belongs to one local account slot AND its linked WhatsApp identity.
// Mutations and notifications run on the main thread, with uid as the object.
extern NSNotificationName const MWVoiceSettingsChanged;
typedef NS_ENUM(NSUInteger, MWVoiceMode) {
    MWVoiceOpenAIThenApple = 0,
    MWVoiceAppleOnly = 1,
    MWVoiceOpenAIOnly = 2,
    MWVoiceWhisperOnly = 3
};
static inline BOOL MWVoiceModeUsesCloud(MWVoiceMode mode) {
    return mode==MWVoiceOpenAIThenApple || mode==MWVoiceOpenAIOnly;
}
static inline BOOL MWVoiceModeUsesApple(MWVoiceMode mode) {
    return mode==MWVoiceOpenAIThenApple || mode==MWVoiceAppleOnly;
}
BOOL MWVoiceEnabled(NSString *uid, NSString *linkedID);
BOOL MWVoiceHasSavedKey(NSString *uid, NSString *linkedID);
MWVoiceMode MWVoiceModeForAccount(NSString *uid, NSString *linkedID);
NSString *MWVoiceLocale(NSString *uid, NSString *linkedID);
// A nil path leaves selection of the multilingual Whisper model automatic.
NSString *MWVoiceWhisperModel(NSString *uid, NSString *linkedID);
BOOL MWVoiceAllowsModelDownload(NSString *uid, NSString *linkedID);
// Background lookup only. Missing consent or a locked Keychain returns nil.
NSString *MWVoiceAPIKey(NSString *uid, NSString *linkedID);
BOOL MWSaveVoiceSettings(NSString *uid, NSString *linkedID, BOOL enabled, MWVoiceMode mode,
                         NSString *locale, BOOL allowDownload, NSString *replacement, NSString *modelPath);
void MWDisableVoice(NSString *uid);
BOOL MWForgetVoiceKey(NSString *uid);
