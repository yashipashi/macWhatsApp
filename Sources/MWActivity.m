#import "MWLocalization.h"
#import "MWActivity.h"
#import "MWEngine.h"
#import <AVFoundation/AVFoundation.h>
#import <AVKit/AVKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSString *string(id value) {
    return [value isKindOfClass:NSString.class] ? value : @"";
}
static NSInteger integer(id value) {
    return [value isKindOfClass:NSNumber.class] ? [value integerValue] : 0;
}
static BOOL flag(id value) { return integer(value) != 0; }
static NSString *stamp(NSDictionary *row) {
    return [NSDateFormatter localizedStringFromDate:[NSDate dateWithTimeIntervalSince1970:integer(row[@"timestamp"])]
                                        dateStyle:NSDateFormatterMediumStyle timeStyle:NSDateFormatterShortStyle];
}
static NSString *duration(NSInteger seconds) {
    return [NSString stringWithFormat:@"%ld:%02ld", (long)seconds / 60, (long)seconds % 60];
}
static NSWindow *panel(NSString *title, CGFloat width, CGFloat height) {
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, width, height)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable
        backing:NSBackingStoreBuffered defer:NO];
    w.title = title;
    w.contentMinSize = NSMakeSize(width, height);
    w.releasedWhenClosed = NO;
    w.restorable = NO;
    [w center];
    return w;
}
static NSColor *accent(void) {
    return [NSColor colorWithSRGBRed:0.025 green:0.52 blue:0.44 alpha:1];
}
static NSTextField *label(NSString *text, CGFloat points, NSFontWeight weight) {
    NSTextField *f = [NSTextField labelWithString:text];
    f.lineBreakMode = NSLineBreakByTruncatingTail;
    f.font = [NSFont systemFontOfSize:points weight:weight];
    return f;
}
static NSButton *button(NSString *text, id target, SEL action) {
    NSButton *b = [NSButton buttonWithTitle:text target:target action:action];
    b.bezelStyle = NSBezelStylePush;
    return b;
}
static void place(NSView *parent, NSView *view, CGFloat x, CGFloat y, CGFloat w, CGFloat h, NSAutoresizingMaskOptions mask) {
    view.frame = NSMakeRect(x, y, w, h);
    view.autoresizingMask = mask;
    [parent addSubview:view];
}
static const NSAutoresizingMaskOptions stretch = NSViewWidthSizable | NSViewHeightSizable;
static const NSAutoresizingMaskOptions topWide = NSViewMinYMargin | NSViewWidthSizable;
static const NSAutoresizingMaskOptions topRight = NSViewMinYMargin | NSViewMinXMargin;
static NSTableView *table(NSView *parent, NSRect frame, NSAutoresizingMaskOptions mask,
                          id<NSTableViewDataSource,NSTableViewDelegate> delegate) {
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:frame];
    scroll.autoresizingMask = mask;
    scroll.hasVerticalScroller = YES;
    scroll.borderType = NSNoBorder;
    NSTableView *t = [[NSTableView alloc] initWithFrame:scroll.bounds];
    t.headerView = nil;
    t.style = NSTableViewStyleInset;
    t.rowHeight = 54;
    t.usesAutomaticRowHeights = NO;
    t.intercellSpacing = NSMakeSize(0, 2);
    NSTableColumn *col = [[NSTableColumn alloc] initWithIdentifier:@"activity"];
    col.width = frame.size.width - 22;
    col.minWidth = 120;
    col.resizingMask = NSTableColumnAutoresizingMask;
    [t addTableColumn:col];
    t.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
    t.dataSource = delegate;
    t.delegate = delegate;
    scroll.documentView = t;
    [parent addSubview:scroll];
    return t;
}

@interface MWActivityRow : NSTableCellView
@property NSTextField *detail;
@end
@implementation MWActivityRow
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.identifier = @"activity";
        NSImageView *icon = [[NSImageView alloc] init];
        place(self, icon, 4, 16, 22, 22, 0);
        self.imageView = icon;
        NSTextField *name = label(@"", 14, NSFontWeightSemibold);
        place(self, name, 36, 27, frame.size.width-42, 19, NSViewWidthSizable);
        self.textField = name;
        _detail = label(@"", 12, NSFontWeightRegular);
        _detail.textColor = NSColor.secondaryLabelColor;
        place(self, _detail, 36, 7, frame.size.width-42, 17, NSViewWidthSizable);
    }
    return self;
}
@end

// A remote participant always has a nonempty JID. A local preview in a
// group occupies its own tile so it cannot cover another participant.
static NSString *const MWCameraTile = @"";
// Stable roster order makes incoming frames update only their own tile.
@interface MWCallGrid : NSView
@property (nonatomic,copy) NSArray<NSString *> *order;
@property (nonatomic,strong) NSMutableDictionary<NSString *,NSImageView *> *tiles;
- (void)sync:(NSArray<NSString *> *)order names:(NSDictionary *)names;
@end
@implementation MWCallGrid
- (void)sync:(NSArray<NSString *> *)order names:(NSDictionary *)names {
    if (!_tiles) _tiles=[NSMutableDictionary dictionary];
    for (NSString *key in _tiles.allKeys) if (![order containsObject:key]) {
        [_tiles[key] removeFromSuperview];
        [_tiles removeObjectForKey:key];
    }
    for (NSString *key in order) {
        NSImageView *tile=_tiles[key];
        if (!tile) {
            _tiles[key]=tile=[NSImageView new];
            tile.imageScaling=NSImageScaleProportionallyUpOrDown;
            tile.wantsLayer=YES;
            tile.layer.cornerRadius=9;
            tile.layer.masksToBounds=YES;
            tile.layer.backgroundColor=[NSColor colorWithWhite:.05 alpha:1].CGColor;
            NSTextField *name=label(@"",13,NSFontWeightSemibold);
            name.drawsBackground=YES;
            name.backgroundColor=[NSColor.blackColor colorWithAlphaComponent:.52];
            name.textColor=NSColor.whiteColor;
            [tile addSubview:name]; [self addSubview:tile];
        }
        NSTextField *name=(id)tile.subviews.lastObject;
        name.stringValue=names[key] ?: @"";
        tile.accessibilityLabel=name.stringValue;
    }
    self.order=order;
    self.hidden=!order.count;
    self.needsLayout=YES;
}
- (void)layout {
    [super layout];
    NSUInteger n=_order.count;
    if (!n) return;
    NSUInteger cols=ceil(sqrt(n)), rows=(n+cols-1)/cols;
    CGFloat w=NSWidth(self.bounds)/cols,h=NSHeight(self.bounds)/rows;
    for (NSUInteger i=0;i<n;i++) {
        NSImageView *tile=_tiles[_order[i]];
        CGFloat pad=i/cols+1==rows ? (cols*rows-n)*w/2 : 0;
        tile.frame=NSMakeRect(round(pad+i%cols*w+2),round((rows-i/cols-1)*h+2),MAX(1,floor(w)-4),MAX(1,floor(h)-4));
        tile.subviews.lastObject.frame=NSMakeRect(6,5,MAX(0,NSWidth(tile.bounds)-12),18);
    }
}
@end

@interface MWActivity () <NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate, NSSearchFieldDelegate>
@end

@implementation MWActivity {
    BOOL _hidden, _reload, _phoneOnly, _answerPending, _protectOnConnect, _cameraRequested;
    NSString *_protectedPhase;
    NSUInteger _suppressedGeneration;
    NSWindow *_history, *_call, *_feed, *_compose;
    NSTableView *_log, *_people;
    NSSearchField *_search;
    NSSegmentedControl *_filter;
    NSTextField *_empty, *_phase, *_caller, *_roster, *_source;
    NSButton *_dial, *_video, *_chat, *_clear, *_answer, *_hang, *_mic, *_speaker, *_camera;
    NSImageView *_remote, *_local;
    MWCallGrid *_grid;
    NSArray<NSPopUpButton *> *_pickers;
    NSArray<NSDictionary *> *_entries, *_visibleEntries, *_statuses;
    NSDictionary *_live, *_devices;
    NSNumber *_session;
    NSTimer *_timer, *_expiry;
    NSTimeInterval _activeSince, _lastRing;
    NSUInteger _generation, _attempt;
    NSArray<NSArray<NSDictionary *> *> *_groups;
    NSMutableSet<NSString *> *_seen, *_requested;
    NSView *_card;
    NSTextField *_statusTitle, *_caption, *_cardText, *_postHint;
    NSButton *_previous, *_next, *_download, *_post, *_pick;
    NSImageView *_photo, *_preview;
    AVPlayerView *_movie;
    NSPopUpButton *_palette;
    NSTextView *_draft;
    NSString *_selectedID, *_selectedPath, *_pickedPath;
    BOOL _posting;
}

- (instancetype)init {
    if ((self = [super init])) {
        _seen = [NSMutableSet set];
        _requested = [NSMutableSet set];
    }
    return self;
}
- (void)dealloc {
    [_timer invalidate];
    [_expiry invalidate];
    [_movie.player pause];
    for (NSWindow *window in @[_history ?: NSNull.null, _call ?: NSNull.null, _feed ?: NSNull.null, _compose ?: NSNull.null]) {
        if ([window isKindOfClass:NSWindow.class]) { window.delegate = nil; [window orderOut:nil]; }
    }
}
- (BOOL)privateChat:(NSString *)chat {
    return chat.length && self.isPrivate && self.isPrivate(chat);
}
- (NSString *)name:(NSString *)chat {
    if (!chat.length || [chat isEqual:@"zapfast-call-link"]) return MWL(@"Call link");
    NSString *display = self.nameForChat ? self.nameForChat(chat) : nil;
    return display.length ? display : [chat componentsSeparatedByString:@"@"].firstObject;
}
- (void)dispatch:(NSDictionary *)command {
    if (!_hidden && self.send) self.send(command);
}
- (void)command:(NSString *)type { [self dispatch:@{@"type":type}]; }
- (BOOL)callAvailable {
    return !self.canStartCall || self.canStartCall();
}
// The worker can outlive its windows. These privacy commands must still be
// delivered after an account switch, when normal UI commands are disabled.
// Each command emits an updated call snapshot, so send once per phase.
- (void)protectCall {
    if (_phoneOnly || !self.inCall || !self.send) return;
    NSString *phase = _live[@"phase"];
    if ([phase isEqual:@"Incoming"] && !_answerPending) return;
    _protectOnConnect = ![phase isEqual:@"Active"];
    if ([phase isEqual:_protectedPhase]) return;
    _protectedPhase = phase;
    self.send(@{@"type":@"SetCallMuted", @"value":@YES});
    self.send(@{@"type":@"SetCallSpeakerMuted", @"value":@YES});
    // Also cover a voice-to-video upgrade still queued by the worker.
    if (_cameraRequested || flag(_live[@"video"]) || flag(_live[@"camera_on"]) || flag(_live[@"video_requested"]))
        self.send(@{@"type":@"SetCallCamera", @"value":@NO});
}
- (void)hide {
    _hidden = YES;
    [self protectCall];
    [self stopMedia];
    [_timer invalidate]; _timer = nil;
    [_expiry invalidate]; _expiry = nil;
    _local.image = nil;
    _remote.image = nil;
    [_grid sync:@[] names:@{}];
    for (NSWindow *w in @[_history ?: NSNull.null, _call ?: NSNull.null, _feed ?: NSNull.null, _compose ?: NSNull.null]) {
        if (![w isKindOfClass:NSWindow.class]) continue;
        if (w.attachedSheet) [w endSheet:w.attachedSheet returnCode:NSModalResponseCancel];
        [w orderOut:nil];
    }
}
- (void)resume {
    _hidden = NO;
    if (_history.visible) [self filterHistory:nil];
    if (_feed.visible) [self groupStatuses];
    if (self.inCall) [self updateCall:YES];
}
- (void)refreshPrivacy {
    if (_hidden) return;
    if (_history.visible) [self filterHistory:nil];
    if (_feed.visible) [self groupStatuses];
    if (self.inCall) [self updateCall:NO];
}
- (void)windowWillClose:(NSNotification *)note {
    if (note.object == _feed) {
        [_expiry invalidate]; _expiry = nil;
        [self stopMedia];
        _selectedID = nil;
        [_people deselectAll:nil];
    }
}
- (BOOL)windowShouldClose:(NSWindow *)sender {
    if (sender != _call || !self.inCall) return YES;
    // Closing an active call window must never leave the microphone running invisibly.
    if ([_live[@"phase"] isEqual:@"Incoming"]) { [self endCall:nil]; return YES; }
    [_call miniaturize:nil];
    return NO;
}
- (void)windowDidBecomeKey:(NSNotification *)note {
    if (note.object == _feed) [self noteViewed];
}
- (void)windowDidResignKey:(NSNotification *)note {
    if (note.object == _feed) [_movie.player pause];
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)t {
    return t == _log ? _visibleEntries.count : _groups.count;
}
- (NSView *)tableView:(NSTableView *)t viewForTableColumn:(NSTableColumn *)col row:(NSInteger)i {
    MWActivityRow *cell = [t makeViewWithIdentifier:@"activity" owner:nil];
    if (!cell) cell = [[MWActivityRow alloc] initWithFrame:NSMakeRect(0, 0, col.width, t.rowHeight)];
    NSString *symbol;
    NSColor *color;
    if (t == _log) {
        NSDictionary *r = _visibleEntries[i], *c = r[@"content"];
        NSString *outcome = [string(c[@"status"]) stringByReplacingOccurrencesOfString:@"_" withString:@" "];
        symbol = flag(c[@"video"]) ? @"video.fill" : @"phone.fill";
        color = [outcome isEqual:@"missed"] ? NSColor.systemRedColor : accent();
        cell.textField.stringValue = [self name:r[@"chat"]];
        NSMutableArray *parts = [NSMutableArray array];
        if (c) {
            [parts addObject:flag(r[@"from_me"]) ? MWL(@"Outgoing") : MWL(@"Incoming")];
            [parts addObject:outcome.capitalizedString];
            if (integer(c[@"duration"])) [parts addObject:duration(integer(c[@"duration"]))];
            if (integer(c[@"participants"])) [parts addObject:[NSString stringWithFormat:@"%@ people", c[@"participants"]]];
            [parts addObject:stamp(r)];
        } else [parts addObject:[string(r[@"chat"]) componentsSeparatedByString:@"@"].firstObject];
        cell.detail.stringValue = [parts componentsJoinedByString:@"  ·  "];
    } else {
        NSArray *posts = _groups[i];
        NSDictionary *latest = posts.lastObject;
        NSUInteger unread = 0;
        for (NSDictionary *post in posts) if (![self viewed:post]) unread++;
        cell.textField.stringValue = [self statusName:latest];
        cell.detail.stringValue = unread ? [NSString stringWithFormat:@"%lu new  ·  %@", (unsigned long)unread, stamp(latest)] : stamp(latest);
        symbol = unread ? @"circle.dashed.inset.filled" : @"circle";
        color = unread ? accent() : NSColor.tertiaryLabelColor;
    }
    cell.imageView.image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil];
    cell.imageView.contentTintColor = color;
    cell.toolTip = cell.detail.stringValue;
    return cell;
}
- (void)tableViewSelectionDidChange:(NSNotification *)note {
    if (_reload) return;
    if (note.object == _log) [self updateButtons];
    if (note.object == _people) {
        NSArray *posts = self.selectedPosts;
        NSDictionary *next = posts.firstObject;
        for (NSDictionary *post in posts) if (![self viewed:post]) { next = post; break; }
        [self showPost:next];
    }
}

#pragma mark - Call history and dialing

- (void)showCalls {
    if (_hidden) return;
    if (!_history) {
        _history = panel(MWL(@"Calls"), 580, 500);
        _history.delegate = self;
        NSView *v = _history.contentView;
        _search = [[NSSearchField alloc] init];
        _search.placeholderString = MWL(@"Search calls");
        _search.delegate = self;
        place(v, _search, 14, 456, 260, 28, topWide);
        _filter = [NSSegmentedControl segmentedControlWithLabels:@[MWL(@"All"), MWL(@"Missed"), MWL(@"New call")] trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(filterHistory:)];
        _filter.selectedSegment = 0;
        place(v, _filter, 286, 454, 280, 32, topRight);
        _log = table(v, NSMakeRect(8, 60, 564, 380), stretch, self);
        _log.target = self;
        _log.doubleAction = @selector(openSelected:);
        _empty = label(@"", 14, NSFontWeightMedium);
        _empty.alignment = NSTextAlignmentCenter;
        _empty.textColor = NSColor.secondaryLabelColor;
        place(v, _empty, 24, 241, 532, 24, NSViewWidthSizable|NSViewMinYMargin|NSViewMaxYMargin);
        _clear = button(MWL(@"Clear log…"), self, @selector(clearLog:));
        place(v, _clear, 10, 14, 110, 32, 0);
        place(v, button(MWL(@"Join link…"), self, @selector(joinLink:)), 122, 14, 110, 32, 0);
        _chat = button(MWL(@"Open chat"), self, @selector(openSelected:));
        _dial = button(MWL(@"Voice call"), self, @selector(dialSelected:));
        _video = button(MWL(@"Video call"), self, @selector(dialSelected:));
        _dial.bezelColor = accent();
        place(v, _chat, 236, 14, 110, 32, NSViewMinXMargin);
        place(v, _dial, 348, 14, 110, 32, NSViewMinXMargin);
        place(v, _video, 460, 14, 110, 32, NSViewMinXMargin);
    }
    [self filterHistory:nil];
    [_history makeKeyAndOrderFront:nil];
    [self command:@"LoadCallLog"];
    if (self.inCall) [self updateCall:YES];
}
- (void)controlTextDidChange:(NSNotification *)note {
    if (note.object == _search) [self filterHistory:nil];
}
- (void)filterHistory:(id)sender {
    NSString *query = _search.stringValue;
    NSMutableArray *rows = [NSMutableArray array];
    BOOL picker = _filter.selectedSegment == 2;
    _search.placeholderString = picker ? MWL(@"Find a chat") : MWL(@"Search calls");
    if (picker && self.chatIDs) {
        for (NSString *chat in self.chatIDs()) {
            if (chat.length && ![self privateChat:chat] && (![query length] || [[self name:chat] localizedCaseInsensitiveContainsString:query] || [chat containsString:query])) {
                [rows addObject:@{@"chat":chat}];
            }
        }
    } else if (!picker) for (NSDictionary *entry in _entries) {
        NSString *chat = string(entry[@"chat"]);
        if ([self privateChat:chat]) continue;
        if (_filter.selectedSegment == 1 && ![entry[@"content"][@"status"] isEqual:@"missed"]) continue;
        if (query.length && ![[self name:chat] localizedCaseInsensitiveContainsString:query] && ![chat containsString:query]) continue;
        [rows addObject:entry];
    }
    _visibleEntries = rows;
    [_log reloadData];
    _empty.hidden = rows.count > 0;
    _empty.stringValue = query.length ? MWL(@"No matches") : (picker ? MWL(@"No chats available") : MWL(@"No calls to show"));
    _clear.enabled = !picker && _entries.count && _session != nil;
    [self updateButtons];
}
- (NSString *)targetChat {
    NSInteger i = _log.selectedRow;
    if (i < 0 || i >= (NSInteger)_visibleEntries.count) return nil;
    NSString *chat = string(_visibleEntries[i][@"chat"]);
    return ![chat isEqual:@"zapfast-call-link"] && ![self privateChat:chat] ? chat : nil;
}
- (void)updateButtons {
    _chat.enabled = self.targetChat.length > 0;
    _dial.enabled = _video.enabled = _chat.enabled && !self.inCall;
}
- (void)openSelected:(id)sender {
    if (!_hidden && self.targetChat.length && self.openChat) self.openChat(self.targetChat);
}
- (void)dialSelected:(id)sender {
    [self startCall:self.targetChat video:sender == _video];
}
- (void)clearLog:(id)sender {
    if (!_session || _hidden) return;
    NSNumber *session = _session;
    NSAlert *a = [NSAlert new];
    a.messageText = MWL(@"Clear call history on this Mac?");
    a.informativeText = MWL(@"This removes all calls from this account’s Calls window, including filtered results. Chat messages will stay in place.");
    [a addButtonWithTitle:MWL(@"Cancel")];
    [a addButtonWithTitle:MWL(@"Clear history")].hasDestructiveAction = YES;
    [a beginSheetModalForWindow:_history completionHandler:^(NSModalResponse response) {
        if (response == NSAlertSecondButtonReturn && [self->_session isEqual:session]) {
            [self dispatch:@{@"type":@"ClearCallLog", @"session":session, @"through":@((long long)NSDate.date.timeIntervalSince1970)}];
        }
    }];
}
- (void)joinLink:(id)sender {
    if (_hidden || self.inCall) return;
    NSAlert *a = [NSAlert new];
    a.messageText = MWL(@"Join a WhatsApp call");
    NSTextField *input = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 350, 28)];
    input.placeholderString = @"https://call.whatsapp.com/…";
    a.accessoryView = input;
    [a addButtonWithTitle:MWL(@"Continue")];
    [a addButtonWithTitle:MWL(@"Cancel")];
    [a.window setInitialFirstResponder:input];
    [a beginSheetModalForWindow:_history completionHandler:^(NSModalResponse response) {
        if (response != NSAlertFirstButtonReturn || self->_hidden) return;
        NSURL *url = [NSURL URLWithString:[input.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]];
        if (![self offerCallLink:url]) {
            NSAlert *error = [NSAlert new];
            error.messageText = MWL(@"Enter a valid WhatsApp voice or video call link.");
            [error beginSheetModalForWindow:self->_history completionHandler:nil];
        }
    }];
}
- (BOOL)offerCallLink:(NSURL *)url {
    if (![@[@"http", @"https"] containsObject:url.scheme.lowercaseString] ||
        ![url.host.lowercaseString isEqual:@"call.whatsapp.com"] || url.user || url.password) return NO;
    NSArray *path = url.pathComponents;
    if (path.count != 3 || ![@[@"voice", @"audio", @"video"] containsObject:path[1]]) return NO;
    NSString *token = path[2];
    if ([token rangeOfString:@"^[A-Za-z0-9_-]{8,64}$" options:NSRegularExpressionSearch].length != token.length || token.length < 8) return NO;
    if (_hidden || ![self callAvailable]) return YES;
    if (self.inCall) { [self updateCall:YES]; return YES; }
    BOOL video = [path[1] isEqual:@"video"];
    NSAlert *a = [NSAlert new];
    a.messageText = video ? MWL(@"Join this video call?") : MWL(@"Join this voice call?");
    a.informativeText = MWL(@"Other participants may see your name and phone number. Calls use a direct connection, bypassing any configured proxy.");
    [a addButtonWithTitle:MWL(@"Cancel")];
    [a addButtonWithTitle:MWL(@"Join call")];
    if ([a runModal] == NSAlertSecondButtonReturn && !_hidden && !self.inCall) {
        [self placeCall:@{@"type":@"JoinCallLink", @"token":token, @"video":MWBool(video)}];
    }
    return YES;
}
- (BOOL)allowDirectCall {
    NSDictionary *env = NSProcessInfo.processInfo.environment;
    if (!self.usesProxy && !env[@"ALL_PROXY"] && !env[@"HTTPS_PROXY"] && !env[@"all_proxy"] && !env[@"https_proxy"]) return YES;
    NSAlert *a = [NSAlert new];
    a.messageText = MWL(@"Connect without the proxy?");
    a.informativeText = MWL(@"Calls bypass the proxy configured for WhatsApp.");
    [a addButtonWithTitle:MWL(@"Cancel")];
    [a addButtonWithTitle:MWL(@"Continue")];
    return [a runModal] == NSAlertSecondButtonReturn && !_hidden;
}
- (void)startCall:(NSString *)chat video:(BOOL)video {
    if (_hidden || !chat.length || [self privateChat:chat] || ![self callAvailable]) return;
    if (self.inCall) { [self updateCall:YES]; return; }
    if (![self allowDirectCall] || self.inCall || [self privateChat:chat]) return;
    [self placeCall:@{@"type":@"StartCall", @"chat":chat, @"video":MWBool(video)}];
}
- (void)placeCall:(NSDictionary *)command {
    // Recheck after a confirmation sheet's nested run loop.
    if (_hidden || self.inCall || ![self callAvailable]) return;
    _protectOnConnect = _answerPending = _cameraRequested = NO;
    _protectedPhase = nil;
    _live = @{@"chat":command[@"chat"] ?: @"", @"phase":@"Placing", @"video":command[@"video"]};
    _phoneOnly = NO;
    [self updateCall:YES];
    [self dispatch:command];
}

#pragma mark - Live calls

- (BOOL)inCall {
    return _live != nil && ![@[@"Ended", @"Failed"] containsObject:_live[@"phase"]];
}
- (void)buildCallWindow {
    _call = panel(MWL(@"Call"), 660, 510);
    _call.delegate = self;
    _call.collectionBehavior = NSWindowCollectionBehaviorFullScreenPrimary;
    NSView *v = _call.contentView;
    _caller = label(@"", 21, NSFontWeightSemibold);
    _caller.alignment = NSTextAlignmentCenter;
    place(v, _caller, 20, 464, 620, 30, topWide);
    _phase = label(@"", 14, NSFontWeightMedium);
    _phase.alignment = NSTextAlignmentCenter;
    _phase.textColor = NSColor.secondaryLabelColor;
    place(v, _phase, 20, 438, 620, 22, topWide);
    _remote = [[NSImageView alloc] init];
    _remote.imageScaling = NSImageScaleProportionallyUpOrDown;
    _remote.wantsLayer = YES;
    _remote.layer.backgroundColor = [NSColor colorWithSRGBRed:0.05 green:0.14 blue:0.15 alpha:1].CGColor;
    _remote.layer.cornerRadius = 16;
    _remote.layer.masksToBounds = YES;
    place(v, _remote, 18, 136, 624, 290, stretch);
    _grid=[MWCallGrid new]; _grid.hidden=YES;
    place(v,_grid,18,136,624,290,stretch);
    _local = [[NSImageView alloc] init];
    _local.imageScaling = NSImageScaleProportionallyUpOrDown;
    _local.wantsLayer = YES;
    _local.layer.cornerRadius = 10;
    _local.layer.masksToBounds = YES;
    place(v, _local, 488, 150, 140, 98, NSViewMinXMargin);
    _source = label(@"", 16, NSFontWeightMedium);
    _source.textColor = NSColor.whiteColor;
    place(v, _source, 36, 150, 430, 24, NSViewWidthSizable);
    _roster = label(@"", 12, NSFontWeightRegular);
    _roster.alignment = NSTextAlignmentCenter;
    place(v, _roster, 18, 110, 624, 20, NSViewWidthSizable);
    NSMutableArray *devices = [NSMutableArray array];
    for (NSInteger i = 0; i < 3; i++) {
        NSPopUpButton *p = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
        p.tag = i;
        p.target = self;
        p.action = @selector(device:);
        p.toolTip = @[MWL(@"Microphone"), MWL(@"Speaker"), MWL(@"Camera")][i];
        p.accessibilityLabel = p.toolTip;
        [devices addObject:p];
        place(v, p, 18 + i*190, 74, 183, 29, NSViewMinXMargin|NSViewMaxXMargin);
    }
    _pickers = devices;
    NSButton *refresh = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"arrow.clockwise" accessibilityDescription:MWL(@"Refresh devices")] target:self action:@selector(refresh:)];
    place(v, refresh, 594, 74, 48, 29, NSViewMinXMargin);
    _mic = button(MWL(@"Mute"), self, @selector(toggle:));
    _speaker = button(MWL(@"Silence"), self, @selector(toggle:));
    _camera = button(MWL(@"Camera on"), self, @selector(toggle:));
    _answer = button(MWL(@"Answer"), self, @selector(answer:));
    _answer.bezelColor = accent();
    _hang = button(MWL(@"End"), self, @selector(endCall:));
    _hang.bezelColor = NSColor.systemRedColor;
    NSArray *controls = @[_mic, _speaker, _camera, _answer, _hang];
    for (NSUInteger i = 0; i < controls.count; i++)
        place(v, controls[i], 16+126*i, 20, 124, 36, NSViewMaxXMargin | NSViewMinXMargin);
}
- (void)refresh:(id)sender {
    if (self.inCall && !_phoneOnly) [self command:@"RefreshCallDevices"];
}
- (void)updateDevices {
    NSArray *fields = @[@"microphone", @"speaker", @"camera"];
    for (NSPopUpButton *p in _pickers) {
        NSString *key = fields[p.tag];
        [p removeAllItems];
        [p addItemWithTitle:[NSString stringWithFormat:@"Default %@", key]];
        for (NSDictionary *item in _devices[[key stringByAppendingString:@"s"]]) {
            NSMenuItem *option = [[NSMenuItem alloc] initWithTitle:string(item[@"label"]) action:nil keyEquivalent:@""];
            option.representedObject = string(item[@"id"]);
            [p.menu addItem:option];
            if ([option.representedObject isEqual:_live[key]]) [p selectItem:option];
        }
    }
}
- (void)device:(NSPopUpButton *)sender {
    if (!self.inCall) return;
    NSString *type = @[@"SetCallMicrophone", @"SetCallSpeaker", @"SetCallCameraDevice"][sender.tag];
    NSString *uid = sender.selectedItem.representedObject;
    [self dispatch:uid.length ? @{@"type":type, @"item":uid} : @{@"type":type}];
}
- (void)answer:(id)sender {
    NSDictionary *ringing = _live;
    if (!_hidden && !_phoneOnly && !_answerPending && [ringing[@"phase"] isEqual:@"Incoming"] &&
        [self callAvailable] && [self allowDirectCall] && ringing == _live && !_hidden &&
        ![self privateChat:string(ringing[@"chat"])] && [self callAvailable]) {
        _answerPending = YES;
        _answer.enabled = NO;
        [self command:@"AnswerCall"];
    }
}
- (void)endCall:(id)sender {
    if (!_phoneOnly && self.inCall) [self command:[_live[@"phase"] isEqual:@"Incoming"] ? @"DeclineCall" : @"HangupCall"];
    _live = nil;
    [self updateCall:NO];
}
- (void)toggle:(NSButton *)sender {
    if (_hidden || !self.inCall || [self privateChat:string(_live[@"chat"])]) return;
    _protectedPhase = nil;
    _protectOnConnect = NO;
    NSString *command = sender == _mic ? @"SetCallMuted" : sender == _speaker ? @"SetCallSpeakerMuted" : @"SetCallCamera";
    NSString *field = sender == _mic ? @"muted" : sender == _speaker ? @"speaker_muted" : @"camera_on";
    if (sender == _camera) _cameraRequested = !flag(_live[field]);
    [self dispatch:@{@"type":command, @"value":MWBool(!flag(_live[field]))}];
}
- (void)tick {
    if (_hidden || !_live) return;
    NSString *phase = string(_live[@"phase"]);
    NSString *type = flag(_live[@"video"]) ? MWL(@"Video call") : MWL(@"Voice call");
    if ([phase isEqual:@"Active"]) phase = duration(MAX(0, NSProcessInfo.processInfo.systemUptime - _activeSince));
    if ([phase isEqual:@"Incoming"] && _lastRing + 3 < NSProcessInfo.processInfo.systemUptime) {
        _lastRing = NSProcessInfo.processInfo.systemUptime;
        [[NSSound soundNamed:@"Glass"] play];
    }
    if (_phoneOnly) phase = MWL(@"Answer on your phone");
    if (!self.inCall) phase = [string(_live[@"outcome"]) stringByReplacingOccurrencesOfString:@"_" withString:@" "].capitalizedString;
    if (flag(_live[@"video_requested"])) phase = MWL(@"Camera requested");
    _phase.stringValue = [NSString stringWithFormat:@"%@  ·  %@", type, MWL(phase.length ? phase : @"Ended")];
}
- (void)updateCall:(BOOL)show {
    [self updateButtons];
    BOOL visible = !_hidden && _live && ![self privateChat:string(_live[@"chat"])];
    if (!visible || _protectOnConnect) [self protectCall];
    if (visible && !_protectOnConnect) _protectedPhase = nil;
    if (!visible || !self.inCall) {
        [_timer invalidate]; _timer = nil;
        _local.image = _remote.image = nil;
        [_grid sync:@[] names:@{}];
        if (!visible) { [_call orderOut:nil]; return; }
        if (!_call.visible) return;
    }
    if (!_call) [self buildCallWindow];
    NSString *phase = _live[@"phase"];
    BOOL incoming = [phase isEqual:@"Incoming"];
    BOOL connected = [@[@"Connecting", @"Accepted", @"Active"] containsObject:phase];
    _caller.stringValue = [self name:string(_live[@"chat"])];
    _answer.hidden = !incoming || _phoneOnly;
    _answer.enabled = !_answerPending && [self callAvailable];
    _hang.title = !self.inCall || _phoneOnly ? MWL(@"Close") : incoming ? MWL(@"Decline") : MWL(@"End call");
    _mic.title = flag(_live[@"muted"]) ? MWL(@"Unmute") : MWL(@"Mute");
    _speaker.title = flag(_live[@"speaker_muted"]) ? MWL(@"Sound on") : MWL(@"Silence");
    _camera.title = flag(_live[@"camera_on"]) ? MWL(@"Camera off") : MWL(@"Camera on");
    _camera.enabled = _speaker.enabled = _mic.enabled = connected;
    for (NSControl *p in _pickers) p.enabled = connected;
    if (!flag(_live[@"camera_on"])) _local.image = nil;
    if (!flag(_live[@"remote_video"])) _remote.image = nil;
    _source.stringValue = _remote.image ? @"" : [NSString stringWithFormat:@"%@  ·  %@", _caller.stringValue, MWL(phase)];
    NSDictionary *group = _live[@"group"];
    NSMutableArray *names = [NSMutableArray array];
    NSMutableArray *streams=[NSMutableArray array];
    NSMutableDictionary *streamNames=[NSMutableDictionary dictionary];
    if ([group isKindOfClass:NSDictionary.class]) {
        for (NSDictionary *person in group[@"participants"]) {
            NSString *jid = string(person[@"id"]);
            if (![self privateChat:jid]) {
                NSString *name = [self name:jid];
                if (jid.length && flag(person[@"joined"]) && flag(person[@"video"]) &&
                    !streamNames[jid] && streams.count<32) {
                    [streams addObject:jid]; streamNames[jid]=name;
                }
                [names addObject:flag(person[@"joined"]) ? name : [name stringByAppendingString:@" (invited)"]];
            }
        }
    }
    BOOL cameraTile = self.inCall && streams.count && flag(_live[@"camera_on"]);
    NSImage *preview = _grid.tiles[MWCameraTile].image ?: _local.image;
    if (cameraTile) {
        [streams addObject:MWCameraTile];
        streamNames[MWCameraTile] = MWL(@"You");
    }
    [_grid sync:self.inCall ? streams : @[] names:streamNames];
    _local.hidden = cameraTile;
    if (cameraTile) {
        _grid.tiles[MWCameraTile].image = preview;
        _local.image = nil;
    } else if (self.inCall && flag(_live[@"camera_on"])) _local.image = preview;
    if (streams.count) { _source.stringValue=@""; _remote.image=nil; }
    _roster.stringValue = [names componentsJoinedByString:@", "];
    _roster.toolTip = _roster.stringValue;
    [self updateDevices];
    [self tick];
    if (show && self.inCall) {
        if (incoming) [_call orderFront:nil]; else [_call makeKeyAndOrderFront:nil];
        [self refresh:nil];
    }
    if (!_timer && self.inCall) {
        __weak MWActivity *weak = self;
        _timer = [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(__unused NSTimer *timer) {
            [weak tick];
        }];
    }
}
- (void)callEvent:(NSDictionary *)event {
    NSDictionary *item = event[@"item"];
    NSUInteger generation = integer(item[@"generation"]);
    if (_suppressedGeneration && generation == _suppressedGeneration) return;
    // Keep the other account's call intact. An unrelated incoming offer can
    // still be picked up on the phone, without seizing this Mac's devices.
    if ([item[@"phase"] isEqual:@"Incoming"] && ![self callAvailable]) {
        _suppressedGeneration = generation;
        return;
    }
    if (generation < _generation || (generation == _generation && _generation && !_live)) return;
    BOOL fresh = !_live || (generation > _generation && ![_live[@"phase"] isEqual:@"Placing"]);
    BOOL finished = [@[@"Ended", @"Failed"] containsObject:item[@"phase"]];
    if (fresh && finished) return;
    if (finished && self.inCall && _live[@"generation"] && generation != _generation) return;
    if (fresh) {
        _local.image = _remote.image = nil;
        [_grid sync:@[] names:@{}];
        _lastRing = 0;
        _protectOnConnect = _cameraRequested = NO;
        _protectedPhase = nil;
    }
    if (fresh || ![item[@"phase"] isEqual:@"Incoming"]) _answerPending = NO;
    _generation = generation;
    _phoneOnly = [event[@"type"] isEqual:@"PhoneOnlyCall"];
    _live = item;
    _activeSince = NSProcessInfo.processInfo.systemUptime - integer(item[@"elapsed"]);
    [self updateCall:fresh];
    if (finished) {
        if (_history.visible) [self command:@"LoadCallLog"];
        __weak MWActivity *weak = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            MWActivity *owner = weak;
            if (owner && owner->_live == item) { owner->_live = nil; [owner updateCall:NO]; }
        });
    }
}
- (void)video:(NSDictionary *)event {
    if (_hidden || !self.nextFrame || !_call.visible || !self.inCall || [self privateChat:string(_live[@"chat"])]) return;
    if (flag(event[@"local"]) && flag(_live[@"camera_on"])) {
        NSImage *frame = self.nextFrame(YES);
        NSImageView *preview = _grid.tiles[MWCameraTile] ?: _local;
        if (frame) preview.image = frame;
    }
    if ([event[@"peers"] count] && self.peerFrame && _live[@"group"]) {
        for (NSString *peer in event[@"peers"]) {
            if (!peer.length) continue;
            NSImageView *tile=_grid.tiles[peer];
            NSImage *image=self.peerFrame(peer);
            if (tile && image && ![self privateChat:peer]) tile.image=image;
        }
    } else if (flag(event[@"remote"]) && !_grid.order.count) {
        NSString *from = string(event[@"from"]);
        NSImage *frame = self.nextFrame(NO);
        if (frame && ![self privateChat:from]) {
            _remote.image = frame;
            _source.stringValue = from.length ? [self name:from] : @"";
        }
    }
}

#pragma mark - Status viewer

- (void)showStatuses {
    if (_hidden) return;
    if (!_feed) {
        _feed = panel(MWL(@"Status"), 810, 560);
        _feed.delegate = self;
        NSView *v = _feed.contentView;
        place(v, button(MWL(@"New status…"), self, @selector(compose:)), 14, 510, 225, 34, NSViewMinYMargin);
        _people = table(v, NSMakeRect(8, 14, 236, 480), NSViewHeightSizable, self);
        _statusTitle = label(@"", 15, NSFontWeightSemibold);
        _statusTitle.alignment = NSTextAlignmentCenter;
        place(v, _statusTitle, 253, 512, 540, 26, topWide);
        _card = [[NSView alloc] init];
        _card.wantsLayer = YES;
        _card.layer.cornerRadius = 16;
        _card.layer.masksToBounds = YES;
        place(v, _card, 253, 98, 540, 396, stretch);
        _photo = [[NSImageView alloc] init];
        _photo.imageScaling = NSImageScaleProportionallyUpOrDown;
        place(_card, _photo, 0, 0, 540, 396, stretch);
        _movie = [[AVPlayerView alloc] init];
        _movie.controlsStyle = AVPlayerViewControlsStyleInline;
        place(_card, _movie, 0, 0, 540, 396, stretch);
        _cardText = [NSTextField wrappingLabelWithString:@""];
        _cardText.font = [NSFont systemFontOfSize:24 weight:NSFontWeightSemibold];
        _cardText.textColor = NSColor.whiteColor;
        _cardText.alignment = NSTextAlignmentCenter;
        _cardText.selectable = YES;
        place(_card, _cardText, 28, 164, 484, 72, NSViewWidthSizable|NSViewMinYMargin|NSViewMaxYMargin);
        _caption = label(@"", 13, NSFontWeightRegular);
        _caption.alignment = NSTextAlignmentCenter;
        place(v, _caption, 253, 65, 540, 21, NSViewWidthSizable);
        _previous = button(MWL(@"Previous"), self, @selector(step:));
        _next = button(MWL(@"Next"), self, @selector(step:));
        _download = button(MWL(@"Download"), self, @selector(download:));
        place(v, _previous, 249, 16, 120, 32, 0);
        place(v, _download, 445, 16, 156, 32, NSViewMinXMargin|NSViewMaxXMargin);
        place(v, _next, 676, 16, 120, 32, NSViewMinXMargin);
    }
    [self groupStatuses];
    [_feed makeKeyAndOrderFront:nil];
    [self command:@"LoadStatuses"];
}
- (NSString *)statusName:(NSDictionary *)post {
    if (flag(post[@"from_me"])) return MWL(@"My status");
    NSString *sender = string(post[@"sender"]), *name = [self name:sender];
    if ([string(post[@"sender_name"]) length] && [sender hasPrefix:name]) return post[@"sender_name"];
    return name;
}
- (BOOL)viewed:(NSDictionary *)post {
    return flag(post[@"from_me"]) || flag(post[@"viewed"]) || [_seen containsObject:post[@"id"]];
}
- (NSArray<NSDictionary *> *)selectedPosts {
    NSInteger index = _people.selectedRow;
    return index < 0 || index >= (NSInteger)_groups.count ? nil : _groups[index];
}
- (NSDictionary *)currentPost {
    for (NSDictionary *post in self.selectedPosts) if ([post[@"id"] isEqual:_selectedID]) return post;
    return nil;
}
- (void)groupStatuses {
    [_expiry invalidate]; _expiry = nil;
    NSMutableDictionary<NSString *, NSMutableArray *> *bySender = [NSMutableDictionary dictionary];
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    NSTimeInterval nextExpiry = now + 86400;
    NSMutableSet *ids = [NSMutableSet set];
    for (NSDictionary *post in _statuses) {
        NSString *sender = string(post[@"sender"]);
        NSTimeInterval expires = integer(post[@"timestamp"]) + 86400;
        if (expires <= now || !sender.length || [self privateChat:sender]) continue;
        nextExpiry = MIN(nextExpiry, expires);
        [ids addObject:post[@"id"]];
        if (!bySender[sender]) bySender[sender] = [NSMutableArray array];
        [bySender[sender] addObject:post];
    }
    [_seen intersectSet:ids];
    [_requested intersectSet:ids];
    for (NSMutableArray *posts in bySender.allValues) {
        [posts sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            return [a[@"timestamp"] compare:b[@"timestamp"]];
        }];
    }
    _groups = [bySender.allValues sortedArrayUsingComparator:^NSComparisonResult(NSArray *a, NSArray *b) {
        NSDictionary *left = a.lastObject, *right = b.lastObject;
        BOOL own = flag(left[@"from_me"]);
        if (own != flag(right[@"from_me"])) return own ? NSOrderedAscending : NSOrderedDescending;
        return [right[@"timestamp"] compare:left[@"timestamp"]];
    }];
    NSInteger index = -1;
    NSDictionary *selected = nil;
    for (NSInteger i=0; i<(NSInteger)_groups.count; i++) {
        for (NSDictionary *post in _groups[i]) {
            if ([post[@"id"] isEqual:_selectedID]) { selected = post; index = i; break; }
        }
        if (selected) break;
    }
    _reload = YES;
    [_people reloadData];
    if (index < 0) [_people deselectAll:nil];
    else [_people selectRowIndexes:[NSIndexSet indexSetWithIndex:index] byExtendingSelection:NO];
    _reload = NO;
    [self showPost:selected];
    if (_groups.count) {
        __weak MWActivity *weak = self;
        _expiry = [NSTimer scheduledTimerWithTimeInterval:MAX(0.1, nextExpiry-now) repeats:NO block:^(__unused NSTimer *t) {
            [weak groupStatuses];
        }];
    }
}
- (void)stopMedia {
    [_movie.player pause];
    _movie.player = nil;
    _movie.hidden = YES;
    _selectedPath = nil;
    _photo.image = nil;
}
- (void)step:(NSButton *)sender {
    NSArray *posts = self.selectedPosts;
    NSDictionary *current = self.currentPost;
    if (!current) return;
    NSInteger i = (NSInteger)[posts indexOfObject:current] + (sender == _next ? 1 : -1);
    if (i >= 0 && i < (NSInteger)posts.count) [self showPost:posts[i]];
}
- (void)download:(id)sender {
    if (!_selectedID || !_feed.visible || _hidden) return;
    [_requested addObject:_selectedID];
    _download.title = MWL(@"Downloading…");
    _download.enabled = NO;
    [self dispatch:@{@"type":@"FetchStatusMedia", @"id":_selectedID}];
}
- (void)noteViewed {
    NSDictionary *post = self.currentPost;
    if (!post || _hidden || !_feed.keyWindow || !_feed.visible || !NSApp.active || [self viewed:post]) return;
    if ([self privateChat:post[@"sender"]] || integer(post[@"timestamp"])+86400 <= NSDate.date.timeIntervalSince1970) return;
    if (![string(post[@"content"][@"kind"]) isEqual:@"text"] && !_photo.image && !_movie.player) return;
    [_seen addObject:_selectedID];
    [self dispatch:@{@"type":@"MarkStatusViewed", @"id":_selectedID, @"sender":post[@"sender"], @"receipts":MWBool(self.receipts)}];
    if (_people.selectedRow >= 0) [_people reloadDataForRowIndexes:[NSIndexSet indexSetWithIndex:_people.selectedRow]
                                                    columnIndexes:[NSIndexSet indexSetWithIndex:0]];
}
static NSColor *colorFromARGB(NSInteger n) {
    return [NSColor colorWithSRGBRed:((n >> 16) & 255)/255.0 green:((n >> 8) & 255)/255.0 blue:(n & 255)/255.0 alpha:1];
}
- (void)showPost:(NSDictionary *)post {
    NSDictionary *content = post[@"content"];
    NSString *kind = string(content[@"kind"]), *path = string(content[@"media"][@"path"]);
    BOOL media = [kind isEqual:@"image"] || [kind isEqual:@"video"];
    BOOL failed = flag(post[@"download_failed"]);
    if (![_selectedID isEqual:post[@"id"]] || ![_selectedPath isEqual:path]) [self stopMedia];
    _selectedID = post[@"id"];
    NSArray *posts = self.selectedPosts;
    NSInteger i = post ? [posts indexOfObject:post] : -1;
    _previous.enabled = i > 0;
    _next.enabled = i >= 0 && i+1 < (NSInteger)posts.count;
    _statusTitle.stringValue = post ? [NSString stringWithFormat:@"%@  ·  %ld of %lu  ·  %@", [self statusName:post], (long)i+1, (unsigned long)posts.count, stamp(post)] : MWL(@"Status updates");
    _download.hidden = YES;
    _caption.stringValue = string(content[@"caption"]);
    _caption.toolTip = _caption.stringValue;
    NSInteger bg = integer(post[@"background"]);
    _card.layer.backgroundColor = colorFromARGB(bg ?: 0xFF133D3F).CGColor;
    NSString *text = post ? string(content[@"text"]) : (_groups.count ? MWL(@"Select a person to view their status.") : MWL(@"No recent updates. Statuses disappear after 24 hours."));
    if (media) {
        if (path.length && [NSFileManager.defaultManager fileExistsAtPath:path]) {
            if (![_selectedPath isEqual:path]) {
                _selectedPath = path;
                if ([kind isEqual:@"image"]) _photo.image = [[NSImage alloc] initWithContentsOfFile:path];
                else {
                    _movie.hidden = NO;
                    _movie.player = [AVPlayer playerWithURL:[NSURL fileURLWithPath:path]];
                    if (_feed.keyWindow) [_movie.player play];
                }
            }
        }
        if (!_photo.image && !_movie.player) {
            text = failed ? MWL(@"This update couldn’t be downloaded.") : MWL(@"Downloading update…");
            _download.hidden = NO;
            _download.enabled = YES;
            _download.title = MWL(@"Retry download");
            if (!failed && ![_requested containsObject:_selectedID]) [self download:nil];
        }
    }
    _cardText.hidden = !text.length;
    _cardText.stringValue = text;
    _cardText.toolTip = text;
    CGFloat w = _card.bounds.size.width - 56;
    CGFloat h = MIN(_card.bounds.size.height-24, [_cardText.cell cellSizeForBounds:NSMakeRect(0,0,w,CGFLOAT_MAX)].height+4);
    _cardText.frame = NSMakeRect(28, (_card.bounds.size.height-h)/2, w, h);
    [self noteViewed];
}

#pragma mark - Status composer

- (void)compose:(id)sender {
    if (_hidden) return;
    if (!_compose) {
        _compose = panel(MWL(@"New status"), 520, 410);
        _compose.delegate = self;
        NSView *v = _compose.contentView;
        _postHint = label(MWL(@"Visible to your status audience for 24 hours."), 13, NSFontWeightRegular);
        _postHint.textColor = NSColor.secondaryLabelColor;
        place(v, _postHint, 18, 367, 484, 22, topWide);
        _preview = [[NSImageView alloc] init];
        _preview.imageScaling = NSImageScaleProportionallyUpOrDown;
        place(v, _preview, 18, 179, 484, 175, topWide);
        NSScrollView *scroll = [NSTextView scrollableTextView];
        scroll.hasVerticalScroller = YES;
        _draft = scroll.documentView;
        _draft.richText = NO;
        _draft.allowsUndo = YES;
        _draft.textContainerInset = NSMakeSize(12,12);
        _draft.font = [NSFont systemFontOfSize:19 weight:NSFontWeightMedium];
        _draft.textColor = NSColor.whiteColor;
        _draft.insertionPointColor = NSColor.whiteColor;
        _draft.accessibilityLabel = MWL(@"Status or photo caption");
        place(v, scroll, 18, 72, 484, 282, stretch);
        _pick = button(MWL(@"Add photo…"), self, @selector(pick:));
        place(v, _pick, 13, 19, 155, 32, 0);
        _palette = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
        [_palette addItemsWithTitles:@[MWL(@"Teal"), MWL(@"Blue"), MWL(@"Berry"), MWL(@"Coral"), MWL(@"Violet"), MWL(@"Charcoal")]];
        _palette.target = self;
        _palette.action = @selector(color:);
        _palette.accessibilityLabel = MWL(@"Status background");
        place(v, _palette, 177, 19, 140, 32, 0);
        _post = button(MWL(@"Post status"), self, @selector(post:));
        _post.bezelColor = accent();
        place(v, _post, 360, 19, 148, 32, NSViewMinXMargin);
        [self updateDraft];
    }
    [_compose makeKeyAndOrderFront:nil];
    [_compose makeFirstResponder:_draft];
}
- (NSNumber *)background {
    return @[@0xFF086D67, @0xFF26569A, @0xFF92275C, @0xFFAF4538, @0xFF6D4099, @0xFF2E343A][_palette.indexOfSelectedItem];
}
- (void)color:(id)sender {
    _draft.backgroundColor = _pickedPath ? NSColor.textBackgroundColor : colorFromARGB(self.background.integerValue);
    _draft.textColor = _draft.insertionPointColor = _pickedPath ? NSColor.textColor : NSColor.whiteColor;
}
- (void)updateDraft {
    BOOL photo = _pickedPath != nil;
    _pick.title = photo ? MWL(@"Remove photo") : MWL(@"Add photo…");
    _preview.hidden = !photo;
    _palette.hidden = photo;
    NSRect frame = _draft.enclosingScrollView.frame;
    frame.size.height = _compose.contentView.bounds.size.height - (photo ? 318 : 128);
    _draft.enclosingScrollView.frame = frame;
    _post.enabled = _pick.enabled = _palette.enabled = _draft.editable = !_posting;
    _post.title = _posting ? MWL(@"Posting…") : MWL(@"Post status");
    [self color:nil];
}
- (void)pick:(id)sender {
    if (_pickedPath) {
        _pickedPath = nil;
        _preview.image = nil;
        [self updateDraft];
        return;
    }
    NSOpenPanel *picker = [NSOpenPanel openPanel];
    picker.allowedContentTypes = @[UTTypeJPEG,UTTypePNG,UTTypeWebP];
    [picker beginSheetModalForWindow:_compose completionHandler:^(NSModalResponse result) {
        if (result != NSModalResponseOK || self->_hidden) return;
        NSImage *img = [[NSImage alloc] initWithContentsOfURL:picker.URL];
        if (!img) { self->_postHint.stringValue = MWL(@"Choose a readable JPEG, PNG or WebP image."); return; }
        self->_pickedPath = picker.URL.path;
        self->_preview.image = img;
        [self updateDraft];
    }];
}
- (void)post:(id)sender {
    if (_posting || _hidden) return;
    NSString *text = [_draft.string stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!text.length && !_pickedPath) { [_compose makeFirstResponder:_draft]; NSBeep(); return; }
    _posting = YES;
    _attempt++;
    [self updateDraft];
    if (_pickedPath) {
        [self dispatch:@{@"type":@"SendStatusImage", @"path":_pickedPath, @"caption":text.length ? text : NSNull.null, @"attempt":@(_attempt)}];
    } else {
        [self dispatch:@{@"type":@"SendStatusText", @"text":text, @"background":self.background, @"attempt":@(_attempt)}];
    }
}

#pragma mark - Events

- (void)handleEvent:(NSDictionary *)event {
    NSString *type = event[@"type"];
    if ([type isEqual:@"Call"] || [type isEqual:@"PhoneOnlyCall"]) {
        [self callEvent:event];
    } else if ([type isEqual:@"CallVideo"]) {
        [self video:event];
    } else if ([type isEqual:@"CallDevices"]) {
        _devices = event[@"item"];
        if (_call.visible && !_hidden) [self updateDevices];
    } else if ([type isEqual:@"CallLog"]) {
        _entries = event[@"entries"];
        _session = event[@"session"];
        if (!_hidden && _history.visible) [self filterHistory:nil];
    } else if ([type isEqual:@"CallLogClearFailed"] && !_hidden && _history.visible) {
        NSAlert *error = [NSAlert new];
        error.messageText = MWL(@"Couldn’t clear call history.");
        [error beginSheetModalForWindow:_history completionHandler:nil];
    } else if ([type isEqual:@"Statuses"]) {
        _statuses = event[@"items"];
        if (!_hidden && _feed.visible) [self groupStatuses];
    } else if (([type isEqual:@"StatusPosted"] || [type isEqual:@"StatusFailed"]) && _posting && (NSUInteger)integer(event[@"attempt"]) == _attempt) {
        _posting = NO;
        if ([type isEqual:@"StatusPosted"]) {
            [_compose orderOut:nil];
            _draft.string = @"";
            [_draft.undoManager removeAllActions];
            _pickedPath = nil;
            _preview.image = nil;
            _postHint.stringValue = MWL(@"Visible to your status audience for 24 hours.");
            [self command:@"LoadStatuses"];
        } else {
            _postHint.stringValue = string(event[@"error"]);
            _postHint.toolTip = _postHint.stringValue;
        }
        [self updateDraft];
    }
}
@end
