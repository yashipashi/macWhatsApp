#import "MWApp.h"
#import "MWVoiceSettings.h"
#import "MWVoiceSession.h"
#import "MWAppleSpeech.h"
#import "MWWhisper.h"
#import "MWLocalization.h"

@implementation MWApp (VoiceTranscription)
- (void)voiceSettingsChanged:(NSNotification *)notification {
    for (MWAccount *account in _accounts) {
        if (![account.uid isEqual:notification.object]) continue;
        if ([notification.userInfo[@"localPreferencesOnly"] boolValue]) {
            [account.voiceSession localPreferencesChanged];
        } else {
            [account.voiceSession cancel];
            account.voiceSession=nil;
        }
        // Logout/account removal can be in the middle of applying an event.
        dispatch_async(dispatch_get_main_queue(),^{
            if (self->_active==account && !self->_locked) [self render];
        });
        break;
    }
}
- (NSArray *)visibleNotes:(MWAccount *)account {
    NSString *chat=_store.selection;
    if (!account || account!=_active || _demo || _locked || !_cover.hidden ||
        !NSApp.active || !_window.keyWindow || !_window.visible || _window.miniaturized ||
        _transcript.hiddenOrHasHiddenAncestor || ![chat isEqual:_shownChat] ||
        ![account.voiceSession.owner isEqual:_store.me[@"id"]] || ![_store visible:chat]) return @[];
    NSMutableArray *notes=[NSMutableArray array];
    for (MWRow *row in _transcript.visibleMessages) {
        if (MWVoiceNoteAllowed(row,_store.chats,account.blocked,chat)) [notes addObject:row];
    }
    return notes;
}
- (void)chooseVoiceLanguage:(MWRow *)message {
    MWAccount *account=_active;
    MWVoiceSession *session=account.voiceSession;
    if (!session || ![message[@"voiceLocal"] boolValue] ||
        ![[self visibleNotes:account] containsObject:message]) return;
    BOOL whisper=[message[@"voiceWhisper"] boolValue];
    void (^showLanguages)(NSArray<NSString *> *)=^(NSArray<NSString *> *languages) {
        if (account.voiceSession!=session || self->_window.attachedSheet ||
            ![[self visibleNotes:account] containsObject:message]) return;
        NSAlert *alert=[NSAlert new];
        if (!languages.count) {
            alert.messageText=MWL(whisper ? @"Whisper is unavailable on this Mac. Try again later." :
                @"Apple Speech is unavailable on this Mac. Try again later.");
            [alert beginSheetModalForWindow:self->_window completionHandler:nil];
            return;
        }
        alert.messageText=MWL(@"Transcribe in Another Language");
        alert.informativeText=MWL(whisper ?
            @"Use Whisper on this Mac for this recording only. Your default language stays the same." :
            @"Use Apple Speech on this Mac for this recording only. Your default language stays the same.");
        NSLocale *display=[NSLocale localeWithLocaleIdentifier:MWLanguage()];
        NSMutableDictionary *names=[NSMutableDictionary dictionary];
        for (NSString *code in languages) names[code]=[display localizedStringForLocaleIdentifier:code] ?: code;
        NSPopUpButton *picker=[[NSPopUpButton alloc] initWithFrame:NSMakeRect(0,0,320,28) pullsDown:NO];
        picker.accessibilityLabel=MWL(whisper ? @"Whisper language" : @"Apple language");
        for (NSString *code in [names keysSortedByValueUsingSelector:@selector(localizedStandardCompare:)])
            [picker.menu addItemWithTitle:names[code] action:NULL keyEquivalent:@""].representedObject=code;
        NSString *current=message[@"voiceLocale"];
        if (whisper && current.length) current=[NSLocale localeWithLocaleIdentifier:current].languageCode;
        NSInteger index=[picker indexOfItemWithRepresentedObject:current];
        [picker selectItemAtIndex:index>=0 ? index : 0];
        alert.accessoryView=picker;
        [alert addButtonWithTitle:MWL(@"Transcribe")];
        [alert addButtonWithTitle:MWL(@"Cancel")];
        alert.window.initialFirstResponder=picker;
        [alert beginSheetModalForWindow:self->_window completionHandler:^(NSModalResponse response) {
            if (response!=NSAlertFirstButtonReturn) return;
            NSString *locale=picker.selectedItem.representedObject;
            // Recheck the original visible note after the sheet releases key focus.
            dispatch_async(dispatch_get_main_queue(),^{
                if (!self->_locked && self->_active==account && account.voiceSession==session)
                    [session retryOnDevice:message locale:locale];
            });
        }];
    };
    if (whisper) showLanguages(MWWhisperLanguages());
    else [MWAppleSpeech locales:showLanguages];
}
- (void)scheduleTranscription {
    MWAccount *account=_active;
    NSString *owner=_store.me[@"id"];
    if (_demo || _locked || !MWVoiceEnabled(account.uid,owner)) return;
    if (![account.voiceSession.owner isEqual:owner]) {
        [account.voiceSession cancel];
        NSURL *support=[NSFileManager.defaultManager URLForDirectory:NSApplicationSupportDirectory
            inDomain:NSUserDomainMask appropriateForURL:nil create:NO error:NULL];
        if (!support || ![[NSUUID alloc] initWithUUIDString:account.uid]) return;
        NSString *directory=[[[support.path stringByAppendingPathComponent:@"org.macWhatsApp.native/Accounts"]
            stringByAppendingPathComponent:account.uid] stringByAppendingPathComponent:@"cache/media"];
        MWVoiceSession *session=[[MWVoiceSession alloc] initWithUID:account.uid owner:owner directory:directory];
        __weak typeof(self) weak=self;
        __weak MWAccount *origin=account;
        session.visible=^NSArray *{ return [weak visibleNotes:origin]; };
        session.languageContext=^NSArray *(NSDictionary *note) {
            MWApp *app=weak;
            MWAccount *source=origin;
            if (!app || !source || app->_active!=source || app->_locked || !app->_cover.hidden) return @[];
            return MWVoiceContextSamples(note,[app->_transcript messagesAround:note radius:12],
                app->_store.chats,source.blocked,app->_store.selection);
        };
        session.changed=^{
            MWApp *app=weak;
            if (app && origin && app->_active==origin && !app->_locked && app->_cover.hidden) [app render];
        };
        account.voiceSession=session;
    }
    [account.voiceSession schedule];
}
@end
