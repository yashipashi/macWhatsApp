#import "MWApp.h"
#import "MWConversationSearch.h"
#import "MWLocalization.h"
#import "MWSpotlightSources.h"
#import "MWDemo.h"
#import <Contacts/Contacts.h>

// Only materialize visible result cells. The scanner sends incremental batches
// and each hit retains its own origin even after the transcript changes pages.
@interface MWResultCell : NSTableCellView
@property NSTextField *source, *date, *snippet;
@end

@implementation MWResultCell
- (BOOL)isFlipped { return YES; }
- (instancetype)init {
    if ((self=[super initWithFrame:NSZeroRect])) {
        _source=MWLabel(@"",12,NSFontWeightSemibold);
        _date=MWLabel(@"",11,NSFontWeightRegular);
        _date.textColor=NSColor.secondaryLabelColor;
        _snippet=MWLabel(@"",13,NSFontWeightRegular);
        _snippet.usesSingleLineMode=NO;
        _snippet.maximumNumberOfLines=2;
        _snippet.cell.wraps=YES;
        _snippet.cell.truncatesLastVisibleLine=YES;
        for (NSTextField *field in @[_source,_date,_snippet]) [self addSubview:field];
    }
    return self;
}
- (void)layout {
    [super layout];
    CGFloat w=NSWidth(self.bounds), d=MIN(w*.49,ceil(_date.intrinsicContentSize.width)+2);
    BOOL rtl=MWRightToLeft();
    _date.frame=NSMakeRect(rtl?11:w-d-11,7,d,17);
    _source.frame=NSMakeRect(rtl?d+17:11,6,MAX(0,w-d-28),18);
    _snippet.frame=NSMakeRect(11,26,MAX(0,w-22),35);
}
@end

@interface MWChatResults : MWPane <NSTableViewDelegate,NSTableViewDataSource>
@property NSMutableArray<NSDictionary *> *hits;
@property NSString *term;
@property NSSegmentedControl *scope;
@property (copy) void (^jump)(NSDictionary *);
- (void)clear;
- (void)append:(NSArray *)hits progress:(NSDictionary *)progress;
- (void)navigate:(SEL)command;
@end

@implementation MWChatResults {
    NSTextField *_status;
    NSScrollView *_scroll;
    NSTableView *_table;
    NSDateFormatter *_dates;
}
- (instancetype)init {
    if ((self=[super initWithFrame:NSZeroRect])) {
        self.fill=NSColor.controlBackgroundColor;
        self.stroke=NSColor.separatorColor;
        _hits=[NSMutableArray array];
        _dates=[NSDateFormatter new];
        _dates.dateStyle=NSDateFormatterShortStyle;
        _dates.timeStyle=NSDateFormatterShortStyle;
        _status=MWLabel(@"",12,NSFontWeightMedium);
        _status.textColor=NSColor.secondaryLabelColor;
        _scope=[NSSegmentedControl segmentedControlWithLabels:@[MWL(@"This Chat"),MWL(@"All Chats")]
            trackingMode:NSSegmentSwitchTrackingSelectOne target:nil action:NULL];
        _scope.segmentDistribution=NSSegmentDistributionFillEqually;
        _scope.selectedSegment=0;
        [self addSubview:_scope];
        _scroll=[NSScrollView new];
        _scroll.hasVerticalScroller=YES;
        _scroll.autohidesScrollers=YES;
        _table=[[NSTableView alloc] initWithFrame:NSMakeRect(0,0,300,100)];
        _table.autoresizingMask=NSViewWidthSizable;
        _table.headerView=nil;
        _table.style=NSTableViewStylePlain;
        _table.intercellSpacing=NSZeroSize;
        _table.rowHeight=66;
        _table.gridStyleMask=NSTableViewSolidHorizontalGridLineMask;
        _table.columnAutoresizingStyle=NSTableViewLastColumnOnlyAutoresizingStyle;
        NSTableColumn *column=[[NSTableColumn alloc] initWithIdentifier:@"Match"];
        column.resizingMask=NSTableColumnAutoresizingMask;
        [_table addTableColumn:column];
        _table.delegate=self; _table.dataSource=self;
        _table.target=self; _table.action=@selector(activate:);
        _scroll.documentView=_table;
        [self addSubview:_status]; [self addSubview:_scroll];
    }
    return self;
}
- (void)layout {
    [super layout];
    CGFloat w=NSWidth(self.bounds), h=NSHeight(self.bounds);
    _scope.frame=NSMakeRect(9,6,MAX(0,w-18),26);
    _status.frame=NSMakeRect(11,36,MAX(0,w-22),18);
    _scroll.frame=NSMakeRect(1,60,MAX(0,w-2),MAX(0,h-61));
    [_scroll tile];
    CGFloat cw=_scroll.contentSize.width;
    if (cw>0 && fabs(_table.tableColumns.firstObject.width-cw)>.5) {
        _table.tableColumns.firstObject.width=cw;
        [_table sizeLastColumnToFit];
    }
}
- (void)clear {
    [_hits removeAllObjects]; _term=nil;
    [_table deselectAll:nil]; [_table reloadData]; [_table scrollPoint:NSZeroPoint];
    _status.stringValue=@""; _status.toolTip=nil;
}
- (void)append:(NSArray *)hits progress:(NSDictionary *)p {
    if ([p[@"failed"] boolValue]) {
        [self clear]; _status.stringValue=MWL(@"Unable to search this history"); return;
    }
    if (hits.count) {
        [_hits addObjectsFromArray:hits];
        if (hits.count==_hits.count) [_table reloadData];
        else [_table noteNumberOfRowsChanged];
    }
    NSString *count=_hits.count ? MWLCount(@"{} match",@"{} matches",_hits.count) : MWL(@"No matches");
    NSString *detail=@"";
    if (![p[@"done"] boolValue]) {
        if (!_hits.count) count=MWL(@"Searching…");
        if ([p[@"scannedDocuments"] unsignedIntegerValue])
            detail=MWLFill(@"{done} of {total} files",@{@"done":[p[@"scannedDocuments"] stringValue],@"total":[p[@"documents"] stringValue]});
        else if ([p[@"totalChats"] unsignedIntegerValue])
            detail=MWLFill(@"{done} of {total} chats",@{@"done":[p[@"chats"] stringValue],@"total":[p[@"totalChats"] stringValue]});
        else if ([p[@"checked"] unsignedIntegerValue])
            detail=MWLCount(@"{} message checked",@"{} messages checked",[p[@"checked"] unsignedIntegerValue]);
    } else if ([p[@"unavailable"] unsignedIntegerValue]) {
        detail=MWLCount(@"{} file skipped",@"{} files skipped",[p[@"unavailable"] unsignedIntegerValue]);
    }
    _status.stringValue=detail.length ? [NSString stringWithFormat:@"%@  ·  %@",count,detail] : count;
    _status.toolTip=[p[@"unavailable"] unsignedIntegerValue] ?
        MWL(@"Some documents are missing, too large, locked or have no supported text.") : _status.stringValue;
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView { return _hits.count; }
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    MWResultCell *cell=[table makeViewWithIdentifier:column.identifier owner:self];
    if (!cell) { cell=[MWResultCell new]; cell.identifier=column.identifier; }
    NSDictionary *hit=_hits[row];
    NSString *file=hit[@"fileName"] ?: ([hit[@"inside"] boolValue]?MWL(@"Document"):nil);
    NSString *medium=hit[@"medium"];
    if ([hit[@"name"] length]) medium=[NSString stringWithFormat:@"%@ · %@",hit[@"name"],medium];
    cell.source.stringValue=file.length ? [NSString stringWithFormat:@"%@ · %@",medium,file] : medium;
    cell.date.stringValue=[_dates stringFromDate:[NSDate dateWithTimeIntervalSince1970:[hit[@"timestamp"] doubleValue]]];
    NSMutableAttributedString *text=[[NSMutableAttributedString alloc] initWithString:hit[@"snippet"]
        attributes:@{NSFontAttributeName:cell.snippet.font}];
    NSRange match=[text.string rangeOfString:_term options:NSCaseInsensitiveSearch|NSDiacriticInsensitiveSearch|NSWidthInsensitiveSearch];
    if (match.length) [text addAttribute:NSFontAttributeName value:[NSFont systemFontOfSize:13 weight:NSFontWeightBold] range:match];
    cell.snippet.attributedStringValue=text;
    cell.toolTip=[NSString stringWithFormat:@"%@\n%@",cell.source.stringValue,text.string];
    cell.needsLayout=YES;
    return cell;
}
- (void)activate:(id)sender {
    NSInteger row=_table.selectedRow;
    if (row>=0 && row<_hits.count && _jump) _jump(_hits[row]);
}
- (void)navigate:(SEL)command {
    if (!_hits.count) return;
    NSInteger row=_table.selectedRow;
    if (row<0) row=command==@selector(moveUp:) ? (NSInteger)_hits.count-1 : 0;
    else if (command==@selector(moveDown:)) row=MIN((NSInteger)_hits.count-1,row+1);
    else if (command==@selector(moveUp:)) row=MAX(0,row-1);
    [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
    [_table scrollRowToVisible:row];
    if (command==@selector(insertNewline:)) [self activate:nil];
}
@end

@implementation MWApp (ChatSearch)
- (BOOL)canSearchSource:(NSString *)jid {
    return jid.length && [_store visible:jid] && ![_store.chats[jid][@"locked"] boolValue];
}
- (BOOL)canSearchChat {
    if (_locked || !_cover.hidden || !_active || _active.store!=_store) return NO;
    return (_searchAllChats || !_store.selection) ? _store.chats.count>0 : [self canSearchSource:_store.selection];
}
- (BOOL)currentSearch:(MWConversationSearch *)scan {
    if (!scan || scan!=_chatScan || scan.allChats!=_searchAllChats || ![self canSearchChat] ||
        ![scan.account isEqual:(_store.me[@"id"] ?: @"")]) return NO;
    if (_searchAllChats) return _searchRevision==_store.nameRevision && _searchRosterCount==_store.chats.count &&
        (!_searchResolved || !_chatSources || _chatSources.isCurrent);
    return ![self resolvingHistoryLinks] && [scan.chat isEqual:_store.selection] &&
        scan.apple==[self appleHistory] && [scan.linkedChats isEqual:[self linkedWhatsAppChats:scan.chat]];
}
- (void)finishSearchJump {
    NSDictionary *hit=_pendingSearchHit;
    if (!hit) return;
    NSString *primary=hit[@"primary"], *source=hit[@"chat"];
    if (![_store.selection isEqual:primary] || ![self currentSearch:_chatScan] ||
        ![self canSearchSource:primary] || ![self canSearchSource:source]) {
        _pendingSearchHit=nil;
        return;
    }
    // Changing chats starts a fresh asynchronous resolution of address and
    // number choices. Wait for it before seeking, even on the first match.
    if ([self resolvingHistoryLinks]) return;
    _pendingSearchHit=nil;
    if (([hit[@"apple"] boolValue] && ![self appleHistory]) ||
        (![primary isEqual:source] && ![[self linkedWhatsAppChats:primary] containsObject:source])) {
        [self toast:MWL(@"This history is no longer linked.")];
        return;
    }
    [self showSharedMessage:hit[@"id"] source:source primary:primary timestamp:[hit[@"timestamp"] longLongValue]];
}
- (void)openSearchHit:(NSDictionary *)hit {
    if (![self currentSearch:_chatScan]) return;
    NSString *primary=_searchAllChats ? hit[@"primary"] : _store.selection;
    if (![self canSearchSource:primary] || ![self canSearchSource:hit[@"chat"]]) return;
    if (_demo) { [self showChat:primary message:hit[@"id"]]; return; }
    if (!_searchAllChats) {
        [self showSharedMessage:hit[@"id"] source:hit[@"chat"] primary:primary timestamp:[hit[@"timestamp"] longLongValue]];
        return;
    }
    _pendingSearchHit=hit;
    if (![_store.selection isEqual:primary]) [self showChat:primary message:nil];
    [self finishSearchJump];
}
- (void)buildChatSearch {
    _chatSearch=[NSSearchField new];
    _chatSearch.controlSize=NSControlSizeLarge;
    _chatSearch.bezelStyle=NSTextFieldRoundedBezel;
    _chatSearch.font=[NSFont systemFontOfSize:13];
    _chatSearch.toolTip=MWL(@"Search linked messages, attachments and document text");
    _chatSearch.delegate=self; _chatSearch.sendsSearchStringImmediately=YES;
    MWChatResults *results=[MWChatResults new];
    _chatResults=results; _chatResults.hidden=YES;
    results.scope.target=self;
    results.scope.action=@selector(changeChatScope:);
    [self refreshSearchScope];
    __weak MWApp *weak=self;
    results.jump=^(NSDictionary *hit) { [weak openSearchHit:hit]; };
}
- (void)refreshSearchScope {
    if (!_chatResults) return;
    BOOL all=_searchAllChats || !_store.selection;
    _chatSearch.placeholderString=_chatSearch.accessibilityLabel=MWL(all ? @"Find in All Chats" : @"Find in Chat");
    NSSegmentedControl *scope=((MWChatResults *)_chatResults).scope;
    [scope setLabel:MWL(@"This Chat") forSegment:0];
    [scope setLabel:MWL(@"All Chats") forSegment:1];
    [scope setEnabled:[self canSearchSource:_store.selection] forSegment:0];
    scope.selectedSegment=all ? 1 : 0;
    NSMenu *menu=[NSMenu new];
    menu.autoenablesItems=NO;
    for (NSInteger i=0;i<2;i++) {
        NSMenuItem *entry=[menu addItemWithTitle:[scope labelForSegment:i] action:@selector(find:) keyEquivalent:@""];
        entry.target=self; entry.tag=i+1;
        entry.enabled=[scope isEnabledForSegment:i];
        entry.state=i==scope.selectedSegment ? NSControlStateValueOn : NSControlStateValueOff;
    }
    _chatSearch.searchMenuTemplate=menu;
}
- (void)setSearchAllChats:(BOOL)all {
    if (_searchAllChats==all) return;
    _searchAllChats=all;
    [self refreshSearchScope];
    _chatSearch.enabled=[self canSearchChat];
    if (_chatSearch.stringValue.length) [self chatQueryChanged];
}
- (void)changeChatScope:(NSSegmentedControl *)sender {
    [self setSearchAllChats:sender.selectedSegment==1];
    [_window makeFirstResponder:_chatSearch];
}
- (void)stopChatScan {
    [_searchTimer invalidate]; _searchTimer=nil;
    [_chatScan cancel]; _chatScan=nil;
    if (_searchContactsObserver) [NSNotificationCenter.defaultCenter removeObserver:_searchContactsObserver];
    _searchContactsObserver=nil;
    _chatSources=nil; _pendingSearchHit=nil; _searchResolved=NO;
    [(MWChatResults *)_chatResults clear];
}
- (void)resetChatSearch {
    [self stopChatScan];
    _searchAllChats=NO;
    [self refreshSearchScope];
    _chatSearch.stringValue=@"";
    if (!_chatResults.hidden) { _chatResults.hidden=YES; _root.needsLayout=YES; }
}
- (void)chatQueryChanged {
    [self stopChatScan];
    if (!_store.selection) _searchAllChats=YES;
    NSString *term=[_chatSearch.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    _chatResults.hidden=!term.length;
    _root.needsLayout=YES;
    if (!term.length) return;
    [(MWChatResults *)_chatResults append:@[] progress:@{}];
    __weak MWApp *weak=self;
    _searchTimer=[NSTimer scheduledTimerWithTimeInterval:.22 repeats:NO block:^(NSTimer *timer) {
        MWApp *app=weak; if (!app || app->_searchTimer!=timer) return;
        app->_searchTimer=nil; [app updateChatSearch];
    }];
}
- (void)updateChatSearch {
    NSSegmentedControl *scope=((MWChatResults *)_chatResults).scope;
    if ([scope isEnabledForSegment:0]!=[self canSearchSource:_store.selection] ||
        scope.selectedSegment!=((_searchAllChats || !_store.selection) ? 1 : 0)) [self refreshSearchScope];
    _chatSearch.enabled=[self canSearchChat];
    if (_chatResults.hidden || _searchTimer) return;
    if (!_chatSearch.enabled) { [self resetChatSearch]; return; }
    if ([self currentSearch:_chatScan]) { [self finishSearchJump]; return; }
    [self stopChatScan];
    MWChatResults *results=(id)_chatResults;
    [results append:@[] progress:@{}];
    if (!_searchAllChats && [self resolvingHistoryLinks]) return;
    NSString *jid=_store.selection, *account=_store.me[@"id"] ?: @"";
    MWEngine *engine=_active.engine;
    MWConversationArchive archive=^NSDictionary *(NSDictionary *request){ return MWClean([engine phoneArchive:request]); };
    __weak MWApp *weak=self;
    if (_searchAllChats) {
        _searchRevision=_store.nameRevision;
        _searchRosterCount=_store.chats.count;
        MWSpotlightSources *sources=_chatSources=[self allChatSearchSources];
        NSMutableArray *demo=nil;
        if (_demo) {
            demo=[NSMutableArray array];
            for (NSString *chat in _store.chats) if ([self canSearchSource:chat])
                [demo addObject:@{@"chat":chat,@"primary":chat,@"name":MWName(_store.chats[chat])}];
        } else {
            _searchContactsObserver=[NSNotificationCenter.defaultCenter addObserverForName:CNContactStoreDidChangeNotification
                object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){
                    MWApp *app=weak;
                    if (app && app->_searchAllChats && app->_chatScan) [app chatQueryChanged];
                }];
        }
        _chatScan=[[MWConversationSearch alloc] initWithAccount:account roster:^NSArray *(BOOL (^cancelled)(void)) {
            if (demo) return demo;
            return [sources resolve:cancelled] ? sources.chats : nil;
        } appleForChat:^MWAppleHistory *(NSString *chat){ return [sources appleForChat:chat]; } archive:archive];
    } else {
        _chatScan=[[MWConversationSearch alloc] initWithChat:jid account:account
            linkedChats:[self linkedWhatsAppChats:jid] apple:[self appleHistory] archive:archive];
    }
    __weak MWConversationSearch *generation=_chatScan;
    results.term=[_chatSearch.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    MWConversationSearchUpdate deliver=^(NSArray *hits, NSDictionary *progress) {
        MWApp *app=weak;
        if (!app || !generation || generation!=app->_chatScan) return;
        if (generation.allChats && ![progress[@"failed"] boolValue]) app->_searchResolved=YES;
        if (![app currentSearch:generation]) { [app chatQueryChanged]; return; }
        if (generation.allChats) for (NSDictionary *hit in hits) {
            if (![app canSearchSource:hit[@"primary"]] || ![app canSearchSource:hit[@"chat"]]) {
                [app chatQueryChanged]; return;
            }
        }
        [(MWChatResults *)app->_chatResults append:hits progress:progress];
    };
    if (_demo) [_chatScan startQuery:results.term messages:_searchAllChats ? [MWDemo searchRows:_active] : _store.messages update:deliver];
    else [_chatScan startQuery:results.term update:deliver];
}
- (void)invalidateChatSearchForEvent:(NSDictionary *)event {
    NSString *type=event[@"type"];
    if (_searchAllChats) {
        // Incoming traffic in unrelated groups must not restart an expensive
        // document scan. Invalidate access changes, deletions and edits.
        if (_store.nameRevision!=_searchRevision || _store.chats.count!=_searchRosterCount ||
            [@[@"ChatCleared",@"MessageDeleted",@"ChatRemoved",@"MessageUpdated",@"AppleChanged",@"Chats"] containsObject:type] ||
            ([type isEqual:@"ChatUpdated"] && [event[@"item"][@"locked"] boolValue])) [self chatQueryChanged];
        return;
    }
    if (![@[@"ChatCleared",@"MessageDeleted",@"ChatRemoved",@"MessageUpdated",@"AppleChanged",@"Incoming"] containsObject:type]) return;
    NSString *jid=event[@"chat"] ?: event[@"item"][@"chat"];
    if (!jid || [_chatScan.chat isEqual:jid] || [_chatScan.linkedChats containsObject:jid]) [self chatQueryChanged];
}
- (BOOL)chatSearchCommand:(SEL)command {
    if (command==@selector(cancelOperation:)) {
        [self resetChatSearch]; [_window makeFirstResponder:_store.selection ? (NSResponder *)_input : _search]; return YES;
    }
    if (command!=@selector(moveUp:) && command!=@selector(moveDown:) && command!=@selector(insertNewline:)) return NO;
    [(MWChatResults *)_chatResults navigate:command]; return YES;
}
@end
