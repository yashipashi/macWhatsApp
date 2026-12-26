#import "MWApp.h"
#import "MWLocalization.h"
#import "MWPhoneBackup.h"
#import "MWPhoneImport.h"
#import "MWPhoneUSB.h"

static NSString *Bytes(unsigned long long n) {
    return [NSByteCountFormatter stringFromByteCount:(long long)n countStyle:NSByteCountFormatterCountStyleFile];
}
static NSString *Count(NSUInteger n) {
    return [NSNumberFormatter localizedStringFromNumber:@(n) numberStyle:NSNumberFormatterDecimalStyle];
}

// A sheet belongs to the exact linked account and engine that opened it.
// Only UI work occurs on the main queue. The serial queue owns the snapshot,
// its decryption keys, the background reader and cleanup, in that order.
@interface MWPhoneSheet : NSObject
@property (nonatomic,copy) void (^finished)(BOOL changed);
@property (atomic) BOOL cancelled;
- (instancetype)initWithAccount:(MWAccount *)account window:(NSWindow *)window;
- (void)start;
- (void)cancel:(id)sender;
@end

@implementation MWPhoneSheet {
    NSWindow *_parent;
    NSPanel *_panel;
    NSOpenPanel *_picker;
    NSTextField *_headline,*_detail,*_status;
    NSProgressIndicator *_progress;
    NSButton *_primary,*_alternative,*_cancel,*_verify;
    NSSecureTextField *_password;
    NSString *_phone;
    MWPhoneUSB *_usb;
    MWPhoneBackup *_backup;
    MWPhoneImport *_import;
    NSURL *_source;
    dispatch_queue_t _work;
    BOOL _committing,_closed,_secondPass;
    uint64_t _transferLimit;
}

- (instancetype)initWithAccount:(MWAccount *)account window:(NSWindow *)window {
    if ((self=[super init])) {
        _parent=window;
        _phone=MWShortID(account.store.me[@"id"]);
        MWEngine *engine=account.engine;
        _import=[[MWPhoneImport alloc] initWithAccount:account.store.me[@"id"] archive:^NSDictionary *(NSDictionary *request){
            return [engine phoneArchive:request];
        }];
        _usb=[MWPhoneUSB new];
        _work=dispatch_queue_create("org.macWhatsApp.iphone",DISPATCH_QUEUE_SERIAL);
        __weak MWPhoneSheet *weak=self;
        _import.progress=^(NSUInteger current,NSUInteger total){
            dispatch_async(dispatch_get_main_queue(),^{
                MWPhoneSheet *s=weak;
                if (!s || s.cancelled) return;
                s->_status.stringValue=[NSString stringWithFormat:@"%@ messages checked",Count(current)];
            });
        };
    }
    return self;
}
- (void)start {
    _panel=[[NSPanel alloc] initWithContentRect:NSMakeRect(0,0,518,326)
        styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    _panel.releasedWhenClosed=NO;
    _panel.restorable=NO;
    _panel.title=MWL(@"Import History from iPhone");
    NSView *v=_panel.contentView;
    NSImageView *icon=[NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"iphone.and.arrow.forward" accessibilityDescription:nil] ?: [NSImage imageWithSystemSymbolName:@"iphone" accessibilityDescription:nil]];
    icon.symbolConfiguration=[NSImageSymbolConfiguration configurationWithPointSize:31 weight:NSFontWeightMedium];
    icon.contentTintColor=NSColor.controlAccentColor;
    icon.frame=NSMakeRect(23,251,42,50);
    [v addSubview:icon];
    _headline=MWLabel(@"",19,NSFontWeightSemibold);
    _headline.frame=NSMakeRect(76,273,420,26);
    [v addSubview:_headline];
    NSTextField *account=MWLabel([NSString stringWithFormat:@"WhatsApp  ·  +%@",_phone],13,NSFontWeightRegular);
    account.frame=NSMakeRect(76,251,412,20); account.textColor=NSColor.secondaryLabelColor;
    [v addSubview:account];
    _detail=[NSTextField wrappingLabelWithString:@""];
    _detail.font=[NSFont systemFontOfSize:13];
    _detail.frame=NSMakeRect(28,111,462,122);
    [v addSubview:_detail];
    _status=MWLabel(@"",12,NSFontWeightRegular);
    _status.textColor=NSColor.secondaryLabelColor;
    _status.frame=NSMakeRect(28,64,462,24);
    _status.lineBreakMode=NSLineBreakByTruncatingTail;
    [v addSubview:_status];
    _password=[[NSSecureTextField alloc] initWithFrame:NSMakeRect(28,92,462,26)];
    _password.placeholderString=MWL(@"Backup password");
    _password.accessibilityLabel=_password.placeholderString;
    [v addSubview:_password];
    _verify=[NSButton checkboxWithTitle:@"I confirm this backup belongs to the WhatsApp number above."
        target:self action:@selector(verified:)];
    _verify.frame=NSMakeRect(28,69,465,32);
    [v addSubview:_verify];
    _progress=[[NSProgressIndicator alloc] initWithFrame:NSMakeRect(28,91,462,14)];
    _progress.indeterminate=YES;
    [v addSubview:_progress];
    _primary=[NSButton buttonWithTitle:@"" target:self action:NULL];
    _alternative=[NSButton buttonWithTitle:MWL(@"Choose Finder Backup…") target:self action:@selector(choose:)];
    _cancel=[NSButton buttonWithTitle:MWL(@"Cancel") target:self action:@selector(cancel:)];
    _primary.keyEquivalent=@"\r";
    _cancel.keyEquivalent=@"\033";
    _alternative.frame=NSMakeRect(20,17,192,34);
    _cancel.frame=NSMakeRect(238,17,105,34);
    _primary.frame=NSMakeRect(342,17,155,34);
    for (NSButton *b in @[_primary,_cancel,_alternative]) [v addSubview:b];
    [self introduction];
    [_parent beginSheet:_panel completionHandler:^(NSModalResponse result){
        if (!self->_closed) [self cancel:nil];
    }];
}
- (void)page:(NSString *)title text:(NSString *)text button:(NSString *)button action:(SEL)action {
    _headline.stringValue=MWL(title);
    _detail.stringValue=text;
    _status.stringValue=@"";
    _primary.hidden=!button; _primary.enabled=YES;
    _primary.title=button ? MWL(button) : @""; _primary.action=action;
    _primary.keyEquivalent=@"\r";
    _cancel.title=MWL(@"Cancel"); _cancel.hidden=NO;
    _alternative.hidden=YES;
    _alternative.title=MWL(@"Choose Finder Backup…");
    _alternative.action=@selector(choose:);
    _password.hidden=YES; _password.stringValue=@"";
    _verify.hidden=YES;
    _progress.hidden=button!=nil;
    if (_progress.hidden) [_progress stopAnimation:nil];
    else [_progress startAnimation:nil];
}
- (void)introduction {
    BOOL usb=MWPhoneUSB.available;
    [self page:@"Import WhatsApp history" text:usb ?
        @"Connect one iPhone by USB, unlock it and tap Trust if asked. Check iPhone reads the device name and checks free space on this Mac. You’ll confirm before the USB scan starts.\n\nYou can also select a completed local Finder backup. New messages sync wirelessly either way." :
        @"Connect your iPhone, unlock it and tap Trust. In Finder, select the phone and click Back Up Now. Choose the completed backup folder here.\n\nDirect USB backup requires libimobiledevice. New messages sync wirelessly either way."
        button:usb ? @"Check iPhone" : @"Choose Backup…" action:usb ? @selector(check:) : @selector(choose:)];
    _alternative.hidden=!usb;
    _cancel.title=MWL(@"Not Now");
    if ([Prefs stringForKey:@"LockVerifier"].length)
        _status.stringValue=@"Locking macWhatsApp stops the import. Use Finder for long backups.";
}
- (void)showError:(NSError *)error {
    NSString *reason=error.localizedDescription ?: @"Check the backup and try again.";
    [self page:@"Couldn’t import history" text:reason button:@"Done" action:@selector(cancel:)];
    _cancel.hidden=YES;
    if (!_committing) _alternative.hidden=NO;
    if (_committing) _status.stringValue=[NSString stringWithFormat:@"%@ messages saved. You can safely retry.",Count(_import.imported)];
}
- (void)check:(id)sender {
    [self page:@"Checking iPhone…" text:@"Keep the iPhone unlocked and connected. Accept the Trust prompt on the phone if it appears." button:nil action:NULL];
    dispatch_async(_work,^{ @autoreleasepool {
        NSError *error=nil;
        NSDictionary *device=[self->_usb inspectPhone:&error];
        dispatch_async(dispatch_get_main_queue(),^{
            if (self.cancelled) return;
            if (!device) {
                [self page:@"Check your connection" text:error.localizedDescription ?: @"Connect one unlocked iPhone and try again."
                    button:@"Try Again" action:@selector(check:)];
                self->_alternative.hidden=NO;
                return;
            }
            [self confirmBackup:device];
        });
    }});
}
- (void)confirmBackup:(NSDictionary *)device {
    _transferLimit=[device[@"limit"] unsignedLongLongValue];
    NSString *free=Bytes([device[@"free"] unsignedLongLongValue]);
    BOOL room=_transferLimit>0;
    NSString *body=room ? [NSString stringWithFormat:
        @"%@  ·  %@ available on this Mac\n\nThe full backup passes over USB. We keep only WhatsApp chats, account settings and backup metadata temporarily, up to %@. Metadata may include other apps’ file names. Local backups may be unencrypted. You’ll review media separately.",
        device[@"name"],free,Bytes(_transferLimit)] :
        [NSString stringWithFormat:@"This Mac has %@ available. Free up space for the scan and at least 1 GB of working room, or use an existing Finder backup.",free];
    [self page:room ? @"Scan for WhatsApp history?" : @"More space needed" text:body
        button:room ? @"Scan iPhone" : @"Done" action:room ? @selector(create:) : @selector(cancel:)];
    if (room) {
        _status.stringValue=@"Test USB reads a short sample, then deletes it without importing.";
        _alternative.title=@"Test USB";
        _alternative.action=@selector(testUSB:);
    }
    _primary.keyEquivalent=@"";
    _alternative.hidden=NO; _cancel.hidden=!room;
}
- (void)usbResult:(NSError *)error {
    [self page:error ? @"USB transfer stopped" : @"USB test passed"
        text:error ? error.localizedDescription :
            @"The iPhone started sending backup files. The test ended after a short sample and removed its temporary files. No history was imported. A complete scan is still needed to check the WhatsApp database."
        button:@"Check iPhone" action:@selector(check:)];
    _primary.keyEquivalent=@"";
    _alternative.hidden=NO;
    _cancel.title=MWL(@"Done");
    _import=[_import freshPlan];
    _import.selectiveUSB=NO;
    _secondPass=NO;
    _source=nil;
}
- (void)testUSB:(id)sender {
    [self page:@"Testing the USB transfer…" text:@"Keep your iPhone connected and approve the backup on the phone if asked. This test reads a small sample of the backup stream. It removes its temporary files and never imports messages." button:nil action:NULL];
    dispatch_async(_work,^{ @autoreleasepool {
        NSError *error=nil;
        BOOL success=[self->_usb testUSBWithProgress:^(NSString *status){
            dispatch_async(dispatch_get_main_queue(),^{ if (!self.cancelled) self->_status.stringValue=status; });
        } error:&error];
        dispatch_async(dispatch_get_main_queue(),^{
            if (!self.cancelled) [self usbResult:success ? nil : (error ?: [NSError errorWithDomain:MWPhoneImportDomain code:1 userInfo:@{NSLocalizedDescriptionKey:@"The USB test stopped."}])];
        });
    }});
}
- (void)create:(id)sender {
    _import.selectiveUSB=YES;
    [self transfer:@[]];
}
- (void)transfer:(NSArray<NSString *> *)ids {
    [self page:ids.count ? @"Getting WhatsApp attachments…" : @"Scanning for WhatsApp history…"
        text:@"Keep the cable connected and enter the passcode on your iPhone if asked. Reading a full backup stream may take a while. Files from other apps are discarded as they arrive. Cancel to remove temporary files."
        button:nil action:NULL];
    dispatch_async(_work,^{ @autoreleasepool {
        NSError *error=nil;
        void (^progress)(NSString *)=^(NSString *status){
            dispatch_async(dispatch_get_main_queue(),^{ if (!self.cancelled) self->_status.stringValue=status; });
        };
        NSURL *url=ids.count ? [self->_usb collectMedia:ids progress:progress error:&error] :
            [self->_usb createBackupWithProgress:progress error:&error];
        dispatch_async(dispatch_get_main_queue(),^{
            if (self.cancelled) return;
            if (!url) { [self usbResult:error ?: [NSError errorWithDomain:MWPhoneImportDomain code:1 userInfo:@{NSLocalizedDescriptionKey:@"The transfer stopped."}]]; return; }
            self->_source=url;
            [self inspect:nil];
        });
    }});
}
- (void)offerMedia {
    unsigned long long bytes=_import.missingBytes;
    unsigned long long available=MWImportFreeBytes();
    BOOL fits=!bytes || (bytes<=_transferLimit && MWImportHasRoom(available,bytes));
    NSString *size=bytes ? [NSString stringWithFormat:@"About %@",Bytes(bytes)] :
        @"File sizes unavailable";
    NSString *body=[NSString stringWithFormat:
        @"%@ missing attachments  ·  %@\n%@ available on this Mac  ·  %@ transfer limit\n\n%@",
        Count(_import.missingFileIDs.count),size,Bytes(available),Bytes(_transferLimit),
        fits ? @"One more full USB scan will keep only the requested WhatsApp media, chat data and backup index. You may need your backup password again. You’ll confirm the final import separately." :
        @"There isn’t enough room for the attachments. You can review the messages alone and get the media later by running the import again."];
    [self page:fits ? @"Include missing attachments?" : @"Not enough room for attachments" text:body
        button:fits ? @"Get Attachments" : @"Review Messages" action:fits ? @selector(getMedia:) : @selector(messagesOnly:)];
    _primary.keyEquivalent=@"";
    if (fits && _import.messages) {
        _alternative.title=@"Review Messages Only";
        _alternative.action=@selector(messagesOnly:);
        _alternative.hidden=NO;
    }
    if (fits && !_import.verified) {
        _verify.hidden=NO; _verify.state=NSControlStateValueOff; _primary.enabled=NO;
    }
    if (!fits && !_import.messages) {
        _primary.title=MWL(@"Done"); _primary.action=@selector(cancel:);
        _cancel.hidden=YES;
    }
}
- (void)messagesOnly:(id)sender { [self review]; }
- (void)getMedia:(id)sender {
    if (!_primary.enabled || _secondPass || self.cancelled || !_import.missingFileIDs.count) return;
    _secondPass=YES;
    MWPhoneImport *first=_import;
    NSArray *ids=first.missingFileIDs;
    _import=[first freshPlan];
    dispatch_async(_work,^{
        [first close];
        [self->_backup close];
        self->_backup=nil;
    });
    [self transfer:ids];
}
- (void)choose:(id)sender {
    if (_picker) return;
    _picker=NSOpenPanel.openPanel;
    _picker.canChooseDirectories=YES; _picker.canChooseFiles=YES; _picker.allowsMultipleSelection=NO;
    _picker.directoryURL=[NSURL fileURLWithPath:[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/MobileSync/Backup"] isDirectory:YES];
    _picker.prompt=MWL(@"Review Backup");
    _picker.message=@"Choose one iPhone backup folder containing Manifest.db, or Manifest.db itself. macWhatsApp will inspect a local working copy before asking to import.";
    [_picker beginSheetModalForWindow:_panel completionHandler:^(NSModalResponse result){
        NSURL *url=self->_picker.URL;
        self->_picker=nil;
        if (self.cancelled || result!=NSModalResponseOK || !url) return;
        self->_import.selectiveUSB=NO;
        dispatch_async(self->_work,^{ [self->_usb close]; });
        self->_source=url;
        [self inspect:nil];
    }];
}
- (void)unlock:(id)sender {
    NSString *password=_password.stringValue.copy;
    _password.stringValue=@"";
    [self inspect:password];
}
- (void)retryPrivacy:(id)sender { [self inspect:nil]; }
- (void)inspect:(NSString *)password {
    [self page:@"Checking WhatsApp history…" text:@"Comparing the backup with messages already on this Mac and estimating the space for missing attachments. No messages will be imported until you confirm." button:nil action:NULL];
    NSURL *source=_source;
    dispatch_async(_work,^{ @autoreleasepool {
        NSError *error=nil;
        if (!self->_backup) self->_backup=[MWPhoneBackup openURL:source password:password error:&error];
        BOOL ok=self->_backup && [self->_import inspect:self->_backup error:&error];
        if (self.cancelled) return;
        dispatch_async(dispatch_get_main_queue(),^{
            if (self.cancelled) return;
            if (ok) {
                if (self->_import.selectiveUSB && !self->_secondPass && self->_import.missingFileIDs.count)
                    [self offerMedia];
                else [self review];
                return;
            }
            if ([error.domain isEqual:MWPhoneImportDomain] && error.code==MWPhonePrivacyPending) {
                [self page:@"Waiting for chat privacy" text:error.localizedDescription button:@"Try Again" action:@selector(retryPrivacy:)];
                return;
            }
            if ([error.domain isEqual:MWPhoneBackupErrorDomain] && error.code==MWPhonePasswordRequired) {
                [self page:@"Encrypted iPhone backup" text:password ?
                    @"The password didn’t unlock this backup. Enter the password you set for local backups in Finder." :
                    @"Enter your local iPhone backup password. It is used on this Mac to open the backup and isn’t saved."
                    button:@"Unlock Backup" action:@selector(unlock:)];
                self->_password.hidden=NO;
                [self->_panel makeFirstResponder:self->_password];
                return;
            }
            [self showError:error];
            self->_alternative.hidden=YES;
            [self cleanup];
        });
    }});
}
- (void)review {
    unsigned long long needed=_import.estimatedBytes, free=MWImportFreeBytes();
    BOOL room=MWImportHasRoom(free,_import.additionalBytes);
    if (!_import.messages && !_import.attachments) {
        [self page:@"No new history to import" text:_import.unavailable ?
            @"No new messages were found. Some attachments were missing from this snapshot. You can retry later or use a completed Finder backup." :
            @"No supported messages or attachments are missing from this account. Some message types and records without WhatsApp IDs are skipped." button:@"Done" action:@selector(cancel:)];
        _cancel.hidden=YES;
        [self cleanup];
        return;
    }
    NSString *text=[NSString stringWithFormat:
        @"%@ new messages and %@ attachments (%@).\nEstimated final storage: %@. Free now: %@.\n%@\n%@",
        Count(_import.messages),Count(_import.attachments),Bytes(_import.mediaBytes),Bytes(needed),Bytes(free),
        _import.selectiveUSB ? [NSString stringWithFormat:@"Extra space needed during import: %@.",Bytes(_import.additionalBytes)] : @"",
        !room ? @"Free up space to keep at least 1 GB available and start again." :
        _import.verified ? @"Import into the linked account above? Existing messages are preserved. New messages keep syncing wirelessly." :
        @"The backup doesn’t identify its WhatsApp account. Only continue if you’re sure it belongs to the number above."];
    [self page:room ? @"Import this history?" : @"More space needed" text:text button:room ? @"Import History" : @"Done" action:room ? @selector(commit:) : @selector(cancel:)];
    _primary.keyEquivalent=@"";
    if (room && !_import.verified) {
        _verify.hidden=NO; _verify.state=NSControlStateValueOff; _primary.enabled=NO;
    } else if (_import.unavailable) {
        _status.stringValue=[NSString stringWithFormat:@"%@ attachments won’t be imported.", Count(_import.unavailable)];
    }
    if (!room) { _cancel.hidden=YES; [self cleanup]; }
}
- (void)verified:(id)sender { _primary.enabled=_verify.state==NSControlStateValueOn; }
- (void)commit:(id)sender {
    if (!_primary.enabled || _committing || self.cancelled) return;
    _committing=YES;
    [self page:@"Importing history…" text:@"You can keep the iPhone disconnected. Stopping keeps the batches already saved on this Mac. You can run the import again without duplicating messages." button:nil action:NULL];
    _cancel.title=MWL(@"Stop");
    dispatch_async(_work,^{ @autoreleasepool {
        NSError *error=nil;
        BOOL ok=[self->_import commit:&error];
        [self dispose];
        dispatch_async(dispatch_get_main_queue(),^{
            if (self.cancelled) return;
            if (!ok) { [self showError:error]; return; }
            NSString *text=[NSString stringWithFormat:
                @"Added %@ messages and %@ attachments to this Mac. %@ attachments were unavailable. Existing, deleted and unsupported records were skipped.\n\nNew messages continue syncing over WhatsApp. You can import another backup in Settings → Data.",
                Count(self->_import.imported),Count(self->_import.copied),Count(self->_import.unavailable)];
            [self page:@"Import complete" text:text button:@"Done" action:@selector(cancel:)];
            self->_cancel.hidden=YES;
        });
    }});
}
- (void)dispose {
    [_import close]; [_backup close]; _backup=nil; [_usb close];
}
- (void)cleanup { dispatch_async(_work,^{ [self dispose]; }); }
- (void)cancel:(id)sender {
    if (self.cancelled) return;
    self.cancelled=YES;
    _closed=YES;
    [_import cancel]; [_usb cancel]; [_picker cancel:nil];
    _password.stringValue=@"";
    [_progress stopAnimation:nil];
    if (_parent.attachedSheet==_panel) [_parent endSheet:_panel returnCode:NSModalResponseCancel];
    dispatch_async(_work,^{
        [self dispose];
        dispatch_async(dispatch_get_main_queue(),^{
            if (self.finished) self.finished(self->_import.imported>0 || self->_import.copied>0);
            self.finished=nil;
        });
    });
}
@end

@implementation MWApp (PhoneImport)
- (void)offerPhoneImport {
    if (_demo || _locked || !_active || _phoneImport || _active.engine.inCall || !_window.keyWindow ||
        _window.attachedSheet || !_cover.hidden || ![_store.link[@"state"] isEqual:@"Connected"] ||
        ![_store.me[@"id"] hasSuffix:@"@s.whatsapp.net"]) return;
    NSString *key=[_active.uid stringByAppendingString:@".PhoneImportOffered"];
    if (![Prefs boolForKey:key]) [self importPhone:nil];
}
- (void)importPhone:(id)sender {
    if (_demo || _locked || _phoneImport || _window.attachedSheet) return;
    if (![_store.me[@"id"] hasSuffix:@"@s.whatsapp.net"]) {
        [self toast:MWL(@"Link your WhatsApp account before importing.")]; return;
    }
    MWAccount *account=_active;
    [_preferences orderOut:nil]; _preferences=nil;
    [Prefs setBool:YES forKey:[account.uid stringByAppendingString:@".PhoneImportOffered"]];
    MWPhoneSheet *sheet=[[MWPhoneSheet alloc] initWithAccount:account window:_window];
    _phoneImport=sheet;
    __weak MWApp *weak=self;
    sheet.finished=^(BOOL changed){
        MWApp *app=weak;
        if (!app) return;
        app->_phoneImport=nil;
        if (changed && app->_active==account && !app->_locked && app->_store.selection)
            [app send:@{@"type":@"LoadChat",@"chat":app->_store.selection}];
        if (app->_quitAfterPhoneImport) [NSApp replyToApplicationShouldTerminate:YES];
        else if (app->_active!=account) [app offerPhoneImport];
    };
    [sheet start];
}
- (void)cancelPhoneImport { [_phoneImport cancel:nil]; }
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    if (!_phoneImport) return NSTerminateNow;
    _quitAfterPhoneImport=YES;
    [self cancelPhoneImport];
    return NSTerminateLater;
}
@end
