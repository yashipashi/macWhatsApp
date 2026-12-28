#import "MWVoiceSettings.h"
#import "MWLinkedChats.h"
#import <Security/Security.h>

NSNotificationName const MWVoiceSettingsChanged = @"MWVoiceSettingsChanged";

static NSString *Preference(NSString *uid) { return [uid stringByAppendingString:@".VoiceTranscription"]; }

// Keep only preferences and an opaque identity in defaults. The API key is a
// local login Keychain password. This also works with a locally signed build
// that has no Apple Team ID or data protection keychain entitlement.
typedef NS_ENUM(NSUInteger, MWVoiceOperation) { ReadKey, WriteKey, DeleteKey };
#if MW_VOICE_SETTINGS_TEST
static OSStatus Credential(MWVoiceOperation op, NSString *uid, NSString *owner, NSString **key, BOOL interactive);
#else
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
static OSStatus Credential(MWVoiceOperation op, NSString *uid, NSString *owner, NSString **key, BOOL interactive) {
    SecKeychainRef login=NULL;
    if (SecKeychainCopyDomainDefault(kSecPreferencesDomainUser,&login)!=errSecSuccess || !login)
        return errSecNotAvailable;
    id local=CFBridgingRelease(login);
    NSMutableDictionary *query=[@{
        (__bridge id)kSecClass:(__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService:[@"org.macWhatsApp.native.transcription." stringByAppendingString:uid],
        (__bridge id)kSecAttrSynchronizable:@NO,
        (__bridge id)kSecMatchSearchList:@[local]
    } mutableCopy];
    // Account removal must also clear keys for previous links in this slot.
    if (op!=DeleteKey) query[(__bridge id)kSecAttrAccount]=owner;
    @synchronized (MWVoiceSettingsChanged) {
        if (op==DeleteKey) return SecItemDelete((__bridge CFDictionaryRef)query);
        if (op==WriteKey) {
            NSDictionary *change=@{(__bridge id)kSecValueData:[*key dataUsingEncoding:NSUTF8StringEncoding]};
            OSStatus status=SecItemUpdate((__bridge CFDictionaryRef)query,(__bridge CFDictionaryRef)change);
            if (status!=errSecItemNotFound) return status;
            [query removeObjectForKey:(__bridge id)kSecMatchSearchList];
            query[(__bridge id)kSecUseKeychain]=local;
            [query addEntriesFromDictionary:change];
            return SecItemAdd((__bridge CFDictionaryRef)query,NULL);
        }
        // Data-protection authentication flags don't silence file-based
        // Keychain prompts. Suppress interaction only for the background read.
        query[(__bridge id)kSecReturnData]=@YES;
        Boolean allowed=false;
        if (!interactive && (SecKeychainGetUserInteractionAllowed(&allowed)!=errSecSuccess ||
            (allowed && SecKeychainSetUserInteractionAllowed(false)!=errSecSuccess)))
            return errSecInteractionNotAllowed;
        CFTypeRef value=NULL;
        OSStatus status=SecItemCopyMatching((__bridge CFDictionaryRef)query,&value);
        if (allowed) SecKeychainSetUserInteractionAllowed(true);
        NSData *data=CFBridgingRelease(value);
        if (status==errSecSuccess && data.length) *key=[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        return status;
    }
}
#pragma clang diagnostic pop
#endif

static NSDictionary *Settings(NSString *uid, NSString *linkedID) {
    if (!uid.length || !linkedID.length) return nil;
    NSDictionary *state=[Prefs dictionaryForKey:Preference(uid)];
    return [state[@"owner"] isEqual:MWLinkID(linkedID,uid)] ? state : nil;
}

static BOOL SupportsApple(void) {
    if (@available(macOS 26.0, *)) return YES;
    return NO;
}

static MWVoiceMode Mode(NSDictionary *state) {
    // Earlier versions saved a preference only when a key was provided.
    // Existing cloud consent permits a local fallback, never a new upload.
    if (!state[@"mode"]) return SupportsApple() ? MWVoiceOpenAIThenApple : MWVoiceOpenAIOnly;
    return [state[@"mode"] unsignedIntegerValue];
}

static BOOL CloudEnabled(NSDictionary *state) {
    return [state[@"enabled"] boolValue] && MWVoiceModeUsesCloud(Mode(state));
}

BOOL MWVoiceEnabled(NSString *uid, NSString *linkedID) {
    NSDictionary *state=Settings(uid,linkedID);
    // Keep local-only consent local even if settings move to an older Mac.
    MWVoiceMode mode=Mode(state);
    return [state[@"enabled"] boolValue] && (MWVoiceModeUsesCloud(mode) || mode==MWVoiceWhisperOnly ||
        (mode==MWVoiceAppleOnly && SupportsApple()));
}

BOOL MWVoiceHasSavedKey(NSString *uid, NSString *linkedID) {
    NSDictionary *state=Settings(uid,linkedID);
    return state && (!state[@"mode"] || [state[@"hasKey"] boolValue]);
}

MWVoiceMode MWVoiceModeForAccount(NSString *uid, NSString *linkedID) {
    MWVoiceMode mode=Mode(Settings(uid,linkedID));
    if (mode==MWVoiceWhisperOnly) return mode;
    return SupportsApple() && mode<=MWVoiceOpenAIOnly ? mode : MWVoiceOpenAIOnly;
}

NSString *MWVoiceLocale(NSString *uid, NSString *linkedID) {
    NSString *locale=Settings(uid,linkedID)[@"locale"];
    return locale.length ? locale : (NSLocale.preferredLanguages.firstObject ?: @"en-US");
}

NSString *MWVoiceWhisperModel(NSString *uid, NSString *linkedID) {
    NSString *path=Settings(uid,linkedID)[@"whisperModel"];
    return path.length ? path : nil;
}

BOOL MWVoiceAllowsModelDownload(NSString *uid, NSString *linkedID) {
    NSDictionary *state=Settings(uid,linkedID);
    return SupportsApple() && MWVoiceModeUsesApple(Mode(state)) && [state[@"download"] boolValue];
}

NSString *MWVoiceAPIKey(NSString *uid, NSString *linkedID) {
    NSDictionary *state=Settings(uid,linkedID);
    if (!CloudEnabled(state)) return nil;
    NSString *key=nil;
    if (Credential(ReadKey,uid,state[@"owner"],&key,NO)!=errSecSuccess || !CloudEnabled(Settings(uid,linkedID))) return nil;
    return key;
}

static void Publish(NSString *uid, NSDictionary *state, BOOL localPreferencesOnly) {
    if (state) [Prefs setObject:state forKey:Preference(uid)];
    else [Prefs removeObjectForKey:Preference(uid)];
    [NSNotificationCenter.defaultCenter postNotificationName:MWVoiceSettingsChanged object:uid
        userInfo:localPreferencesOnly ? @{@"localPreferencesOnly":@YES} : nil];
}

void MWDisableVoice(NSString *uid) {
    if (!uid.length) return;
    NSMutableDictionary *state=[[Prefs dictionaryForKey:Preference(uid)] mutableCopy];
    if (![state[@"enabled"] boolValue] || ![state[@"owner"] length]) return;
    state[@"enabled"]=@NO;
    Publish(uid,state.copy,NO);
}

BOOL MWForgetVoiceKey(NSString *uid) {
    if (!uid.length || ![Prefs dictionaryForKey:Preference(uid)]) return YES;
    MWDisableVoice(uid);
    OSStatus status=Credential(DeleteKey,uid,nil,NULL,YES);
    if (status!=errSecSuccess && status!=errSecItemNotFound) return NO;
    Publish(uid,nil,NO);
    return YES;
}

BOOL MWSaveVoiceSettings(NSString *uid, NSString *linkedID, BOOL enabled, MWVoiceMode mode,
                         NSString *locale, BOOL allowDownload, NSString *replacement, NSString *modelPath) {
    if (!uid.length || !linkedID.length || mode>MWVoiceWhisperOnly ||
        (MWVoiceModeUsesApple(mode) && !SupportsApple())) return NO;
    if (modelPath.length && (!modelPath.isAbsolutePath || ![modelPath.pathExtension.lowercaseString isEqual:@"bin"])) return NO;
    NSString *owner=MWLinkID(linkedID,uid);
    BOOL saved=MWVoiceHasSavedKey(uid,linkedID);
    NSString *key=MWVoiceModeUsesCloud(mode) ?
        [replacement stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : nil;
    if (!enabled && key.length) MWDisableVoice(uid);
    NSDictionary *old=Settings(uid,linkedID);
    NSString *language=[locale stringByReplacingOccurrencesOfString:@"_" withString:@"-"] ?: @"";
    BOOL download=allowDownload && MWVoiceModeUsesApple(mode);
    NSDictionary *state=@{@"owner":owner, @"enabled":@(enabled), @"mode":@(mode),
        @"hasKey":@(saved || key.length), @"locale":language, @"download":@(download),
        @"whisperModel":modelPath ?: @""};
    BOOL localPreferencesOnly=old && [old[@"enabled"] boolValue]==enabled && Mode(old)==mode && !key.length;
    if (key.length) {
        NSCharacterSet *invalid=[NSCharacterSet characterSetWithRange:NSMakeRange(33,94)].invertedSet;
        if ([key rangeOfCharacterFromSet:invalid].location!=NSNotFound ||
            Credential(WriteKey,uid,owner,&key,YES)!=errSecSuccess) return NO;
    } else {
        // A no-op Save must not drop transcripts or cause another billed
        // request, including when the dialog was opened with legacy settings.
        if (localPreferencesOnly && [old[@"download"] boolValue]==download &&
            [(old[@"whisperModel"] ?: @"") isEqual:state[@"whisperModel"]] &&
            ([(old[@"locale"] ?: @"") isEqual:language] ||
             (![old[@"locale"] length] && [language isEqual:MWVoiceLocale(uid,linkedID)]))) return YES;
        if (CloudEnabled(state) && !CloudEnabled(old) &&
            (!saved || Credential(ReadKey,uid,owner,&key,YES)!=errSecSuccess || !key.length)) return NO;
    }
    Publish(uid,state,localPreferencesOnly);
    return YES;
}
