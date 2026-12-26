#import "MWAddressPicker.h"
#import "MWLocalization.h"

@interface MWAddressCell : NSTableCellView
@property NSButton *check;
@end

@implementation MWAddressCell
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self=[super initWithFrame:frame])) {
        self.identifier=@"MessagesAddress";
        _check=[NSButton checkboxWithTitle:@"" target:nil action:nil];
        _check.lineBreakMode=NSLineBreakByTruncatingMiddle;
        [self addSubview:_check];
        NSTextField *badge=[NSTextField labelWithString:@""];
        badge.font=[NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
        badge.textColor=NSColor.secondaryLabelColor;
        badge.alignment=NSTextAlignmentRight;
        badge.lineBreakMode=NSLineBreakByTruncatingTail;
        [self addSubview:badge];
        self.textField=badge;
    }
    return self;
}
- (void)layout {
    [super layout];
    CGFloat w=NSWidth(self.bounds), badge=self.textField.stringValue.length ? MIN(w/3, self.textField.intrinsicContentSize.width+6) : 0;
    self.textField.frame=NSMakeRect(w-badge-8,8,badge,16);
    _check.frame=NSMakeRect(6,4,MAX(0,w-badge-17),24);
}
@end

@interface MWAddressPicker () <NSTableViewDataSource,NSTableViewDelegate,NSSearchFieldDelegate>
@end

@implementation MWAddressPicker {
    NSArray<NSString *> *_addresses, *_visible;
    NSSet<NSString *> *_matched, *_suggested;
    NSMutableOrderedSet<NSString *> *_chosen;
    NSTextField *_summary, *_empty;
    NSTableView *_table;
    BOOL _confirmed;
}

+ (void)presentIn:(NSWindow *)window contact:(NSString *)name handles:(NSArray<NSString *> *)handles
          matched:(NSArray<NSString *> *)matched suggested:(NSArray<NSString *> *)suggested
         included:(NSArray<NSString *> *)included completion:(void (^)(NSArray<NSString *> *))completion {
    MWAddressPicker *sheet=[[self alloc] initWithContentRect:NSMakeRect(0,0,490,465) styleMask:NSWindowStyleMaskTitled
                                                     backing:NSBackingStoreBuffered defer:NO];
    sheet.releasedWhenClosed=NO;
    sheet.restorable=NO;
    sheet.title=MWL(@"Messages history");
    sheet->_matched=[NSSet setWithArray:matched];
    sheet->_suggested=[NSSet setWithArray:suggested];
    NSSet *available=[NSSet setWithArray:handles];
    sheet->_chosen=[NSMutableOrderedSet orderedSetWithArray:included];
    [sheet->_chosen intersectSet:available];
    // Keep the order stable while checking rows and filtering the list.
    NSMutableOrderedSet *addresses=sheet->_chosen.mutableCopy;
    [addresses addObjectsFromArray:matched];
    [addresses addObjectsFromArray:suggested];
    [addresses addObjectsFromArray:[handles sortedArrayUsingSelector:@selector(localizedStandardCompare:)]];
    [addresses intersectSet:available];
    sheet->_addresses=sheet->_visible=addresses.array.copy;
    [sheet buildFor:name];
    [window beginSheet:sheet completionHandler:^(NSModalResponse response) {
        if (response==NSModalResponseOK && sheet->_confirmed) completion(sheet->_chosen.array.copy);
    }];
}

- (void)buildFor:(NSString *)name {
    NSTextField *title=[NSTextField labelWithString:name];
    title.font=[NSFont systemFontOfSize:18 weight:NSFontWeightSemibold];
    title.lineBreakMode=NSLineBreakByTruncatingTail;
    title.frame=NSMakeRect(20,424,450,25);
    NSTextField *detail=[NSTextField wrappingLabelWithString:
        MWL(@"Include Messages history from the phone numbers and email addresses that belong to this person.")];
    detail.selectable=NO;
    detail.textColor=NSColor.secondaryLabelColor;
    detail.frame=NSMakeRect(20,382,450,39);
    NSSearchField *search=[[NSSearchField alloc] initWithFrame:NSMakeRect(20,345,450,28)];
    search.placeholderString=MWL(@"Search by phone number or email");
    search.accessibilityLabel=search.placeholderString;
    search.sendsSearchStringImmediately=YES;
    search.delegate=self;

    NSScrollView *scroll=[[NSScrollView alloc] initWithFrame:NSMakeRect(20,65,450,270)];
    scroll.hasVerticalScroller=YES;
    scroll.borderType=NSBezelBorder;
    _table=[[NSTableView alloc] initWithFrame:scroll.contentView.bounds];
    _table.headerView=nil;
    _table.style=NSTableViewStylePlain;
    _table.rowHeight=32;
    _table.selectionHighlightStyle=NSTableViewSelectionHighlightStyleNone;
    _table.columnAutoresizingStyle=NSTableViewLastColumnOnlyAutoresizingStyle;
    _table.usesAlternatingRowBackgroundColors=YES;
    _table.accessibilityLabel=MWL(@"Messages addresses");
    NSTableColumn *column=[[NSTableColumn alloc] initWithIdentifier:@"Address"];
    column.editable=NO;
    column.width=NSWidth(scroll.contentView.bounds);
    [_table addTableColumn:column];
    _table.dataSource=self;
    _table.delegate=self;
    scroll.documentView=_table;
    _empty=[NSTextField labelWithString:_addresses.count ? MWL(@"No matching addresses") : MWL(@"No Messages addresses found")];
    _empty.textColor=NSColor.secondaryLabelColor;
    _empty.alignment=NSTextAlignmentCenter;
    _empty.frame=NSMakeRect(35,191,420,20);
    _summary=[NSTextField labelWithString:@""];
    _summary.frame=NSMakeRect(20,23,245,19);
    _summary.textColor=NSColor.secondaryLabelColor;
    NSButton *cancel=[NSButton buttonWithTitle:MWL(@"Cancel") target:self action:@selector(cancelOperation:)];
    cancel.frame=NSMakeRect(271,14,98,34);
    cancel.keyEquivalent=@"\033";
    NSButton *save=[NSButton buttonWithTitle:MWL(@"Save") target:self action:@selector(save:)];
    save.frame=NSMakeRect(373,14,102,34);
    save.keyEquivalent=@"\r";
    for (NSView *v in @[title,detail,search,scroll,_empty,_summary,cancel,save]) [self.contentView addSubview:v];
    self.initialFirstResponder=search;
    [self updateSummary];
}

- (void)updateSummary {
    _summary.stringValue=MWLCount(@"{} address selected",@"{} addresses selected",_chosen.count);
    _empty.hidden=_visible.count>0;
}

- (void)controlTextDidChange:(NSNotification *)note {
    NSString *term=[[note.object stringValue] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    _visible=term.length ? [_addresses filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *address,NSDictionary *bindings) {
        return [address localizedStandardContainsString:term];
    }]] : _addresses;
    [_table reloadData];
    if (_visible.count) [_table scrollRowToVisible:0];
    [self updateSummary];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)table { return _visible.count; }
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    MWAddressCell *cell=[table makeViewWithIdentifier:@"MessagesAddress" owner:nil];
    if (!cell) cell=[[MWAddressCell alloc] initWithFrame:NSZeroRect];
    NSString *address=_visible[row];
    cell.check.target=self;
    cell.check.action=@selector(toggle:);
    cell.check.title=address;
    cell.check.toolTip=address;
    cell.check.state=[_chosen containsObject:address] ? NSControlStateValueOn : NSControlStateValueOff;
    cell.textField.stringValue=[_matched containsObject:address] ? MWL(@"Automatic match") :
                               [_suggested containsObject:address] ? MWL(@"Suggested") : @"";
    cell.check.accessibilityHelp=cell.textField.stringValue;
    cell.needsLayout=YES;
    return cell;
}

- (void)toggle:(NSButton *)sender {
    if (sender.state==NSControlStateValueOn) [_chosen addObject:sender.title];
    else [_chosen removeObject:sender.title];
    [self updateSummary];
}

- (void)save:(id)sender {
    _confirmed=YES;
    [self.sheetParent endSheet:self returnCode:NSModalResponseOK];
}
- (void)cancelOperation:(id)sender {
    [self.sheetParent endSheet:self returnCode:NSModalResponseCancel];
}
@end
