#import "MWLocalization.h"
#import "MWApp.h"
#import "MWFormatting.h"

static NSString *MWReceiptTime(NSNumber *seconds) {
    if (!seconds) return @"—";
    return [NSDateFormatter localizedStringFromDate:[NSDate dateWithTimeIntervalSince1970:seconds.doubleValue] dateStyle:NSDateFormatterMediumStyle timeStyle:NSDateFormatterShortStyle];
}

// Rows are recycled by AppKit. Selection is by chat ID, so it survives filtering.
@interface MWRecipients : NSObject <NSTableViewDataSource,NSTableViewDelegate,NSSearchFieldDelegate>
@property NSArray *all, *rows;
@property NSMutableOrderedSet *chosen;
@property NSUInteger limit;
@property NSTableView *table;
@property NSButton *confirm;
@property NSTextField *summary;
@end
@implementation MWRecipients
- (NSInteger)numberOfRowsInTableView:(NSTableView *)view { return _rows.count; }
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    MWRow *chat=_rows[row];
    NSButton *b=[table makeViewWithIdentifier:@"Recipient" owner:nil];
    if (!b) {
        b=[NSButton checkboxWithTitle:@"" target:self action:@selector(toggle:)];
        b.identifier=@"Recipient"; b.lineBreakMode=NSLineBreakByTruncatingTail;
    }
    b.tag=row;
    b.title=MWName(chat);
    b.toolTip=chat[@"id"];
    b.state=[_chosen containsObject:chat[@"id"]] ? NSControlStateValueOn : NSControlStateValueOff;
    return b;
}
- (void)toggle:(NSButton *)sender {
    if ((NSUInteger)sender.tag>=_rows.count) return;
    NSString *jid=_rows[sender.tag][@"id"];
    if (sender.state==NSControlStateValueOff) [_chosen removeObject:jid];
    else if (_chosen.count<_limit) [_chosen addObject:jid];
    else { sender.state=NSControlStateValueOff; NSBeep(); }
    _confirm.enabled=_chosen.count>0;
    _summary.stringValue=MWLFill(@"{count} of {limit} selected",@{@"count":@(_chosen.count).stringValue,@"limit":@(_limit).stringValue});
}
- (void)controlTextDidChange:(NSNotification *)note {
    NSString *filter=[note.object stringValue];
    _rows=filter.length?[_all filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(MWRow *chat,NSDictionary *_) {
        return [MWName(chat) localizedStandardContainsString:filter] || [MWShortID(chat[@"id"]) containsString:filter];
    }]]:_all;
    [_table reloadData];
}
- (NSView *)viewForAlert:(NSAlert *)alert {
    NSView *form=[[NSView alloc] initWithFrame:NSMakeRect(0,0,346,326)];
    NSSearchField *search=[[NSSearchField alloc] initWithFrame:NSMakeRect(0,298,346,26)];
    search.placeholderString=MWL(@"Find chats"); search.delegate=self;
    search.sendsSearchStringImmediately=YES; [form addSubview:search];
    _rows=_all; _chosen=[NSMutableOrderedSet orderedSet];
    _table=[[NSTableView alloc] initWithFrame:NSMakeRect(0,0,340,260)];
    _table.headerView=nil; _table.rowHeight=29; _table.style=NSTableViewStylePlain;
    _table.selectionHighlightStyle=NSTableViewSelectionHighlightStyleNone;
    NSTableColumn *col=[[NSTableColumn alloc] initWithIdentifier:@"Recipients"]; col.width=330;
    [_table addTableColumn:col]; _table.delegate=self; _table.dataSource=self;
    NSScrollView *list=[[NSScrollView alloc] initWithFrame:NSMakeRect(0,26,346,264)];
    list.hasVerticalScroller=YES; list.documentView=_table; [form addSubview:list];
    _summary=MWLabel(MWLFill(@"{count} of {limit} selected",@{@"count":@"0",@"limit":@(_limit).stringValue}),12,NSFontWeightMedium);
    _summary.frame=NSMakeRect(2,1,342,20); [form addSubview:_summary];
    _confirm=[alert addButtonWithTitle:MWL(@"Forward")]; _confirm.enabled=NO;
    [alert addButtonWithTitle:MWL(@"Cancel")];
    return form;
}
@end

@implementation MWApp (Details)
- (void)dismissDetails {
    if (_window.attachedSheet) [_window endSheet:_window.attachedSheet returnCode:NSModalResponseCancel];
    _forwardIDs=nil; _receiptID=nil; _receiptText=nil;
}
- (void)requestForward:(NSArray *)ids {
    if (_locked || !_store.selection || !ids.count) return;
    _forwardIDs=[ids copy];
    if (_demo) {
        [self chooseRecipients:@{@"from_chat":_store.selection,@"messages":ids,@"limit":@5}];
    } else [self send:@{@"type":@"ForwardLimit",@"from_chat":_store.selection,@"messages":ids}];
}
- (void)chooseRecipients:(MWRow *)event {
    NSString *chat=_store.selection;
    NSArray *ids=_forwardIDs;
    if (![_forwardIDs isEqual:event[@"messages"]] || ![event[@"from_chat"] isEqual:chat] || _locked) return;
    _forwardIDs=nil;
    MWRecipients *picker=[MWRecipients new];
    picker.limit=[event[@"limit"] unsignedIntegerValue];
    NSMutableArray *available=[NSMutableArray array];
    for (MWRow *r in _store.chats.allValues) {
        if (![_store visible:r[@"id"]]) continue;
        if (![r[@"left"] boolValue] && ![r[@"read_only"] boolValue]) [available addObject:r];
    }
    if (!available.count || !picker.limit) { [self toast:MWL(@"No available destinations for these messages")]; return; }
    picker.all=[available sortedArrayUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"last_activity" ascending:NO]]];
    MWAccount *account=_active;
    NSAlert *alert=[NSAlert new];
    alert.messageText=ids.count==1 ? MWL(@"Forward message") : MWLCount(@"Forward {count} message",@"Forward {count} messages",ids.count);
    alert.accessoryView=[picker viewForAlert:alert];
    [alert beginSheetModalForWindow:_window completionHandler:^(NSModalResponse response) {
        if (response!=NSAlertFirstButtonReturn || self->_active!=account || self->_locked || ![self->_store.selection isEqual:chat] || !picker.chosen.count) return;
        for (NSString *target in picker.chosen) if (![account.store visible:target]) return;
        [self send:@{@"type":@"Forward",@"from_chat":chat,@"messages":ids,@"to_chats":picker.chosen.array}];
    }];
}
- (void)messageInformation:(MWRow *)message {
    if (_window.attachedSheet || _locked) return;
    NSString *mid=message[@"id"], *chat=message[@"chat"];
    BOOL watch=!_demo && [message[@"from_me"] boolValue];
    NSAlert *info=[NSAlert new];
    info.messageText=MWL(@"Message information");
    info.informativeText=[NSString stringWithFormat:@"%@\n%@   %@\n%@   %@\n%@   %@\n%@",[_store authorForMessage:message],MWL(@"Sent"),MWReceiptTime(message[@"timestamp"]),MWL(@"Delivered"),MWReceiptTime(message[@"delivered_at"]),MWL(@"Read"),MWReceiptTime(message[@"read_at"]),MWL([message[@"status"] capitalizedString]) ?: @""];
    [info addButtonWithTitle:MWL(@"Done")];
    [info addButtonWithTitle:MWL(@"Reload Earlier History")];
    MWAccount *owner=_active;
    if (watch) {
        NSScrollView *pane=[[NSScrollView alloc] initWithFrame:NSMakeRect(0,0,354,170)];
        pane.hasVerticalScroller=YES;
        _receiptText=[[NSTextView alloc] initWithFrame:pane.contentView.bounds];
        _receiptText.editable=NO; _receiptText.font=[NSFont systemFontOfSize:12];
        _receiptText.autoresizingMask=NSViewWidthSizable; _receiptText.textContainerInset=NSMakeSize(5,6);
        _receiptText.string=MWL(@"Waiting for recipient details…");
        pane.documentView=_receiptText; info.accessoryView=pane;
        _receiptID=mid;
        [owner send:@{@"type":@"WatchReceipts",@"chat":chat,@"message":mid}];
    }
    [info beginSheetModalForWindow:_window completionHandler:^(NSModalResponse response) {
        if (watch) [owner send:@{@"type":@"WatchReceipts"}];
        self->_receiptText=nil; self->_receiptID=nil;
        if (response==NSAlertSecondButtonReturn && self->_active==owner && [chat isEqual:self->_store.selection])
            [self send:@{@"type":@"ReloadHistory",@"chat":chat,@"message":mid}];
    }];
}
- (void)receipts:(MWRow *)item {
    if (!_receiptText || _locked || ![item[@"chat"] isEqual:_store.selection] || ![item[@"message"] isEqual:_receiptID]) return;
    NSMutableArray *lines=[NSMutableArray array];
    for (MWRow *row in item[@"recipients"]) {
        NSString *jid=row[@"id"]; if (!jid) continue;
        NSString *who=[_store authorForMessage:@{@"sender":jid}];
        NSMutableArray *times=[NSMutableArray array];
        for (NSString *verb in @[@"Played",@"Read",@"Delivered"]) {
            NSNumber *t=row[[verb.lowercaseString stringByAppendingString:@"_at"]];
            if (t) [times addObject:[NSString stringWithFormat:@"%@   %@",MWL(verb),MWReceiptTime(t)]];
        }
        [lines addObject:[NSString stringWithFormat:@"%@\n%@",who,times.count?[times componentsJoinedByString:@"\n"]:MWL(@"Waiting for delivery")]];
    }
    _receiptText.string=lines.count?[lines componentsJoinedByString:@"\n\n"]:MWL(@"No recipient details available.");
}
@end
