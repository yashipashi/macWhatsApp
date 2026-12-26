#import "MWLocalization.h"
#import "MWApp.h"
#import "MWNotificationPolicy.h"
#import <LocalAuthentication/LocalAuthentication.h>
#import <QuartzCore/QuartzCore.h>

// The worker provides QR modules directly. Paint integral pixels and keep
// a four-module white border at every backing scale, including 1x monitors.
@interface MWPairingCode : NSView
@property (copy) NSArray<NSString *> *modules;
@end
@implementation MWPairingCode
- (BOOL)isFlipped { return YES; }
- (BOOL)isAccessibilityElement { return YES; }
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityImageRole; }
- (NSString *)accessibilityLabel { return MWL(@"WhatsApp pairing QR code"); }
- (NSString *)accessibilityHelp { return MWL(@"Scan with your phone or choose Link with phone number."); }
- (void)drawRect:(NSRect)dirtyRect {
    NSUInteger n=_modules.count;
    if (n==0 || n>177) return;
    CGFloat scale=self.window.backingScaleFactor ?: 1;
    CGFloat pixel=floor(NSWidth(self.bounds)*scale/(n+8))/scale;
    CGFloat start=floor((NSWidth(self.bounds)-n*pixel)*scale/2)/scale;
    [NSColor.whiteColor setFill]; NSRectFill(self.bounds);
    [NSColor.blackColor setFill];
    for (NSUInteger y=0;y<n;y++) {
        NSString *row=_modules[y]; if (row.length!=n) return;
        for (NSUInteger x=0;x<n;x++) if ([row characterAtIndex:x]=='1')
            NSRectFill(NSMakeRect(start+x*pixel,start+y*pixel,pixel,pixel));
    }
}
@end

@interface MWInput (ComposerEditing)
+ (void)addFormatsToMenu:(NSMenu *)menu target:(id)target;
- (void)mwFormat:(NSMenuItem *)sender;
@end

@implementation MWApp (Desktop)
- (NSString *)chatAppearance {
    NSString *mode=[Prefs stringForKey:@"Appearance"];
    return [mode isEqual:@"Light"] || [mode isEqual:@"Dark"] ? mode : @"System";
}
- (void)refreshAppearanceControls {
    NSString *mode=[self chatAppearance];
    NSString *label=MWL([mode isEqual:@"System"] ? @"Follow system" : mode);
    _appearanceButton.toolTip=[NSString stringWithFormat:@"%@ · %@   ⇧⌘D",MWL(@"Appearance"),label];
    _appearanceButton.accessibilityValue=label;
    _appearanceButton.image=MWSymbol([mode isEqual:@"System"] ? @"circle.lefthalf.filled" :
        [mode isEqual:@"Dark"] ? @"moon.fill" : @"sun.max",label,15);
    [self syncAppearancePicker];
    _send.needsDisplay=YES;
    _field.needsDisplay=YES;
    _contactPill.needsDisplay=YES;
}
- (void)setChatAppearance:(NSString *)mode {
    if (_locked || ![@[@"System",@"Light",@"Dark"] containsObject:mode]) return;
    if ([mode isEqual:@"System"]) [Prefs removeObjectForKey:@"Appearance"];
    else [Prefs setObject:mode forKey:@"Appearance"];
    [self applyWindowTheme];
}
- (void)applyWindowTheme {
    NSString *mode=[self chatAppearance];
    // nil restores AppKit inheritance, including automatic changes at sunset.
    NSAppearance *appearance=[mode isEqual:@"Dark"] ? [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua] :
        [mode isEqual:@"Light"] ? [NSAppearance appearanceNamed:NSAppearanceNameAqua] : nil;
    NSApp.appearance=appearance;
    // Apply the override to existing windows too. Clear it on all three
    // objects when returning to the Mac's automatic appearance.
    _window.appearance=appearance;
    _preferences.appearance=appearance;
    [self refreshAppearanceControls];
}
- (void)toggleDarkMode:(id)sender {
    BOOL dark=[[NSApp.effectiveAppearance bestMatchFromAppearancesWithNames:
        @[NSAppearanceNameAqua,NSAppearanceNameDarkAqua]] isEqual:NSAppearanceNameDarkAqua];
    [self setChatAppearance:dark ? @"Light" : @"Dark"];
}
- (void)chooseAppearance:(NSMenuItem *)sender { [self setChatAppearance:sender.representedObject]; }
- (void)addAppearanceChoicesTo:(NSMenu *)menu {
    NSArray *icons=@[@"circle.lefthalf.filled",@"sun.max",@"moon"];
    NSUInteger index=0;
    for (NSString *mode in @[@"System",@"Light",@"Dark"]) {
        NSString *label=MWL([mode isEqual:@"System"] ? @"Follow system" : mode);
        NSMenuItem *item=[menu addItemWithTitle:label action:@selector(chooseAppearance:) keyEquivalent:@""];
        item.target=self; item.representedObject=mode;
        item.image=MWSymbol(icons[index++],label,13);
        item.state=[[self chatAppearance] isEqual:mode]?NSControlStateValueOn:NSControlStateValueOff;
    }
}
- (void)showAppearanceMenu:(NSButton *)sender {
    if (_locked) return;
    NSMenu *menu=[NSMenu new];
    [self addAppearanceChoicesTo:menu];
    MWPop(menu,sender);
}
- (void)installMenu {
    NSMenu *bar=[NSMenu new];
    NSMenu *(^section)(NSString *)=^NSMenu *(NSString *title){
        NSMenuItem *item=[bar addItemWithTitle:title action:NULL keyEquivalent:@""];
        item.submenu=[[NSMenu alloc] initWithTitle:title]; return item.submenu;
    };
    NSMenu *app=section(@"macWhatsApp");
    [app addItemWithTitle:MWL(@"About macWhatsApp") action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    if (!_demo) [app addItemWithTitle:MWL(@"Check for Updates…") action:@selector(checkForUpdates:) keyEquivalent:@""].target=self;
    [app addItemWithTitle:MWL(@"Settings…") action:@selector(settings:) keyEquivalent:@","].target=self;
    [app addItemWithTitle:MWL(@"Lock macWhatsApp") action:@selector(lock:) keyEquivalent:@"L"].target=self;
    [app addItem:NSMenuItem.separatorItem];
    [app addItemWithTitle:MWL(@"Hide macWhatsApp") action:@selector(hide:) keyEquivalent:@"h"];
    [app addItemWithTitle:MWL(@"Quit macWhatsApp") action:@selector(terminate:) keyEquivalent:@"q"];
    NSMenu *file=section(MWL(@"File"));
    [file addItemWithTitle:MWL(@"New Chat…") action:@selector(newChat:) keyEquivalent:@"n"].target=self;
    [file addItemWithTitle:MWL(@"Attachments…") action:@selector(attachments:) keyEquivalent:@"u"].target=self;
    if (!_demo) [file addItemWithTitle:MWL(@"Import History from iPhone…") action:@selector(importPhone:) keyEquivalent:@""].target=self;
    if (!_demo) [file addItemWithTitle:@"Messages History…" action:@selector(messagesHistory:) keyEquivalent:@""].target=self;
    [file addItemWithTitle:MWL(@"Close") action:@selector(performClose:) keyEquivalent:@"w"];
    NSMenu *edit=section(MWLC(@"application menu",@"Edit"));
    [edit addItemWithTitle:MWL(@"Undo") action:@selector(undo:) keyEquivalent:@"z"];
    [edit addItemWithTitle:MWL(@"Redo") action:@selector(redo:) keyEquivalent:@"Z"];
    [edit addItem:NSMenuItem.separatorItem];
    [edit addItemWithTitle:MWL(@"Cut") action:@selector(cut:) keyEquivalent:@"x"];
    [edit addItemWithTitle:MWL(@"Copy") action:@selector(copy:) keyEquivalent:@"c"];
    [edit addItemWithTitle:MWL(@"Paste") action:@selector(paste:) keyEquivalent:@"v"];
    NSMenuItem *plain=[edit addItemWithTitle:MWL(@"Paste as Plain Text") action:@selector(pasteAsPlainText:) keyEquivalent:@"v"];
    plain.keyEquivalentModifierMask=NSEventModifierFlagCommand|NSEventModifierFlagShift|NSEventModifierFlagOption;
    NSMenuItem *alternate=[edit addItemWithTitle:MWL(@"Paste as Plain Text") action:@selector(pasteAsPlainText:) keyEquivalent:@"v"];
    alternate.keyEquivalentModifierMask=NSEventModifierFlagCommand|NSEventModifierFlagShift;
    alternate.hidden=YES; alternate.allowsKeyEquivalentWhenHidden=YES;
    [edit addItemWithTitle:MWL(@"Select All") action:@selector(selectAll:) keyEquivalent:@"a"];
    [edit addItem:NSMenuItem.separatorItem];
    [edit addItemWithTitle:MWL(@"Search Chats") action:@selector(find:) keyEquivalent:@"k"].target=self;
    NSMenuItem *find=[edit addItemWithTitle:MWL(@"Find in Chat") action:@selector(find:) keyEquivalent:@"f"]; find.tag=1; find.target=self;
    NSMenu *view=section(MWL(@"View"));
    NSMenuItem *toggle=[view addItemWithTitle:MWL(@"Toggle Dark Mode") action:@selector(toggleDarkMode:) keyEquivalent:@"d"];
    toggle.target=self;
    toggle.keyEquivalentModifierMask=NSEventModifierFlagCommand|NSEventModifierFlagShift;
    [view addItem:NSMenuItem.separatorItem];
    [self addAppearanceChoicesTo:view];
    NSMenu *format=section(MWL(@"Format"));
    [MWInput addFormatsToMenu:format target:self];
    NSMenu *chats=section(MWL(@"Chats"));
    if (!_demo) [chats addItemWithTitle:@"Messages Addresses…" action:@selector(messagesAddresses:) keyEquivalent:@""].target=self;
    [chats addItemWithTitle:MWL(@"Next Account") action:@selector(switchNext:) keyEquivalent:@"A"].target=self;
    for (NSInteger i=0;i<9;i++) {
        NSMenuItem *item=[chats addItemWithTitle:[NSString stringWithFormat:@"%@ %ld",MWL(@"Chat"),i+1] action:@selector(pickRow:) keyEquivalent:@(i+1).stringValue];
        item.target=self; item.tag=i;
    }
    for (NSInteger offset=-1;offset<=1;offset+=2) {
        unichar key=offset<0 ? NSUpArrowFunctionKey : NSDownArrowFunctionKey;
        NSMenuItem *item=[chats addItemWithTitle:offset<0?MWL(@"Previous Chat"):MWL(@"Next Chat") action:@selector(adjacent:) keyEquivalent:[NSString stringWithCharacters:&key length:1]];
        item.keyEquivalentModifierMask=NSEventModifierFlagOption; item.tag=offset; item.target=self;
    }
    [chats addItem:NSMenuItem.separatorItem];
    [chats addItemWithTitle:MWL(@"Focus the message input") action:@selector(focusInput:) keyEquivalent:@"l"].target=self;
    NSMenuItem *list=[chats addItemWithTitle:MWL(@"Go to the message list") action:@selector(focusHistory:) keyEquivalent:@"2"];
    list.keyEquivalentModifierMask=NSEventModifierFlagControl; list.target=self;
    [chats addItemWithTitle:MWL(@"Archive or unarchive the open chat") action:@selector(toggleArchive:) keyEquivalent:@"e"].target=self;
    [chats addItemWithTitle:MWL(@"Collapse or expand the chat list") action:@selector(toggleSidebar:) keyEquivalent:@"b"].target=self;
    NSArray *areas=@[@"Chats",@"Calls",@"Updates",@"Communities"];
    for (NSInteger i=0;i<4;i++) {
        NSMenuItem *area=[chats addItemWithTitle:MWL(areas[i]) action:@selector(jumpSection:) keyEquivalent:@(i+1).stringValue];
        area.target=self; area.tag=i; area.keyEquivalentModifierMask=NSEventModifierFlagCommand|NSEventModifierFlagShift;
    }
    for (NSString *symbol in @[@"[",@"]"]) {
        NSMenuItem *alt=[chats addItemWithTitle:MWL([symbol isEqual:@"["]?@"Previous Chat":@"Next Chat") action:@selector(adjacent:) keyEquivalent:symbol];
        alt.target=self; alt.tag=[symbol isEqual:@"["]?-1:1; alt.hidden=YES; alt.allowsKeyEquivalentWhenHidden=YES;
        alt.keyEquivalentModifierMask=NSEventModifierFlagCommand|NSEventModifierFlagShift;
    }
    [edit addItemWithTitle:MWL(@"Search chats") action:@selector(find:) keyEquivalent:@"F"].target=self;
    NSMenu *window=section(MWL(@"Window"));
    for (NSArray *item in @[@[@"Zoom in",@"+",@1],@[@"Zoom in",@"=",@1],@[@"Zoom out",@"-",@(-1)],@[@"Reset zoom",@"0",@0]]) {
        NSMenuItem *zoom=[window addItemWithTitle:MWL(item[0]) action:@selector(zoomChat:) keyEquivalent:item[1]];
        zoom.target=self; zoom.tag=[item[2] integerValue]; zoom.hidden=[item[1] isEqual:@"="]; zoom.allowsKeyEquivalentWhenHidden=YES;
    }
    [window addItemWithTitle:MWL(@"Keyboard shortcuts") action:@selector(showShortcuts:) keyEquivalent:@"/"].target=self;
    [window addItemWithTitle:MWL(@"Minimize") action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [window addItemWithTitle:MWL(@"Show Chats") action:@selector(showMain:) keyEquivalent:@""].target=self;
    NSApp.windowsMenu=window; NSApp.mainMenu=bar;
}
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (item.action==@selector(showMain:)) return YES;
    if (_locked) return NO;
    if (item.action==@selector(toggleDarkMode:)) return YES;
    if (item.action==@selector(chooseAppearance:)) {
        item.state=[item.representedObject isEqual:[self chatAppearance]] ? NSControlStateValueOn : NSControlStateValueOff;
        return YES;
    }
    if (item.action==@selector(settings:) || item.action==@selector(switchNext:)) return YES;
    if (!_cover.hidden || !_window.keyWindow) return NO;
    if (item.action==@selector(messagesHistory:)) return !_demo && _active.uid.length && !_window.attachedSheet;
    if (item.action==@selector(messagesAddresses:)) return !_demo && _store.selection && [_store.chats[_store.selection][@"kind"] isEqual:@"direct"] && !_window.attachedSheet;
    if (item.action==@selector(call:)) return _store.selection && _video.enabled;
    if (item.action==@selector(importPhone:)) return !_demo && !_phoneImport && [_store.me[@"id"] hasSuffix:@"@s.whatsapp.net"];
    if (item.action==@selector(toggleSidebar:)) return _store.selection && !(_window.firstResponder==_input && _input.selectedRange.length);
    if (item.action==@selector(focusInput:) || item.action==@selector(focusHistory:) || item.action==@selector(toggleArchive:)) return _store.selection!=nil;
    if (item.action==@selector(formatSelection:)) return _input.editable && _window.firstResponder==_input && !_input.hasMarkedText && _input.selectedRange.length;
    if (item.action==@selector(attachments:)) return _store.selection!=nil && _input.editable;
    if (item.action==@selector(pickRow:)) return item.tag>=0 && item.tag<_rows.count;
    return YES;
}
- (void)focusInput:(id)sender { if (!_locked && _input.editable) [_window makeFirstResponder:_input]; }
- (void)focusHistory:(id)sender { if (!_locked) [_transcript focusMessages]; }
- (void)jumpSection:(NSMenuItem *)item { if (!_locked && item.tag>=0 && item.tag<_nav.count) [self navigate:_nav[item.tag]]; }
- (void)toggleArchive:(id)sender {
    NSString *chat=_store.selection;
    if (!chat || _locked || !_store.chats[chat]) return;
    [self send:@{@"type":@"SetArchived",@"chat":chat,@"value":MWBool(![_store.chats[chat][@"archived"] boolValue])}];
}
- (void)updateSidebar {
    _sidebar.hidden=!_cover.hidden || (_collapsed && _store.selection && !_finding && !_store.search.length);
    _root.needsLayout=YES;
}
- (void)toggleSidebar:(id)sender {
    if (_locked || !_store.selection) return;
    if (_store.search.length || _finding) [self filter:@"All"];
    _collapsed=!_collapsed; [self updateSidebar];
}
- (void)applyZoom {
    if (!_zoom) _zoom=1;
    _window.minSize=NSMakeSize(870*_zoom,610*_zoom);
    NSSize size=_root.frame.size;
    _root.bounds=NSMakeRect(0,0,size.width/_zoom,size.height/_zoom);
    _root.needsLayout=YES;
}
- (void)zoomChat:(NSMenuItem *)sender {
    if (_locked) return;
    _zoom=sender.tag?MIN(1.5,MAX(.8,round((_zoom+.1*sender.tag)*10)/10)):1;
    [self applyZoom];
    if (!_demo) [Prefs setDouble:_zoom forKey:@"InterfaceZoom"];
}
- (void)showShortcuts:(id)sender {
    if (_locked) return;
    NSAlert *alert=[NSAlert new]; alert.messageText=MWL(@"Keyboard shortcuts");
    NSMutableArray *lines=[NSMutableArray array];
    for (NSArray *row in @[@[@"⌘K / ⇧⌘F",@"Search chats"],@[@"⌘F",@"Find in Chat"],@[@"⌘L",@"Focus the message input"],@[@"⌃2",@"Go to the message list"],@[@"⌘B",@"Collapse or expand the chat list"],@[@"⌘E",@"Archive or unarchive the open chat"],@[@"⌥↑ / ⌥↓",@"Previous / next chat"],@[@"⇧⌘1–4",@"Chats, calls, updates, communities"],@[@"R / E / C / F",@"Reply, react, copy, forward"],@[@"G",@"Go to the replied message (in the message list)"],@[@"⇧F10",@"Message menu (in the message list)"],@[@"⌘+ / ⌘− / ⌘0",@"Zoom in / out"],@[@"⇧⌘D",@"Toggle Dark Mode"],@[@"⇧⌘L",@"Lock macWhatsApp"]])
        [lines addObject:[NSString stringWithFormat:@"%@    %@",row[0],MWL(row[1])]];
    alert.informativeText=[lines componentsJoinedByString:@"\n\n"]; [alert runModal];
}
- (void)formatSelection:(NSMenuItem *)sender {
    if (_locked || !_store.selection || !_input.editable) return;
    [_input mwFormat:sender];
}
- (void)pickRow:(NSMenuItem *)sender {
    if (sender.tag<0 || sender.tag>=_rows.count || _locked) return;
    _table.searchCursor=0;
    MWRow *r=_rows[sender.tag]; [self showChat:r[@"chat"][@"id"] message:r[@"hit"][@"id"]];
    [_table scrollRowToVisible:[self sidebarRowForChatIndex:sender.tag]];
}
- (void)adjacent:(NSMenuItem *)sender {
    if (!_rows.count || _locked) return;
    NSInteger idx=-1;
    for (NSInteger i=0;i<_rows.count;i++) if ([_rows[i][@"chat"][@"id"] isEqual:_store.selection]) { idx=i; break; }
    _table.searchCursor=0;
    NSInteger row=idx<0 ? (sender.tag<0 ? (NSInteger)_rows.count-1 : 0) :
        (idx+sender.tag+(NSInteger)_rows.count)%(NSInteger)_rows.count;
    if (row<0) row=0;
    MWRow *r=_rows[row]; [self showChat:r[@"chat"][@"id"] message:r[@"hit"][@"id"]]; [_table scrollRowToVisible:[self sidebarRowForChatIndex:row]];
}
- (void)switchNext:(id)sender {
    if (_accounts.count<2 || _locked) return;
    [self activate:_accounts[([_accounts indexOfObject:_active]+1)%_accounts.count]];
}
- (void)showAccounts:(id)sender {
    if (_locked) return;
    NSMenu *menu=[NSMenu new];
    for (MWAccount *a in _accounts) {
        NSUInteger unread=0;
        for (MWRow *row in a.store.chats.allValues) if (![row[@"locked"] boolValue] && !MWMuted(row)) unread+=[row[@"unread"] unsignedIntegerValue];
        NSString *name=unread ? [NSString stringWithFormat:@"%@  ·  %lu %@",a.name,unread,MWL(@"unread")] : a.name;
        [menu addItem:MWCheck(name,a==_active,^{ [self activate:a]; })];
    }
    if (_accounts.count>1) {
        NSMutableArray *all=[NSMutableArray array];
        for (MWAccount *a in _accounts) for (MWRow *row in a.store.chats.allValues) {
            if ([row[@"locked"] boolValue] || [row[@"archived"] boolValue]) continue;
            if (![row[@"unread"] integerValue] && ![row[@"marked_unread"] boolValue]) continue;
            [all addObject:@{@"chat":row,@"account":a}];
        }
        [all sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"chat.last_activity" ascending:NO]]];
        NSMenu *unread=[NSMenu new];
        for (MWRow *row in all) {
            MWAccount *a=row[@"account"]; MWRow *chat=row[@"chat"];
            NSString *line=[NSString stringWithFormat:@"%@  ·  %@",MWName(chat),a.name];
            [unread addItem:MWItem(line,^{ [self activate:a]; [self showChat:chat[@"id"] message:nil]; })];
        }
        if (!all.count) [unread addItem:MWItem(MWL(@"All caught up"),nil)];
        [menu addItem:MWSubmenu(MWL(@"Unread across accounts"), unread)];
    }
    if (!_demo) {
        [menu addItem:NSMenuItem.separatorItem];
        [menu addItem:MWItem(MWL(@"Link another account"),^{[self createAccount];})];
        MWAccount *account=_active;
        if (account.store.me[@"id"]) [menu addItem:MWItem(MWL(@"Unlink this account…"),^{
            if (MWConfirm(MWL(@"Unlink this Mac?"),MWL(@"This ends the session and clears this account’s local message history and media cache."),MWL(@"Unlink"))) [account send:@{@"type":@"Unlink"}];
        })];
        if (_accounts.count>1 || account.store.me[@"id"]) [menu addItem:MWItem(MWL(@"Remove account and local data…"),^{
            if (MWConfirm(MWL(@"Remove this account?"),MWL(@"This removes this account’s local archive and downloaded media. You cannot undo this."),MWL(@"Delete")))
                [account send:@{@"type":@"RemoveAccount"}];
        })];
    }
    MWPop(menu,[sender isKindOfClass:NSView.class]?sender:_options);
}
- (void)startTray {
    if (_demo) return;
    if (!_tray) _tray=[NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
    _tray.button.image=MWSymbol(@"bubble.left.and.bubble.right",@"macWhatsApp",15); _tray.button.imagePosition=NSImageLeading;
    NSMenu *menu=[NSMenu new];
    [menu addItemWithTitle:MWL(@"Open macWhatsApp") action:@selector(showMain:) keyEquivalent:@""].target=self;
    [menu addItemWithTitle:MWL(@"Lock") action:@selector(lock:) keyEquivalent:@""].target=self;
    [menu addItem:NSMenuItem.separatorItem]; [menu addItemWithTitle:MWL(@"Quit") action:@selector(terminate:) keyEquivalent:@""];
    _tray.menu=menu;
}
- (void)updateBadge {
    if (_demo) return;
    NSUInteger n=0;
    if (!_locked) for (MWAccount *a in _accounts) for (MWRow *chat in a.store.chats.allValues)
        if (![chat[@"locked"] boolValue] && !MWMuted(chat) && ![chat[@"archived"] boolValue]) n+=[chat[@"unread"] unsignedIntegerValue];
    NSString *amount=n ? (n>999 ? @"999+" : @(n).stringValue) : @"";
    if (![_tray.button.title isEqual:amount]) { _tray.button.title=amount; NSApp.dockTile.badgeLabel=amount; }
}
- (void)clearNotificationsForAccount:(MWAccount *)account {
    if (_demo) return;
    NSString *uid=account.uid;
    UNUserNotificationCenter *center=UNUserNotificationCenter.currentNotificationCenter;
    [center getDeliveredNotificationsWithCompletionHandler:^(NSArray<UNNotification *> *items) {
        NSMutableArray *ids=[NSMutableArray array];
        for (UNNotification *item in items)
            if ([item.request.content.userInfo[@"uid"] isEqual:uid]) [ids addObject:item.request.identifier];
        if (ids.count) [center removeDeliveredNotificationsWithIdentifiers:ids];
    }];
}
- (void)removeReadNotifications:(MWRow *)event account:(MWAccount *)account {
    NSString *chat=event[@"chat"], *uid=account.uid;
    if (_demo || !chat.length || !uid.length) return;
    NSSet *ids=[NSSet setWithArray:event[@"ids"] ?: @[]];
    NSNumber *cutoff=event[@"read_through"];
    UNUserNotificationCenter *center=UNUserNotificationCenter.currentNotificationCenter;
    [center getDeliveredNotificationsWithCompletionHandler:^(NSArray<UNNotification *> *notes) {
        for (UNNotification *note in notes) {
            NSDictionary *data=note.request.content.userInfo;
            if (![data[@"uid"] isEqual:uid] || ![data[@"chat"] isEqual:chat]) continue;
            if ([ids containsObject:data[@"message"]] || (cutoff && data[@"timestamp"] && [data[@"timestamp"] compare:cutoff]!=NSOrderedDescending))
                [center removeDeliveredNotificationsWithIdentifiers:@[note.request.identifier]];
        }
    }];
}
- (void)notify:(MWRow *)event account:(MWAccount *)a {
    NSString *jid=event[@"chat"];
    if (!jid || _demo || !a.notifications || (a==_active && _window.keyWindow && [jid isEqual:_store.selection])) return;
    MWRow *c=a.store.chats[jid];
    if (!MWRecentNotification(c,event[@"message"],(long long)NSDate.date.timeIntervalSince1970) || MWMuted(c)) return;
    UNMutableNotificationContent *content=[UNMutableNotificationContent new];
    BOOL private=_locked || [Prefs boolForKey:@"HidePreviews"] || [Prefs boolForKey:@"LockApp"];
    content.title=private?@"macWhatsApp":MWName(c);
    content.body=private?MWL(@"New message"):MWText(event[@"message"]); content.sound=[self soundForEvent:event chat:c account:a];
    content.userInfo=@{@"uid":a.uid,@"chat":jid,@"message":event[@"message"][@"id"] ?: @"",@"timestamp":event[@"message"][@"timestamp"] ?: @0};
    [UNUserNotificationCenter.currentNotificationCenter addNotificationRequest:[UNNotificationRequest requestWithIdentifier:[a.uid stringByAppendingString:jid] content:content trigger:nil] withCompletionHandler:nil];
}
- (void)userNotificationCenter:(UNUserNotificationCenter *)center willPresentNotification:(UNNotification *)note withCompletionHandler:(void (^)(UNNotificationPresentationOptions))completion {
    completion(UNNotificationPresentationOptionBanner|UNNotificationPresentationOptionSound);
}
- (void)userNotificationCenter:(UNUserNotificationCenter *)center didReceiveNotificationResponse:(UNNotificationResponse *)response withCompletionHandler:(void (^)(void))completion {
    NSDictionary *target=response.notification.request.content.userInfo;
    dispatch_async(dispatch_get_main_queue(),^{
        [self showMain:nil];
        if (!self->_locked) for (MWAccount *account in self->_accounts) if ([account.uid isEqual:target[@"uid"]]) {
            [self activate:account]; [self showChat:target[@"chat"] message:target[@"message"]]; break;
        }
        completion();
    });
}
- (void)updateAppearance {
    [self applyWindowTheme];
    unsigned rgb=(unsigned)[Prefs integerForKey:@"Canvas"];
    _transcript.canvasColor=rgb?MWColor(rgb):NSColor.textBackgroundColor;
    [self refreshWallpaper];
    _transcript.accent=MWAccent(); _replyLabel.textColor=MWAccent(); _emptyIcon.contentTintColor=MWAccent();
    _send.needsDisplay=YES;
    if (_store) [self render];
}
- (void)authenticate:(NSString *)reason completion:(void (^)(void))block {
    if (_authenticating) return;
    if ([Prefs stringForKey:@"LockVerifier"].length && !_demo) {
        [self authenticatePassword:reason completion:block];
        return;
    }
    NSUInteger generation=_lockGeneration;
    LAContext *ctx=[LAContext new]; NSError *error=nil;
    if (![ctx canEvaluatePolicy:LAPolicyDeviceOwnerAuthentication error:&error]) {
        NSAlert *alert=[NSAlert alertWithError:error]; [alert runModal]; return;
    }
    _authenticating=YES;
    [ctx evaluatePolicy:LAPolicyDeviceOwnerAuthentication localizedReason:reason reply:^(BOOL success,NSError *failure){
        dispatch_async(dispatch_get_main_queue(), ^{ self->_authenticating=NO; if (success && generation==self->_lockGeneration) block(); });
    }];
}
- (void)lock:(id)sender {
    if (_locked) return;
    [self cancelPhoneImport];
    [self saveDraft]; [self parkAttachments]; [self resetComposer]; [_transcript stopPlayback];
    _lockGeneration++;
    [_soundPreview stop]; [_advanced close]; _advanced=nil;
    if (NSApp.modalWindow) [NSApp abortModal];
    if (_window.attachedSheet) [_window endSheet:_window.attachedSheet returnCode:NSModalResponseCancel];
    [MWAvatar purgeCache];
    [self resetMessagesSession];
    [_transcript showMessages:@[] chat:@""];
    [_muteExpiryTimer invalidate]; _muteExpiryTimer=nil;
    _locked=YES; [self dismissDetails]; _store.unlocked=NO; _filter=@"All"; _store.search=@""; _search.stringValue=@""; _finding=NO;
    [_preferences orderOut:nil]; _preferences=nil; _notice.hidden=YES; _shownChat=nil;
    [_window makeFirstResponder:nil]; _input.string=@"";
    for (MWAccount *a in _accounts) {
        [a.activity hide]; [a send:@{@"type":@"SetOnline",@"value":@NO}]; [a send:@{@"type":@"SetChatExportAllowed",@"value":@NO}];
    }
    if (!_demo) [UNUserNotificationCenter.currentNotificationCenter removeAllDeliveredNotifications];
    [self render];
}
- (void)unlock:(id)sender {
    [self authenticate:MWL(@"Unlock your messages") completion:^{
        self->_locked=NO; self->_lastInteraction=NSProcessInfo.processInfo.systemUptime; self->_root.needsLayout=YES;
        for (MWAccount *a in self->_accounts) {
            [a send:@{@"type":@"SetChatExportAllowed",@"value":@YES}];
            [a send:@{@"type":@"SetOnline",@"value":@YES}];
        }
        [self->_active.activity resume]; [self render]; [self read]; [self offerPhoneImport];
    }];
}
- (void)phoneLink:(id)sender {
    if (_locked) return;
    NSString *input=MWAsk(MWL(@"Link with a phone number"),MWL(@"Include your country code. Enter the code shown here in WhatsApp on your phone."),@"",MWL(@"Get code"));
    if (!input) return;
    NSString *number=MWPhone(input);
    if (!number) { [self toast:MWL(@"Use a valid number with country code")]; return; }
    [self send:@{@"type":@"PairWithPhone",@"item":number}];
}
- (void)retry:(id)sender {
    if ([_store.link[@"state"] isEqual:@"LoggedOut"]) [self send:@{@"type":@"Relink"}];
    else if ([@[@"KeyLost",@"Failed"] containsObject:_store.link[@"state"]]) {
        if (_active.engine) {
            [_active.engine stop];
            [_store apply:@{@"type":@"Link",@"state":@"Starting"}]; [self startEngine:_active]; [self render];
        }
    } else [self send:@{@"type":@"Reconnect"}];
}
- (void)applyLink {
    NSDictionary *link=_store.link; NSString *state=link[@"state"];
    BOOL pairing=[state isEqual:@"Unlinked"], ready=[state isEqual:@"Connected"] ||
        (([state isEqual:@"Connecting"] || [state isEqual:@"Disconnected"]) && (_store.chats.count || _store.me[@"id"]));
    BOOL show=_locked || !ready;
    _cover.hidden=!show;
    _rail.hidden=_conversation.hidden=show; [self updateSidebar];
    if (!show) {
        if (_cover.subviews.count) { _cover.place=nil; _cover.subviews=@[]; }
        return;
    }
    [_transcript stopPlayback]; [_window makeFirstResponder:nil];

    _cover.subviews=@[];
    BOOL locked=_locked;
    BOOL code=!locked && pairing && [link[@"pair_code"] length];
    BOOL requesting=!locked && pairing && !code && [link[@"pairing_phone"] length];
    BOOL qr=!locked && pairing && !code && !requesting && [link[@"modules"] count];
    BOOL wait=!locked && ([state isEqual:@"Starting"] || [state isEqual:@"Connecting"]);
    NSString *title=locked?MWL(@"macWhatsApp is locked"):pairing?MWL(@"Link this Mac"):wait?MWL(@"Connecting to WhatsApp…"):[state isEqual:@"LoggedOut"]?MWL(@"This Mac was unlinked"):MWL(@"Can’t connect");
    NSString *hint=locked?MWL(@"Use Touch ID or your Mac password to continue."):pairing?MWL(@"On your phone, open WhatsApp → Settings → Linked Devices → Link a Device."):link[@"reason"] ?: (wait?MWL(@"Your conversations will appear here."):MWL(@"Link again to access WhatsApp on this Mac."));
    if (locked && [Prefs stringForKey:@"LockVerifier"].length) hint=MWL(@"Enter your password to unlock macWhatsApp.");
    if (requesting) {
        title=MWL(@"Requesting a pairing code…");
        hint=MWL(@"Keep WhatsApp open on your phone.");
    } else if (code) {
        title=MWL(@"Enter this code on your phone");
        hint=MWL(@"In WhatsApp, choose Linked Devices → Link a Device → Link with phone number instead. Keep this code private.");
    } else if (!locked && pairing && !qr) {
        hint=MWL(@"Waiting for a QR code from WhatsApp. You can also link with your phone number.");
    }
    NSTextField *head=MWLabel(title,25,NSFontWeightBold); head.alignment=NSTextAlignmentCenter;
    NSTextField *body=[NSTextField wrappingLabelWithString:hint]; body.font=[NSFont systemFontOfSize:14]; body.alignment=NSTextAlignmentCenter; body.textColor=NSColor.secondaryLabelColor;
    NSImageView *picture=[NSImageView new];
    MWPairingCode *matrix=[MWPairingCode new];
    MWPane *paper=[MWPane new]; paper.fill=qr?NSColor.whiteColor:NSColor.clearColor; paper.radius=16;
    if (qr) {
        matrix.modules=link[@"modules"];
        [paper addSubview:matrix];
    } else {
        picture.image=MWSymbol(locked?@"lock.fill":(requesting || code)?@"iphone":@"bubble.left.and.bubble.right.fill",title,54);
        picture.imageScaling=NSImageScaleNone;
        picture.contentTintColor=MWAccent();
        [paper addSubview:picture];
    }
    NSTextField *token=MWLabel(code?link[@"pair_code"]:@"",34,NSFontWeightBold);
    token.font=[NSFont monospacedSystemFontOfSize:34 weight:NSFontWeightBold]; token.alignment=NSTextAlignmentCenter; token.hidden=!code;
    NSButton *go=[NSButton buttonWithTitle:locked?MWL(@"Unlock"):pairing?MWL(@"Link with phone number"):[state isEqual:@"LoggedOut"]?MWL(@"Link again"):MWL(@"Retry") target:self action:locked?@selector(unlock:):pairing?@selector(phoneLink:):@selector(retry:)];
    go.bezelStyle=NSBezelStyleRounded; go.controlSize=NSControlSizeLarge; go.hidden=wait || code || requesting;
    NSButton *other=[NSButton buttonWithTitle:MWL(@"Accounts") target:self action:@selector(showAccounts:)];
    other.hidden=locked || _accounts.count<2;
    NSTextField *foot=MWLabel(locked?@"":MWL(@"Unofficial client   ·   Linking may put your account at risk."),12,NSFontWeightRegular); foot.textColor=NSColor.secondaryLabelColor; foot.alignment=NSTextAlignmentCenter;
    _cover.subviews=@[paper,head,body,token,go,other,foot];
    _cover.place=^(CGFloat w, CGFloat h){
        CGFloat top=MAX(12,round((h-(qr?500:320))/2)), box=qr?286:92;
        paper.frame=NSMakeRect(round((w-box)/2),top,box,box); picture.frame=NSInsetRect(paper.bounds,qr?18:0,qr?18:0); matrix.frame=paper.bounds;
        CGFloat y=top+box+18;
        head.frame=NSMakeRect(20,y,w-40,36); body.frame=NSMakeRect((w-560)/2,y+46,560,55);
        token.frame=NSMakeRect(20,y+95,w-40,52); go.frame=NSMakeRect((w-224)/2,y+100,224,40);
        other.frame=NSMakeRect(w-115,15,100,30); foot.frame=NSMakeRect(20,h-42,w-40,22);
    };
    _cover.needsLayout=YES;
}
@end
