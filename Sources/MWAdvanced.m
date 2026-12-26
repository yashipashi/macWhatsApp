#import "MWApp.h"
#import "MWLocalization.h"
#import "mw.h"
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#define MW_LIVE_DESKTOP (!MW_DEMO && !MW_BRIDGE_TEST)

static void MWNotice(NSString *title,NSString *detail) {
    NSAlert *alert=[NSAlert new]; alert.messageText=MWL(title); alert.informativeText=MWL(detail);
    [alert runModal];
}

static NSURL *MWWallpaperURL(void) {
    NSURL *base=[NSFileManager.defaultManager URLForDirectory:NSApplicationSupportDirectory inDomain:NSUserDomainMask appropriateForURL:nil create:NO error:NULL];
    return [[base URLByAppendingPathComponent:NSBundle.mainBundle.bundleIdentifier ?: @"org.macWhatsApp.offline"] URLByAppendingPathComponent:@"Wallpaper.png"];
}

static NSString *MWManagedSound(id value) {
    if ([value isEqual:@"receive"] || [value isEqual:@"alert"]) return [value stringByAppendingString:@".wav"];
    if (![value isKindOfClass:NSDictionary.class]) return nil;
    NSString *name=value[@"custom"];
    if (![name isKindOfClass:NSString.class] || ![name hasPrefix:@"macWhatsApp-"] ||
        ![name isEqual:name.lastPathComponent] || ![name.pathExtension isEqual:@"caf"]) return nil;
    return name;
}
static NSURL *MWSoundsDirectory(void) {
    return [[NSFileManager.defaultManager URLForDirectory:NSLibraryDirectory inDomain:NSUserDomainMask appropriateForURL:nil create:NO error:NULL] URLByAppendingPathComponent:@"Sounds"];
}

// UNNotificationSound looks in Library/Sounds and the app's resources.
// Decode locally and copy only a bounded, short CAF. Never play a file
// behind Notification Center's back when Focus silences an alert.
static NSString *MWImportSound(NSURL *url,NSURL *folder) {
    NSNumber *size=nil,*regular=nil;
    if (![url getResourceValue:&regular forKey:NSURLIsRegularFileKey error:NULL] || !regular.boolValue ||
        ![url getResourceValue:&size forKey:NSURLFileSizeKey error:NULL] || size.unsignedLongLongValue>10*1024*1024) return nil;
    AVAudioFile *source=[[AVAudioFile alloc] initForReading:url error:NULL];
    AVAudioFormat *fmt=source.processingFormat;
    if (!source || source.length<=0 || fmt.sampleRate<8000 || fmt.sampleRate>96000 ||
        source.length>=30*fmt.sampleRate || fmt.channelCount<1 || fmt.channelCount>2) return nil;
    if (![NSFileManager.defaultManager createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:NULL]) return nil;
    NSString *name=[NSString stringWithFormat:@"macWhatsApp-%@.caf",NSUUID.UUID.UUIDString];
    NSURL *dest=[folder URLByAppendingPathComponent:name];
    NSDictionary *settings=@{AVFormatIDKey:@(kAudioFormatLinearPCM),AVSampleRateKey:@(fmt.sampleRate),
        AVNumberOfChannelsKey:@(fmt.channelCount),AVLinearPCMBitDepthKey:@16,AVLinearPCMIsFloatKey:@NO};
    AVAudioFile *out=[[AVAudioFile alloc] initForWriting:dest settings:settings error:NULL];
    AVAudioPCMBuffer *buffer=[[AVAudioPCMBuffer alloc] initWithPCMFormat:fmt frameCapacity:8192];
    AVAudioFramePosition left=source.length;
    while (out && buffer && left>0) {
        if (![source readIntoBuffer:buffer frameCount:(AVAudioFrameCount)MIN(8192,left) error:NULL] ||
            !buffer.frameLength || ![out writeFromBuffer:buffer error:NULL]) break;
        left-=buffer.frameLength;
    }
    out=nil;
    if (!left) return name;
    [NSFileManager.defaultManager removeItemAtURL:dest error:NULL];
    return nil;
}

#if MW_DEMO
NSString *MWTestImportSound(NSURL *url,NSURL *folder) { return MWImportSound(url,folder); }
NSString *MWTestManagedSound(id value) { return MWManagedSound(value); }
#endif

#if MW_LIVE_DESKTOP
static BOOL MWPasswordFitsCString(NSString *secret) {
    const char *raw=secret.UTF8String;
    return raw && *raw && strlen(raw)==[secret lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
}
#endif

static BOOL MWIsMention(MWRow *message, MWRow *me) {
    BOOL (^own)(NSString *)=^BOOL(NSString *jid){
        return jid.length && ([jid isEqual:me[@"id"]] || [jid isEqual:me[@"lid"]]);
    };
    if (own(message[@"quoted"][@"sender"])) return YES;
    for (MWRow *mention in message[@"mentions"])
        if (own(mention[@"id"]) || [mention[@"id"] isEqual:@"mention-all"]) return YES;
    return NO;
}

static NSImage *MWWallpaperThumbnail(NSURL *url) {
    CGImageSourceRef source=CGImageSourceCreateWithURL((__bridge CFURLRef)url,NULL);
    if (!source) return nil;
    NSDictionary *options=@{(__bridge id)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
        (__bridge id)kCGImageSourceCreateThumbnailWithTransform:@YES,(__bridge id)kCGImageSourceThumbnailMaxPixelSize:@2560};
    CGImageRef image=CGImageSourceCreateThumbnailAtIndex(source,0,(__bridge CFDictionaryRef)options);
    CFRelease(source);
    if (!image) return nil;
    NSImage *result=[[NSImage alloc] initWithCGImage:image size:NSZeroSize];
    CGImageRelease(image);
    return result;
}

static void MWPut(NSView *v, NSView *child, CGFloat x, CGFloat y, CGFloat w, CGFloat h) {
    if (MWRightToLeft()) {
        x=NSWidth(v.bounds)-x-w;
        child.userInterfaceLayoutDirection=NSUserInterfaceLayoutDirectionRightToLeft;
        if ([child isKindOfClass:NSTextField.class]) [(NSTextField *)child setAlignment:NSTextAlignmentRight];
    }
    child.frame=NSMakeRect(x,y,w,h);
    [v addSubview:child];
}
static NSPopUpButton *MWOptions(NSView *v,NSString *title,NSArray *labels,CGFloat y,id target,SEL action) {
    MWPut(v,MWLabel(MWL(title),13,NSFontWeightRegular),24,y+4,210,22);
    NSPopUpButton *p=[[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    for (NSString *label in labels) [p addItemWithTitle:MWL(label)];
    p.accessibilityLabel=MWL(title);
    p.target=target; p.action=action;
    MWPut(v,p,237,y,278,30);
    return p;
}
static NSArray *MWSoundOptions(void) { return @[@"receive",@"alert",@"system",@"none"]; }
static NSString *MWSoundKey(NSInteger tag) { return tag==1?@"MentionSound":@"MessageSound"; }
static id MWSoundDefault(NSInteger tag) { return [Prefs objectForKey:MWSoundKey(tag)] ?: (tag==1?@"alert":@"receive"); }

@implementation MWApp (Advanced)
- (void)refreshWallpaper {
    NSString *mode=[Prefs stringForKey:@"Wallpaper"] ?: @"plain";
    _transcript.tiledWallpaper=[mode isEqual:@"doodle"];
    if ([mode isEqual:@"photo"]) {
        _transcript.wallpaper=[[NSImage alloc] initWithContentsOfURL:MWWallpaperURL()];
    } else if (_transcript.tiledWallpaper) {
        NSURL *asset=[NSBundle.mainBundle URLForResource:@"wallpaper" withExtension:@"svg"];
        // The upstream tile uses currentColor. Pick the ink for each drawing appearance.
        NSString *svg=asset?[NSString stringWithContentsOfURL:asset encoding:NSUTF8StringEncoding error:NULL]:nil;
        if (!svg) { _transcript.wallpaper=nil; return; }
        NSImage *(^ink)(NSString *)=^NSImage *(NSString *color) {
            NSData *data=[[svg stringByReplacingOccurrencesOfString:@"currentColor" withString:color] dataUsingEncoding:NSUTF8StringEncoding];
            return [[NSImage alloc] initWithData:data];
        };
        NSImage *light=ink(@"#1e1e1e"), *dark=ink(@"#ffffff");
        _transcript.wallpaper=[NSImage imageWithSize:NSMakeSize(374,666) flipped:NO drawingHandler:^BOOL(NSRect rect) {
            BOOL night=[[NSAppearance.currentDrawingAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameDarkAqua,NSAppearanceNameAqua]] isEqual:NSAppearanceNameDarkAqua];
            [(night?dark:light) drawInRect:rect]; return YES;
        }];
    } else _transcript.wallpaper=nil;
}
- (void)wallpaperChanged:(NSPopUpButton *)sender {
    if (_locked) return;
    NSArray *modes=@[@"doodle",@"plain",@"photo"];
    NSString *mode=modes[sender.indexOfSelectedItem];
    if ([mode isEqual:@"photo"]) {
        NSOpenPanel *panel=NSOpenPanel.openPanel;
        panel.allowedContentTypes=@[UTTypeJPEG,UTTypePNG,UTTypeGIF,UTTypeWebP,UTTypeHEIC];
        [sender selectItemAtIndex:[modes indexOfObject:[Prefs stringForKey:@"Wallpaper"] ?: @"plain"]];
        if (panel.runModal!=NSModalResponseOK || _locked) return;
        NSURL *source=panel.URL,*dest=MWWallpaperURL();
        sender.enabled=NO;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
            NSImage *image=MWWallpaperThumbnail(source);
            CGImageRef pixels=[image CGImageForProposedRect:NULL context:nil hints:nil];
            NSData *data=pixels ? [[[NSBitmapImageRep alloc] initWithCGImage:pixels] representationUsingType:NSBitmapImageFileTypePNG properties:@{}] : nil;
            BOOL ok=data && [NSFileManager.defaultManager createDirectoryAtURL:dest.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:NULL] && [data writeToURL:dest atomically:YES];
            dispatch_async(dispatch_get_main_queue(),^{
                sender.enabled=YES;
                if (ok) {
                    [Prefs setObject:mode forKey:@"Wallpaper"];
                    [sender selectItemAtIndex:2]; [self refreshWallpaper];
                } else if (!self->_locked) MWNotice(@"Couldn’t read image",@"Choose a different picture.");
            });
        });
        return;
    }
    [Prefs setObject:mode forKey:@"Wallpaper"];
    [self refreshWallpaper];
}
- (UNNotificationSound *)soundForEvent:(MWRow *)event chat:(MWRow *)chat account:(MWAccount *)account {
    BOOL mention=[chat[@"kind"] isEqual:@"group"] && MWIsMention(event[@"message"],account.store.me);
    id selection=_locked ? MWSoundDefault(0) : (chat[@"notification_sound"] ?: MWSoundDefault(mention));
    if ([selection isEqual:@"none"]) return nil;
    NSString *name=MWManagedSound(selection);
    return name ? [UNNotificationSound soundNamed:name] : UNNotificationSound.defaultSound;
}
- (void)pickSound:(void (^)(NSDictionary *))done {
    if (_locked) return;
    NSOpenPanel *panel=NSOpenPanel.openPanel; panel.allowedContentTypes=@[UTTypeAudio];
    panel.message=MWL(@"Choose audio under 30 seconds and up to 10 MiB.");
    if (panel.runModal!=NSModalResponseOK || _locked) return;
    NSURL *url=panel.URL;
    MWAccount *account=_active;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        NSString *name=MWImportSound(url,MWSoundsDirectory());
        dispatch_async(dispatch_get_main_queue(),^{
            if (self->_locked || self->_active!=account) return;
            if (!name) MWNotice(@"Couldn’t import sound",@"Choose audio under 30 seconds and up to 10 MiB.");
            else done(@{@"custom":name});
        });
    });
}
- (void)chooseSoundForChat:(NSString *)chat {
    [self pickSound:^(NSDictionary *value){
        if ([self->_store visible:chat]) [self send:@{@"type":@"SetChatSound",@"chat":chat,@"sound":value}];
    }];
}
- (void)soundChanged:(NSPopUpButton *)sender {
    if (_locked) return;
    NSInteger index=sender.indexOfSelectedItem;
    if (index>=4) {
        [sender selectItemAtIndex:MIN(4UL,[MWSoundOptions() indexOfObject:MWSoundDefault(sender.tag)])];
        [self pickSound:^(NSDictionary *value){
            [Prefs setObject:value forKey:MWSoundKey(sender.tag)];
            [sender selectItemAtIndex:4]; [self playSound:sender];
        }];
    } else {
        [Prefs setObject:MWSoundOptions()[index] forKey:MWSoundKey(sender.tag)];
        [self playSound:sender];
    }
}
- (void)playSound:(NSControl *)sender {
    if (_locked) return;
    [_soundPreview stop];
    id value=MWSoundDefault(sender.tag);
    NSString *name=MWManagedSound(value);
    if (!name) { if ([value isEqual:@"system"]) NSBeep(); return; }
    NSURL *url=[value isKindOfClass:NSDictionary.class]?[MWSoundsDirectory() URLByAppendingPathComponent:name]:
        [NSBundle.mainBundle URLForResource:name withExtension:nil];
    if (url) { _soundPreview=[[NSSound alloc] initWithContentsOfURL:url byReference:YES]; [_soundPreview play]; }
}
- (void)syncPasswordControls {
    BOOL on=[Prefs stringForKey:@"LockVerifier"].length>0;
    _passwordSet.title=on?MWL(@"Change password…"):MWL(@"Set password…");
    _passwordSet.enabled=!_demo;
    _passwordRemove.enabled=on && !_demo;
    _idleChoice.enabled=on && !_demo;
    [(NSButton *)[_advanced.contentView viewWithTag:744] setEnabled:!_demo && [Prefs stringForKey:@"ChatVerifier"].length];
    [self refreshLoginState];
}
- (void)idleChoice:(NSPopUpButton *)sender {
    if (!_locked) [Prefs setInteger:[@[@60,@900,@3600][sender.indexOfSelectedItem] integerValue] forKey:@"LockDelay"];
}
- (void)advancedSettings:(id)sender {
    if (_locked) return;
    if (_advanced.visible) { [_advanced makeKeyAndOrderFront:nil]; return; }
    _advanced=[[NSPanel alloc] initWithContentRect:NSMakeRect(0,0,540,521)
        styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];
    _advanced.title=MWL(@"Advanced"); _advanced.releasedWhenClosed=NO;
    NSView *v=_advanced.contentView;
    MWPut(v,MWLabel(MWL(@"Appearance"),15,NSFontWeightSemibold),24,477,480,22);
    NSPopUpButton *wall=MWOptions(v,@"Chat background",@[@"Doodles",@"Solid color",@"Choose image…"],439,self,@selector(wallpaperChanged:));
    [wall selectItemAtIndex:[@[@"doodle",@"plain",@"photo"] indexOfObject:[Prefs stringForKey:@"Wallpaper"] ?: @"plain"]];
    MWPut(v,MWLabel(MWL(@"Notification sound"),15,NSFontWeightSemibold),24,396,480,22);
    for (NSInteger i=0;i<2;i++) {
        CGFloat y=357-35*i;
        NSPopUpButton *p=MWOptions(v,i?@"Mentions and replies":@"Messages",@[@"Message sound",@"Alert",@"System sound",@"Silent",@"Choose sound…"],y,self,@selector(soundChanged:));
        p.tag=i; [p selectItemAtIndex:MIN(4UL,[MWSoundOptions() indexOfObject:MWSoundDefault(i)])];
        [p setFrameSize:NSMakeSize(236,30)];
        if (MWRightToLeft()) [p setFrameOrigin:NSMakePoint(67,y)];
        NSButton *play=MWButton(@"play.circle",MWL(@"Play"),self,@selector(playSound:));
        play.tag=i; MWPut(v,play,477,y,36,30);
    }
    MWPut(v,MWLabel(MWL(@"App lock"),15,NSFontWeightSemibold),24,279,480,22);
    _passwordSet=[NSButton buttonWithTitle:@"" target:self action:@selector(editPassword:)];
    _passwordRemove=[NSButton buttonWithTitle:MWL(@"Remove password…") target:self action:@selector(removePassword:)];
    MWPut(v,_passwordSet,20,242,228,32); MWPut(v,_passwordRemove,261,242,254,32);
    _idleChoice=MWOptions(v,@"Lock when inactive",@[@"After 1 minute",@"After 15 minutes",@"After 1 hour"],206,self,@selector(idleChoice:));
    NSInteger delay=[Prefs integerForKey:@"LockDelay"];
    [_idleChoice selectItemAtIndex:delay==60?0:delay==3600?2:1];
    NSButton *code=[NSButton buttonWithTitle:MWL(@"Locked chats code…") target:self action:@selector(changeChatCode:)];
    NSButton *clearCode=[NSButton buttonWithTitle:MWL(@"Remove chat code…") target:self action:@selector(clearChatCode:)];
    code.enabled=!_demo;
    clearCode.tag=744;
    MWPut(v,code,20,166,228,32); MWPut(v,clearCode,261,166,254,32);
    [self syncPasswordControls];
    MWPut(v,MWLabel(MWL(@"Updates"),15,NSFontWeightSemibold),24,121,480,22);
    NSButton *autoCheck=[NSButton checkboxWithTitle:MWL(@"Check for updates automatically") target:self action:@selector(updatePreference:)];
    autoCheck.enabled=NO;
#if MW_LIVE_DESKTOP
    autoCheck.enabled=!_demo && mw_update_enabled();
#endif
    autoCheck.state=autoCheck.enabled && ![Prefs boolForKey:@"NoAutomaticUpdates"] ? NSControlStateValueOn : NSControlStateValueOff;
    MWPut(v,autoCheck,24,84,484,26);
    NSTextField *hint=[NSTextField wrappingLabelWithString:autoCheck.enabled?MWL(@"Verified releases are checked daily. You choose when to restart."):MWL(@"This development build has no signed macWhatsApp release channel. Install new builds manually.")];
    hint.textColor=NSColor.secondaryLabelColor; hint.font=[NSFont systemFontOfSize:12];
    MWPut(v,hint,24,16,492,58);
    [_advanced center]; [_advanced makeKeyAndOrderFront:nil];
}

#pragma mark - App lock
// Keep the password off the JSON command channel and out of defaults. Only
// the verifier returned by ZapFast's password implementation is persisted.
- (void)authenticatePassword:(NSString *)reason completion:(void (^)(void))block {
    [self verifyKey:@"LockVerifier" reason:reason completion:block];
}
- (void)authenticateChats:(NSString *)reason completion:(void (^)(void))block {
    if (_locked || _authenticating) return;
    if (!_demo && [Prefs stringForKey:@"ChatVerifier"].length)
        [self verifyKey:@"ChatVerifier" reason:reason completion:block];
    else [self authenticate:reason completion:block];
}
- (void)verifyKey:(NSString *)key reason:(NSString *)reason completion:(void (^)(void))block {
#if MW_LIVE_DESKTOP
    if (_authenticating) return;
    NSString *verifier=[Prefs stringForKey:key];
    if (!verifier.length) return;
    if (_retryAfter>NSProcessInfo.processInfo.systemUptime) {
        MWNotice(@"Try again later",@"Too many incorrect attempts. Wait a moment and try again."); return;
    }
    NSUInteger generation=_lockGeneration;
    _authenticating=YES;
    NSAlert *prompt=[NSAlert new]; prompt.messageText=reason;
    NSSecureTextField *field=[[NSSecureTextField alloc] initWithFrame:NSMakeRect(0,0,306,26)];
    field.placeholderString=field.accessibilityLabel=MWL(@"Password");
    prompt.accessoryView=field;
    [prompt addButtonWithTitle:MWL(@"Continue")]; [prompt addButtonWithTitle:MWL(@"Cancel")];
    prompt.window.initialFirstResponder=field;
    NSModalResponse result=prompt.runModal;
    NSString *secret=field.stringValue.copy; field.stringValue=@"";
    if (result!=NSAlertFirstButtonReturn || generation!=_lockGeneration) { _authenticating=NO; return; }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        BOOL ok=MWPasswordFitsCString(secret) &&
                mw_lock_verify(verifier.UTF8String, secret.UTF8String);
        dispatch_async(dispatch_get_main_queue(),^{
            self->_authenticating=NO;
            if (generation!=self->_lockGeneration || ![verifier isEqual:[Prefs stringForKey:key]]) return;
            if (ok) {
                self->_unlockFailures=0; self->_retryAfter=0;
                block();
            } else {
                self->_retryAfter=NSProcessInfo.processInfo.systemUptime+mw_lock_wait(++self->_unlockFailures);
                MWNotice(@"Incorrect password",@"Try again.");
            }
        });
    });
#endif
}
- (void)openLockedFolder {
    MWAccount *account=_active;
    [self authenticateChats:MWL(@"View locked chats") completion:^{
        if (self->_active!=account || self->_locked || !self->_window.visible) return;
        void (^openFolder)(void)=^{
            if (self->_active!=account || self->_locked || !self->_window.visible) return;
            account.store.unlocked=YES;
            [self filter:@"Locked"];
        };
        if (!self->_demo && ![Prefs stringForKey:@"ChatVerifier"].length && ![Prefs boolForKey:@"ChatCodeOffered"]) {
            NSAlert *alert=[NSAlert new];
            alert.messageText=MWL(@"Set a code for locked chats");
            alert.informativeText=MWL(@"You can protect locked chats with their own code on this Mac.");
            [alert addButtonWithTitle:MWL(@"Set a separate code")];
            [alert addButtonWithTitle:MWL(@"Use current authentication")];
            [alert addButtonWithTitle:MWL(@"Cancel")];
            NSModalResponse result=alert.runModal;
            if (self->_locked || self->_active!=account) return;
            if (result==NSAlertFirstButtonReturn) {
                [self setNewPasswordForChats:YES completion:openFolder];
                return;
            }
            if (result!=NSAlertSecondButtonReturn) return;
            [Prefs setBool:YES forKey:@"ChatCodeOffered"];
        }
        openFolder();
    }];
}
- (void)changeChatCode:(id)sender {
    if (_demo) return;
    [self authenticateChats:MWL(@"Set a code for locked chats") completion:^{
        if (!self->_locked && self->_advanced.visible) [self setNewPasswordForChats:YES completion:nil];
    }];
}
- (void)clearChatCode:(id)sender {
    if (_locked || _demo) return;
    [self verifyKey:@"ChatVerifier" reason:MWL(@"Remove chat code") completion:^{
        if (self->_locked || !self->_advanced.visible) return;
        [Prefs removeObjectForKey:@"ChatVerifier"];
        [Prefs setBool:YES forKey:@"ChatCodeOffered"];
        [self concealLockedChats];
        [self syncPasswordControls];
    }];
}
- (void)editPassword:(id)sender {
    if (_locked || _demo || _authenticating) return;
    [self authenticate:MWL(@"Set app password") completion:^{
        if (!self->_locked && self->_advanced.visible) [self setNewPasswordForChats:NO completion:nil];
    }];
}
- (void)setNewPasswordForChats:(BOOL)chats completion:(void (^)(void))completion {
#if MW_LIVE_DESKTOP
    NSUInteger generation=_lockGeneration;
    MWAccount *owner=_active;
    NSAlert *a=[NSAlert new]; a.messageText=chats?MWL(@"Set a code for locked chats"):MWL(@"Set app password");
    a.informativeText=chats ? MWL(@"Use at least six characters. This code only opens the locked folder on this Mac. Keep it safe. There is no code recovery.") : MWL(@"Use at least six characters. Keep your app password safe. There is no password recovery.");
    NSSecureTextField *first=[[NSSecureTextField alloc] initWithFrame:NSMakeRect(0,38,330,26)];
    NSSecureTextField *second=[[NSSecureTextField alloc] initWithFrame:NSMakeRect(0,0,330,26)];
    first.placeholderString=first.accessibilityLabel=MWL(@"New password");
    second.placeholderString=second.accessibilityLabel=MWL(@"Confirm password");
    NSView *box=[[NSView alloc] initWithFrame:NSMakeRect(0,0,330,68)];
    [box addSubview:first]; [box addSubview:second]; a.accessoryView=box;
    [a addButtonWithTitle:MWL(@"Save")]; [a addButtonWithTitle:MWL(@"Cancel")];
    a.window.initialFirstResponder=first; first.nextKeyView=second;
    if (a.runModal!=NSAlertFirstButtonReturn || _locked || generation!=_lockGeneration) return;
    NSString *secret=first.stringValue.copy;
    BOOL match=[secret isEqual:second.stringValue];
    first.stringValue=second.stringValue=@"";
    if (!match || !MWPasswordFitsCString(secret)) {
        MWNotice(@"Check your password",@"Enter the same password twice."); return;
    }
    _authenticating=YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        char *raw=mw_lock_create(secret.UTF8String);
        NSString *verifier=raw ? [NSString stringWithUTF8String:raw] : nil;
        mw_free(raw);
        dispatch_async(dispatch_get_main_queue(),^{
            self->_authenticating=NO;
            if (self->_locked || owner!=self->_active || generation!=self->_lockGeneration ||
                !(completion ? self->_window.visible : self->_advanced.visible)) return;
            if (!verifier) { MWNotice(@"Check your password",@"Use at least six characters."); return; }
            if (chats) {
                [Prefs setObject:verifier forKey:@"ChatVerifier"];
                [self concealLockedChats];
                [self syncPasswordControls];
                if (completion) completion();
                return;
            }
            if (![Prefs stringForKey:@"LockVerifier"])
                [Prefs setBool:[Prefs boolForKey:@"LockApp"] forKey:@"BeforePasswordLock"];
            [Prefs setBool:YES forKey:@"LockApp"];
            [Prefs setObject:verifier forKey:@"LockVerifier"];
            [self concealLockedChats];
            self->_lastInteraction=NSProcessInfo.processInfo.systemUptime;
            [self syncPasswordControls];
        });
    });
#endif
}
- (void)removePassword:(id)sender {
    if (_locked || _demo) return;
    [self authenticatePassword:MWL(@"Remove password") completion:^{
        if (self->_locked || !self->_advanced.visible) return;
        [Prefs removeObjectForKey:@"LockVerifier"];
        [self concealLockedChats];
        [Prefs setBool:[Prefs boolForKey:@"BeforePasswordLock"] forKey:@"LockApp"];
        [Prefs removeObjectForKey:@"BeforePasswordLock"];
        [self syncPasswordControls];
    }];
}

#pragma mark - Signed native releases
- (void)configureDesktop {
    if (_demo) return;
#if MW_LIVE_DESKTOP
    __weak MWApp *owner=self;
    _lastInteraction=NSProcessInfo.processInfo.systemUptime;
    NSEventMask events=NSEventMaskKeyDown | NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown |
        NSEventMaskOtherMouseDown | NSEventMaskScrollWheel | NSEventMaskLeftMouseDragged;
    _inputMonitor=[NSEvent addLocalMonitorForEventsMatchingMask:events handler:^NSEvent *(NSEvent *event) {
        MWApp *app=owner;
        if (app) app->_lastInteraction=NSProcessInfo.processInfo.systemUptime;
        return event;
    }];
    _idleTimer=[NSTimer scheduledTimerWithTimeInterval:2 repeats:YES block:^(NSTimer *timer){
        MWApp *app=owner;
        if (!app || app->_locked || ![Prefs stringForKey:@"LockVerifier"].length) return;
        NSInteger seconds=[Prefs integerForKey:@"LockDelay"];
        if (seconds!=60 && seconds!=3600) seconds=900;
        if (NSProcessInfo.processInfo.systemUptime-app->_lastInteraction>=seconds) [app lock:nil];
    }];
    [NSRunLoop.mainRunLoop addTimer:_idleTimer forMode:NSRunLoopCommonModes];
    [NSRunLoop.mainRunLoop addTimer:_idleTimer forMode:NSModalPanelRunLoopMode];
    if (!mw_update_ready()) [self toast:MWL(@"The update could not be completed.")];
    if (mw_update_enabled()) {
        _updateTimer=[NSTimer scheduledTimerWithTimeInterval:3600 repeats:YES block:^(NSTimer *t){ [owner checkForUpdates:nil]; }];
        [self checkForUpdates:nil];
    }
#endif
}
- (void)updatePreference:(NSButton *)button {
    if (_locked || _demo) return;
    [Prefs setBool:button.state!=NSControlStateValueOn forKey:@"NoAutomaticUpdates"];
    if (button.state==NSControlStateValueOn) [self checkForUpdates:nil];
}
- (void)checkForUpdates:(id)sender {
#if MW_LIVE_DESKTOP
    if (_demo || _locked || _updating) return;
    BOOL manual=sender!=nil;
    if (!mw_update_enabled()) {
        if (manual) MWNotice(@"Updates",@"This development build has no signed macWhatsApp release channel. Install new builds manually.");
        return;
    }
    if (!manual && ([Prefs boolForKey:@"NoAutomaticUpdates"] ||
        NSDate.date.timeIntervalSince1970-[Prefs doubleForKey:@"LastUpdateCheck"]<86400)) return;
    _updating=YES;
    [Prefs setDouble:NSDate.date.timeIntervalSince1970 forKey:@"LastUpdateCheck"];
    if (manual) [self toast:MWL(@"Checking for updates…")];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
        char *raw=mw_update_fetch(true);
        NSString *version=raw?[NSString stringWithUTF8String:raw]:nil; mw_free(raw);
        dispatch_async(dispatch_get_main_queue(),^{
            self->_updating=NO;
            if (self->_locked || (!manual && [Prefs boolForKey:@"NoAutomaticUpdates"])) return;
            if (!version.length) {
                if (manual) [self toast:version ? MWL(@"You’re up to date") : MWL(@"Couldn’t check for updates.")];
                return;
            }
            if (![self readyToRestart]) { [self toast:MWL(@"Update ready. Finish your work and check again to restart.")]; return; }
            if (!MWConfirm([@"macWhatsApp " stringByAppendingString:version],MWL(@"An update is ready. Restart to install it?"),MWL(@"Restart")) ||
                ![self readyToRestart]) return;
            self->_updating=YES;
            // The helper waits for normal application termination and
            // restores the old bundle if the new window never appears.
            if (mw_update_install()) [NSApp terminate:nil];
            else { [self toast:MWL(@"The update could not be completed.")]; self->_updating=NO; }
        });
    });
#endif
}
- (BOOL)readyToRestart {
    if (_locked || _recorder || _files.count || _editing || _window.attachedSheet || NSApp.modalWindow) return NO;
    for (MWAccount *account in _accounts)
        if (account.activity.inCall || account.exporting || [self hasPendingAttachments:account]) return NO;
    return YES;
}
@end
