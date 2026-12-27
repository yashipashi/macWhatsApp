#import "MWApp.h"
#import "MWFonts.h"
#import "MWLocalization.h"
#import "MWPinnedGrid.h"

// Compiled only in the standalone, non-activating synthetic demo harness.
// Its defaults domain and working directory are isolated from the live app.
#define CHECK(expr) do { if (!(expr)) { fprintf(stderr, "Language window check failed at %d: %s\n",__LINE__,#expr); exit(1); } } while(0)

static NSPopUpButton *picker(NSView *view,NSString *identifier) {
    if ([view isKindOfClass:NSPopUpButton.class] && [view.identifier isEqual:identifier]) return (id)view;
    for (NSView *child in view.subviews) {
        NSPopUpButton *button=picker(child,identifier);
        if (button) return button;
    }
    return nil;
}

// Exercise the native manager and panel, but never order the panel onscreen.
@interface MWOffscreenFontPanel : NSFontPanel
@end
@implementation MWOffscreenFontPanel
- (void)orderWindow:(NSWindowOrderingMode)place relativeTo:(NSInteger)other {
    if (place==NSWindowOut) [super orderWindow:place relativeTo:other];
}
- (void)orderFront:(id)sender {}
- (void)makeKeyAndOrderFront:(id)sender {}
@end

static NSControl *fontControl(NSView *tab, NSString *identifier) {
    for (NSView *view in tab.subviews)
        if ([view.identifier isEqual:identifier] && [view isKindOfClass:NSControl.class]) return (id)view;
    return nil;
}
static void clickFont(NSView *tab, NSString *identifier) {
    NSControl *button=fontControl(tab,identifier);
    CHECK(button.enabled && [button sendAction:button.action to:button.target]);
}
static NSTabView *settingsTabs(NSWindow *window) {
    for (NSView *view in window.contentView.subviews)
        if ([view isKindOfClass:NSTabView.class]) return (id)view;
    return nil;
}

@interface MWApp (WindowShortcuts)
- (void)toggleSidebar:(id)item;
- (void)zoomChat:(NSMenuItem *)item;
- (BOOL)validateMenuItem:(NSMenuItem *)item;
- (void)setChatAppearance:(NSString *)choice;
- (NSString *)chatAppearance;
- (void)toggleDarkMode:(id)sender;
- (void)chooseAppearance:(NSMenuItem *)sender;
@end

static NSMenuItem *appearanceItem(NSMenu *menu,SEL action,NSString *choice) {
    for (NSMenuItem *item in menu.itemArray) {
        if (item.action==action && (!choice || [item.representedObject isEqual:choice])) return item;
        if (item.submenu) {
            NSMenuItem *nested=appearanceItem(item.submenu,action,choice);
            if (nested) return nested;
        }
    }
    return nil;
}

@implementation MWApp (LanguageWindowTests)
- (NSButton *)demoPin {
    CHECK(_pinnedCount==1 && [_rows.firstObject[@"chat"][@"pinned"] boolValue]);
    CHECK([self sidebarRowForChatIndex:0]==0 && [self sidebarRowForChatIndex:1]==1);
    CHECK([_table viewAtColumn:0 row:0 makeIfNecessary:YES]==_pinnedGrid);
    CHECK(_pinnedGrid.subviews.count==1+(_mutedGroupPin!=nil));
    NSButton *tile=nil;
    for (NSButton *item in _pinnedGrid.subviews)
        if ([item.accessibilityLabel isEqual:MWName(_rows.firstObject[@"chat"])]) tile=item;
    CHECK([tile isKindOfClass:NSButton.class] && tile.enabled && tile.action);
    CHECK([tile.accessibilityLabel isEqual:MWName(_rows.firstObject[@"chat"])]);
    return tile;
}

- (void)checkSidebarLayout {
    [_root layoutSubtreeIfNeeded];
    CHECK(_rail.superview==_root && _sidebar.superview==_root);
    NSRect rail=[_sidebar convertRect:_rail.bounds fromView:_rail];
    NSRect search=[_sidebar convertRect:_search.bounds fromView:_search];
    CHECK(!NSIsEmptyRect(rail) && NSContainsRect(_sidebar.bounds,rail));
    CHECK(!NSIsEmptyRect(search) && NSContainsRect(_sidebar.bounds,search));
    CHECK(!NSIntersectsRect(rail,search));
    CHECK((NSMinX(_rail.frame)>NSMinX(_conversation.frame))==MWRightToLeft());
}

- (void)exerciseAppearance {
    CHECK(_demo && [NSProcessInfo.processInfo.arguments containsObject:@"--ui-test"]);
    CHECK(![NSBundle.mainBundle.bundleIdentifier isEqual:@"org.macWhatsApp.native"]);
    id previous=[Prefs objectForKey:@"Appearance"];
    NSString *draft=_input.string.copy, *chat=_store.selection.copy;
    NSRange selected=[draft rangeOfString:@"שלום"];
    CHECK(selected.location!=NSNotFound && chat.length);
    _input.selectedRange=selected;
    NSArray *files=_files.copy;
    NSPopUpButton *popup=picker(_preferences.contentView,@"Appearance");
    CHECK(popup.numberOfItems==3);
    NSMenu *view=[NSApp.mainMenu itemWithTitle:MWL(@"View")].submenu;
    NSMenuItem *toggle=appearanceItem(view,@selector(toggleDarkMode:),nil);
    CHECK(toggle && !toggle.hidden && [self validateMenuItem:toggle]);
    NSEventModifierFlags modifiers=NSEventModifierFlagCommand|NSEventModifierFlagShift;
    CHECK([toggle.keyEquivalent.lowercaseString isEqual:@"d"] && toggle.keyEquivalentModifierMask==modifiers);
    [_root layoutSubtreeIfNeeded];
    NSButton *railButton=[self valueForKey:@"appearanceButton"];
    CHECK(railButton.superview==_rail && railButton.enabled && !railButton.hidden && railButton.action);
    CHECK(!NSIsEmptyRect(railButton.frame) && NSContainsRect(_rail.bounds,railButton.frame));
    NSArray *modes=@[@"System",@"Light",@"Dark"];
    void (^verify)(NSString *)=^(NSString *mode) {
        CHECK([[self chatAppearance] isEqual:mode] && [popup.selectedItem.representedObject isEqual:mode]);
        if ([mode isEqual:@"System"]) CHECK(NSApp.appearance==nil && !self->_window.appearance && !self->_preferences.appearance);
        else {
            NSAppearanceName expected=[mode isEqual:@"Dark"] ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua;
            CHECK([NSApp.appearance.name isEqual:expected]);
            NSArray *names=@[NSAppearanceNameAqua,NSAppearanceNameDarkAqua];
            CHECK([[NSApp.effectiveAppearance bestMatchFromAppearancesWithNames:names] isEqual:expected]);
            CHECK([[self->_root.effectiveAppearance bestMatchFromAppearancesWithNames:names] isEqual:expected]);
            CHECK([[self->_preferences.effectiveAppearance bestMatchFromAppearancesWithNames:names] isEqual:expected]);
        }
        for (NSString *candidate in modes) {
            NSMenuItem *item=appearanceItem(view,@selector(chooseAppearance:),candidate);
            CHECK(item && [self validateMenuItem:item]);
            CHECK(item.state==([mode isEqual:candidate] ? NSControlStateValueOn : NSControlStateValueOff));
        }
        CHECK([self->_input.string isEqual:draft] && NSEqualRanges(self->_input.selectedRange,selected));
        CHECK([self->_store.selection isEqual:chat] && [self->_files isEqual:files]);
    };
    [self setChatAppearance:@"System"];
    verify(@"System");
    for (NSString *mode in @[@"Light",@"Dark",@"System"]) {
        NSInteger index=[popup indexOfItemWithRepresentedObject:mode];
        CHECK(index>=0);
        [popup selectItemAtIndex:index];
        CHECK([popup sendAction:popup.action to:popup.target]);
        verify(mode);
    }
    NSMenuItem *dark=appearanceItem(view,@selector(chooseAppearance:),@"Dark");
    CHECK([NSApp sendAction:dark.action to:dark.target from:dark]);
    verify(@"Dark");
    // Dispatch entirely inside this test's menu, without posting a system keystroke.
    NSEvent *key=[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:modifiers
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:_preferences.windowNumber context:nil
        characters:@"D" charactersIgnoringModifiers:@"d" isARepeat:NO keyCode:2];
    CHECK([view performKeyEquivalent:key]);
    verify(@"Light");
    CHECK([view performKeyEquivalent:key]);
    verify(@"Dark");
    NSMenuItem *system=appearanceItem(view,@selector(chooseAppearance:),@"System");
    CHECK([NSApp sendAction:system.action to:system.target from:system]);
    verify(@"System");
    if (previous) [Prefs setObject:previous forKey:@"Appearance"];
    else [Prefs removeObjectForKey:@"Appearance"];
    [self updateAppearance];
    puts("PASS Settings and View appearance switching, dark mode shortcut, system reset and draft preservation");
}

- (void)exerciseFonts {
    CHECK(_demo && [NSProcessInfo.processInfo.arguments containsObject:@"--ui-test"]);
    CHECK(![NSBundle.mainBundle.bundleIdentifier isEqual:@"org.macWhatsApp.native"]);
    NSArray *roles=@[@"List",@"Message",@"Code"];
    NSMutableDictionary *old=[NSMutableDictionary dictionary];
    for (NSString *role in roles) {
        old[role]=[Prefs objectForKey:MWFontKey(role)];
        MWSetFont(role,nil);
    }
    [self applyChatFonts];
    [self settings:nil];
    NSTabView *tabs=settingsTabs(_preferences);
    [tabs selectTabViewItemWithIdentifier:@"Fonts"];
    CHECK([tabs.selectedTabViewItem.identifier isEqual:@"Fonts"]);
    NSView *tab=tabs.selectedTabViewItem.view;
    NSString *draft=_input.string.copy;
    NSRange selection=[draft rangeOfString:@"שלום"];
    CHECK(selection.location!=NSNotFound);
    _input.selectedRange=selection;
    NSFont *cascadia=[NSFont fontWithName:@"CascadiaMono-Regular" size:18];
    NSControl *preset=fontControl(tab,@"FontPresetCascadia18");
    CHECK((preset!=nil)==(cascadia!=nil));
    if (cascadia) {
        CHECK(!NSIntersectsRect(preset.frame,fontControl(tab,@"FontPresetMenlo18").frame));
        clickFont(tab,@"FontPresetCascadia18");
        for (NSString *role in roles) CHECK([MWCustomFont(role) isEqual:cascadia]);
        CHECK([_input.font isEqual:cascadia] && [_input.string isEqual:draft] && NSEqualRanges(_input.selectedRange,selection));
        puts("PASS Cascadia Mono Regular 18 for chat list, message, composer and code with Hebrew selection");
    }
    clickFont(tab,@"FontPresetMenlo18");
    NSFont *menlo=[NSFont fontWithName:@"Menlo-Regular" size:18];
    for (NSString *role in roles) {
        CHECK([MWCustomFont(role) isEqual:menlo]);
        NSControl *sample=fontControl(tab,[@"FontPreview" stringByAppendingString:role]);
        CHECK([sample.font isEqual:menlo] && NSContainsRect(tab.bounds,sample.frame));
        CHECK(fontControl(tab,[@"FontReset" stringByAppendingString:role]).enabled);
    }
    CHECK([_input.font isEqual:menlo] && [_input.string isEqual:draft] && NSEqualRanges(_input.selectedRange,selection));
    clickFont(tab,@"FontResetCode");
    CHECK(!MWHadCustomFont(@"Code") && !fontControl(tab,@"FontResetCode").enabled);
    CHECK([fontControl(tab,@"FontPreviewCode").font isEqual:MWCodeFont()]);
    CHECK([MWListFont() isEqual:menlo] && [MWMessageFont() isEqual:menlo]);

    [NSFontManager setFontPanelFactory:MWOffscreenFontPanel.class];
    NSFontManager *manager=NSFontManager.sharedFontManager;
    // Only the manager's factory accessor honors setFontPanelFactory:.
    NSFontPanel *panel=[manager fontPanel:YES];
    CHECK([panel isKindOfClass:MWOffscreenFontPanel.class] && panel==NSFontPanel.sharedFontPanel && !panel.visible);
    id originalTarget=manager.target;
    SEL originalAction=manager.action;
    // A second client of the shared manager must regain both its target
    // and its non-default action after the Fonts tab releases the panel.
    NSButton *priorClient=[NSButton new];
    manager.target=priorClient;
    manager.action=@selector(performClick:);
    clickFont(tab,@"FontSelectMessage");
    CHECK(manager.target==_preferences && manager.action==@selector(changeFont:));
    NSFontPanelModeMask modes=[(id<NSFontChanging>)manager.target validModesForFontPanel:panel];
    CHECK((modes&NSFontPanelModeMaskFace) && (modes&NSFontPanelModeMaskSize) && !(modes&NSFontPanelModeMaskAllEffects));
    NSMenuItem *larger=[NSMenuItem new];
    larger.tag=NSSizeUpFontAction;
    [manager modifyFont:larger];
    CHECK(MWMessageFont().pointSize>18 && [_input.font isEqual:MWMessageFont()]);
    CHECK([fontControl(tab,@"FontPreviewMessage").font isEqual:MWMessageFont()]);
    CHECK([MWListFont() isEqual:menlo] && !MWHadCustomFont(@"Code"));
    [tabs selectTabViewItemWithIdentifier:@"General"];
    CHECK(manager.target==priorClient && manager.action==@selector(performClick:));
    [tabs selectTabViewItemWithIdentifier:@"Fonts"];
    clickFont(tab,@"FontSelectMessage");
    clickFont(tab,@"FontSelectList");
    NSMenuItem *bold=[NSMenuItem new];
    bold.tag=NSBoldFontMask;
    [manager addFontTrait:bold];
    CHECK(([manager traitsOfFont:MWListFont()]&NSBoldFontMask) && MWListFont().pointSize==18);
    CHECK(MWMessageFont().pointSize>18 && !MWHadCustomFont(@"Code"));
    [NSNotificationCenter.defaultCenter postNotificationName:NSWindowWillCloseNotification object:panel];
    CHECK(manager.target==priorClient && manager.action==@selector(performClick:));
    clickFont(tab,@"FontSelectCode");
    CGFloat defaultSize=MWCodeFont().pointSize;
    [manager modifyFont:larger];
    CHECK(MWCodeFont().pointSize>defaultSize && [fontControl(tab,@"FontPreviewCode").font isEqual:MWCodeFont()]);
    [_preferences orderOut:nil];
    CHECK(!panel.visible && manager.target==priorClient && manager.action==@selector(performClick:));
    [self settings:nil];
    clickFont(tab,@"FontResetList");
    clickFont(tab,@"FontResetMessage");
    CHECK(!MWHadCustomFont(@"List") && !MWHadCustomFont(@"Message") && MWHadCustomFont(@"Code"));
    CHECK([_input.font isEqual:MWMessageFont()]);
    clickFont(tab,@"FontSelectList");
    [_preferences close];
    CHECK(!panel.visible && manager.target==priorClient && manager.action==@selector(performClick:));
    manager.target=originalTarget;
    manager.action=originalAction;
    CHECK([_input.string isEqual:draft] && NSEqualRanges(_input.selectedRange,selection));
    for (NSString *role in roles) {
        if (old[role]) [Prefs setObject:old[role] forKey:MWFontKey(role)];
        else MWSetFont(role,nil);
    }
    [self applyChatFonts];
    [tabs selectTabViewItemWithIdentifier:@"General"];
    puts("PASS font presets, previews, reset, native size and weight actions, panel routing and draft selection");
}
- (void)checkInputScrolling {
    NSFont *saved=_input.font;
    NSScrollerStyle style=_entry.scrollerStyle;
    NSFont *mono=[NSFont fontWithName:@"CascadiaMono-Regular" size:18] ?: [NSFont fontWithName:@"Menlo-Regular" size:18];
    for (NSFont *font in @[saved,mono,[NSFont systemFontOfSize:32]]) {
        _input.font=font;
        for (NSNumber *kind in @[@(NSScrollerStyleOverlay),@(NSScrollerStyleLegacy)]) {
            _entry.scrollerStyle=kind.integerValue;
            for (NSString *text in @[@"",@"Hello",@"שלום 👋",@"One\n",@"Two\nlines"]) {
                [self setComposerText:text]; [_root layoutSubtreeIfNeeded];
                CHECK(!_entry.hasVerticalScroller && NSMinY(_entry.contentView.bounds)==0);
                CHECK(NSHeight(_input.frame)<=NSHeight(_entry.contentView.bounds)+.5);
                if ([text containsString:@"\n"]) CHECK(NSHeight(_entry.frame)>[font boundingRectForFont].size.height);
            }
            NSString *longDraft=[@"" stringByPaddingToLength:960 withString:@"English and עברית\n" startingAtIndex:0];
            [self setComposerText:longDraft]; [_root layoutSubtreeIfNeeded];
            CHECK(_entry.hasVerticalScroller && NSHeight(_entry.frame)==132);
            CHECK(NSHeight(_input.frame)>NSHeight(_entry.frame));
            [_input scrollRangeToVisible:NSMakeRange(_input.string.length,0)];
            CHECK(NSMinY(_entry.contentView.bounds)>0);
            [self setComposerText:@""]; [_root layoutSubtreeIfNeeded];
            CHECK(!_entry.hasVerticalScroller && NSMinY(_entry.contentView.bounds)==0);
        }
    }
    _input.font=saved;
    _entry.scrollerStyle=style;
    puts("PASS composer expands without an empty scrollbar, scrolls long drafts and resets after clearing");
}
- (void)exercise {
    [self checkInputScrolling];
    NSString *prior=[Prefs stringForKey:@"InterfaceLanguage"];
    [self setComposerText:@""];
    CHECK(_input.editable && !_placeholder.hidden && [_placeholder.stringValue isEqual:@"WhatsApp"]);
    [self setComposerText:@"Subject\nשלום עולם"];
    CHECK(_placeholder.hidden);
    NSString *chat=_store.selection.copy;
    CHECK(_rows.count>1);
    [self toggleSidebar:nil]; [_root layoutSubtreeIfNeeded];
    CHECK(_sidebar.hidden && NSWidth(_conversation.frame)>NSWidth(_root.bounds)-80);
    [self toggleSidebar:nil]; [_root layoutSubtreeIfNeeded]; CHECK(!_sidebar.hidden);
    NSMenuItem *zoom=[NSMenuItem new]; zoom.tag=1;
    CGFloat before=NSWidth(_root.bounds);
    [self zoomChat:zoom]; [_root layoutSubtreeIfNeeded]; CHECK(NSWidth(_root.bounds)<before);
    [self checkSidebarLayout];
    zoom.tag=0; [self zoomChat:zoom]; [_root layoutSubtreeIfNeeded]; CHECK(fabs(before-NSWidth(_root.bounds))<.01);
    CHECK([chat isEqual:_rows.firstObject[@"chat"][@"id"]] && [self demoPin].accessibilitySelected);
    NSTextView *editor=[NSTextView new];
    CHECK([self control:_search textView:editor doCommandBySelector:@selector(moveDown:)]);
    CHECK(_table.searchCursor==1 && [_store.selection isEqual:chat]);
    CHECK([self control:_search textView:editor doCommandBySelector:@selector(moveDown:)]);
    CHECK(_table.searchCursor==2 && [_store.selection isEqual:chat]);
    CHECK([self control:_search textView:editor doCommandBySelector:@selector(moveUp:)]);
    CHECK(_table.searchCursor==1 && [_store.selection isEqual:chat]);
    // Confirm a different chat, then return by clicking the tile in row zero.
    CHECK([self control:_search textView:editor doCommandBySelector:@selector(moveDown:)]);
    NSString *dest=_rows[1][@"chat"][@"id"];
    CHECK(_table.searchCursor==2 && ![dest isEqual:chat]);
    CHECK([self control:_search textView:editor doCommandBySelector:@selector(insertNewline:)]);
    CHECK([_store.selection isEqual:dest] && !_table.searchCursor);
    NSButton *pin=[self demoPin];
    CHECK(!pin.accessibilitySelected && [pin sendAction:pin.action to:pin.target]);
    CHECK([_store.selection isEqual:chat] && [self demoPin].accessibilitySelected && !_table.searchCursor);
    [self setComposerText:@"Subject\nשלום עולם"];
    puts("PASS sidebar layout and zoom, pinned grid selection, arrow navigation and explicit result opening");
    NSArray *pending=@[[NSURL fileURLWithPath:@"/synthetic/language-test.png"]];
    _files=pending;
    [self exerciseFonts];
    [self settings:nil];
    [self exerciseAppearance];
    for (NSString *language in @[@"he",@"ar",@"pl",@"de",@"zh-Hant",@"en"]) {
        NSPopUpButton *p=picker(_preferences.contentView,@"InterfaceLanguage");
        CHECK(p && p.numberOfItems==21);
        [p selectItemAtIndex:1+[MWLanguageCodes() indexOfObject:language]];
        CHECK([p sendAction:p.action to:p.target]);
        CHECK([MWLanguage() isEqual:language]);
        if ([language isEqual:@"he"]) {
            NSTabView *tabs=settingsTabs(_preferences);
            [tabs selectTabViewItemWithIdentifier:@"Fonts"];
            CHECK([tabs.selectedTabViewItem.label isEqual:@"גופנים"]);
            CHECK([fontControl(tabs.selectedTabViewItem.view,@"FontResetCode").accessibilityLabel isEqual:@"איפוס גופן קוד"]);
            [tabs selectTabViewItemWithIdentifier:@"General"];
        }
        CHECK([_preferences.title isEqual:MWL(@"Settings")]);
        CHECK([_input.string isEqual:@"Subject\nשלום עולם"]);
        CHECK([_store.selection isEqual:chat]);
        CHECK([_files isEqual:pending]);
        CHECK([NSApp.mainMenu.itemArray[1].title isEqual:MWL(@"File")]);
        CHECK(appearanceItem(NSApp.mainMenu,@selector(showMain:),nil).target==self);
        CHECK(appearanceItem(NSApp.mainMenu,@selector(lock:),nil).target==self);
        CHECK(appearanceItem(NSApp.mainMenu,@selector(terminate:),nil));
        CHECK([_heading.stringValue isEqual:MWL(@"Chats")]);
        CHECK([_search.placeholderString isEqual:MWL(@"Search chats")]);
        CHECK([_search.accessibilityLabel isEqual:MWL(@"Search chats")]);
        CHECK([_chatSearch.placeholderString isEqual:MWL(@"Find in Chat")]);
        NSArray *filters=@[@"All",@"Unread",@"Favorites",@"Groups"];
        CHECK(_chips.count==filters.count);
        for (NSUInteger i=0;i<filters.count;i++) {
            NSMenuItem *item=_chips[i];
            CHECK([item isKindOfClass:NSMenuItem.class] && item.target==self && item.action);
            CHECK([item.identifier isEqual:filters[i]] && [item.title isEqual:MWL(filters[i])]);
        }
        [self checkSidebarLayout];
        CHECK(picker(_preferences.contentView,@"Appearance").selectedItem.representedObject!=nil);
        [self advancedSettings:nil];
        CHECK([_advanced.title isEqual:MWL(@"Advanced")]);
        CHECK(![_advanced.contentView viewWithTag:744].hidden);
        CHECK(!_passwordSet.enabled && !_passwordRemove.enabled && !_idleChoice.enabled);
        for (NSView *control in _advanced.contentView.subviews)
            CHECK(NSContainsRect(_advanced.contentView.bounds,control.frame));
        [_advanced close];
        CHECK([NSApp sendAction:_chips[1].action to:self from:_chips[1]]);
        CHECK([_filter isEqual:@"Unread"]);
        CHECK([NSApp sendAction:_chips[0].action to:self from:_chips[0]]);
        CHECK([_filter isEqual:@"All"]);
    }
    if (prior) [Prefs setObject:prior forKey:@"InterfaceLanguage"];
    else [Prefs removeObjectForKey:@"InterfaceLanguage"];
    _files=nil;
    [_preferences close];
    NSString *privateID=@"private@example.invalid";
    [_store apply:@{@"type":@"ChatUpdated",@"item":@{@"id":privateID,@"name":@"Private",@"locked":@YES,@"kind":@"direct"}}];
    _store.unlocked=YES;
    [self filter:@"Locked"];
    [self showChat:privateID message:nil];
    CHECK([_store.selection isEqual:privateID]);
    [self setComposerText:@"Hidden sample"];
    [self windowWillClose:[NSNotification notificationWithName:NSWindowWillCloseNotification object:_window]];
    CHECK(!_store.unlocked && ![_store visible:privateID] && !_store.selection && !_shownChat);
    CHECK(!_input.string.length && [_filter isEqual:@"All"]);
    puts("PASS Advanced control layout and locked folder concealment on close");
    puts("PASS language picker, locale changes, RTL layout, menu and filter identity, draft and attachment preservation");
    exit(0);
}
@end
