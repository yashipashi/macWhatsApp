#import "MWApp.h"
#import "MWFonts.h"
#import "MWLocalization.h"
#import "MWVoiceSettings.h"
#import "MWAppleSpeech.h"
#import "MWWhisper.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <ServiceManagement/ServiceManagement.h>

// The settings window belongs to one account. MWApp discards it on account switch.
@interface MWSettingsWindow : NSWindow <NSFontChanging,NSTabViewDelegate,NSWindowDelegate>
@property BOOL requestingPrivacy;
@property NSPopUpButton *theme;
@property NSTextField *profileName, *about, *notice, *location;
@property NSTextField *voiceStatus;
@property (weak) NSSecureTextField *voiceKeyField;
@property NSSecureTextField *proxy;
@property NSButton *login,*lockOnLaunch;
@property (weak) MWApp *owner;
@property NSArray<NSString *> *fontRoles;
@property NSArray<NSTextField *> *fontPreviews,*fontDescriptions;
@property NSArray<NSButton *> *fontResets;
@property NSString *editingFont;
@property (weak) id previousFontTarget;
@property SEL previousFontAction;
- (void)addFontsTo:(NSTabView *)tabs;
@end

static void put(NSView *parent, NSView *child, CGFloat x, CGFloat y, CGFloat w, CGFloat h) {
    if (MWRightToLeft()) {
        x=NSWidth(parent.bounds)-x-w;
        child.userInterfaceLayoutDirection=NSUserInterfaceLayoutDirectionRightToLeft;
        if ([child isKindOfClass:NSTextField.class] && ![(NSTextField *)child isEditable])
            [(NSTextField *)child setAlignment:NSTextAlignmentRight];
    }
    child.frame=NSMakeRect(x,y,w,h);
    [parent addSubview:child];
}
static void title(NSView *v, NSString *s, CGFloat y) {
    put(v,MWLabel(MWL(s),15,NSFontWeightSemibold),20,y,472,24);
}
static void hint(NSView *v, NSString *s, CGFloat y) {
    NSTextField *text=[NSTextField wrappingLabelWithString:MWL(s)];
    text.font=[NSFont systemFontOfSize:12];
    text.textColor=NSColor.secondaryLabelColor;
    put(v,text,20,y,472,40);
}
static NSView *tab(NSTabView *tabs,NSString *name) {
    NSTabViewItem *item=[[NSTabViewItem alloc] initWithIdentifier:name];
    item.label=MWL(name);
    item.view=[[NSView alloc] initWithFrame:NSMakeRect(0,0,514,364)];
    [tabs addTabViewItem:item];
    return item.view;
}
static NSButton *action(NSView *v,NSString *label,id target,SEL sel,CGFloat x,CGFloat y,CGFloat width) {
    NSButton *b=[NSButton buttonWithTitle:MWL(label) target:target action:sel];
    b.toolTip=b.title; b.lineBreakMode=NSLineBreakByTruncatingTail;
    put(v,b,x,y,width,32);
    return b;
}
static NSButton *check(NSView *v,NSString *label,NSString *key,BOOL on,id target,CGFloat y) {
    NSButton *b=[NSButton checkboxWithTitle:MWL(label) target:target action:@selector(preferenceToggle:)];
    b.identifier=key;
    b.state=on?NSControlStateValueOn:NSControlStateValueOff;
    put(v,b,21,y,468,24);
    return b;
}
static NSPopUpButton *popup(NSView *v,NSString *caption,NSArray *options,CGFloat y) {
    put(v,MWLabel(MWL(caption),13,NSFontWeightRegular),21,y+3,171,22);
    NSPopUpButton *p=[[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    for (NSString *option in options) {
        NSMenuItem *item=[p.menu addItemWithTitle:MWL(option) action:NULL keyEquivalent:@""];
        item.representedObject=option;
    }
    p.accessibilityLabel=MWL(caption);
    put(v,p,201,y,284,29);
    return p;
}

@interface MWVoiceForm : NSView
@property NSButton *enableButton, *downloadButton;
@property NSPopUpButton *mode, *language, *model;
@property (copy) NSString *modelPath;
@property (copy) NSArray<NSString *> *appleLocales;
@property NSTextField *modelLabel, *modelStatus, *downloadHelp;
@property NSSecureTextField *keyField;
@property NSTextField *explanation, *keyLabel, *languageLabel;
@end

@implementation MWVoiceForm
- (void)updateLanguageOptions {
    NSString *current=_language.selectedItem.representedObject;
    NSArray *locales=_mode.selectedTag==MWVoiceWhisperOnly ? MWWhisperLanguages() : _appleLocales;
    NSLocale *display=[NSLocale localeWithLocaleIdentifier:MWLanguage()];
    NSMutableDictionary *options=[NSMutableDictionary dictionary];
    for (NSString *value in [locales ?: @[] arrayByAddingObject:current]) {
        NSString *code=[value stringByReplacingOccurrencesOfString:@"_" withString:@"-"];
        options[code]=[display localizedStringForLocaleIdentifier:code] ?: code;
    }
    [_language removeAllItems];
    for (NSString *code in [options keysSortedByValueUsingSelector:@selector(localizedStandardCompare:)])
        [_language.menu addItemWithTitle:options[code] action:NULL keyEquivalent:@""].representedObject=code;
    [_language selectItemAtIndex:[_language indexOfItemWithRepresentedObject:current]];
    _language.enabled=_mode.selectedTag!=MWVoiceOpenAIOnly && _language.numberOfItems>1;
}
- (void)updateModel {
    BOOL whisper=_mode.selectedTag==MWVoiceWhisperOnly, cloudOnly=_mode.selectedTag==MWVoiceOpenAIOnly;
    NSString *automatic=MWWhisperResolvedModel(nil);
    NSString *title=automatic ? [NSString stringWithFormat:@"%@ · %@",MWL(@"Automatic"),automatic.lastPathComponent] : MWL(@"Automatic");
    [_model removeAllItems];
    [_model addItemWithTitle:title];
    if (whisper && _modelPath.length) [_model addItemWithTitle:_modelPath.lastPathComponent];
    [_model.menu addItem:NSMenuItem.separatorItem];
    [_model.menu addItemWithTitle:MWL(@"Choose Model…") action:NULL keyEquivalent:@""].tag=1;
    [_model selectItemAtIndex:whisper && _modelPath.length ? 1 : 0];
    _model.toolTip=whisper && _modelPath.length ? _modelPath : automatic;
    _model.enabled=whisper;
    _modelLabel.textColor=cloudOnly ? NSColor.disabledControlTextColor : NSColor.labelColor;
    _modelStatus.hidden=cloudOnly;
    if (!MWWhisperInstalled())
        _modelStatus.stringValue=MWL(@"Whisper is unavailable in this build.");
    else if (!automatic)
        _modelStatus.stringValue=MWL(@"The built-in multilingual Whisper model is unavailable.");
    else if (whisper && _modelPath.length && !MWWhisperResolvedModel(_modelPath))
        _modelStatus.stringValue=MWL(@"The selected model is unavailable. Choose another model or Automatic.");
    else if (whisper && _modelPath.length)
        _modelStatus.stringValue=MWL(@"The built-in model detects the language. Your model transcribes the audio.");
    else
        _modelStatus.stringValue=MWL(@"Whisper detects the spoken language on this Mac.");
}
- (void)modelChanged:(NSPopUpButton *)sender {
    if (sender.selectedTag!=1) {
        if (!sender.indexOfSelectedItem) _modelPath=nil;
        [self updateModel];
        return;
    }
    [self updateModel];
    NSOpenPanel *panel=NSOpenPanel.openPanel;
    panel.allowedContentTypes=@[[UTType typeWithFilenameExtension:@"bin"]];
    panel.message=MWL(@"Choose a trusted whisper.cpp model such as ggml-small.bin for local transcription.");
    panel.prompt=MWL(@"Use Model");
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse result) {
        if (result!=NSModalResponseOK || !self.window.visible) return;
        if (!panel.URL.isFileURL || !MWWhisperResolvedModel(panel.URL.path)) {
            self.modelStatus.stringValue=MWL(@"Choose a readable whisper.cpp model with a .bin extension.");
            return;
        }
        self.modelPath=panel.URL.path;
        [self updateModel];
    }];
}
- (void)modeChanged:(id)sender {
    MWVoiceMode mode=_mode.selectedTag;
    BOOL cloud=MWVoiceModeUsesCloud(mode), apple=MWVoiceModeUsesApple(mode);
    _keyField.enabled=cloud;
    _keyLabel.textColor=cloud ? NSColor.labelColor : NSColor.disabledControlTextColor;
    _languageLabel.textColor=mode==MWVoiceOpenAIOnly ? NSColor.disabledControlTextColor : NSColor.labelColor;
    _downloadButton.enabled=apple;
    _downloadHelp.textColor=apple ? NSColor.secondaryLabelColor : NSColor.disabledControlTextColor;
    if (mode==MWVoiceWhisperOnly)
        _explanation.stringValue=MWL(@"Whisper transcribes on this Mac. Audio and nearby chat text stay on your device. No API key is needed.");
    else if (mode==MWVoiceAppleOnly)
        _explanation.stringValue=MWL(@"Apple transcribes on this Mac. Audio and nearby chat text stay on your device. No API key is needed.");
    else if (apple)
        _explanation.stringValue=MWL(@"OpenAI receives audio first. API charges may recur after restart. If it fails, Apple transcribes on this Mac.");
    else
        _explanation.stringValue=MWL(@"Each note goes to OpenAI. API charges may apply again if you view a note after quitting the app.");
    [self updateLanguageOptions];
    [self updateModel];
}
- (instancetype)initWithUID:(NSString *)uid linkedID:(NSString *)linkedID {
    if (!(self=[super initWithFrame:NSMakeRect(0,0,410,300)])) return nil;
    _enableButton=[NSButton checkboxWithTitle:MWL(@"Transcribe voice notes for this account") target:nil action:NULL];
    _enableButton.state=MWVoiceEnabled(uid,linkedID) ? NSControlStateValueOn : NSControlStateValueOff;
    put(self,_enableButton,0,276,410,24);
    put(self,MWLabel(MWL(@"Transcription"),13,NSFontWeightRegular),0,245,123,21);
    _mode=[[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    _mode.accessibilityLabel=MWL(@"Transcription");
    if (@available(macOS 26.0,*)) {
        [_mode.menu addItemWithTitle:MWL(@"OpenAI with Apple fallback") action:NULL keyEquivalent:@""].tag=MWVoiceOpenAIThenApple;
        [_mode.menu addItemWithTitle:MWL(@"Apple (on device)") action:NULL keyEquivalent:@""].tag=MWVoiceAppleOnly;
    }
    [_mode.menu addItemWithTitle:MWL(@"Whisper (on device)") action:NULL keyEquivalent:@""].tag=MWVoiceWhisperOnly;
    [_mode.menu addItemWithTitle:MWL(@"OpenAI only") action:NULL keyEquivalent:@""].tag=MWVoiceOpenAIOnly;
    [_mode selectItemWithTag:MWVoiceModeForAccount(uid,linkedID)];
    _mode.enabled=_mode.numberOfItems>1;
    _mode.target=self;
    _mode.action=@selector(modeChanged:);
    put(self,_mode,126,242,284,28);
    _explanation=[NSTextField wrappingLabelWithString:@""];
    _explanation.font=[NSFont systemFontOfSize:12];
    _explanation.textColor=NSColor.secondaryLabelColor;
    put(self,_explanation,0,190,410,48);
    _keyLabel=MWLabel(MWL(@"OpenAI API key"),13,NSFontWeightRegular);
    put(self,_keyLabel,0,164,123,21);
    _keyField=[NSSecureTextField new];
    _keyField.placeholderString=MWVoiceHasSavedKey(uid,linkedID) ?
        MWL(@"Leave blank to use the saved key") : MWL(@"Enter a key to save in Keychain");
    _keyField.accessibilityLabel=_keyLabel.stringValue;
    put(self,_keyField,128,161,280,27);
    _keyField.baseWritingDirection=NSWritingDirectionLeftToRight;
    _languageLabel=MWLabel(MWL(@"Fallback language"),13,NSFontWeightRegular);
    put(self,_languageLabel,0,129,123,21);
    _language=[[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    _language.accessibilityLabel=_languageLabel.stringValue;
    put(self,_language,126,126,284,28);
    NSString *current=[MWVoiceLocale(uid,linkedID) stringByReplacingOccurrencesOfString:@"_" withString:@"-"];
    [_language.menu addItemWithTitle:current action:NULL keyEquivalent:@""].representedObject=current;
    [_language selectItemAtIndex:0];
    _modelLabel=MWLabel(MWL(@"Whisper model"),13,NSFontWeightRegular);
    put(self,_modelLabel,0,94,123,21);
    _modelPath=MWVoiceWhisperModel(uid,linkedID);
    _model=[[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    _model.accessibilityLabel=_modelLabel.stringValue;
    _model.target=self;
    _model.action=@selector(modelChanged:);
    put(self,_model,126,91,284,28);
    _modelStatus=[NSTextField wrappingLabelWithString:@""];
    _modelStatus.font=[NSFont systemFontOfSize:12];
    _modelStatus.textColor=NSColor.secondaryLabelColor;
    put(self,_modelStatus,0,55,410,33);
    if (@available(macOS 26.0,*)) {
        _downloadButton=[NSButton checkboxWithTitle:MWL(@"Let macOS download Apple speech models as needed") target:nil action:NULL];
        _downloadButton.state=MWVoiceAllowsModelDownload(uid,linkedID) ? NSControlStateValueOn : NSControlStateValueOff;
        put(self,_downloadButton,0,30,410,24);
        _downloadHelp=MWLabel(MWL(@"Leave this off to use only Apple models installed on this Mac."),12,NSFontWeightRegular);
        put(self,_downloadHelp,0,7,410,21);
        __weak typeof(self) weak=self;
        [MWAppleSpeech locales:^(NSArray<NSString *> *identifiers) {
            MWVoiceForm *form=weak;
            if (!form) return;
            if (!identifiers.count)
                form.downloadHelp.stringValue=MWL(@"Apple Speech is unavailable on this Mac. Try again later.");
            form.appleLocales=identifiers;
            if (MWVoiceModeUsesApple(form.mode.selectedTag)) [form updateLanguageOptions];
        }];
    } else {
        NSTextField *help=MWLabel(MWL(@"Apple transcription requires macOS 26 or later."),12,NSFontWeightRegular);
        help.textColor=NSColor.secondaryLabelColor;
        put(self,help,0,30,410,21);
    }
    [self modeChanged:nil];
    return self;
}
@end

static NSArray *colors(BOOL canvas) {
    return canvas ? @[@0,@0xE6F2EB,@0xF6F0E6,@0xE8EEF8,@0x252B32,@0x142A27] :
                    @[@0,@0x007A62,@0x2563C8,@0x8152BD,@0xC74368,@0xA85C13];
}

static NSFont *fontForRole(NSString *role) {
    if ([role isEqual:@"List"]) return MWListFont();
    if ([role isEqual:@"Message"]) return MWMessageFont();
    return MWCodeFont();
}
static CGFloat fontRowCenter(NSUInteger row) { return 262-76*row; }

@implementation MWSettingsWindow
- (void)refreshFonts {
    for (NSUInteger i=0;i<_fontRoles.count;i++) {
        NSFont *font=fontForRole(_fontRoles[i]);
        // Variable fonts can repeat the style in the localized display name.
        NSString *name=font.displayName ?: font.fontName;
        if ([font.fontName isEqual:@"CascadiaMono-Regular"]) name=@"Cascadia Mono Regular";
        NSString *description=[NSString stringWithFormat:@"%@ %g",name,font.pointSize];
        _fontDescriptions[i].stringValue=description;
        _fontDescriptions[i].toolTip=description;
        NSTextField *preview=_fontPreviews[i];
        preview.font=font;
        preview.toolTip=description;
        NSRect frame=preview.frame;
        frame.size.height=MIN(54,ceil(preview.intrinsicContentSize.height));
        frame.origin.y=round(fontRowCenter(i)-frame.size.height/2);
        preview.frame=frame;
        _fontResets[i].enabled=MWHadCustomFont(_fontRoles[i]);
    }
}
- (void)addFontsTo:(NSTabView *)tabs {
    NSView *v=tab(tabs,@"Fonts");
    put(v,MWLabel(MWL(@"Chat fonts"),15,NSFontWeightSemibold),20,304,171,24);
    NSString *range=MWLFill(@"Font sizes from {min} to {max} pt",
        @{@"min":@(MWFontMinimumSize).stringValue,@"max":@(MWFontMaximumSize).stringValue});
    NSTextField *limits=MWLabel(range,12,NSFontWeightRegular);
    limits.textColor=NSColor.secondaryLabelColor;
    put(v,limits,197,305,295,20);
    limits.alignment=MWRightToLeft()?NSTextAlignmentLeft:NSTextAlignmentRight;
    _fontRoles=@[@"List",@"Message",@"Code"];
    NSArray *labels=@[MWL(@"Chat list font"),MWL(@"Message font"),MWL(@"Code font")];
    NSMutableArray *previews=[NSMutableArray array], *descriptions=[NSMutableArray array], *resets=[NSMutableArray array];
    for (NSUInteger i=0;i<_fontRoles.count;i++) {
        NSString *role=_fontRoles[i], *label=labels[i];
        CGFloat y=fontRowCenter(i);
        put(v,MWLabel(label,13,NSFontWeightMedium),20,y,181,20);
        NSTextField *info=MWLabel(@"",12,NSFontWeightRegular);
        info.textColor=NSColor.secondaryLabelColor;
        info.lineBreakMode=NSLineBreakByTruncatingMiddle;
        put(v,info,20,y-20,181,19);
        [descriptions addObject:info];
        NSTextField *preview=MWLabel(MWL(@"Aa 123"),13,NSFontWeightRegular);
        preview.identifier=[@"FontPreview" stringByAppendingString:role];
        preview.accessibilityLabel=label;
        put(v,preview,203,y-27,120,54);
        preview.alignment=NSTextAlignmentCenter;
        [previews addObject:preview];
        NSButton *choose=action(v,@"Select…",self,@selector(selectFont:),327,y-16,87);
        choose.tag=i;
        choose.identifier=[@"FontSelect" stringByAppendingString:role];
        choose.accessibilityLabel=MWLFill(@"Select {font}…",@{@"font":label});
        NSButton *reset=action(v,@"Reset",self,@selector(resetFont:),418,y-16,76);
        reset.tag=i;
        reset.identifier=[@"FontReset" stringByAppendingString:role];
        reset.accessibilityLabel=MWLFill(@"Reset {font}",@{@"font":label});
        reset.toolTip=MWL(@"Restore the default font");
        [resets addObject:reset];
    }
    _fontPreviews=previews; _fontDescriptions=descriptions; _fontResets=resets;
    NSBox *line=[NSBox new];
    line.boxType=NSBoxSeparator;
    put(v,line,20,69,472,1);
    BOOL cascadia=[NSFont fontWithName:@"CascadiaMono-Regular" size:18]!=nil;
    NSString *help=MWL(@"Use for all three fonts");
    NSTextField *presetLabel=MWLabel(help,13,NSFontWeightRegular);
    presetLabel.toolTip=help;
    put(v,presetLabel,20,24,cascadia?157:265,22);
    NSButton *preset=action(v,@"Menlo Regular 18",self,@selector(useFontPreset:),cascadia?180:291,20,cascadia?143:203);
    preset.identifier=@"FontPresetMenlo18";
    preset.accessibilityLabel=preset.title;
    preset.accessibilityHelp=help;
    preset.enabled=[NSFont fontWithName:@"Menlo-Regular" size:18]!=nil;
    if (cascadia) {
        NSButton *mono=action(v,@"Cascadia Mono 18",self,@selector(useFontPreset:),327,20,167);
        mono.identifier=@"FontPresetCascadia18";
        mono.accessibilityLabel=mono.title;
        mono.accessibilityHelp=help;
    }
    [self refreshFonts];
    tabs.delegate=self;
    self.delegate=self;
}

// The Fonts panel is shared by the entire application. Route its actions to
// this window only while editing one of these roles, never to the composer.
- (NSFontPanelModeMask)validModesForFontPanel:(NSFontPanel *)panel {
    return NSFontPanelModeMaskCollection | NSFontPanelModeMaskFace | NSFontPanelModeMaskSize;
}
- (void)selectFont:(NSButton *)button {
    if (button.window!=self || !self.visible) return;
    // The panel asks the responder chain which controls to show. End any
    // field editing first so the window supplies its face/size-only modes.
    if (![self makeFirstResponder:nil]) return;
    NSFontManager *manager=NSFontManager.sharedFontManager;
    if (!_editingFont) {
        _previousFontTarget=manager.target;
        _previousFontAction=manager.action;
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(fontPanelClosing:)
            name:NSWindowWillCloseNotification object:NSFontPanel.sharedFontPanel];
    }
    _editingFont=_fontRoles[button.tag];
    manager.target=self;
    manager.action=@selector(changeFont:);
    [manager setSelectedFont:fontForRole(_editingFont) isMultiple:NO];
    [manager orderFrontFontPanel:button];
}
- (void)changeFont:(NSFontManager *)sender {
    if (!_editingFont || !self.visible || sender.target!=self) return;
    NSFont *font=[sender convertFont:fontForRole(_editingFont)];
    if (!font) return;
    MWSetFont(_editingFont,font);
    [self refreshFonts];
    [_owner applyChatFonts];
    if (font.pointSize<MWFontMinimumSize || font.pointSize>MWFontMaximumSize)
        [sender setSelectedFont:fontForRole(_editingFont) isMultiple:NO];
}
- (void)endFontSelection {
    if (!_editingFont) return;
    _editingFont=nil;
    NSFontPanel *panel=NSFontPanel.sharedFontPanel;
    [NSNotificationCenter.defaultCenter removeObserver:self name:NSWindowWillCloseNotification object:panel];
    NSFontManager *manager=NSFontManager.sharedFontManager;
    if (manager.target==self) {
        manager.target=_previousFontTarget;
        manager.action=_previousFontAction;
        [panel orderOut:nil];
    }
}
- (void)fontPanelClosing:(NSNotification *)note { [self endFontSelection]; }
- (void)windowDidResignMain:(NSNotification *)note { [self endFontSelection]; }
- (void)windowWillClose:(NSNotification *)note { [self endFontSelection]; }
// Locking the app or switching accounts hides Settings without closing it.
- (void)orderOut:(id)sender {
    [self endFontSelection];
    if (self.attachedSheet && self.attachedSheet==_voiceKeyField.window) {
        _voiceKeyField.stringValue=@"";
        NSWindow *panel=self.attachedSheet.attachedSheet;
        if (panel) [self.attachedSheet endSheet:panel returnCode:NSModalResponseCancel];
        [self endSheet:self.attachedSheet returnCode:NSModalResponseCancel];
    }
    [super orderOut:sender];
}
- (void)tabView:(NSTabView *)tabs didSelectTabViewItem:(NSTabViewItem *)item {
    if (![item.identifier isEqual:@"Fonts"]) [self endFontSelection];
}
- (void)resetFont:(NSButton *)button {
    if (button.window!=self || !self.visible) return;
    [self endFontSelection];
    MWSetFont(_fontRoles[button.tag],nil);
    [self refreshFonts];
    [_owner applyChatFonts];
}
- (void)useFontPreset:(NSButton *)button {
    NSString *face=[button.identifier isEqual:@"FontPresetCascadia18"] ? @"CascadiaMono-Regular" : @"Menlo-Regular";
    NSFont *font=[NSFont fontWithName:face size:18];
    if (!font || button.window!=self || !self.visible) return;
    [self endFontSelection];
    for (NSString *role in _fontRoles) MWSetFont(role,font);
    [self refreshFonts];
    [_owner applyChatFonts];
}
@end

@interface NSButton (MWIconLanguage)
- (void)refreshLanguage;
@end

@implementation MWApp (Preferences)
- (void)languageChoice:(NSPopUpButton *)sender {
    if (_locked || sender.window!=_preferences) return;
    NSInteger index=sender.indexOfSelectedItem;
    if (index<0 || index>(NSInteger)MWLanguageCodes().count) return;
    NSString *choice=index?MWLanguageCodes()[index-1]:nil;
    if (!MWConfigureLanguage(choice,NSLocale.preferredLanguages,NSBundle.mainBundle.resourceURL)) {
        [self preferenceStatus:@"Language resources are missing. Reinstall this build."];
        return;
    }
    if (choice) [Prefs setObject:choice forKey:@"InterfaceLanguage"];
    else [Prefs removeObjectForKey:@"InterfaceLanguage"];
    for (MWAccount *account in _accounts)
        if (!account.demo) [account send:@{@"type":@"SetLocale",@"item":MWLanguage()}];
    [_soundPreview stop];
    [_advanced close];
    _advanced=nil;
    [self installMenu];
    for (NSMenuItem *b in [_chips arrayByAddingObjectsFromArray:_nav]) b.title=MWL(b.identifier);
    for (NSView *pane in @[_rail,_sidebar,_conversation,_header,_editor,_field])
        for (NSView *v in pane.subviews)
            if ([v respondsToSelector:@selector(refreshLanguage)]) [(NSButton *)v refreshLanguage];
    [self refreshAppearanceControls];
    _plus.identifier=_emoji.identifier=nil;
    _search.placeholderString=_search.accessibilityLabel=MWL(@"Search chats");
    [self refreshSearchScope];
    _input.accessibilityLabel=MWLC(@"composer field",@"Message");
    _emptyTitle.stringValue=MWL(@"Your messages");
    _emptyHint.stringValue=MWL(@"Select a conversation or press ⌘N to start a chat.");
    _window.title=_demo?MWL(@"macWhatsApp   ·   Offline demo"):@"macWhatsApp";
    _root.needsLayout=YES;
    [self render];
    // Recreate only the panel. Keep unsaved profile and proxy edits and
    // leave the live session, chat scroll position and composer untouched.
    MWSettingsWindow *prior=(id)_preferences;
    [prior orderOut:nil];
    _preferences=nil;
    [self settings:nil];
    MWSettingsWindow *current=(id)_preferences;
    [current setFrameOrigin:prior.frame.origin];
    current.profileName.stringValue=prior.profileName.stringValue;
    current.about.stringValue=prior.about.stringValue;
    current.proxy.stringValue=prior.proxy.stringValue;
    prior.proxy.stringValue=@"";
    current.requestingPrivacy=prior.requestingPrivacy;
    [prior close];
}

- (void)settings:(id)sender {
    if (_locked || !_active) return;
    if (_preferences) {
        [self refreshLoginState];
        [_preferences makeKeyAndOrderFront:nil];
        return;
    }
    MWSettingsWindow *w=[[MWSettingsWindow alloc] initWithContentRect:NSMakeRect(0,0,554,486)
        styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];
    _preferences=w;
    w.appearance=NSApp.appearance;
    w.owner=self;
    w.releasedWhenClosed=NO;
    w.restorable=NO;
    w.title=MWL(@"Settings");
    [w center];
    put(w.contentView,MWLabel(_active.name ?: MWL(@"Account"),17,NSFontWeightSemibold),23,439,372,26);
    action(w.contentView,@"Accounts…",self,@selector(showAccounts:),402,436,132).enabled=!_demo;
    NSTabView *pages=[[NSTabView alloc] initWithFrame:NSMakeRect(10,39,534,385)];
    [w.contentView addSubview:pages];
    NSView *general=tab(pages,@"General");
    title(general,@"Appearance",304);
    action(general,@"Advanced…",self,@selector(advancedSettings:),306,302,179);
    NSPopUpButton *language=popup(general,@"Language",@[],268);
    language.identifier=@"InterfaceLanguage";
    [language addItemWithTitle:MWL(@"Follow system")];
    [language addItemsWithTitles:MWLanguageNames()];
    NSString *choice=[Prefs stringForKey:language.identifier];
    NSUInteger index=choice?[MWLanguageCodes() indexOfObject:choice]:NSNotFound;
    [language selectItemAtIndex:index==NSNotFound?0:index+1];
    language.target=self;
    language.action=@selector(languageChoice:);
    NSPopUpButton *appearance=popup(general,@"Window theme",@[@"System",@"Light",@"Dark"],233);
    w.theme=appearance;
    [appearance itemAtIndex:0].title=MWL(@"Follow system");
    NSString *theme=[self chatAppearance];
    [appearance selectItemAtIndex:MAX(0,[appearance indexOfItemWithRepresentedObject:theme])];
    appearance.identifier=@"Appearance";
    appearance.target=self; appearance.action=@selector(themeChoice:);
    for (NSInteger i=0;i<2;i++) {
        NSString *key=i?@"Canvas":@"Accent";
        NSArray *choices=i?@[@"Automatic",@"Mint",@"Sand",@"Ice",@"Graphite",@"Pine"]:@[@"Default",@"Teal",@"Blue",@"Violet",@"Berry",@"Amber"];
        NSPopUpButton *p=popup(general,i?@"Chat background":@"Accent",choices,198-35*i);
        NSUInteger index=[colors(i) indexOfObject:@([Prefs integerForKey:key])];
        [p selectItemAtIndex:index==NSNotFound?0:index];
        p.identifier=key; p.target=self; p.action=@selector(themeChoice:);
        for (NSInteger j=1;j<p.numberOfItems;j++) {
            NSColor *color=MWColor([colors(i)[j] unsignedIntValue]);
            [p itemAtIndex:j].image=[NSImage imageWithSize:NSMakeSize(16,16) flipped:NO drawingHandler:^BOOL(NSRect rect){
                [color setFill]; [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(rect,1,1)] fill]; return YES;
            }];
        }
    }
    title(general,@"Desktop",131);
    w.login=check(general,@"Open macWhatsApp at login",@"OpenAtLogin",NO,self,105);
    w.login.enabled=!_demo;
    [self refreshLoginState];
    check(general,@"Show notifications for this account",@"Notifications",_active.notifications,self,77).enabled=!_demo;
    check(general,@"Hide message previews for all accounts",@"HidePreviews",[Prefs boolForKey:@"HidePreviews"],self,49);
    hint(general,@"macOS also controls alerts and sounds in System Settings › Notifications.",5);

    [w addFontsTo:pages];
    NSView *privacy=tab(pages,@"Privacy");
    title(privacy,@"On this Mac",304);
    w.lockOnLaunch=check(privacy,@"Lock on launch and when this Mac sleeps",@"LockApp",[Prefs boolForKey:@"LockApp"],self,269);
    w.lockOnLaunch.enabled=!_demo && ![Prefs stringForKey:@"LockVerifier"];
    check(privacy,@"Send read receipts from this account",@"Receipts",_active.receipts,self,236).enabled=!_demo;
    hint(privacy,@"Account-wide privacy settings can also restrict receipts. Group chats may still send them.",184);
    title(privacy,@"WhatsApp account",149);
    action(privacy,@"Account privacy…",self,@selector(fetchPrivacy:),16,108,209).enabled=!_demo;
    action(privacy,@"Blocked contacts…",self,@selector(blockedContacts:),235,108,208).enabled=!_demo;
    hint(privacy,@"Changes to your account privacy and blocked contacts apply on your other linked devices.",48);

    action(privacy,@"Spotlight…",self,@selector(spotlightSettings:),16,9,154).enabled=!_demo;
    NSTextField *spot=MWLabel(@"",12,NSFontWeightRegular);
    spot.textColor=NSColor.secondaryLabelColor;
    put(privacy,spot,179,14,311,21);
    _spotStatus=spot; [self refreshSpotlightStatus];

    NSView *profile=tab(pages,@"Profile");
    title(profile,@"Your WhatsApp profile",304);
    w.profileName=[NSTextField textFieldWithString:_store.me[@"name"] ?: @""];
    w.about=[NSTextField textFieldWithString:_store.me[@"about"] ?: @""];
    for (NSInteger i=0;i<2;i++) {
        NSTextField *field=i?w.about:w.profileName;
        field.accessibilityLabel=i?MWLC(@"profile",@"About"):MWL(@"Name");
        put(profile,MWLabel(field.accessibilityLabel,13,NSFontWeightRegular),20,258-46*i,95,22);
        field.enabled=!_demo;
        put(profile,field,115,256-46*i,365,26);
    }
    action(profile,@"Save profile",self,@selector(saveProfile:),329,157,155).enabled=!_demo;
    action(profile,@"Change photo…",self,@selector(changePhoto:),16,157,200).enabled=!_demo;
    hint(profile,@"Your name, About and profile picture are shared according to your WhatsApp privacy settings.",90);

    NSView *data=tab(pages,@"Data");
    title(data,@"History and media",304);
    action(data,@"Import from iPhone…",self,@selector(importPhone:),265,301,219).enabled=!_demo && !_phoneImport && [_store.me[@"id"] hasSuffix:@"@s.whatsapp.net"];
    put(data,MWLabel(MWL(@"Import older chats over USB or from a Finder backup."),12,NSFontWeightRegular),20,277,472,23);
    NSButton *automatic=check(data,@"Automatically download media up to 64 MiB",@"AutoMedia",
                              MWAutoMediaEnabled(Prefs, _active.uid),self,251);
    automatic.enabled=!_demo;
    automatic.toolTip=MWL(@"Downloads visible WhatsApp media and requests individual visible attachments from Messages on this Mac. WhatsApp may also fetch one nearby item up to 5 MiB. Visible stickers can load even when this is off.");
    action(data,@"Check storage",self,@selector(checkStorage:),16,216,191).enabled=!_demo;
    action(data,@"Clear media cache…",self,@selector(clearCache:),216,216,210).enabled=!_demo;
    check(data,@"Keep chats archived when new messages arrive",@"KeepArchived",![Prefs boolForKey:[_active.uid stringByAppendingString:@".Unarchive"]],self,190).enabled=!_demo;
    if (!_demo && !_active.demo) {
        action(data,@"Automatic Transcription…",self,@selector(voiceSettings:),16,152,244).enabled=[_store.me[@"id"] length]>0;
        w.voiceStatus=MWLabel(MWVoiceEnabled(_active.uid,_store.me[@"id"]) ? MWL(@"On") : MWL(@"Off"),12,NSFontWeightRegular);
        w.voiceStatus.textColor=NSColor.secondaryLabelColor;
        put(data,w.voiceStatus,267,157,220,21);
    }
    title(data,@"New attachments",122);
    NSButton *folder=action(data,@"Choose folder…",self,@selector(downloads:),16,85,191);
    folder.enabled=!_demo;
    NSButton *reset=action(data,@"Use app cache",self,@selector(downloads:),216,85,210); reset.tag=1; reset.enabled=!_demo;
    hint(data,@"Files saved outside the app cache can be read by other apps. Removing an account leaves those files on this Mac.",36);
    NSString *current=[Prefs stringForKey:[_active.uid stringByAppendingString:@".Downloads"]];
    NSTextField *location=MWLabel(current ?: MWL(@"App cache"),12,NSFontWeightMedium);
    w.location=location; location.toolTip=current; location.lineBreakMode=NSLineBreakByTruncatingMiddle;
    put(data,location,20,9,460,21);
    data=tab(pages,@"Network");
    title(data,@"Connection",304);
    w.proxy=[[NSSecureTextField alloc] init];
    w.proxy.placeholderString=@"socks5://host:port or http://host:port";
    w.proxy.accessibilityLabel=MWL(@"Session proxy");
    w.proxy.enabled=!_demo;
    put(data,w.proxy,20,252,460,27);
    action(data,@"Apply proxy",self,@selector(applyProxy:),16,205,165).enabled=!_demo;
    action(data,@"Reset proxy",self,@selector(resetProxy:),191,205,160).enabled=!_demo;
    hint(data,@"Applies to all accounts for this session. Calls bypass the proxy. Reset restores the default connection, including any environment proxy.",139);
    w.notice=MWLabel(_demo?MWL(@"Offline demo  ·  Account settings are unavailable."):@"",12,NSFontWeightRegular);
    w.notice.textColor=NSColor.secondaryLabelColor;
    put(w.contentView,w.notice,21,10,519,21);
    [w makeKeyAndOrderFront:nil];
}
- (void)preferenceStatus:(NSString *)text {
    if (_locked) return;
    MWSettingsWindow *w=(id)_preferences;
    w.notice.stringValue=MWL(text);
    w.notice.toolTip=w.notice.stringValue;
}
- (void)voiceSettings:(NSButton *)sender {
    MWAccount *account=_active;
    NSString *linkedID=_store.me[@"id"];
    MWSettingsWindow *window=(id)_preferences;
    if (_locked || _demo || account.demo || !linkedID.length || sender.window!=window || window.attachedSheet) return;
    BOOL saved=MWVoiceHasSavedKey(account.uid,linkedID);
    NSAlert *alert=[NSAlert new];
    alert.messageText=MWL(@"Automatic Transcription");
    alert.informativeText=MWL(@"Transcribe downloaded WhatsApp voice notes as they appear in your chats. Transcripts stay in memory until you quit.");
    [alert addButtonWithTitle:MWL(@"Save")];
    [alert addButtonWithTitle:MWL(@"Cancel")];
    if (saved) [alert addButtonWithTitle:MWL(@"Forget Key")].hasDestructiveAction=YES;
    MWVoiceForm *form=[[MWVoiceForm alloc] initWithUID:account.uid linkedID:linkedID];
    NSSecureTextField *field=form.keyField;
    alert.accessoryView=form;
    alert.window.restorable=NO;
    alert.window.initialFirstResponder=field.enabled && !saved ? (NSView *)field : form.mode;
    window.voiceKeyField=field;
    [alert beginSheetModalForWindow:window completionHandler:^(NSModalResponse response) {
        MWVoiceMode mode=form.mode.selectedTag;
        NSString *key=response==NSAlertFirstButtonReturn && MWVoiceModeUsesCloud(mode) ? field.stringValue : nil;
        field.stringValue=@"";
        window.voiceKeyField=nil;
        if (self->_locked || self->_active!=account || self->_preferences!=window ||
            ![self->_store.me[@"id"] isEqual:linkedID]) return;
        BOOL on=form.enableButton.state==NSControlStateValueOn;
        NSString *notice;
        if (response==NSAlertThirdButtonReturn) {
            notice=MWForgetVoiceKey(account.uid) ? @"Transcription is off. The API key was removed." :
                @"Transcription is off. Keychain could not remove the API key.";
        } else if (response==NSAlertFirstButtonReturn) {
            if (on && MWVoiceModeUsesCloud(mode) && !saved && ![key stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length)
                notice=@"Enter an API key to use OpenAI.";
            else if (on && mode==MWVoiceWhisperOnly && (!MWWhisperInstalled() || !MWWhisperResolvedModel(form.modelPath)))
                notice=@"Whisper needs a local model. Choose Automatic or a compatible .bin file.";
            else if (!MWSaveVoiceSettings(account.uid,linkedID,on,mode,form.language.selectedItem.representedObject,
                                           form.downloadButton.state==NSControlStateValueOn,key,form.modelPath))
                notice=MWVoiceModeUsesCloud(mode) ? @"Check your API key and login Keychain, then try again." :
                    @"Couldn’t save transcription settings.";
            else notice=on ? @"Automatic transcription is on." : @"Automatic transcription is off.";
        } else return;
        window.voiceStatus.stringValue=MWVoiceEnabled(account.uid,linkedID) ? MWL(@"On") : MWL(@"Off");
        [self preferenceStatus:notice];
    }];
}
- (void)refreshLoginState {
    if (_demo) return;
    MWSettingsWindow *w=(id)_preferences;
    w.lockOnLaunch.enabled=![Prefs stringForKey:@"LockVerifier"];
    w.lockOnLaunch.state=[Prefs boolForKey:@"LockApp"]?NSControlStateValueOn:NSControlStateValueOff;
    SMAppServiceStatus status=SMAppService.mainAppService.status;
    w.login.state=status==SMAppServiceStatusEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    w.login.title=status==SMAppServiceStatusRequiresApproval ?
        MWL(@"Allow macWhatsApp in Login Items…") : MWL(@"Open macWhatsApp at login");
}
- (void)syncAppearancePicker {
    NSPopUpButton *theme=((MWSettingsWindow *)_preferences).theme;
    if (theme) [theme selectItemAtIndex:[theme indexOfItemWithRepresentedObject:[self chatAppearance]]];
}
- (void)themeChoice:(NSPopUpButton *)sender {
    if (_locked) return;
    NSString *key=sender.identifier;
    if ([key isEqual:@"Appearance"]) { [self setChatAppearance:sender.selectedItem.representedObject]; return; }
    [Prefs setObject:colors([key isEqual:@"Canvas"])[sender.indexOfSelectedItem] forKey:key];
    [self updateAppearance];
}
- (void)preferenceToggle:(NSButton *)sender {
    if (_locked || sender.window!=_preferences) return;
    BOOL on=sender.state==NSControlStateValueOn;
    NSString *key=sender.identifier;
    MWAccount *account=_active;
    if ([key isEqual:@"OpenAtLogin"]) {
        if (_demo) return;
        SMAppService *service=SMAppService.mainAppService;
        if (service.status==SMAppServiceStatusRequiresApproval) {
            [SMAppService openSystemSettingsLoginItems];
        } else {
            NSError *error=nil;
            BOOL ok=on ? [service registerAndReturnError:&error] : [service unregisterAndReturnError:&error];
            if (!ok) [self preferenceStatus:error.localizedDescription ?: @"Unable to update Login Items."];
            else if (service.status==SMAppServiceStatusRequiresApproval)
                [self preferenceStatus:@"Allow macWhatsApp in System Settings › General › Login Items."];
            else [self preferenceStatus:@""];
        }
        [self refreshLoginState];
    } else if ([key isEqual:@"Receipts"]) {
        account.receipts=on;
        account.activity.receipts=on && _store.mayRead;
        [Prefs setBool:!on forKey:[account.uid stringByAppendingString:@".NoReceipts"]];
    } else if ([key isEqual:@"Notifications"]) {
        if (_demo) return;
        NSString *pref=[account.uid stringByAppendingString:@".Notifications"];
        if (!on) {
            account.notifications=NO;
            [Prefs setBool:NO forKey:pref];
            return;
        }
        sender.enabled=NO;
        [UNUserNotificationCenter.currentNotificationCenter requestAuthorizationWithOptions:UNAuthorizationOptionAlert|UNAuthorizationOptionBadge|UNAuthorizationOptionSound
            completionHandler:^(BOOL granted,NSError *error){
                dispatch_async(dispatch_get_main_queue(),^{
                    account.notifications=granted;
                    [Prefs setBool:granted forKey:pref];
                    sender.enabled=YES;
                    sender.state=granted?NSControlStateValueOn:NSControlStateValueOff;
                    if (!granted && account==self->_active) [self preferenceStatus:error.localizedDescription ?: @"Allow alerts in System Settings › Notifications."];
                });
            }];
    } else if ([key isEqual:@"AutoMedia"] && !_demo) {
        [Prefs setBool:on forKey:[account.uid stringByAppendingString:@".AutoMedia"]];
        [self scheduleVisibleMedia];
    } else if ([key isEqual:@"KeepArchived"]) {
        [Prefs setBool:!on forKey:[account.uid stringByAppendingString:@".Unarchive"]];
        [self send:@{@"type":@"SetKeepChatsArchived",@"value":MWBool(on)}];
    } else if ([key isEqual:@"LockApp"]) {
        sender.state=on?NSControlStateValueOff:NSControlStateValueOn;
        if ([Prefs stringForKey:@"LockVerifier"]) { [self refreshLoginState]; return; }
        [self authenticate:on?MWL(@"Enable app lock"):MWL(@"Disable app lock") completion:^{
            if (self->_locked || self->_preferences!=sender.window || [Prefs stringForKey:@"LockVerifier"]) return;
            [Prefs setBool:on forKey:key]; sender.state=on?NSControlStateValueOn:NSControlStateValueOff;
        }];
    } else if ([key isEqual:@"HidePreviews"]) [Prefs setBool:on forKey:key];
}
- (void)saveProfile:(id)sender {
    MWSettingsWindow *w=(id)_preferences;
    NSString *name=[w.profileName.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!name.length) { [self preferenceStatus:@"Enter a profile name."]; return; }
    [self send:@{@"type":@"SetProfile",@"name":name,@"about":w.about.stringValue}];
    [self preferenceStatus:@"Profile update requested."];
}
- (void)changePhoto:(id)sender {
    NSOpenPanel *panel=NSOpenPanel.openPanel;
    panel.allowedContentTypes=@[UTTypeJPEG];
    MWAccount *account=_active;
    [panel beginSheetModalForWindow:_preferences completionHandler:^(NSModalResponse result){
        if (result!=NSModalResponseOK || self->_active!=account || self->_locked) return;
        NSNumber *size=nil;
        [panel.URL getResourceValue:&size forKey:NSURLFileSizeKey error:NULL];
        if (!size || size.unsignedLongLongValue>8*1024*1024) { [self preferenceStatus:@"Choose a JPEG smaller than 8 MB."]; return; }
        [self send:@{@"type":@"SetProfilePicture",@"path":panel.URL.path}];
        [self preferenceStatus:@"Profile picture update requested."];
    }];
}
- (void)applyProxy:(id)sender {
    MWSettingsWindow *w=(id)_preferences;
    NSString *address=w.proxy.stringValue;
    if (!address.length) { [self preferenceStatus:@"Enter a proxy address, or use Reset proxy."]; return; }
    _sessionProxy=YES; for (MWAccount *a in _accounts) a.activity.usesProxy=YES;
    [self send:@{@"type":@"SetProxy",@"item":address}];
    w.proxy.stringValue=@"";
    [self preferenceStatus:@"Proxy change requested for this session."];
}
- (void)resetProxy:(id)sender {
    [self send:@{@"type":@"SetProxy",@"item":@""}];
    _sessionProxy=NO; for (MWAccount *a in _accounts) a.activity.usesProxy=NO;
    [(MWSettingsWindow *)_preferences proxy].stringValue=@"";
    [self preferenceStatus:@"Default connection requested."];
}
- (void)downloads:(NSButton *)button {
    if (_locked || _demo || button.window!=_preferences) return;
    MWAccount *owner=_active;
    MWSettingsWindow *window=(id)_preferences;
    NSString *key=[owner.uid stringByAppendingString:@".Downloads"];
    if (button.tag) {
        [Prefs removeObjectForKey:key];
        [owner send:@{@"type":@"SetDownloadFolder"}];
        window.location.stringValue=MWL(@"App cache"); window.location.toolTip=nil;
        return;
    }
    NSOpenPanel *panel=NSOpenPanel.openPanel;
    panel.canChooseDirectories=YES; panel.canChooseFiles=NO; panel.canCreateDirectories=YES; panel.prompt=MWL(@"Use Folder");
    [panel beginSheetModalForWindow:window completionHandler:^(NSModalResponse result) {
        if (result!=NSModalResponseOK || self->_active!=owner || self->_locked || self->_preferences!=window) return;
        NSString *path=panel.URL.path;
        if (!path.isAbsolutePath || ![NSFileManager.defaultManager isWritableFileAtPath:path]) {
            [self preferenceStatus:@"Choose a folder where you can write files."]; return;
        }
        [Prefs setObject:path forKey:key];
        [owner send:@{@"type":@"SetDownloadFolder",@"item":path}];
        window.location.stringValue=path; window.location.toolTip=path;
    }];
}
- (void)checkStorage:(id)sender {
    [self send:@{@"type":@"LoadStorageStats"}];
    [_preferences orderOut:nil];
}
- (void)clearCache:(id)sender {
    MWAccount *account=_active;
    if (MWConfirm(MWL(@"Clear downloaded media?"),MWL(@"This removes cached files for this account on this Mac. Some older attachments may no longer be available for download."),MWL(@"Clear media")) && !_locked && _active==account) {
        [self send:@{@"type":@"ClearMediaCache"}];
        [_preferences orderOut:nil];
    }
}
- (void)blockedContacts:(id)sender {
    MWAccount *account=_active;
    NSArray *ids=account.blocked;
    if (!ids.count) {
        [self send:@{@"type":@"FetchBlocklist"}];
        [self preferenceStatus:ids?@"No blocked contacts.":@"Refreshing blocked contacts. Open the list again shortly."];
        return;
    }
    NSMutableArray *names=[NSMutableArray array];
    for (NSString *jid in ids) {
        NSString *display=account.activity.nameForChat(jid);
        [names addObject:[NSString stringWithFormat:@"%@  ·  %@", display ?: MWL(@"Contact"),MWShortID(jid)]];
    }
    NSInteger i=MWChoose(MWL(@"Blocked contacts"),names,MWL(@"Unblock"));
    if (i>=0 && i<(NSInteger)ids.count && account==_active && !_locked)
        [self send:@{@"type":@"SetBlocked",@"chat":ids[i],@"blocked":@NO}];
}
- (void)fetchPrivacy:(id)sender {
    ((MWSettingsWindow *)_preferences).requestingPrivacy=YES;
    [self preferenceStatus:@"Fetching privacy settings…"];
    [self send:@{@"type":@"FetchAccountPrivacy"}];
}
- (void)accountPrivacy {
    MWSettingsWindow *w=(id)_preferences;
    if (_locked || !w.requestingPrivacy || !w.visible) return;
    w.requestingPrivacy=NO;
    MWAccount *a=_active;
    if (!a.privacy.count) { [self preferenceStatus:@"Couldn’t load account privacy. Try again when connected."]; return; }
    [self preferenceStatus:@""];
    NSDictionary *labels=@{@"LastSeen":@"Last seen",@"Profile":@"Profile photo",@"Online":@"Online",@"About":@"About",@"GroupAdd":@"Group invitations",@"CallAdd":@"Incoming calls",@"ReadReceipts":@"Read receipts"};
    NSDictionary *options=@{@"GroupAdd":@[@"Everyone",@"Contacts"],@"Online":@[@"Everyone",@"SameAsLastSeen"],@"ReadReceipts":@[@"Everyone",@"Nobody"],@"CallAdd":@[@"Everyone",@"Known"]};
    NSDictionary *pretty=@{@"Contacts":@"My contacts",@"Except":@"My contacts except… (edit on phone)",@"SameAsLastSeen":@"Same as last seen",@"Known":@"Silence unknown callers"};
    NSAlert *alert=[NSAlert new];
    alert.messageText=MWL(@"WhatsApp account privacy");
    alert.informativeText=MWL(@"Changes apply across all linked devices. Group chats always send read receipts.");
    [alert addButtonWithTitle:MWL(@"Save changes")];
    [alert addButtonWithTitle:MWL(@"Cancel")];
    NSView *form=[[NSView alloc] initWithFrame:NSMakeRect(0,0,504,38*a.privacy.count)];
    NSMutableArray *controls=[NSMutableArray array];
    for (NSArray *row in a.privacy) {
        NSString *key=row[0], *current=row[1];
        NSArray *choices=options[key] ?: @[@"Everyone",@"Contacts",@"Nobody"];
        if (![choices containsObject:current]) choices=[@[current] arrayByAddingObjectsFromArray:choices];
        NSPopUpButton *p=popup(form,MWLC(@"privacy",labels[key] ?: key),@[],form.bounds.size.height-36-38*controls.count);
        p.identifier=key;
        for (NSString *choice in choices) {
            [p addItemWithTitle:MWLC(@"privacy",pretty[choice] ?: choice)];
            p.lastItem.representedObject=choice;
            if ([choice isEqual:current]) [p selectItem:p.lastItem];
        }
        [controls addObject:p];
    }
    alert.accessoryView=form;
    NSArray *snapshot=a.privacy;
    [alert beginSheetModalForWindow:w completionHandler:^(NSModalResponse response){
        if (response!=NSAlertFirstButtonReturn || self->_locked || self->_active!=a || w!=self->_preferences) return;
        for (NSUInteger i=0;i<controls.count;i++) {
            NSPopUpButton *p=controls[i];
            NSString *choice=p.selectedItem.representedObject;
            if (choice && ![choice isEqual:snapshot[i][1]]) [a send:@{@"type":@"SetAccountPrivacy",@"kind":p.identifier,@"choice":choice}];
        }
    }];
}
@end
