#import "MWAddressPicker.h"
#import "MWLocalization.h"

typedef NS_ENUM(NSUInteger, MWAddressKind) {
    MWAutomaticAddress=1, MWSuggestedAddress, MWContactOnlyAddress, MWRelatedAddress, MWOtherAddress
};

@interface MWAddressChoice : NSObject
@property (copy) NSString *key, *label;
@property BOOL whatsApp;
@property MWAddressKind kind;
@property NSUInteger priority;
@end
@implementation MWAddressChoice
@end

// Keep real handles and chat IDs separate, even if both services display the
// same phone number. The initial order stays fixed through edits and searches.
static NSMutableOrderedSet<NSString *> *addChoices(NSMutableArray *rows, NSDictionary *source, BOOL whatsApp) {
    NSDictionary *labels=source[@"labels"];
    NSArray *available=whatsApp ? labels.allKeys : source[@"handles"];
    NSMutableOrderedSet *keys=[NSMutableOrderedSet orderedSetWithArray:available ?: @[]];
    NSMutableOrderedSet *chosen=[NSMutableOrderedSet orderedSetWithArray:source[@"included"] ?: @[]];
    [chosen intersectSet:keys.set];
    NSSet *matched=[NSSet setWithArray:source[@"matched"] ?: @[]];
    NSSet *suggested=[NSSet setWithArray:source[@"suggested"] ?: @[]];
    NSSet *related=whatsApp ? nil : [NSSet setWithArray:source[@"related"] ?: @[]];
    NSUInteger count=keys.count;
    if (!whatsApp) [keys addObjectsFromArray:source[@"noHistory"] ?: @[]];
    [keys enumerateObjectsUsingBlock:^(NSString *key, NSUInteger index, BOOL *stop) {
        MWAddressChoice *choice=[MWAddressChoice new];
        choice.key=key;
        choice.label=whatsApp ? labels[key] : key;
        choice.whatsApp=whatsApp;
        if (index>=count) choice.kind=MWContactOnlyAddress;
        else if ([matched containsObject:key]) choice.kind=MWAutomaticAddress;
        else if ([suggested containsObject:key]) choice.kind=MWSuggestedAddress;
        else if ([related containsObject:key]) choice.kind=MWRelatedAddress;
        else choice.kind=MWOtherAddress;
        choice.priority=[chosen containsObject:key] ? 0 : choice.kind;
        [rows addObject:choice];
    }];
    return chosen;
}

@interface MWAddressCell : NSTableCellView
@property NSButton *check;
@property NSTextField *service;
@end

@implementation MWAddressCell
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self=[super initWithFrame:frame])) {
        self.identifier=@"HistoryAddress";
        _check=[NSButton checkboxWithTitle:@"" target:nil action:nil];
        _check.lineBreakMode=NSLineBreakByTruncatingMiddle;
        [self addSubview:_check];
        _service=[NSTextField labelWithString:@""];
        _service.font=[NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
        [self addSubview:_service];
        NSImageView *icon=[NSImageView new];
        [self addSubview:icon];
        self.imageView=icon;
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
    CGFloat w=NSWidth(self.bounds), y=NSMidY(self.bounds);
    CGFloat badge=MAX(123,self.textField.intrinsicContentSize.width+6);
    CGFloat x=MAX(0,w-MIN(badge, w/3)-106);
    _check.frame=NSMakeRect(6,y-12,MAX(0,x-12),24);
    self.imageView.frame=NSMakeRect(x,y-8,16,16);
    _service.frame=NSMakeRect(x+21,y-8,74,17);
    self.textField.frame=NSMakeRect(x+98,y-8,MAX(0,w-x-106),16);
}
@end

@interface MWAddressPicker () <NSTableViewDataSource,NSTableViewDelegate,NSSearchFieldDelegate>
@end

@implementation MWAddressPicker {
    NSArray<MWAddressChoice *> *_choices, *_visible;
    NSMutableOrderedSet<NSString *> *_messages, *_whatsApp;
    NSTextField *_summary, *_empty;
    NSTableView *_table;
    BOOL _confirmed;
}

+ (void)presentIn:(NSWindow *)window contact:(NSString *)name messages:(NSDictionary *)messages
         whatsApp:(NSDictionary *)whatsApp completion:(void (^)(NSArray<NSString *> *, NSArray<NSString *> *))completion {
    MWAddressPicker *sheet=[[self alloc] initWithContentRect:NSMakeRect(0,0,580,490) styleMask:NSWindowStyleMaskTitled
                                                     backing:NSBackingStoreBuffered defer:NO];
    sheet.releasedWhenClosed=NO;
    sheet.restorable=NO;
    sheet.title=MWL(@"Link Histories");
    NSMutableArray *rows=[NSMutableArray array];
    sheet->_messages=addChoices(rows,messages,NO);
    sheet->_whatsApp=addChoices(rows,whatsApp,YES);
    [rows sortUsingComparator:^NSComparisonResult(MWAddressChoice *a, MWAddressChoice *b) {
        if (a.priority!=b.priority) return a.priority<b.priority ? NSOrderedAscending : NSOrderedDescending;
        NSComparisonResult order=[a.label localizedStandardCompare:b.label];
        if (order) return order;
        if (a.whatsApp!=b.whatsApp) return a.whatsApp ? NSOrderedDescending : NSOrderedAscending;
        return [a.key compare:b.key];
    }];
    sheet->_choices=sheet->_visible=rows.copy;
    NSString *contactsHint=messages[@"contactsHint"];
    if (!contactsHint.length) contactsHint=whatsApp[@"contactsHint"];
    NSString *messagesHint=whatsApp[@"messagesHint"] ?: messages[@"messagesHint"];
    if (!messages && !messagesHint.length) messagesHint=@"To include Messages, connect it in File → Messages History…";
    [sheet buildFor:name contactsHint:contactsHint messagesHint:messagesHint];
    [window beginSheet:sheet completionHandler:^(NSModalResponse response) {
        if (response==NSModalResponseOK && sheet->_confirmed)
            completion(sheet->_messages.array.copy,sheet->_whatsApp.array.copy);
    }];
}

// Keep setup guidance visible while the user filters the histories. Wrap
// longer status lines without consuming a fixed slot when a hint is absent.
- (CGFloat)addHint:(NSString *)text symbol:(NSString *)symbol top:(CGFloat)top {
    if (!text.length) return top;
    NSTextField *hint=[NSTextField wrappingLabelWithString:MWL(text)];
    hint.font=[NSFont systemFontOfSize:12];
    hint.textColor=NSColor.labelColor;
    hint.selectable=NO;
    hint.toolTip=hint.stringValue;
    hint.maximumNumberOfLines=3;
    CGFloat height=MAX(18,ceil([hint.cell cellSizeForBounds:NSMakeRect(0,0,518,60)].height));
    hint.frame=NSMakeRect(42,top-height,518,height);
    NSImageView *icon=[NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil]];
    icon.contentTintColor=NSColor.secondaryLabelColor;
    icon.frame=NSMakeRect(20,top-16,16,16);
    [self.contentView addSubview:icon];
    [self.contentView addSubview:hint];
    return NSMinY(hint.frame)-4;
}

- (void)buildFor:(NSString *)name contactsHint:(NSString *)contactsHint messagesHint:(NSString *)messagesHint {
    NSTextField *title=[NSTextField labelWithString:name];
    title.font=[NSFont systemFontOfSize:18 weight:NSFontWeightSemibold];
    title.toolTip=name;
    title.lineBreakMode=NSLineBreakByTruncatingMiddle;
    title.frame=NSMakeRect(20,449,540,25);
    NSTextField *detail=[NSTextField wrappingLabelWithString:
        MWL(@"Choose which histories to show together. Replies still go to the current WhatsApp number. Uncheck a history to separate it again.")];
    detail.selectable=NO;
    detail.textColor=NSColor.secondaryLabelColor;
    detail.frame=NSMakeRect(20,407,540,39);
    CGFloat top=[self addHint:contactsHint symbol:@"person.crop.circle" top:403];
    top=[self addHint:messagesHint symbol:@"message" top:top];
    CGFloat searchY=top-33;
    NSSearchField *search=[[NSSearchField alloc] initWithFrame:NSMakeRect(20,searchY,540,28)];
    search.placeholderString=MWL(@"Search by name, phone number, email or service");
    search.accessibilityLabel=search.placeholderString;
    search.sendsSearchStringImmediately=YES;
    search.delegate=self;

    NSScrollView *scroll=[[NSScrollView alloc] initWithFrame:NSMakeRect(20,65,540,searchY-75)];
    scroll.hasVerticalScroller=YES;
    scroll.borderType=NSBezelBorder;
    _table=[[NSTableView alloc] initWithFrame:scroll.contentView.bounds];
    _table.headerView=nil;
    _table.style=NSTableViewStylePlain;
    _table.rowHeight=34;
    _table.selectionHighlightStyle=NSTableViewSelectionHighlightStyleNone;
    _table.columnAutoresizingStyle=NSTableViewLastColumnOnlyAutoresizingStyle;
    _table.usesAlternatingRowBackgroundColors=YES;
    _table.accessibilityLabel=MWL(@"Messages and WhatsApp histories");
    NSTableColumn *column=[[NSTableColumn alloc] initWithIdentifier:@"Address"];
    column.editable=NO;
    column.width=NSWidth(scroll.contentView.bounds);
    [_table addTableColumn:column];
    _table.dataSource=self;
    _table.delegate=self;
    scroll.documentView=_table;
    _empty=[NSTextField labelWithString:_choices.count ? MWL(@"No matching histories") : MWL(@"No other histories found")];
    _empty.textColor=NSColor.secondaryLabelColor;
    _empty.alignment=NSTextAlignmentCenter;
    _empty.frame=NSMakeRect(35,NSMidY(scroll.frame)-10,510,20);
    _summary=[NSTextField labelWithString:@""];
    _summary.frame=NSMakeRect(20,23,335,19);
    _summary.textColor=NSColor.secondaryLabelColor;
    NSButton *cancel=[NSButton buttonWithTitle:MWL(@"Cancel") target:self action:@selector(cancelOperation:)];
    cancel.frame=NSMakeRect(361,14,98,34);
    cancel.keyEquivalent=@"\033";
    NSButton *save=[NSButton buttonWithTitle:MWL(@"Save") target:self action:@selector(save:)];
    save.frame=NSMakeRect(463,14,102,34);
    save.keyEquivalent=@"\r";
    for (NSView *v in @[title,detail,search,scroll,_empty,_summary,cancel,save]) [self.contentView addSubview:v];
    self.initialFirstResponder=search;
    [self updateSummary];
}

- (void)updateSummary {
    _summary.stringValue=MWLCount(@"{} history selected",@"{} histories selected",_messages.count+_whatsApp.count);
    _empty.hidden=_visible.count>0;
}

// Search only. Neither a display name nor a substring of its digits is an ID.
static NSString *searchDigits(NSString *value) {
    NSArray *parts=[value componentsSeparatedByCharactersInSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet];
    NSString *digits=[parts componentsJoinedByString:@""];
    return [digits hasPrefix:@"00"] ? [digits substringFromIndex:2] : digits;
}

- (void)controlTextDidChange:(NSNotification *)note {
    NSString *term=[[note.object stringValue] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString *digits=[term rangeOfCharacterFromSet:NSCharacterSet.letterCharacterSet].location==NSNotFound &&
                     ![term containsString:@"@"] ? searchDigits(term) : nil;
    // A single letter in a service name shouldn't match an entire archive.
    BOOL matchesMessages=[MWL(@"Messages") localizedCaseInsensitiveCompare:term]==NSOrderedSame ||
                         [@"iMessage" localizedCaseInsensitiveCompare:term]==NSOrderedSame;
    BOOL matchesWhatsApp=[@"WhatsApp" localizedCaseInsensitiveCompare:term]==NSOrderedSame;
    _visible=term.length ? [_choices filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(MWAddressChoice *choice,NSDictionary *bindings) {
        return (choice.whatsApp ? matchesWhatsApp : matchesMessages) || [choice.label localizedStandardContainsString:term] ||
               (digits.length && [searchDigits(choice.label) containsString:digits]);
    }]] : _choices;
    [_table reloadData];
    if (_visible.count) [_table scrollRowToVisible:0];
    [self updateSummary];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)table { return _visible.count; }
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    MWAddressCell *cell=[table makeViewWithIdentifier:@"HistoryAddress" owner:nil];
    if (!cell) cell=[[MWAddressCell alloc] initWithFrame:NSZeroRect];
    MWAddressChoice *choice=_visible[row];
    cell.check.target=self;
    cell.check.action=@selector(toggle:);
    [cell.check.cell setRepresentedObject:choice.key];
    cell.check.tag=choice.whatsApp;
    cell.check.title=choice.label;
    cell.check.enabled=choice.kind!=MWContactOnlyAddress;
    NSOrderedSet *selected=choice.whatsApp ? _whatsApp : _messages;
    cell.check.state=[selected containsObject:choice.key] ? NSControlStateValueOn : NSControlStateValueOff;
    cell.service.stringValue=choice.whatsApp ? @"WhatsApp" : MWL(@"Messages");
    cell.imageView.image=[NSImage imageWithSystemSymbolName:choice.whatsApp ? @"phone.fill" : @"message.fill"
                                  accessibilityDescription:nil];
    cell.imageView.contentTintColor=choice.whatsApp ? NSColor.systemGreenColor : NSColor.systemBlueColor;
    cell.textField.stringValue=choice.kind==MWContactOnlyAddress ? MWL(@"No Messages history") :
                               choice.kind==MWAutomaticAddress ? MWL(@"Automatic match") :
                               choice.kind==MWSuggestedAddress ? MWL(@"Suggested") :
                               choice.kind==MWRelatedAddress ? MWL(@"Similar address") : @"";
    cell.check.toolTip=cell.check.accessibilityLabel=[NSString stringWithFormat:@"%@ · %@",choice.label,cell.service.stringValue];
    cell.check.accessibilityHelp=cell.textField.stringValue;
    cell.needsLayout=YES;
    return cell;
}

- (void)toggle:(NSButton *)sender {
    if (!sender.enabled) return;
    NSString *key=[sender.cell representedObject];
    NSMutableOrderedSet *chosen=sender.tag ? _whatsApp : _messages;
    if (sender.state==NSControlStateValueOn) [chosen addObject:key];
    else [chosen removeObject:key];
    [self updateSummary];
}

- (void)save:(id)sender {
    _confirmed=!self.canRemainOpen || self.canRemainOpen();
    [self.sheetParent endSheet:self returnCode:_confirmed ? NSModalResponseOK : NSModalResponseCancel];
}
- (void)cancelOperation:(id)sender {
    [self.sheetParent endSheet:self returnCode:NSModalResponseCancel];
}
@end
