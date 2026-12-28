#import "MWPhoneBackup.h"
#import "MWPhoneUSB.h"
#import "MWLocalization.h"
#import "MWApp.h"
#import "MWVoiceSession.h"
#import "MWVoiceSettings.h"
#import "MWYearHistory.h"
#import "MWAddressPicker.h"
#import "MWPinnedGrid.h"
#import "MWMutedGroups.h"
#import "MWFonts.h"
#import "MWDemo.h"
#import "mw.h"
#import "MWArchiveReader.h"
#import "MWAppleDownloads.h"
#import <sys/stat.h>
#import <QuartzCore/QuartzCore.h>
@implementation MWAccount
- (instancetype)init {
    if ((self=[super init])) {
        _store=[MWStore new]; _activity=[MWActivity new]; _imageRequests=[NSMutableSet set];
    }
    return self;
}
- (NSString *)name {
    NSString *name=_store.me[@"name"];
    if (name.length) return name;
    return _store.me[@"id"] ? MWShortID(_store.me[@"id"]) : MWL(@"Link a device");
}
- (void)send:(MWRow *)command {
    if (!command) return;
    if (_demo) [MWDemo handle:command account:self];
    else [_engine send:command];
}
@end

static void Add(NSView *view, NSArray<NSView *> *children) { for (NSView *child in children) [view addSubview:child]; }
static void MWPlace(NSView *v, CGFloat x, CGFloat y, CGFloat w, CGFloat h) {
    if (MWRightToLeft() && v.superview) x=NSWidth(v.superview.bounds)-x-w;
    NSRect rect=NSMakeRect(round(x),round(y),MAX(0,round(w)),MAX(0,round(h)));
    if (!NSEqualRects(v.frame,rect)) v.frame=rect;
}

@interface MWApp (ChatKeyboard)
- (void)focusComposerForTyping:(NSEvent *)event;
@end

// Move focus before AppKit dispatches the original key. Let the input
// method handle composition, dead keys, undo and the first typed character.
@interface MWChatWindow : NSWindow
@end
@implementation MWChatWindow
- (void)sendEvent:(NSEvent *)event {
    if (event.type==NSEventTypeKeyDown && !self.attachedSheet &&
        !(event.modifierFlags & (NSEventModifierFlagCommand|NSEventModifierFlagControl|NSEventModifierFlagFunction)) &&
        [self.delegate isKindOfClass:MWApp.class]) {
        NSString *text=event.characters.length ? event.characters : event.charactersIgnoringModifiers;
        if (text.length) {
            unichar c=[text characterAtIndex:0];
            if (c>=0x20 && c!=NSDeleteCharacter && !(c>=0xF700 && c<=0xF8FF))
                [(MWApp *)self.delegate focusComposerForTyping:event];
        }
    }
    [super sendEvent:event];
}
@end

@implementation MWApp (ChatKeyboard)
- (void)focusComposerForTyping:(NSEvent *)event {
    NSResponder *focus=_window.firstResponder;
    if (focus==_input || _locked || !_cover.hidden || !_input.editable || _input.hiddenOrHasHiddenAncestor ||
        !_store.selection.length || ![_shownChat isEqual:_store.selection]) return;
    // Only yield from the main chat surfaces. Search field editors, year
    // navigation, embedded players and other tools keep their own keystrokes.
    if (focus && focus!=_window && focus!=_table && focus!=_scroller && focus!=_root &&
        focus!=_sidebar && focus!=_conversation && focus!=_editor &&
        !([focus isKindOfClass:NSButton.class] && ![event.characters isEqual:@" "]) &&
        ![_transcript canYieldToComposer:event]) return;
    [_window makeFirstResponder:_input];
}
@end

@implementation MWApp (Window)
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    umask(0077);
    if (![NSProcessInfo.processInfo.arguments containsObject:@"--ui-test"])
        MWConfigureLanguage([Prefs stringForKey:@"InterfaceLanguage"],NSLocale.preferredLanguages,NSBundle.mainBundle.resourceURL);
    _demo=MW_DEMO || [NSProcessInfo.processInfo.arguments containsObject:@"--demo"];
    _accounts=[NSMutableArray array];
    _filter=@"All";
    [self installMenu];
    [self buildWindow];
    _zoom=_demo?1:[Prefs doubleForKey:@"InterfaceZoom"];
    if (_zoom<.75 || _zoom>1.5) _zoom=1;
    [self applyZoom];
    [self updateAppearance];
    if (!_demo) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{ [MWPhoneUSB cleanupAbandonedBackups]; [MWPhoneBackup cleanupAbandonedBackups]; });
        UNUserNotificationCenter.currentNotificationCenter.delegate=self;
        _locked=[Prefs boolForKey:@"LockApp"] || [Prefs stringForKey:@"LockVerifier"].length;
    }
    if (!_demo) {
        [self forgetSpotlight];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(voiceSettingsChanged:)
            name:MWVoiceSettingsChanged object:nil];
    }
    NSArray *uids=_demo ? @[@"demo"] : [Prefs arrayForKey:@"AccountIDs"];
    for (NSString *uid in uids) if (_demo || ([uid isKindOfClass:NSString.class] && [[NSUUID alloc] initWithUUIDString:uid])) [self add:uid];
    if (!_accounts.count) {
        [self add:NSUUID.UUID.UUIDString];
        [Prefs setObject:[_accounts valueForKey:@"uid"] forKey:@"AccountIDs"];
        [self activate:_accounts.firstObject];
    }
    else {
        MWAccount *initial=_accounts.firstObject;
        for (MWAccount *a in _accounts) if ([a.uid isEqual:[Prefs stringForKey:@"SelectedAccount"]]) initial=a;
        [self activate:initial];
    }
    if (_demo) { [MWDemo start:_active]; [self showChat:@"trail@g.us" message:nil]; }
    [self render];
#if MW_DEMO
    if ([NSProcessInfo.processInfo.arguments containsObject:@"--ui-test"]) {
        [self exercise]; return;
    }
#endif
    [self showMain:nil];
    [self configureDesktop];
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(sleep:) name:NSWorkspaceSessionDidResignActiveNotification object:nil];
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(sleep:) name:NSWorkspaceWillSleepNotification object:nil];
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(wake:) name:NSWorkspaceDidWakeNotification object:nil];
}
- (void)add:(NSString *)uid {
    MWAccount *a=[MWAccount new]; a.uid=uid; a.demo=_demo;
    [_accounts addObject:a];
    a.receipts=![Prefs boolForKey:[uid stringByAppendingString:@".NoReceipts"]];
    a.notifications=[Prefs boolForKey:[uid stringByAppendingString:@".Notifications"]];
    __weak MWApp *weak=self; __weak MWAccount *wa=a;
    a.route=^(NSArray *batch) { [weak receive:batch account:wa]; };
    [self configureActivity:a];
    if (!_demo) [self startEngine:a];
}
- (void)configureActivity:(MWAccount *)a {
    __weak MWApp *weak=self; __weak MWAccount *wa=a;
    a.activity.usesProxy=_sessionProxy;
    a.activity.canStartCall=^BOOL{
        MWApp *app=weak;
        if (!app || !wa) return NO;
        for (MWAccount *other in app->_accounts) {
            if (other!=wa && other.activity.inCall) {
                if (wa==app->_active && !app->_locked) [app toast:MWL(@"Finish your call on the other account first.")];
                return NO;
            }
        }
        return YES;
    };
    a.activity.send=^(MWRow *cmd) {
        MWAccount *account=wa;
        if (!account) return;
        [account send:cmd];
        NSString *field=@{@"SetCallMicrophone":@"microphone",@"SetCallSpeaker":@"speaker",@"SetCallCameraDevice":@"camera"}[cmd[@"type"]];
        if (field && !account.demo) {
            NSString *key=[account.uid stringByAppendingString:@".Devices"];
            NSMutableDictionary *devices=[[Prefs dictionaryForKey:key] mutableCopy] ?: [NSMutableDictionary dictionary];
            devices[field]=cmd[@"item"];
            [Prefs setObject:devices forKey:key];
            [account send:@{@"type":@"SetPreferredDevices",@"item":devices}];
        }
    };
    a.activity.nameForChat=^NSString *(NSString *jid) { return wa.store.chats[jid]?MWName(wa.store.chats[jid]):MWShortID(jid); };
    a.activity.isPrivate=^BOOL(NSString *jid) { return [wa.store.chats[jid][@"locked"] boolValue] && !wa.store.unlocked; };
    a.activity.chatIDs=^NSArray *{ return [[wa.store list:@"All"] valueForKey:@"id"]; };
    a.activity.openChat=^(NSString *chat) { MWApp *app=weak; if (app && app->_active==wa && !app->_locked) [app showChat:chat message:nil]; };
    a.activity.peerFrame=^NSImage *(NSString *peer) { return [wa.engine frameForPeer:peer]; };
    a.activity.nextFrame=^NSImage *(BOOL local) { return [wa.engine frame:local]; };
    a.activity.receipts=a.receipts;
    [a.activity hide];
}
- (void)startEngine:(MWAccount *)a {
    NSString *uid=a.uid;
    a.engine=[[MWEngine alloc] initWithAccountID:uid];
    a.engine.events=a.route;
    [a.engine start];
    [a send:@{@"type":@"SetLocale",@"item":MWLanguage()}];
    NSString *folder=[Prefs stringForKey:[uid stringByAppendingString:@".Downloads"]];
    if (folder.isAbsolutePath) [a send:@{@"type":@"SetDownloadFolder",@"item":folder}];
    NSDictionary *devices=[Prefs dictionaryForKey:[uid stringByAppendingString:@".Devices"]];
    if (devices) [a send:@{@"type":@"SetPreferredDevices",@"item":devices}];
    [a send:@{@"type":@"SetKeepChatsArchived",@"value":MWBool(![Prefs boolForKey:[uid stringByAppendingString:@".Unarchive"]])}];
    if (_locked) [a send:@{@"type":@"SetChatExportAllowed",@"value":@NO}];
}
- (void)createAccount {
    if (_locked || _demo) return;
    [self add:NSUUID.UUID.UUIDString];
    [Prefs setObject:[_accounts valueForKey:@"uid"] forKey:@"AccountIDs"];
    [self activate:_accounts.lastObject];
}
- (void)activate:(MWAccount *)account {
    if (!account) return;
    if (_active!=account) {
        [_active.voiceSession cancel];
        if (_active) { [self resetSidebarLinks]; _spotPending=nil; [self forgetSpotlight]; }
        [self resetChatSearch];
        [self resetYearHistory];
        [self resetMessagesSession];
        [self cancelPhoneImport];
        _active.pendingContactRequest=nil;
        [self dismissDetails];
        [self saveDraft]; [self parkAttachments]; [self resetComposer]; [_active.activity hide]; [_transcript stopPlayback];
        [MWAvatar purgeCache]; _renderedChats=nil;
        [_muteExpiryTimer invalidate]; _muteExpiryTimer=nil; _mutedGroups=nil;
        [_sharedBrowser close];
        _store.unlocked=NO; _store.search=@""; _input.string=@""; [_window.undoManager removeAllActions]; _active=account; _store=account.store;
        _shownChat=nil; _waitingForGIF=nil; _search.stringValue=@""; _olderPending=NO;
        _filter=@"All"; _notice.hidden=YES;
        [_advanced close]; _advanced=nil;
        [_preferences orderOut:nil]; _preferences=nil;
        if (!_demo) [Prefs setObject:account.uid forKey:@"SelectedAccount"];
        if (!_locked) [account.activity resume];
    }
    [self render]; [self read]; [self offerPhoneImport];
}
- (void)send:(MWRow *)cmd {
    if (_locked || !_active) return;
    if (_transcript.browsingHistory && [cmd[@"chat"] isEqual:_store.selection] &&
        ([cmd[@"type"] hasPrefix:@"Send"] || [cmd[@"type"] isEqual:@"CreatePoll"])) [self selectHistoryTime:0];
    [_active send:cmd];
}
- (void)showMain:(id)sender {
    [_window makeKeyAndOrderFront:nil]; [NSApp activate]; [self read];
}
- (void)buildWindow {
    _window=[[MWChatWindow alloc] initWithContentRect:NSMakeRect(0,0,1110,738) styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskResizable|NSWindowStyleMaskMiniaturizable|NSWindowStyleMaskFullSizeContentView backing:NSBackingStoreBuffered defer:NO];
    _window.title=_demo?MWL(@"macWhatsApp   ·   Offline demo"):@"macWhatsApp";
    _window.titleVisibility=NSWindowTitleHidden;
    _window.titlebarAppearsTransparent=YES;
    _window.titlebarSeparatorStyle=NSTitlebarSeparatorStyleNone;
    _window.releasedWhenClosed=NO; _window.minSize=NSMakeSize(870,610); _window.delegate=self;
    _window.restorable=NO; [_window center]; if (!_demo) [_window setFrameAutosaveName:@"Main"];
    // Opaque fills keep the hairline and sidebar distinct over the full-size content view.
    _root=[MWPane new]; _root.fill=MWAdaptive(0xd8d8db,0x404043); _window.contentView=_root;
    _rail=[MWPane new]; _rail.fill=NSColor.clearColor;
    _sidebar=[MWPane new]; _sidebar.fill=MWAdaptive(0xeeeeef,0x252526);
    _conversation=[MWDropPane new]; _conversation.fill=NSColor.textBackgroundColor;
    _cover=[MWPane new]; _cover.fill=MWAdaptive(0xf4f8f6,0x171e1c);
    _notice=[MWPane new]; _notice.fill=MWAdaptive(0x253832,0xe1f3ed); _notice.radius=12; _notice.hidden=YES;
    _noticeText=MWLabel(@"",13,NSFontWeightMedium); _noticeText.textColor=MWAdaptive(0xffffff,0x18231f); _noticeText.alignment=NSTextAlignmentCenter;
    [_notice addSubview:_noticeText];
    Add(_root,@[_sidebar,_conversation,_rail,_cover,_notice]);
    __weak MWApp *weak=self;
    _root.appearanceChanged=^{ [weak refreshAppearanceControls]; };
    _root.place=^(CGFloat w, CGFloat h){ [weak layout:w height:h]; };
    _conversation.dropFiles=^(NSArray *urls){ [weak attach:urls documents:NO]; };
    [_conversation registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
    NSArray *symbols=@[@"bubble.left.and.bubble.right.fill",@"phone",@"circle.dotted",@"person.3",@"star",@"archivebox",@"lock"];
    NSArray *labels=@[@"Chats",@"Calls",@"Updates",@"Communities",@"Starred messages",@"Archived chats",@"Locked chats"];
    NSMutableArray *nav=[NSMutableArray array];
    for (NSUInteger i=0;i<symbols.count;i++) {
        NSMenuItem *item=[[NSMenuItem alloc] initWithTitle:MWL(labels[i]) action:@selector(navigate:) keyEquivalent:@""];
        item.image=MWSymbol(symbols[i],item.title,14);
        item.identifier=labels[i]; item.target=self; [nav addObject:item];
    }
    _nav=nav;
    _heading=MWLabel(MWL(@"Chats"),13,NSFontWeightSemibold);
    _backToChats=MWButton(@"chevron.backward",@"Back to Chats",self,@selector(backToChats:));
    _backToChats.hidden=YES;
    _new=MWButton(@"square.and.pencil",@"New chat",self,@selector(newChat:));
    _appearanceButton=MWButton(@"circle.lefthalf.filled",@"Appearance",self,@selector(showAppearanceMenu:));
    _options=MWButton(@"line.3.horizontal.decrease",@"More options",self,@selector(options:));
    Add(_rail,@[_appearanceButton,_options]);
    _search=[NSSearchField new]; _search.placeholderString=MWL(@"Search chats"); _search.delegate=self; _search.sendsSearchStringImmediately=YES;
    [_search setAccessibilityLabel:MWL(@"Search chats")];
    _search.controlSize=NSControlSizeLarge; _search.bezelStyle=NSTextFieldRoundedBezel; _search.font=[NSFont systemFontOfSize:13];
    _subtitle=MWLabel(@"",11,NSFontWeightMedium); _subtitle.textColor=NSColor.secondaryLabelColor;
    _table=[MWList new]; _table.style=NSTableViewStylePlain; _table.headerView=nil;
    _table.rowHeight=MWChatRowHeight(); _table.intercellSpacing=NSZeroSize; _table.backgroundColor=NSColor.clearColor;
    _table.selectionHighlightStyle=NSTableViewSelectionHighlightStyleNone; _table.focusRingType=NSFocusRingTypeNone;
    _table.columnAutoresizingStyle=NSTableViewLastColumnOnlyAutoresizingStyle;
    NSTableColumn *col=[[NSTableColumn alloc] initWithIdentifier:@"chat"]; col.editable=NO; col.minWidth=240; col.width=310; [_table addTableColumn:col];
    _table.dataSource=self; _table.delegate=self;
    _pinnedGrid=[MWPinnedGrid new];
    _pinnedGrid.openChat=^(NSString *jid) {
        MWApp *app=weak;
        if (!app || app->_locked || !app->_cover.hidden) return;
        if ([jid isEqual:MWMutedGroupsID]) {
            if (app->_mutedGroupPin) [app filter:MWMutedGroupsFilter];
            return;
        }
        if (![app->_store visible:jid]) return;
        app->_table.searchCursor=0;
        [app->_table deselectAll:nil];
        [app showChat:jid message:nil];
    };
    _pinnedGrid.context=^NSMenu *(MWRow *chat) {
        MWApp *app=weak;
        if (!app || app->_locked || !app->_cover.hidden) return nil;
        return [chat[@"id"] isEqual:MWMutedGroupsID] ? [app mutedGroupsMenu] : [app menuForChat:chat];
    };
    _table.context=^NSMenu *(NSInteger row){
        MWApp *app=weak;
        if (!app || app->_locked) return nil;
        if ([app hasPinGrid] && !row) return [app->_pinnedGrid menuForEvent:NSApp.currentEvent];
        NSInteger index=[app chatIndexForSidebarRow:row];
        return index>=0 && index<app->_rows.count ? [app menuForChat:app->_rows[index][@"chat"]] : nil;
    };
    _scroller=[NSScrollView new]; _scroller.drawsBackground=NO; _scroller.hasVerticalScroller=YES; _scroller.autohidesScrollers=YES; _scroller.documentView=_table;
    Add(_sidebar,@[_backToChats,_heading,_search,_scroller,_subtitle]);
    NSMutableArray *buttons=[NSMutableArray array];
    for (NSString *title in @[@"All",@"Unread",@"Favorites",@"Groups"]) {
        NSMenuItem *item=[[NSMenuItem alloc] initWithTitle:MWL(title) action:@selector(chip:) keyEquivalent:@""];
        item.identifier=title; item.target=self; [buttons addObject:item];
    }
    _chips=buttons;
    _header=[MWPane new]; _header.fill=NSColor.textBackgroundColor;
    _contactPill=[MWPane new]; _contactPill.radius=14;
    _contactPill.fill=MWAdaptive(0xfafafa,0x303032);
    _contactPill.stroke=[NSColor.separatorColor colorWithAlphaComponent:.16];
    _avatar=[MWAvatar new]; _headerName=MWLabel(@"",13,NSFontWeightSemibold);
    _detail=MWLabel(@"",10.5,NSFontWeightRegular); _detail.textColor=NSColor.secondaryLabelColor;
    _detail.alignment=_headerName.alignment=NSTextAlignmentCenter;
    _video=MWButton(@"video",@"Video call",self,@selector(call:));
    _more=MWButton(@"ellipsis",@"Chat details and actions",self,@selector(more:));
    _more.image=nil; _more.imagePosition=NSNoImage;
    Add(_contactPill,@[_headerName,_detail]);
    Add(_header,@[_contactPill,_avatar,_video,_more]);
    _transcript=[MWTranscript new];
    _transcript.yearSelection=^(long long time){ [weak selectHistoryTime:time]; };
    _transcript.pageHistory=^(BOOL older){ [weak pageYearHistory:older]; };
    if (!_demo) _transcript.importHistory=^{ [weak importPhone:nil]; };
    _transcript.visibleMessagesChanged=^{ [weak scheduleVisibleMedia]; };
    _transcript.displayAuthor=^NSString *(MWRow *message) {
        MWApp *app=weak;
        if (!app || app->_locked) return MWL(@"Unknown contact");
        return [app->_store authorForMessage:message];
    };
    _transcript.resolveName=^NSString *(NSString *sender,NSString *hint,BOOL own) {
        MWApp *app=weak;
        if (!app || app->_locked) return @"Unknown";
        return [app->_store copyNameForSender:sender hint:hint outgoing:own];
    };
    _transcript.action=^(NSString *name, MWRow *message, id value) {
        MWApp *app=weak;
        if (app && [name isEqual:@"retryVoice"]) [app->_active.voiceSession retry:message];
        else if (app && [name isEqual:@"voiceEngine"]) [app->_active.voiceSession retryOnDevice:message useWhisper:[value boolValue]];
        else if ([name isEqual:@"voiceLanguage"]) [app chooseVoiceLanguage:message];
        else [app action:name message:message value:value];
    };
    _empty=[MWPane new]; _empty.fill=_conversation.fill;
    _emptyIcon=[NSImageView imageViewWithImage:MWSymbol(@"bubble.left.and.bubble.right",@"",54)]; _emptyIcon.contentTintColor=MWAccent();
    _emptyTitle=MWLabel(MWL(@"Your messages"),21,NSFontWeightSemibold); _emptyTitle.alignment=NSTextAlignmentCenter;
    _emptyHint=MWLabel(MWL(@"Select a conversation or press ⌘N to start a chat."),14,NSFontWeightRegular); _emptyHint.textColor=NSColor.secondaryLabelColor; _emptyHint.alignment=NSTextAlignmentCenter;
    Add(_empty,@[_emptyIcon,_emptyTitle,_emptyHint]);
    _editor=[MWPane new]; _editor.fill=NSColor.textBackgroundColor;
    _field=[MWPane new]; _field.fill=NSColor.textBackgroundColor; _field.stroke=NSColor.separatorColor; _field.radius=18;
    _plus=MWButton(@"plus",@"Attach or share",self,@selector(attachments:));
    _emoji=MWButton(@"face.smiling",@"Emoji and symbols",self,@selector(emoji:));
    _send=MWButton(@"arrow.up",@"Send",self,@selector(submit:)); _send.tag=900; _send.contentTintColor=NSColor.whiteColor;
    _record=MWButton(@"waveform",@"Record a voice message",self,@selector(record:));
    _cancel=MWButton(@"xmark.circle.fill",@"Cancel",self,@selector(cancelComposer:));
    _replyLabel=MWLabel(@"",13,NSFontWeightMedium); _replyLabel.textColor=MWAccent();
    _entry=[NSScrollView new]; _entry.drawsBackground=NO; _entry.autohidesScrollers=YES;
    _entry.verticalScrollElasticity=NSScrollElasticityNone;
    _input=[[MWInput alloc] initWithFrame:NSMakeRect(0,0,300,26)];
    _input.richText=NO; _input.font=MWMessageFont(); _input.usesFontPanel=NO; _input.drawsBackground=NO;
    _input.textContainerInset=NSMakeSize(0,3); _input.automaticQuoteSubstitutionEnabled=NO; _input.automaticDashSubstitutionEnabled=NO;
    // The initial 26-point frame must not become the minimum height.
    _input.minSize=NSZeroSize; _input.maxSize=NSMakeSize(CGFLOAT_MAX,CGFLOAT_MAX);
    _input.verticallyResizable=YES; _input.horizontallyResizable=NO; _input.autoresizingMask=NSViewWidthSizable; _input.textContainer.widthTracksTextView=YES;
    _input.allowsUndo=YES; _input.delegate=self; [_input setAccessibilityLabel:MWLC(@"composer field",@"Message")];
    _input.editPrevious=^BOOL{
        MWApp *app=weak;
        if (!app || app->_editing || app->_files.count || app->_recorder || app->_locked || app->_reply) return NO;
        for (MWRow *row in app->_store.messages.reverseObjectEnumerator) {
            if (![row[@"from_me"] boolValue] || ![row[@"content"][@"kind"] isEqual:@"text"]) continue;
            if ([row[@"status"] isEqual:@"pending"] || [row[@"status"] isEqual:@"failed"] ||
                NSDate.date.timeIntervalSince1970-[row[@"timestamp"] doubleValue]>900) return NO;
            [app action:@"edit" message:row value:nil]; return YES;
        }
        return NO;
    };
    _input.scrollHistory=^(NSInteger key){ MWApp *app=weak; if (app) [app->_transcript historyKey:key]; };
    _input.submit=^{ [weak submit:nil]; }; _input.escape=^{ [weak escape]; };
    _input.attach=^(NSArray *urls){ [weak attach:urls documents:NO]; }; _entry.documentView=_input;
    _placeholder=MWLabel(@"WhatsApp",15,NSFontWeightRegular); _placeholder.font=_input.font; _placeholder.textColor=NSColor.placeholderTextColor;
    for (NSButton *b in @[_new,_appearanceButton,_options,_video,_plus,_emoji]) {
        b.tag=902; b.contentTintColor=NSColor.labelColor;
    }
    Add(_field,@[_placeholder,_entry,_record,_send]);
    Add(_editor,@[_plus,_field,_emoji,_replyLabel,_cancel]);
    [self buildChatSearch];
    Add(_conversation,@[_header,_transcript,_editor,_empty,_chatSearch,_chatResults,_new]);
}
- (void)layout:(CGFloat)width height:(CGFloat)h {
    CGFloat side=MIN(348,MAX(286,round(width*.24)));
    BOOL compact=_collapsed && _store.selection && !_store.search.length;
    CGFloat offset=compact?0:side+1, w=width-offset;
    _sidebar.hidden=compact || !_cover.hidden;
    MWPlace(_sidebar,0,0,side,h); MWPlace(_conversation,offset,0,w,h);
    MWPlace(_rail,compact?84:side-85,3,80,40);
    MWPlace(_appearanceButton,0,1,37,37); MWPlace(_options,42,1,37,37);
    MWPlace(_new,compact?171:7,4,37,37);
    MWPlace(_search,9,50,side-18,34);
    CGFloat start=89;
    _heading.hidden=[_filter isEqual:@"All"];
    _backToChats.hidden=![_filter isEqual:MWMutedGroupsFilter];
    if (!_heading.hidden) {
        if (_backToChats.hidden) { MWPlace(_heading,16,start,side-28,22); start+=24; }
        else {
            MWPlace(_backToChats,7,start-2,30,30);
            MWPlace(_heading,40,start+2,side-52,22);
            start+=32;
        }
    }
    _subtitle.hidden=[_store.link[@"state"] isEqual:@"Connected"] || _demo;
    CGFloat bottom=_subtitle.hidden ? 0 : 23;
    MWPlace(_scroller,0,start,side,h-start-bottom); MWPlace(_subtitle,15,h-21,side-26,18);
    CGFloat listWidth=NSWidth(_scroller.contentView.bounds);
    if (listWidth>=240 && fabs(_table.tableColumns.firstObject.width-listWidth)>.5) {
        _table.tableColumns.firstObject.width=listWidth;
        if ([self hasPinGrid]) [_table noteHeightOfRowsWithIndexesChanged:[NSIndexSet indexSetWithIndex:0]];
    }
    // Float the contact card at the center, independently of the side buttons.
    CGFloat cardWidth=MIN(MIN(312,w-(compact?426:134)),MAX(96,MAX(_headerName.intrinsicContentSize.width,
        _detail.hidden?0:_detail.intrinsicContentSize.width)+34));
    CGFloat cardHeight=_detail.hidden?27:40;
    CGFloat headerHeight=37+cardHeight+4;
    MWPlace(_header,0,0,w,headerHeight);
    MWPlace(_contactPill,(w-cardWidth)/2,34,cardWidth,cardHeight);
    MWPlace(_avatar,(w-38)/2,1,38,38);
    MWPlace(_headerName,9,4,cardWidth-18,18); MWPlace(_detail,9,21,cardWidth-18,15);
    MWPlace(_more,(w-cardWidth)/2,1,cardWidth,cardHeight+33);
    MWPlace(_video,w-44,4,37,37);
    CGFloat searchWidth=MIN(282,floor(w/2)-86);
    if (_store.selection) MWPlace(_chatSearch,w-51-searchWidth,5,searchWidth,28);
    else MWPlace(_chatSearch,w-294,7,282,28);
    // Measure at the final width, including TextKit's extra fragment for
    // a trailing Return. AppKit's automatic scroller can appear for a
    // one-point rounding difference even on an empty draft.
    CGFloat fieldWidth=w-96, entryWidth=fieldWidth-48;
    BOOL resized=fabs(NSWidth(_entry.frame)-entryWidth)>.5;
    if (resized) [_entry setFrameSize:NSMakeSize(entryWidth,MAX(24,NSHeight(_entry.frame)))];
    NSLayoutManager *layout=_input.layoutManager;
    CGFloat lineHeight=ceil([layout defaultLineHeightForFont:_input.font]);
    CGFloat required=MAX(24,lineHeight+2*_input.textContainerInset.height);
    if (_input.string.length) {
        [layout ensureLayoutForTextContainer:_input.textContainer];
        CGFloat bottom=NSMaxY([layout usedRectForTextContainer:_input.textContainer]);
        if (layout.extraLineFragmentTextContainer==_input.textContainer)
            bottom=MAX(bottom,NSMaxY(layout.extraLineFragmentRect));
        required=MAX(required,ceil(bottom+2*_input.textContainerInset.height));
    }
    CGFloat th=MIN(132,required);
    BOOL overflow=required>th;
    BOOL toggled=_entry.hasVerticalScroller!=overflow;
    if (toggled) {
        _entry.hasVerticalScroller=overflow;
        _entry.verticalScrollElasticity=overflow ? NSScrollElasticityAutomatic : NSScrollElasticityNone;
    }
    CGFloat extra=_replyLabel.hidden ? 0 : 30, eh=th+28+extra;
    MWPlace(_editor,0,h-eh,w,eh);
    CGFloat body=h-eh-headerHeight;
    CGFloat dock=!_chatResults.hidden && w>=800 ? MIN(350,floor(w*.38)) : 0;
    CGFloat above=!_chatResults.hidden && !dock ? MIN(245,floor(body*.45)) : 0;
    MWPlace(_transcript,0,headerHeight+above,w-dock,body-above);
    if (!_chatResults.hidden) {
        if (_store.selection) MWPlace(_chatResults,dock?w-dock:0,headerHeight,dock?:w,dock?body:above);
        else MWPlace(_chatResults,0,44,w,h-44);
    }
    CGFloat fieldHeight=th+8;
    MWPlace(_field,48,extra+9,fieldWidth,fieldHeight);
    _field.radius=MIN(20,fieldHeight/2);
    MWPlace(_plus,7,extra+fieldHeight-24,34,34);
    MWPlace(_emoji,w-41,extra+fieldHeight-24,34,34);
    MWPlace(_placeholder,12,6,fieldWidth-57,lineHeight+4);
    MWPlace(_entry,8,4,entryWidth,th);
    if (!overflow) {
        if (NSHeight(_input.frame)!=th) [_input setFrameSize:NSMakeSize(NSWidth(_input.frame),th)];
        if (NSMinY(_entry.contentView.bounds)!=0) [_entry.contentView scrollToPoint:NSZeroPoint];
    } else if (toggled || resized) {
        [_input scrollRangeToVisible:_input.selectedRange];
    }
    MWPlace(_record,fieldWidth-34,fieldHeight-32,30,30);
    MWPlace(_send,fieldWidth-34,fieldHeight-32,30,30);
    MWPlace(_replyLabel,60,10,w-122,22); MWPlace(_cancel,w-55,6,30,30);
    MWPlace(_empty,0,0,w,h); MWPlace(_emptyIcon,w/2-45,h/2-78,90,65); MWPlace(_emptyTitle,15,h/2+4,w-30,29); MWPlace(_emptyHint,10,h/2+42,w-20,22);
    MWPlace(_cover,0,0,width,h);
    CGFloat span=_cover.hidden?w:width;
    CGFloat noticeWidth=MIN(span-32,MAX(180,_noticeText.intrinsicContentSize.width+38));
    MWPlace(_notice,width-span+(span-noticeWidth)/2,_cover.hidden?h-eh-54:h-86,noticeWidth,38);
    MWPlace(_noticeText,13,9,noticeWidth-26,20);
}

- (void)applyChatFonts {
    NSFont *font=MWMessageFont();
    if (![_input.font isEqual:font]) {
        NSArray *ranges=_input.selectedRanges;
        _input.font=font;
        _input.selectedRanges=ranges;
        _placeholder.font=font;
    }
    _table.rowHeight=MWChatRowHeight();
    [self refreshSidebarCells];
    if (_table.numberOfRows) [_table noteHeightOfRowsWithIndexesChanged:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0,_table.numberOfRows)]];
    [_transcript reloadChatFonts];
    _root.needsLayout=YES;
    [_root layoutSubtreeIfNeeded];
}

- (void)backToChats:(id)sender { [self filter:@"All"]; }
- (BOOL)hasPinGrid { return _pinnedCount || _mutedGroupPin!=nil; }

// _rows retains the flat chat order for keyboard shortcuts and search.
// Only the table compresses the leading pinned chats into one scrolling row.
- (NSInteger)sidebarRowForChatIndex:(NSInteger)index {
    if (![self hasPinGrid] || index<0) return index;
    return index<(NSInteger)_pinnedCount ? 0 : index-(NSInteger)_pinnedCount+1;
}
- (NSInteger)chatIndexForSidebarRow:(NSInteger)row {
    if (![self hasPinGrid] || row<0) return row;
    return row==0 ? -1 : row+(NSInteger)_pinnedCount-1;
}
- (void)requestAvatar:(NSString *)jid {
    if (jid && ![_active.imageRequests containsObject:jid] && !_demo && [_store.link[@"state"] isEqual:@"Connected"]) {
        [_active.imageRequests addObject:jid];
        [self send:@{@"type":@"FetchAvatar",@"id":jid}];
    }
}
- (void)refreshPins {
    if (![self hasPinGrid] || _locked) return;
    NSMutableArray *pins=[NSMutableArray arrayWithCapacity:_pinnedCount];
    for (NSUInteger i=0;i<_pinnedCount;i++) {
        MWRow *chat=_rows[i][@"chat"];
        [pins addObject:chat];
        [self requestAvatar:chat[@"id"]];
    }
    NSUInteger cursor=_table.searchCursor;
    NSString *selected=cursor && cursor<=_rows.count ? _rows[cursor-1][@"chat"][@"id"] : _store.selection;
    if (_mutedGroupPin) {
        [pins addObject:_mutedGroupPin];
        if (selected && [_mutedGroups includes:_store.chats[selected]]) selected=MWMutedGroupsID;
    }
    // Reading table.bounds can synchronously ask for row 0's height before
    // the pins have been restored after clearing a sidebar search.
    CGFloat width=NSWidth(_scroller.contentView.bounds), oldHeight=[_pinnedGrid heightForWidth:width];
    [_pinnedGrid configure:pins avatars:_store.avatars selected:selected];
    if (oldHeight>0 && _table.numberOfRows && oldHeight!=[_pinnedGrid heightForWidth:width])
        [_table noteHeightOfRowsWithIndexesChanged:[NSIndexSet indexSetWithIndex:0]];
}
- (void)configureSidebarCell:(MWChatCell *)cell row:(NSInteger)row {
    row=[self chatIndexForSidebarRow:row];
    if (_locked || row<0 || row>=_rows.count) return;
    MWRow *entry=_rows[row], *chat=entry[@"chat"];
    NSString *jid=chat[@"id"];
    NSString *author=nil;
    MWRow *last=chat[@"last"];
    if ([jid hasSuffix:@"@g.us"] && ![last[@"from_me"] boolValue] && [last[@"sender"] length] && [last[@"summary"] length]) {
        NSString *name=[_store authorForMessage:last];
        if (![name isEqual:MWL(@"Unknown contact")] && ![name hasPrefix:@"+"])
            author=[name componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].firstObject;
    }
    cell.previewAuthor=author;
    [cell configure:chat path:_store.avatars[jid] draft:_store.drafts[jid] activity:_store.activity[jid] active:(_table.searchCursor ? _table.searchCursor==row+1 : [jid isEqual:_store.selection]) hit:entry[@"hit"]];
    [self requestAvatar:jid];
}
- (void)refreshSidebarCells {
    [self refreshPins];
    // Include rows AppKit has already prepared just beyond the viewport.
    [_table enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *view,NSInteger row) {
        MWChatCell *cell=[view viewAtColumn:0];
        if ([cell isKindOfClass:MWChatCell.class]) [self configureSidebarCell:cell row:row];
    }];
}
- (void)refreshSidebarAvatars:(NSSet<NSString *> *)updates typing:(NSSet<NSString *> *)typing {
    if (_pinnedCount) for (NSString *jid in updates) [_pinnedGrid updateAvatarForChatID:jid path:_store.avatars[jid]];
    [_table enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *view,NSInteger row) {
        NSInteger index=[self chatIndexForSidebarRow:row];
        if (index<0 || index>=self->_rows.count) return;
        NSString *jid=self->_rows[index][@"chat"][@"id"];
        BOOL preview=[typing containsObject:jid] && !self->_rows[index][@"hit"];
        if (!preview && ![updates containsObject:jid]) return;
        MWChatCell *cell=[view viewAtColumn:0];
        if (preview) [self configureSidebarCell:cell row:row];
        else [cell updateAvatarForChatID:jid path:self->_store.avatars[jid]];
    }];
    if (_shownChat && [updates containsObject:_shownChat] && [_shownChat isEqual:_store.selection])
        [_avatar update:_store.chats[_shownChat] path:_store.avatars[_shownChat]];
}
// Only touch the sidebar. The canonical chat list stays intact for search,
// notifications, calls, labels and keyboard navigation in other filters.
- (void)trackMuteExpiry:(NSTimeInterval)expiry {
    if (_muteExpiryTimer.valid && _muteExpiryTimer.fireDate.timeIntervalSince1970==expiry) return;
    [_muteExpiryTimer invalidate]; _muteExpiryTimer=nil;
    if (expiry<=0) return;
    __weak MWApp *weak=self;
    _muteExpiryTimer=[[NSTimer alloc] initWithFireDate:[NSDate dateWithTimeIntervalSince1970:expiry]
        interval:0 repeats:NO block:^(NSTimer *timer) {
            MWApp *app=weak;
            if (!app || app->_muteExpiryTimer!=timer) return;
            app->_muteExpiryTimer=nil;
            if (!app->_locked && app->_cover.hidden) [app refreshList];
        }];
    [NSRunLoop.mainRunLoop addTimer:_muteExpiryTimer forMode:NSRunLoopCommonModes];
}
- (void)refreshList {
    if (_locked) return;
    NSMutableArray *rows=[NSMutableArray array];
    BOOL starred=[_filter isEqual:@"Starred"] && !_store.search.length;
    if (!_mutedGroups) _mutedGroups=[[MWMutedGroups alloc] initWithAccount:_active.uid defaults:_demo ? nil : Prefs];
    BOOL hadTile=_mutedGroupPin!=nil;
    _mutedGroupPin=nil;
    BOOL collection=[_filter isEqual:MWMutedGroupsFilter];
    BOOL split=(collection || [_filter isEqual:@"All"]) && !_store.search.length;
    NSArray *chats=starred ? nil : [_store list:collection ? @"All" : _filter];
    if (chats) chats=[self sidebarChats:chats];
    if (split) {
        [_mutedGroups partition:chats];
        if (collection && !_mutedGroups.groups.count) {
            _filter=@"All";
            collection=NO;
        }
        chats=collection ? _mutedGroups.groups : _mutedGroups.chats;
        if (!collection && _mutedGroups.groups.count)
            _mutedGroupPin=@{@"id":MWMutedGroupsID,@"kind":@"mutedGroups",@"name":MWL(MWMutedGroupsFilter),
                @"count":@(_mutedGroups.groups.count),@"unread":@(_mutedGroups.unread),
                @"marked_unread":@(_mutedGroups.markedUnread)};
    }
    [self trackMuteExpiry:split ? _mutedGroups.nextExpiry : 0];
    BOOL reused=chats && chats==_renderedChats;
    BOOL sameOrder=chats && _renderedChats && chats.count==_rows.count;
    if (!reused) for (MWRow *chat in chats) {
        MWRow *previous=sameOrder ? _rows[rows.count] : nil;
        if (previous && previous[@"chat"]==chat) [rows addObject:previous];
        else {
            if (![previous[@"chat"][@"id"] isEqual:chat[@"id"]]) sameOrder=NO;
            [rows addObject:@{@"chat":chat}];
        }
    }
    if (starred) for (MWRow *r in _store.stars) {
        MWRow *m=r[@"message"];
        if ([_store visible:m[@"chat"]]) [rows addObject:@{@"chat":_store.chats[m[@"chat"]],@"hit":m}];
    }
    _renderedChats=chats;
    if (!reused) {
        NSUInteger cursor=_table.searchCursor;
        if (cursor && (cursor>_rows.count || cursor>rows.count ||
            ![rows[cursor-1] isEqual:_rows[cursor-1]])) _table.searchCursor=0;
        _rows=rows;
    }
    NSUInteger pins=0;
    if ([_filter isEqual:@"All"] && !_store.search.length)
        while (pins<chats.count && [chats[pins][@"pinned"] boolValue]) pins++;
    if (pins!=_pinnedCount || hadTile!=(_mutedGroupPin!=nil)) {
        sameOrder=NO;
        if (!pins && !_mutedGroupPin) [_pinnedGrid configure:@[] avatars:@{} selected:nil];
        _pinnedCount=pins;
    }
    _refreshing=YES;
    if (!sameOrder) [self refreshPins];
    if (sameOrder) [self refreshSidebarCells];
    else [_table reloadData];
    // Keyboard navigation and list reordering can leave AppKit's selected
    // row pointing at a different chat. A click there must still select it.
    NSInteger selected=[self chatIndexForSidebarRow:_table.selectedRow];
    if (_table.selectedRow>=0 && (selected<0 || selected>=_rows.count ||
        ![_rows[selected][@"chat"][@"id"] isEqual:_store.selection])) [_table deselectAll:nil];
    _refreshing=NO;
    NSString *heading=[_filter isEqual:@"All"] ? MWL(@"Chats") : MWL(_filter);
    if ([_filter hasPrefix:@"label:"]) for (MWRow *label in _store.labels)
        if ([_filter isEqual:[@"label:" stringByAppendingString:label[@"id"]]]) heading=label[@"name"];
    if (![_heading.stringValue isEqual:heading]) { _heading.stringValue=heading; _root.needsLayout=YES; }
    for (NSMenuItem *item in _chips)
        item.state=[item.identifier isEqual:_filter] ? NSControlStateValueOn:NSControlStateValueOff;
    _options.contentTintColor=[_filter isEqual:@"All"] ? NSColor.labelColor : MWAccent();
    NSString *status=_demo ? @"Offline demo" : _store.link[@"state"] ?: @"Starting";
    NSString *count=(_store.search.length || starred)
        ? [NSString stringWithFormat:@"%lu %@",(unsigned long)_rows.count,MWL(@"results")]
        : MWLCount(@"{} chat",@"{} chats",_rows.count);
    if (_subtitle.hidden!=([_store.link[@"state"] isEqual:@"Connected"] || _demo)) _root.needsLayout=YES;
    _subtitle.stringValue=[NSString stringWithFormat:@"%@  ·  %@",MWL(status),count];
}
- (void)render {
    [self applyLink]; [self updateBadge];
    [self updateSpotlight];
    if (_window.attachedSheet) {
        MWAddressPicker *sheet=(id)_window.attachedSheet;
        if ([sheet isKindOfClass:MWAddressPicker.class] && sheet.canRemainOpen && !sheet.canRemainOpen())
            [_window endSheet:sheet returnCode:NSModalResponseCancel];
    }
    if (_sharedBrowser && (!_cover.hidden || !_store.selection)) [self sharedResults:nil];
    if (!_cover.hidden) { [self resetSidebarLinks]; [self resetChatSearch]; [self resetYearHistory]; [self resetMessagesSession]; return; }
    [self refreshList];
    NSString *jid=_store.selection;
    // Even if the composer is temporarily unavailable, typing must never
    // select a different recipient behind the user's back.
    _table.allowsTypeSelect=!jid.length;
    BOOL changed=![_shownChat isEqual:jid] && (_shownChat || jid);
    if (changed) {
        if (!_searchAllChats || !_chatSearch.stringValue.length) [self resetChatSearch];
        [self dismissDetails];
        [self parkAttachments];
        _shownChat=jid; _root.needsLayout=YES;
        [_input.undoManager removeAllActionsWithTarget:_input];
        [self resetComposer]; [self setComposerText:jid ? _store.drafts[jid] : @""]; [self restoreAttachments];
    }
    _empty.hidden=jid!=nil;
    if (!jid) {
        [self resetYearHistory]; [self resetMessagesSession]; [_transcript showMessages:@[] chat:@""];
        [self updateChatSearch]; return;
    }
    MWRow *c=_store.chats[jid];
    _transcript.voiceSpeed=[c[@"voice_speed"] floatValue] ?: 1;
    [_avatar update:c path:_store.avatars[jid]];
    NSString *header=[MWName(c) stringByAppendingString:MWRightToLeft()?@"  ‹":@"  ›"];
    if (![_headerName.stringValue isEqual:header]) { _headerName.stringValue=header; _root.needsLayout=YES; }
    NSString *status=[_store selectedDetail];
    if (_detail.hidden != (status.length==0)) {
        _detail.hidden=status.length==0;
        _root.needsLayout=YES;
    }
    if (![_detail.stringValue isEqual:status]) { _detail.stringValue=status; _root.needsLayout=YES; }
    _detail.textColor=(_store.activity[jid] || [_store.presence[jid][@"online"] boolValue]) ? MWAccent() : NSColor.secondaryLabelColor;
    BOOL canSend=![c[@"read_only"] boolValue] && ![c[@"left"] boolValue];
    _video.enabled=![c[@"kind"] isEqual:@"broadcast"] && ![c[@"left"] boolValue];
    _input.editable=_plus.enabled=_emoji.enabled=_record.enabled=_send.enabled=canSend;
    _placeholder.stringValue=canSend?@"WhatsApp":MWL(@"This chat is read-only");
    [self composeLayout];
    _transcript.nameRevision=_store.nameRevision;
    NSArray *timeline=[self timelineWithHistory:[self combinedMessages:_store.messages]];
    MWVoiceSession *voice=_active.voiceSession;
    if (voice && [voice.owner isEqual:_store.me[@"id"]] && MWVoiceEnabled(_active.uid,voice.owner))
        timeline=[voice decorate:timeline chats:_store.chats blocked:_active.blocked selection:jid];
    [self updateChatSearch];
    if (_sharedBrowser) [self sharedResults:nil];
    NSString *scope=[NSString stringWithFormat:@"%@/%@",_active.uid,jid];
    if (_active.pendingMessage) [_transcript showMessages:timeline chat:scope];
    else [_transcript showTimeline:timeline chat:scope];
    if (changed) [_transcript scrollToBottom];
    if (_active.pendingMessage && [_store message:_active.pendingMessage]) {
        // A deep search hit may predate the current Messages page. Page the
        // local Apple side until the target is part of the visible interval.
        NSDictionary *target=[_store message:_active.pendingMessage];
        if (!timeline.count ||
            [timeline.firstObject[@"timestamp"] compare:target[@"timestamp"]]!=NSOrderedDescending ||
            ![self pageMessagesHistory]) {
            [_transcript jumpToMessage:_active.pendingMessage]; _active.pendingMessage=nil;
        }
    }
    [self scheduleVisibleMedia];
}
- (void)receive:(NSArray *)events account:(MWAccount *)a {
    if (!a || ![_accounts containsObject:a]) return;
    BOOL redraw=NO, markRead=NO, badgeChanged=NO;
    NSMutableSet<NSString *> *avatarUpdates=nil, *typingUpdates=nil;
    for (MWRow *e in events) {
        NSString *t=e[@"type"], *chat=e[@"chat"];
        MWStore *s=a.store;
        if ([t isEqual:@"Avatar"]) {
            NSString *jid=e[@"id"];
            if (!jid.length) continue;
            if (a==_active && ([e[@"changed"] boolValue] || !e[@"path"]))
                [MWAvatar invalidatePath:e[@"path"] ?: s.avatars[jid]];
            [s apply:e];
            if (a==_active && !_locked && _cover.hidden) {
                if (!avatarUpdates) avatarUpdates=[NSMutableSet set];
                [avatarUpdates addObject:jid];
            }
            continue;
        }
        // Progress and video can arrive every frame. Their own handlers
        // update the relevant views without scanning every account's chats.
        if ([t isEqual:@"DownloadProgress"]) { [self mediaEvent:e account:a]; continue; }
        if ([t isEqual:@"Chats"] || [t isEqual:@"ChatUpdated"] || [t isEqual:@"ChatRemoved"] ||
            [t isEqual:@"Link"] || [t isEqual:@"BlocklistMapped"]) badgeChanged=YES;
        BOOL typing=[t isEqual:@"Typing"] && chat;
        NSString *priorActivity=typing ? s.activity[chat] : nil;
        NSString *previousState=s.link[@"state"];
        // An unlink clears the account ID in the store. Handle it while
        // consent can still be matched to the correct account, even mid-purge.
        BOOL endsLink=[t isEqual:@"AccountRemoved"] || ([t isEqual:@"Link"] &&
            [@[@"LoggedOut",@"Unlinked"] containsObject:e[@"state"]]);
        if (endsLink && a==_active && !_demo) [self spotlightEvent:e];
        if (endsLink && !_demo) MWDisableVoice(a.uid);
        [s apply:e];
        if (!endsLink && a==_active && _spotSession) [self spotlightEvent:e];
        BOOL autoMedia=([t isEqual:@"Media"] || [t isEqual:@"Motion"] || [t isEqual:@"Link"] || [t isEqual:@"StorageStats"]) && [self mediaEvent:e account:a];
        // QR rotations and phone-code responses reuse Unlinked. Do not
        // close a user's sheet or discard a pairing error on every refresh.
        if ([t isEqual:@"Link"] && ![previousState isEqual:e[@"state"]] &&
            [@[@"Unlinked",@"LoggedOut"] containsObject:e[@"state"]]) {
            if (a==_active) [self cancelPhoneImport];
            if (a==_active) [self resetMessagesSession];
            [Prefs removeObjectForKey:[a.uid stringByAppendingString:@".MessagesHistory"]];
            [Prefs removeObjectForKey:[a.uid stringByAppendingString:@".WhatsAppHistoryLinks"]];
            _linkedChatCache=nil;
            [Prefs removeObjectForKey:[a.uid stringByAppendingString:@".PhoneImportOffered"]];
            [a.activity hide];
            a.activity=[MWActivity new]; [self configureActivity:a];
            if (a.engine.inCall) a.engine.inCall=NO;
            [a.imageRequests removeAllObjects];
            a.linkPreviewsDisabled=NO;
            a.pendingMessage=nil; a.pendingChat=nil; a.pendingContactRequest=nil;
            a.blocked=nil; a.privacy=nil; a.chatPinLimit=0;
            [self clearCompositionForAccount:a];
            if (a==_active) {
                [MWAvatar purgeCache];
                [self resetChatSearch]; [self dismissDetails]; _input.string=@""; _search.stringValue=@""; _shownChat=nil;
                [_muteExpiryTimer invalidate]; _muteExpiryTimer=nil;
                _mutedGroups=nil; _mutedGroupPin=nil;
                _renderedChats=nil; _rows=@[]; _pinnedCount=0; [_pinnedGrid configure:@[] avatars:@{} selected:nil]; [_table reloadData];
                [_transcript showMessages:@[] chat:@""]; [_window.undoManager removeAllActions];
                [_advanced close]; _advanced=nil;
        [_preferences orderOut:nil]; _preferences=nil; _notice.hidden=YES;
            }
            [self clearNotificationsForAccount:a];
        }
        if ([t isEqual:@"AccountRemoved"]) {
            if (a==_active) [self cancelPhoneImport];
            if (a==_active) [self resetMessagesSession];
            [Prefs removeObjectForKey:[a.uid stringByAppendingString:@".MessagesHistory"]];
            [Prefs removeObjectForKey:[a.uid stringByAppendingString:@".WhatsAppHistoryLinks"]];
            _linkedChatCache=nil;
            [Prefs removeObjectForKey:[a.uid stringByAppendingString:@".PhoneImportOffered"]];
            [a.activity hide];
            [self clearCompositionForAccount:a];
            [self clearNotificationsForAccount:a];
            BOOL cleaned=[a.engine removeAfterAcknowledgement];
            if (!_demo && !MWForgetVoiceKey(a.uid)) cleaned=NO;
            for (NSString *suffix in @[@".NoReceipts",@".Notifications",@".Unarchive",@".Downloads",@".Devices",@".AutoMedia"])
                [Prefs removeObjectForKey:[a.uid stringByAppendingString:suffix]];
            [_accounts removeObject:a];
            [Prefs setObject:[_accounts valueForKey:@"uid"] forKey:@"AccountIDs"];
            if (_accounts.count) [self activate:_accounts.firstObject]; else [self createAccount];
            if (!cleaned) [self toast:MWL(@"The account was removed, but some local files or Keychain items may remain.")];
            return;
        }
        if ([t isEqual:@"PinLimit"]) { a.chatPinLimit=[e[@"item"] unsignedIntegerValue]; continue; }
        if ([t isEqual:@"ReceiptsPrivacy"]) a.activity.receipts=a.receipts && s.mayRead;
        if ([t isEqual:@"AccountPrivacy"]) a.privacy=[e[@"failed"] boolValue] ? nil : e[@"values"];
        if ([t isEqual:@"AccountPrivacySaved"] && [e[@"kind"] isEqual:@"ReadReceipts"])
            [a send:@{@"type":@"FetchAccountPrivacy"}];
        if ([t isEqual:@"LinkPreviewsDisabled"]) {
            a.linkPreviewsDisabled=[e[@"value"] boolValue];
            if (a.linkPreviewsDisabled) [self dropPreviewForAccount:a];
        }
        if ([t isEqual:@"ReadElsewhere"]) [self removeReadNotifications:e account:a];
        if (!_demo && a.notifications) {
            NSString *clear=nil;
            if ([t isEqual:@"ChatRemoved"] || [t isEqual:@"ChatCleared"]) clear=chat;
            if ([t isEqual:@"ChatUpdated"] && ([e[@"item"][@"locked"] boolValue] || ![e[@"item"][@"unread"] integerValue]))
                clear=e[@"item"][@"id"];
            if (clear) [UNUserNotificationCenter.currentNotificationCenter removeDeliveredNotificationsWithIdentifiers:@[[a.uid stringByAppendingString:clear]]];
        }
        if ([t hasPrefix:@"Blocklist"]) {
            a.blocked=e[@"state"][@"ids"];
            if (a==_active && a.voiceSession) redraw=YES;
        }
        if ([t isEqual:@"Link"] && [e[@"state"] isEqual:@"Connected"]) {
            if (a==_active && !_locked) [a.activity resume];
            [a send:@{@"type":@"SetOnline",@"value":MWBool(NSApp.active && !_locked)}];
            [a send:@{@"type":@"RecentStickers"}];
            [a send:@{@"type":@"FetchBlocklist"}];
        }
        if ([t isEqual:@"Incoming"] && [e[@"notify"] boolValue]) [self notify:e account:a];
        if ([t containsString:@"Call"] || [t containsString:@"Status"] || [t isEqual:@"Media"]) {
            [a.activity handleEvent:e];
            if (a.activity.inCall != a.engine.inCall) a.engine.inCall=a.activity.inCall;
            if ([t isEqual:@"CallVideo"]) continue;
        }
        if ([t isEqual:@"SendRefused"] && [e[@"paths"] count]) [self restoreRefusedFiles:e account:a];
        if ([t isEqual:@"SendRefused"] && e[@"text"] && chat) {
            BOOL writing=a==_active && [chat isEqual:s.selection] && [chat isEqual:_shownChat] && !_locked && !_editing;
            NSString *draft=writing ? _input.string.copy : s.drafts[chat] ?: @"";
            s.drafts[chat]=draft.length ? [NSString stringWithFormat:@"%@\n%@",e[@"text"],draft]:e[@"text"];
            [a send:@{@"type":@"SaveDraft",@"chat":chat,@"text":s.drafts[chat]}];
            if (writing) [self setComposerText:s.drafts[chat]];
        }
        if ([t isEqual:@"UploadProgress"] || [t isEqual:@"UploadEnded"]) [self uploadEvent:e account:a];
        if ([t isEqual:@"ChatExportProgress"]) a.exporting=YES;
        if ([t isEqual:@"ChatExportFinished"]) a.exporting=NO;
        if (typing && e[@"activity"]) {
            // Inactive accounts and locked chats also need their indicators cleared.
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,12*NSEC_PER_SEC),dispatch_get_main_queue(),^{
                if (![s expireTyping:e] || s!=self->_store || self->_locked || !self->_cover.hidden) return;
                if ([chat isEqual:s.selection]) [self render];
                else [self refreshSidebarAvatars:nil typing:[NSSet setWithObject:chat]];
            });
        }
        if ([t isEqual:@"HistoryUnavailable"] && [chat isEqual:s.selection]) a.pendingMessage=nil;
        if ([t isEqual:@"ContactReady"] || [t isEqual:@"ContactFailed"]) {
            if (![a.pendingContactRequest isEqual:e[@"request"]]) continue;
            a.pendingContactRequest=nil;
            if (a!=_active || _locked || !_cover.hidden) continue;
            if ([t isEqual:@"ContactReady"]) [self startChat:e[@"id"] name:e[@"name"]];
            else [self toast:e[@"error"] ?: MWL(@"Couldn’t check this phone number.")];
            continue;
        }
        if (a!=_active || _locked) continue;
        if ([t isEqual:@"Media"] && e[@"path"] && !e[@"card"]) [self refreshBackupMedia:e];
        if (_yearHistory.linkedChats.count) {
            NSString *source=chat;
            if (!source && [e[@"item"] isKindOfClass:NSDictionary.class])
                source=[t isEqual:@"ChatUpdated"] ? e[@"item"][@"id"] : e[@"item"][@"chat"];
            if (source && [_yearHistory.linkedChats containsObject:source]) {
                if ([@[@"ChatCleared",@"MessageDeleted",@"ChatRemoved",@"MessageUpdated"] containsObject:t]) {
                    [self resetYearHistory];
                    redraw=YES;
                }
                else if ([@[@"Incoming",@"Messages",@"Media",@"ChatUpdated"] containsObject:t])
                    [_yearHistory invalidateLatest];
            }
        }
        if ([chat isEqual:_shownChat] && ([t isEqual:@"ChatCleared"] || [t isEqual:@"MessageDeleted"])) {
            [self resetYearHistory];
            BOOL (^removed)(MWRow *)=^BOOL(MWRow *message) {
                if (!message || ![message[@"chat"] isEqual:chat]) return NO;
                if ([t isEqual:@"MessageDeleted"]) return [e[@"id"] isEqual:message[@"id"]];
                return !e[@"through"] || [message[@"timestamp"] longLongValue]<=[e[@"through"] longLongValue];
            };
            if (removed(_reply)) { _reply=nil; [self composeLayout]; }
            if (removed(_editing)) { _editing=nil; [self setComposerText:s.drafts[chat] ?: @""]; }
            if ([t isEqual:@"ChatCleared"] || [_receiptID isEqual:e[@"id"]]) [self dismissDetails];
        }
        if ([t isEqual:@"Receipts"]) { [self receipts:e[@"item"]]; continue; }
        if ([t isEqual:@"ForwardLimit"]) { [self chooseRecipients:e]; continue; }
        if ([t isEqual:@"Chats"] || [t isEqual:@"ChatUpdated"] || [t isEqual:@"BlocklistMapped"]) [a.activity refreshPrivacy];
        if ([t isEqual:@"ArchiveFailed"]) [self toast:[e[@"archived"] boolValue]?MWL(@"Couldn’t archive chat"):MWL(@"Couldn’t unarchive chat")];
        if ([t isEqual:@"ChatExportProgress"]) [self toast:MWLFill(@"Exporting   {messages} messages  ·  {files} files",@{@"messages":[e[@"counts"][@"messages"] stringValue] ?: @"0",@"files":[e[@"counts"][@"files"] stringValue] ?: @"0"})];
        if ([t isEqual:@"ChatExportFinished"] && [e[@"cancelled"] boolValue]) [self toast:MWL(@"Export cancelled")];
        if ([t isEqual:@"StickerPackPreview"] || [t isEqual:@"Motion"] || [t isEqual:@"Media"] || [t isEqual:@"GifAnimated"]) [self attachmentEvent:e];
        if ([t isEqual:@"Messages"] && [chat isEqual:s.selection]) {
            if ([e[@"older"] boolValue]) _olderPending=NO;
            if (a.pendingMessage && ![s message:a.pendingMessage] && ![e[@"older"] boolValue] && s.messages.count) {
                MWRow *first=s.messages.firstObject;
                [self send:@{@"type":@"LoadUntil",@"chat":chat,@"id":a.pendingMessage,@"before":@[first[@"timestamp"],first[@"id"]]}];
            }
        }
        if ([chat isEqual:s.selection] && (([t isEqual:@"OlderFetched"] && ![e[@"silent"] boolValue]) ||
                                          [t isEqual:@"HistoryUnavailable"])) _olderPending=NO;
        if ([chat isEqual:s.selection] && [t isEqual:@"OlderFetched"] && ![e[@"silent"] boolValue] &&
            [e[@"more"] boolValue] && !s.messages.count) [a send:@{@"type":@"LoadChat",@"chat":chat}];
        if ([t isEqual:@"StarChanged"] && [_filter isEqual:@"Starred"]) [self send:@{@"type":@"LoadStarred"}];
        if ([t isEqual:@"PinChanged"]) [self send:@{@"type":@"LoadPins",@"chat":chat}];
        if ([t isEqual:@"Incoming"] && [chat isEqual:s.selection]) markRead=YES;
        if ([t isEqual:@"Drafts"] && s.selection && !_input.string.length) [self setComposerText:s.drafts[s.selection]];
        if ([t isEqual:@"GroupCreated"] && chat) a.pendingChat=chat;
        if (_sharedBrowser && [@[@"ChatCleared",@"MessageDeleted",@"ChatRemoved",@"ChatUpdated",@"MessageUpdated",@"Chats",@"Link"] containsObject:t])
            [self sharedResults:e];
        if (_sharedBrowser && [t isEqual:@"ChatShared"]) [self sharedResults:e];
        if ([t isEqual:@"InvitePreview"] && e[@"subject"] && MWConfirm(MWL(@"Join group?"),e[@"subject"],MWL(@"Join"))) {
            NSMutableDictionary *join=[e[@"target"] mutableCopy]; join[@"type"]=@"JoinInvite"; [self send:join];
        }
        if ([t isEqual:@"InviteJoined"] && chat) {
            if ([e[@"pending"] boolValue]) [self toast:MWL(@"Request sent to group admins")]; else a.pendingChat=chat;
        }
        if (_chatScan) [self invalidateChatSearchForEvent:e];
        if ([t isEqual:@"ChatExportFinished"] && e[@"path"]) [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:e[@"path"]]]];
        if ([t isEqual:@"LinkPreview"]) [self receivePreview:e];
        if ([t isEqual:@"Gifs"] && [_waitingForGIF isEqual:s.selection]) [self showGIFs:e];
        if ([t isEqual:@"AccountPrivacyFailed"]) [self toast:MWL(@"Couldn’t update this privacy setting.")];
        if ([t isEqual:@"AccountPrivacy"] && _preferences.visible) [self accountPrivacy];
        if ([t isEqual:@"StorageStats"] && e[@"stats"]) {
            MWRow *st=e[@"stats"]; long long total=0;
            for (NSString *key in @[@"image_bytes",@"video_bytes",@"sticker_bytes",@"other_bytes"]) total+=[st[key] longLongValue];
            [self toast:[MWL(@"Media storage   ") stringByAppendingString:[NSByteCountFormatter stringFromByteCount:total countStyle:NSByteCountFormatterCountStyleFile]]];
        }
        if ([t isEqual:@"GroupInviteLink"] && e[@"link"]) {
            NSAlert *alert=[NSAlert new]; alert.messageText=MWL(@"Group invite"); alert.informativeText=e[@"link"];
            [alert addButtonWithTitle:MWL(@"Copy")]; [alert addButtonWithTitle:MWL(@"Cancel")];
            if (alert.runModal==NSAlertFirstButtonReturn) { [NSPasteboard.generalPasteboard clearContents]; [NSPasteboard.generalPasteboard setString:e[@"link"] forType:NSPasteboardTypeString]; }
        }
        if ([t isEqual:@"SendRefused"]) [self toast:MWLFill(@"Couldn’t send · {reason}",@{@"reason":MWL(e[@"reason"] ?: @"Try again")})];
        if ([@[@"Error",@"Info",@"ConnectionError",@"PhoneSilent",@"CommunitiesRefreshFailed"] containsObject:t]) [self toast:MWL(e[@"item"])];
        else if (!autoMedia && [e[@"error"] isKindOfClass:NSString.class]) [self toast:MWL(e[@"error"])];
        if (typing) {
            // Repeated events refresh the timeout even if the text is unchanged.
            if (priorActivity==s.activity[chat] || [priorActivity isEqual:s.activity[chat]]) continue;
            if (![chat isEqual:s.selection]) {
                if (!typingUpdates) typingUpdates=[NSMutableSet set];
                [typingUpdates addObject:chat];
                continue;
            }
        }
        if ([t isEqual:@"Presence"] && ![e[@"id"] isEqual:s.selection]) continue;
        if ([t isEqual:@"MessageUpdated"] && ![e[@"item"][@"chat"] isEqual:s.selection]) continue;
        if ([t hasSuffix:@"Progress"]) {
            if (e[@"percent"]) [self toast:[NSString stringWithFormat:@"%@   %@%%", [t hasPrefix:@"Upload"]?MWL(@"Uploading"):[t hasPrefix:@"Sync"]?MWL(@"Syncing"):MWL(@"Downloading"),e[@"percent"]]];
            continue;
        }
        redraw=YES;
    }
    if (a==_active && !_locked && a.pendingChat && [a.store visible:a.pendingChat]) {
        NSString *jid=a.pendingChat; a.pendingChat=nil; [self showChat:jid message:nil]; return;
    }
    if (redraw) [self render];
    else {
        if ((avatarUpdates.count || typingUpdates.count) && a==_active && !_locked && _cover.hidden)
            [self refreshSidebarAvatars:avatarUpdates typing:typingUpdates];
        if (badgeChanged) [self updateBadge];
    }
    if (markRead) [self read];
    if (a==_active && redraw) [self offerPhoneImport];
}
- (void)startChat:(NSString *)jid name:(NSString *)name {
    if (_locked || !_cover.hidden || !jid.length) return;
    _active.pendingContactRequest=nil;
    if (!_store.chats[jid]) {
        // EnsureChat writes to the archive without emitting a roster event.
        // The serial engine queue must see it before showChat's LoadChat.
        MWRow *row=@{@"id":jid,@"name":name ?: @"",@"kind":@"direct",@"unread":@0,@"last_activity":@0};
        [_store apply:@{@"type":@"ChatUpdated",@"item":row}];
        [self send:@{@"type":@"EnsureChat",@"chat":jid,@"name":row[@"name"]}];
    }
    [self showChat:jid message:nil];
}
- (void)showChat:(NSString *)jid message:(NSString *)message {
    if (_locked || !_cover.hidden || ![_store visible:jid]) return;
    _active.pendingContactRequest=nil;
    BOOL changed=![_store.selection isEqual:jid];
    if (changed) {
        [self saveDraft]; [self parkAttachments]; [_transcript stopPlayback]; [self resetComposer];
        _store.selection=jid; _olderPending=NO;
    }
    if (changed || message) [self resetYearHistory];
    _active.pendingMessage=message;
    [self render];
    if (changed || _active.pendingMessage) [self send:@{@"type":@"LoadChat",@"chat":jid}];
    [_window makeFirstResponder:_input];
    [self read];
}
- (void)read {
    NSString *chat=_store.selection;
    if (!chat || _locked || !_cover.hidden || _transcript.browsingHistory || !_window.keyWindow || !NSApp.active) return;
    [self send:@{@"type":@"MarkRead",@"chat":chat,@"receipts":MWBool(_active.receipts && _store.mayRead)}];
    if (!_demo) [UNUserNotificationCenter.currentNotificationCenter removeDeliveredNotificationsWithIdentifiers:@[[_active.uid stringByAppendingString:chat]]];
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)table {
    return [self hasPinGrid] ? (NSInteger)_rows.count-(NSInteger)_pinnedCount+1 : (NSInteger)_rows.count;
}
- (CGFloat)tableView:(NSTableView *)table heightOfRow:(NSInteger)row {
    return ([self hasPinGrid] && row==0) ? [_pinnedGrid heightForWidth:NSWidth(table.bounds)] : table.rowHeight;
}
- (BOOL)tableView:(NSTableView *)table shouldSelectRow:(NSInteger)row { return ![self hasPinGrid] || row!=0; }
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    if ([self hasPinGrid] && row==0) return _pinnedGrid;
    MWChatCell *cell=[table makeViewWithIdentifier:@"chat" owner:self] ?: [[MWChatCell alloc] initWithFrame:NSZeroRect];
    [self configureSidebarCell:cell row:row];
    return cell;
}
- (void)tableViewSelectionDidChange:(NSNotification *)n {
    NSInteger ix=[self chatIndexForSidebarRow:_table.selectedRow];
    if (_locked || _refreshing || ix<0 || ix>=_rows.count) return;
    _table.searchCursor=0;
    MWRow *row=_rows[ix]; [self showChat:row[@"chat"][@"id"] message:row[@"hit"][@"id"]];
}
- (void)filter:(NSString *)filter {
    if (_locked) return;
    if (![_filter isEqual:filter] && [_filter isEqual:@"Locked"]) {
        [self saveDraft]; _store.unlocked=NO; [MWAvatar purgeCache]; [_active.activity resume];
    }
    _table.searchCursor=0;
    _filter=filter; _search.stringValue=@"";
    _store.search=@""; [self render]; [_table scrollPoint:NSZeroPoint];
    if ([filter isEqual:@"Starred"]) [self send:@{@"type":@"LoadStarred"}];
}
- (void)chip:(NSMenuItem *)sender { [self filter:sender.identifier]; }
- (void)navigate:(NSMenuItem *)button {
    if (_locked) return;
    _collapsed=NO; [self updateSidebar];
    if (button!=_nav[6]) [self concealLockedChats];
    switch ([_nav indexOfObject:button]) {
        case 1: [_active.activity showCalls]; break;
        case 2: [_active.activity showStatuses]; break;
        case 3: {
            [self send:@{@"type":@"RefreshCommunities"}];
            NSMenu *menu=[NSMenu new];
            for (MWRow *c in _store.communities) {
                NSMenu *groups=[NSMenu new];
                for (MWRow *g in c[@"subgroups"]) {
                    [groups addItem:MWItem(g[@"name"],^{
                        if ([self->_store visible:g[@"id"]]) [self showChat:g[@"id"] message:nil];
                        else if (!self->_store.chats[g[@"id"]] && MWConfirm(MWL(@"Join this group?"),g[@"name"],MWL(@"Join")))
                            [self send:@{@"type":@"JoinCommunitySubgroup",@"community":c[@"id"],@"subgroup":g[@"id"]}];
                    })];
                }
                [menu addItem:MWSubmenu(c[@"name"],groups)];
            }
            if (!menu.numberOfItems) [menu addItem:MWItem(MWL(@"No communities loaded"),nil)];
            MWPop(menu,_options); break;
        }
        case 4: [self filter:@"Starred"]; break;
        case 5: [self filter:@"Archived"]; break;
        case 6: [self openLockedFolder]; break;
        default: [self filter:@"All"]; break;
    }
}
- (void)find:(id)sender {
    if (_locked || !_cover.hidden) return;
    NSSearchField *field=_search;
    if ([sender tag]==2 || ([sender tag]==1 && _store.selection)) {
        [self setSearchAllChats:[sender tag]==2];
        field=_chatSearch;
    }
    else { _collapsed=NO; [self updateSidebar]; _table.searchCursor=0; }
    [_window makeFirstResponder:field]; [field selectText:nil];
}
- (void)controlTextDidChange:(NSNotification *)n {
    if (_locked || !_cover.hidden) return;
    if (n.object==_chatSearch) { [self chatQueryChanged]; return; }
    if (n.object!=_search) return;
    _table.searchCursor=0; [_table deselectAll:nil];
    _store.search=_search.stringValue;
    if (!_store.search.length) { [self filter:_filter]; return; }
    [self refreshList];
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)editor doCommandBySelector:(SEL)selector {
    if (_locked || editor.hasMarkedText || !_cover.hidden) return NO;
    if (control==_chatSearch) return [self chatSearchCommand:selector];
    if (control!=_search) return NO;
    if (selector==@selector(cancelOperation:)) {
        [self filter:_filter];
        [_window makeFirstResponder:_store.selection ? (NSResponder *)_input : _table];
        return YES;
    }
    if (selector!=@selector(moveUp:) && selector!=@selector(moveDown:) && selector!=@selector(insertNewline:)) return NO;
    NSInteger count=_rows.count, index=(NSInteger)_table.searchCursor-1;
    if (!count) return YES;
    if (selector==@selector(insertNewline:)) {
        MWRow *entry=_rows[index>=0 && index<count ? index : 0];
        _table.searchCursor=0;
        [self showChat:entry[@"chat"][@"id"] message:entry[@"hit"][@"id"]];
    } else {
        NSInteger next=index<0 ? (selector==@selector(moveDown:)?0:count-1) :
            MAX(0,MIN(count-1,index+(selector==@selector(moveDown:)?1:-1)));
        // Moving the highlight should never mark a conversation read.
        _table.searchCursor=next+1;
        [_table scrollRowToVisible:[self sidebarRowForChatIndex:next]];
        [self refreshSidebarCells];
    }
    return YES;
}
- (void)call:(id)sender { if (_store.selection && !_locked) [_active.activity startCall:_store.selection video:sender==_video]; }
- (void)toast:(NSString *)message {
    if (_locked || !message.length) return;
    if ([message containsString:@"MediaFailure {"] || [message containsString:@"CDN rejected"])
        message=MWL(@"Download failed. Click to retry.");
    _noticeText.stringValue=message; _noticeText.toolTip=message; _notice.hidden=NO; _root.needsLayout=YES;
    [_toastTimer invalidate]; _toastTimer=[NSTimer scheduledTimerWithTimeInterval:5 repeats:NO block:^(NSTimer *t){ self->_notice.hidden=YES; self->_noticeText.stringValue=@""; self->_noticeText.toolTip=nil; }];
}
- (void)escape {
    _active.pendingContactRequest=nil;
    if (_locked) return;
    if (_chatSearch.stringValue.length) [self resetChatSearch];
    else if (_files.count) [self cancelComposer:nil];
    else if (_reply || _editing || _recorder) [self resetComposer];
    else if (_store.search.length || ![_filter isEqual:@"All"]) [self filter:@"All"];
    else { [self saveDraft]; _store.selection=nil; [self render]; }
}
- (void)cancelOperation:(id)sender { [self escape]; }
- (void)windowDidBecomeKey:(NSNotification *)n { if (n.object==_window) { [self read]; [self scheduleVisibleMedia]; [self offerPhoneImport]; } }
- (void)concealLockedChats {
    if (!_store.unlocked) return;
    [self dismissDetails];
    if (_store.selection && [_store.chats[_store.selection][@"locked"] boolValue]) {
        [self saveDraft]; [self parkAttachments];
        [_transcript stopPlayback];
    }
    _store.unlocked=NO;
    [self filter:@"All"];
}
- (void)windowWillClose:(NSNotification *)n {
    if (n.object!=_window) return;
    [self resetChatSearch];
    [self cancelPhoneImport];
    _lockGeneration++;
    [self concealLockedChats];
    [self saveDraft]; [self cancelRecord]; [_transcript stopPlayback];
    if ([Prefs boolForKey:@"LockApp"] && !_demo) [self lock:nil];
}
- (void)sleep:(NSNotification *)n {
    _lockGeneration++;
    if ([Prefs boolForKey:@"LockApp"] && !_demo) [self lock:nil];
    else [self concealLockedChats];
}
- (void)wake:(NSNotification *)n { for (MWAccount *a in _accounts) [a send:@{@"type":@"Resumed"}]; }
- (void)applicationDidBecomeActive:(NSNotification *)n { [self pollMessagesHistory]; for (MWAccount *a in _accounts) [a send:@{@"type":@"SetOnline",@"value":MWBool(!_locked)}]; [self read]; }
- (void)applicationDidResignActive:(NSNotification *)n { for (MWAccount *a in _accounts) [a send:@{@"type":@"SetOnline",@"value":@NO}]; }
- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)has { [self showMain:nil]; return YES; }
- (void)applicationWillTerminate:(NSNotification *)n {
    [self stopSpotlight];
    [self cancelPhoneImport];
    [_idleTimer invalidate]; [_updateTimer invalidate];
    if (_inputMonitor) [NSEvent removeMonitor:_inputMonitor];
    [self saveDraft]; [self cancelRecord]; [_transcript stopPlayback];
    for (MWAccount *a in _accounts) { [a.voiceSession cancel]; [a.activity hide]; [a.engine stop]; [self clearCompositionForAccount:a]; }
}
@end
@implementation MWApp
@end

int main(int argc, const char **argv) {
    @autoreleasepool {
#if !MW_DEMO && !MW_BRIDGE_TEST
        if (argc==2 && !strcmp(argv[1],"--messages-attachment")) return MWAppleDownloadWorker();
        if (argc==2 && !strcmp(argv[1],"--check-archive-reader")) return MWVerifyArchiveReader() ? 0 : 1;
        // Only the signed app opts into authenticated XPC. Never fall back
        // to asking again from the main executable after a refused read.
        if ([NSBundle.mainBundle.infoDictionary[@"MWArchiveClient"] isEqual:@"v2"] &&
            !mw_set_archive_reader(MWReadArchiveKey)) return 1;
        mw_update_start();
#endif
        NSApplication *app=NSApplication.sharedApplication;
        __attribute__((objc_precise_lifetime)) MWApp *delegate=[MWApp new];
        app.delegate=delegate;
#if MW_DEMO
        if ([NSProcessInfo.processInfo.arguments containsObject:@"--ui-test"]) {
            [app setActivationPolicy:NSApplicationActivationPolicyProhibited];
            @try {
                [delegate applicationDidFinishLaunching:[NSNotification notificationWithName:NSApplicationDidFinishLaunchingNotification object:app]];
                for (;;) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
            } @catch (NSException *exception) {
                fprintf(stderr, "%s\n%s\n", exception.reason.UTF8String, exception.callStackSymbols.description.UTF8String);
                return 2;
            }
        }
#endif
        [app setActivationPolicy:NSApplicationActivationPolicyRegular]; [app run];
        (void)delegate;
    }
    return 0;
}
