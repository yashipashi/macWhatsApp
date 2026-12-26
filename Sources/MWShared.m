#import "MWLocalization.h"
#import "MWApp.h"
#import "MWFormatting.h"

// The worker returns an archive snapshot, newest first. Treat remote links and
// file names as plain labels. Nothing here reads files or resolves remote URLs.
static NSArray<NSString *> *sharedSections(void) { return @[MWL(@"Media"), MWL(@"Files"), MWL(@"Links")]; }
static NSArray<NSString *> *sharedKeys(void) { return @[@"media", @"docs", @"links"]; }

static MWRow *sharedRow(MWRow *record, NSInteger section, NSDateFormatter *dates, MWStore *store) {
    NSString *mid=section==2 ? record[@"message"] : record[@"id"];
    if (!mid.length) return nil;
    MWRow *content=record[@"content"];
    NSString *symbol=@"link", *title=record[@"title"], *detail=record[@"url"];
    if (section==2) {
        if (!title.length) { title=detail; detail=MWL(@"Web link"); }
    } else {
        BOOL video=[content[@"kind"] isEqual:@"video"];
        symbol=section==1 ? @"doc.text" : video ? @"video" : @"photo";
        NSString *kind=section==1 ? MWL(@"Document") : [content[@"gif"] boolValue] ? @"GIF" : video ? MWL(@"Video") : MWL(@"Photo");
        NSString *caption=content[@"caption"];
        title=section==1 ? content[@"file_name"] : caption;
        if (!title.length) title=kind;
        NSMutableArray *parts=[NSMutableArray array];
        NSString *sender=[store authorForMessage:record];
        if (sender.length) [parts addObject:sender];
        if (![title isEqual:kind] && section!=1) [parts addObject:kind];
        long long bytes=[content[@"media"][@"size"] longLongValue];
        if (bytes>0) [parts addObject:[NSByteCountFormatter stringFromByteCount:bytes countStyle:NSByteCountFormatterCountStyleFile]];
        if (section==1 && caption.length) [parts addObject:caption];
        detail=[parts componentsJoinedByString:@"  ·  "];
    }
    if (!title.length) return nil;
    NSString *date=record[@"timestamp"] ? [dates stringFromDate:[NSDate dateWithTimeIntervalSince1970:[record[@"timestamp"] doubleValue]]] : @"";
    return @{@"id":mid,@"symbol":symbol,@"heading":title,@"detail":detail ?: @"",@"date":date};
}

@interface MWSharedCell : NSTableCellView
@property NSTextField *date, *detail;
@end
@implementation MWSharedCell
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self=[super initWithFrame:frame])) {
        self.identifier=@"shared";
        NSImageView *icon=[[NSImageView alloc] initWithFrame:NSMakeRect(9,16,24,24)];
        icon.contentTintColor=MWAccent();
        NSTextField *heading=MWLabel(@"",14,NSFontWeightMedium);
        _detail=MWLabel(@"",12,NSFontWeightRegular);
        _date=MWLabel(@"",11,NSFontWeightRegular);
        _date.alignment=NSTextAlignmentRight;
        _date.textColor=_detail.textColor=NSColor.secondaryLabelColor;
        for (NSView *v in @[icon,heading,_detail,_date]) [self addSubview:v];
        self.imageView=icon;
        self.textField=heading;
    }
    return self;
}
- (void)layout {
    [super layout];
    CGFloat width=NSWidth(self.bounds);
    self.textField.frame=NSMakeRect(45,27,MAX(0,width-225),20);
    _date.frame=NSMakeRect(width-178,28,169,17);
    _detail.frame=NSMakeRect(45,8,MAX(0,width-54),17);
}
@end

@interface MWSharedSheet : NSWindow <NSTableViewDelegate, NSTableViewDataSource, NSSearchFieldDelegate>
@property (weak) MWAccount *owner;
@property (copy) NSString *chat;
@property NSNumber *requestID;
@property (copy) NSString *messageID;
- (instancetype)initForChat:(NSString *)chat owner:(MWAccount *)owner;
- (void)loadSnapshot:(MWRow *)event;
@end

@implementation MWSharedSheet {
    NSSegmentedControl *_tabs;
    NSSearchField *_filter;
    NSButton *_open;
    NSTableView *_list;
    NSTextField *_status, *_empty;
    NSArray<NSArray *> *_sections;
    NSArray<MWRow *> *_rows;
    NSArray<NSNumber *> *_truncated;
}
- (instancetype)initForChat:(NSString *)chat owner:(MWAccount *)owner {
    if (!(self=[super initWithContentRect:NSMakeRect(0,0,640,520) styleMask:NSWindowStyleMaskTitled
                                  backing:NSBackingStoreBuffered defer:NO])) return nil;
    self.releasedWhenClosed=NO;
    self.restorable=NO;
    self.title=MWL(@"Photos, files and links");
    _owner=owner;
    _chat=chat.copy;
    static uint64_t serial=0; // All sheet creation is on the main thread.
    _requestID=@(++serial);
    NSTextField *heading=MWLabel(MWName(owner.store.chats[chat]),19,NSFontWeightSemibold);
    heading.frame=NSMakeRect(22,471,596,27);
    _tabs=[NSSegmentedControl segmentedControlWithLabels:sharedSections() trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(changed:)];
    _tabs.frame=NSMakeRect(18,426,604,32);
    _tabs.selectedSegment=0;
    _tabs.enabled=NO;
    _tabs.accessibilityLabel=MWL(@"Shared content type");
    _tabs.toolTip=MWL(@"Command-1 for media, Command-2 for files, Command-3 for links");
    for (NSInteger i=0;i<3;i++) [_tabs setWidth:194 forSegment:i];
    _filter=[[NSSearchField alloc] initWithFrame:NSMakeRect(22,389,596,27)];
    _filter.delegate=self;
    _filter.placeholderString=MWL(@"Search shared content");
    _filter.sendsSearchStringImmediately=YES;
    _filter.accessibilityLabel=MWL(@"Search the selected category");
    _filter.enabled=NO;
    NSScrollView *scroll=[[NSScrollView alloc] initWithFrame:NSMakeRect(22,72,596,304)];
    scroll.hasVerticalScroller=YES;
    scroll.borderType=NSBezelBorder;
    _list=[[NSTableView alloc] initWithFrame:scroll.contentView.bounds];
    _list.headerView=nil;
    _list.style=NSTableViewStylePlain;
    _list.rowHeight=56;
    _list.intercellSpacing=NSZeroSize;
    _list.usesAlternatingRowBackgroundColors=YES;
    _list.columnAutoresizingStyle=NSTableViewLastColumnOnlyAutoresizingStyle;
    NSTableColumn *column=[[NSTableColumn alloc] initWithIdentifier:@"item"];
    column.width=NSWidth(scroll.contentView.bounds);
    [_list addTableColumn:column];
    _list.delegate=self;
    _list.dataSource=self;
    _list.target=self;
    _list.doubleAction=@selector(openMessage:);
    _list.accessibilityLabel=MWL(@"Shared items");
    scroll.documentView=_list;
    _empty=MWLabel(MWL(@"Loading shared content…"),14,NSFontWeightRegular);
    _empty.alignment=NSTextAlignmentCenter;
    _empty.textColor=NSColor.secondaryLabelColor;
    _empty.frame=NSMakeRect(37,213,566,24);
    _status=MWLabel(@"",12,NSFontWeightRegular);
    _status.textColor=NSColor.secondaryLabelColor;
    _status.frame=NSMakeRect(22,25,318,20);
    NSButton *close=[NSButton buttonWithTitle:MWL(@"Close") target:self action:@selector(cancelOperation:)];
    close.frame=NSMakeRect(345,18,100,34);
    close.keyEquivalent=@"\033";
    _open=[NSButton buttonWithTitle:MWL(@"Go to Message") target:self action:@selector(openMessage:)];
    _open.frame=NSMakeRect(450,18,172,34);
    _open.enabled=NO;
    _open.keyEquivalent=@"\r";
    for (NSView *v in @[heading,_tabs,_filter,scroll,_empty,_status,close,_open]) [self.contentView addSubview:v];
    _tabs.nextKeyView=_filter;
    _filter.nextKeyView=_list;
    _list.nextKeyView=_open;
    _open.nextKeyView=close;
    close.nextKeyView=_tabs;
    return self;
}
- (void)loadSnapshot:(MWRow *)event {
    if (_sections) return;
    if (event[@"error"]) {
        _empty.stringValue=MWL(@"Unable to load shared content. Close and try again.");
        return;
    }
    NSDateFormatter *dates=[NSDateFormatter new];
    dates.dateStyle=NSDateFormatterMediumStyle;
    dates.timeStyle=NSDateFormatterShortStyle;
    NSMutableArray *sections=[NSMutableArray array], *truncated=[NSMutableArray array];
    NSInteger first=-1;
    for (NSInteger i=0;i<3;i++) {
        NSString *key=sharedKeys()[i];
        NSMutableArray *rows=[NSMutableArray array];
        for (MWRow *record in event[key]) {
            if (record[@"chat"] && ![record[@"chat"] isEqual:_chat]) continue;
            MWRow *row=sharedRow(record,i,dates,_owner.store);
            if (row) [rows addObject:row];
        }
        [sections addObject:rows];
        BOOL cut=[event[[key stringByAppendingString:@"_truncated"]] boolValue];
        [truncated addObject:@(cut)];
        if (rows.count && first<0) first=i;
        [_tabs setLabel:[NSString stringWithFormat:@"%@  %lu%@",sharedSections()[i],(unsigned long)rows.count,cut?@"+":@""] forSegment:i];
    }
    _sections=sections; _truncated=truncated;
    _tabs.enabled=_filter.enabled=YES;
    _tabs.selectedSegment=MAX(first,0);
    [self changed:nil];
    [self makeFirstResponder:_filter];
}
- (void)controlTextDidChange:(NSNotification *)notification { [self changed:nil]; }
- (void)changed:(id)sender {
    NSInteger i=_tabs.selectedSegment;
    if (!_sections || i<0 || i>=3) return;
    NSString *query=[_filter.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    _filter.placeholderString=@[MWL(@"Search captions or senders"),MWL(@"Search file names, captions or senders"),MWL(@"Search web addresses or titles")][i];
    NSArray *original=_sections[i];
    _rows=!query.length ? original : [original filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(MWRow *r,NSDictionary *bindings) {
        return [r[@"heading"] localizedStandardContainsString:query] || [r[@"detail"] localizedStandardContainsString:query] ||
               [r[@"date"] localizedStandardContainsString:query];
    }]];
    [_list reloadData];
    if (_rows.count) {
        [_list selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
        [_list scrollRowToVisible:0];
    } else [_list deselectAll:nil];
    _empty.hidden=_rows.count>0;
    _empty.stringValue=query.length ? MWL(@"No matches in this category.") : @[MWL(@"No shared photos or videos."),MWL(@"No shared files."),MWL(@"No shared links.")][i];
    _open.enabled=_list.selectedRow>=0;
    NSString *count=[NSString stringWithFormat:@"%lu %@",(unsigned long)_rows.count,_rows.count==1?@"item":@"items"];
    _status.stringValue=_truncated[i].boolValue ? [count stringByAppendingFormat:@"  ·  Most recent %lu only",(unsigned long)original.count] : count;
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)view { return _rows.count; }
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    MWSharedCell *cell=[table makeViewWithIdentifier:@"shared" owner:nil] ?: [[MWSharedCell alloc] initWithFrame:NSMakeRect(0,0,column.width,56)];
    MWRow *item=_rows[row];
    cell.imageView.image=MWSymbol(item[@"symbol"],nil,19);
    cell.textField.stringValue=item[@"heading"];
    cell.detail.stringValue=item[@"detail"];
    cell.date.stringValue=item[@"date"];
    cell.toolTip=[NSString stringWithFormat:@"%@\n%@\n%@",item[@"heading"],item[@"detail"],item[@"date"]];
    cell.accessibilityLabel=cell.toolTip;
    return cell;
}
- (void)tableViewSelectionDidChange:(NSNotification *)notification {
    _open.enabled=_list.selectedRow>=0 && _list.selectedRow<(NSInteger)_rows.count;
}
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if ((event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask) == NSEventModifierFlagCommand && _sections) {
        NSString *key=event.charactersIgnoringModifiers;
        if ([key isEqual:@"f"]) { [self makeFirstResponder:_filter]; [_filter selectText:nil]; return YES; }
        if (key.integerValue>=1 && key.integerValue<=3) {
            _tabs.selectedSegment=key.integerValue-1;
            [self changed:nil];
            return YES;
        }
    }
    return [super performKeyEquivalent:event];
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)editor doCommandBySelector:(SEL)selector {
    if (selector==@selector(moveDown:) && _rows.count) { [self makeFirstResponder:_list]; return YES; }
    if (selector==@selector(insertNewline:)) { [self openMessage:nil]; return YES; }
    return NO;
}
- (void)cancelOperation:(id)sender { [self.sheetParent endSheet:self returnCode:NSModalResponseCancel]; }
- (void)openMessage:(id)sender {
    NSInteger i=sender==_list ? _list.clickedRow : _list.selectedRow;
    if (i<0 || i>=(NSInteger)_rows.count) return;
    _messageID=_rows[i][@"id"];
    [self.sheetParent endSheet:self returnCode:NSModalResponseOK];
}
@end

@implementation MWApp (SharedContent)
- (void)openSharedContent:(NSString *)jid {
    if (_locked || !_cover.hidden || _window.attachedSheet || ![_store visible:jid]) return;
    [self showChat:jid message:nil];
    if (![jid isEqual:_store.selection]) return;
    MWSharedSheet *sheet=[[MWSharedSheet alloc] initForChat:jid owner:_active];
    [_window beginSheet:sheet completionHandler:^(NSModalResponse response) {
        if (response==NSModalResponseOK && sheet.messageID.length && !self->_locked && self->_cover.hidden &&
            self->_active==sheet.owner && [self->_store.selection isEqual:jid] && [self->_store visible:jid]) {
            [self showChat:jid message:sheet.messageID];
        }
    }];
    [self send:@{@"type":@"ListChatShared",@"chat":jid,@"request":sheet.requestID}];
}
- (void)sharedResults:(MWRow *)event {
    MWSharedSheet *sheet=(id)_window.attachedSheet;
    if (![sheet isKindOfClass:MWSharedSheet.class] || _locked || !_cover.hidden || sheet.owner!=_active ||
        ![_store.selection isEqual:sheet.chat] || ![_store visible:sheet.chat]) return;
    if (!_demo && ![sheet.requestID isEqual:event[@"request"]]) return;
    if (!event[@"error"] && ![sheet.chat isEqual:event[@"chat"]]) return;
    [sheet loadSnapshot:event];
}
@end
