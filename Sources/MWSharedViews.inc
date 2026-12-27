// Shared list and thumbnail layouts use the same chronological result.
// The table recycles a row of cells at a time. Indexes outside this file
// identify items, so a resize cannot redirect Quick Look or a context action.
- (BOOL)grid { return _mode.selectedSegment==1; }
- (NSInteger)tableRow:(NSInteger)item { return item<0 ? -1 : item/MAX(1,_columns); }
- (NSInteger)firstVisibleItem {
    NSRange range=[_list rowsInRect:_list.visibleRect];
    return range.length ? (NSInteger)range.location*_columns : -1;
}
- (NSInteger)selectedItem {
    NSInteger row=_list.selectedRow;
    if (row<0 || !_rows.count || row*_columns>=(NSInteger)_rows.count) return -1;
    return MIN(row*_columns+_selectedColumn,(NSInteger)_rows.count-1);
}
- (void)selectItem:(NSInteger)item scroll:(BOOL)scroll {
    if (item<0 || item>=(NSInteger)_rows.count) return;
    NSInteger row=[self tableRow:item];
    BOOL sameRow=_list.selectedRow==row;
    _selectedColumn=item%_columns;
    if (!sameRow) [_list selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
    else [self updateActions];
    if (scroll) [_list scrollRowToVisible:row];
}
- (NSInteger)itemAtPoint:(NSPoint)point {
    NSInteger row=[_list rowAtPoint:point], column=[_list columnAtPoint:point];
    NSInteger item=row*_columns+column;
    return row<0 || column<0 || item>=(NSInteger)_rows.count ? -1 : item;
}
- (void)selectAtPoint:(NSPoint)point {
    NSInteger item=[self itemAtPoint:point];
    if (item<0) return;
    NSInteger old=[self selectedItem];
    [self selectItem:item scroll:NO];
    if (old!=item && (_previewRows || _photoPreview.visible) && [self tableRow:old]==[self tableRow:item])
        [self previewRow:item];
}
- (BOOL)canOpen { return !_failed && [self selectedItem]>=0; }
- (BOOL)canLook { return [self canOpen] && sharedCanPreview(_rows[[self selectedItem]]); }
- (void)updateActions {
    if (![self grid] || _reflowing) return;
    NSInteger selected=[self selectedItem];
    [_list enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *view,NSInteger row) {
        for (NSInteger col=0;col<view.numberOfColumns;col++) {
            MWSharedCell *cell=[view viewAtColumn:col];
            if ([cell isKindOfClass:MWSharedCell.class]) cell.highlighted=(row*self->_columns+col==selected);
        }
    }];
}
- (NSString *)sizeKey { return [self grid] ? @"SharedGridSize" : @"SharedListSize"; }
- (void)restoreSize {
    _size.minValue=[self grid] ? 76 : 36;
    _size.maxValue=[self grid] ? 240 : 112;
    CGFloat value=[Prefs doubleForKey:[self sizeKey]];
    _size.doubleValue=value>0 ? MIN(_size.maxValue,MAX(_size.minValue,value)) : ([self grid] ? 136 : 44);
}
- (void)changeMode:(id)sender {
    [Prefs setBool:[self grid] forKey:@"SharedGridView"];
    [self restoreSize];
    [self layoutBrowser];
    [self makeFirstResponder:_list];
}
- (void)changeSize:(id)sender {
    [Prefs setDouble:round(_size.doubleValue) forKey:[self sizeKey]];
    [self layoutBrowser];
    [self makeFirstResponder:_list];
}
- (void)windowDidResize:(NSNotification *)notification { [self layoutBrowser]; }
- (void)layoutStatus {
    CGFloat left=_busy?40:18;
    _status.frame=NSMakeRect(left,10,NSWidth(self.contentView.bounds)-left-235,19);
}
- (void)layoutBrowser {
    if (!_scroll || _reflowing) return;
    _reflowing=YES;
    NSInteger selected=[self selectedItem], first=[self firstVisibleItem];
    NSRange visible=[_list rowsInRect:_list.visibleRect];
    BOOL showing=selected>=0 && NSLocationInRange([self tableRow:selected],visible);
    CGFloat w=NSWidth(self.contentView.bounds),h=NSHeight(self.contentView.bounds);
    CGFloat tabs=MIN(w-112,530);
    _tabs.frame=NSMakeRect(14,h-39,tabs,29);
    _mode.frame=NSMakeRect(w-92,h-39,78,29);
    _filter.frame=NSMakeRect(17,h-75,w-34,26);
    _scroll.frame=NSMakeRect(0,40,w,h-126);
    [_scroll tile];
    [_yearDial layoutInBounds:_scroll.frame];
    _empty.frame=NSMakeRect(12,NSMidY(_scroll.frame)-11,w-24,22);
    _spinner.frame=NSMakeRect(16,12,16,16);
    [self layoutStatus];
    _size.frame=NSMakeRect(w-200,9,160,22);

    BOOL grid=[self grid];
    CGFloat width=NSWidth(_scroll.contentView.bounds), side=round(_size.doubleValue);
    NSInteger columns=grid ? MAX(1,floor(width/(side+12))) : 1;
    CGFloat height=side+(grid ? 32 : 12);
    BOOL reload=columns!=_columns || height!=_list.rowHeight || _list.usesAlternatingRowBackgroundColors==grid;
    BOOL moving=_movingPreview;
    _movingPreview=YES;
    _columns=columns;
    _list.selectionHighlightStyle=grid ? NSTableViewSelectionHighlightStyleNone : NSTableViewSelectionHighlightStyleRegular;
    _list.usesAlternatingRowBackgroundColors=!grid;
    _list.rowHeight=height;
    while (_list.numberOfColumns>columns) [_list removeTableColumn:_list.tableColumns.lastObject];
    while (_list.numberOfColumns<columns) {
        NSTableColumn *column=[[NSTableColumn alloc] initWithIdentifier:@(_list.numberOfColumns).stringValue];
        [_list addTableColumn:column];
    }
    for (NSInteger i=0;i<columns;i++) {
        NSTableColumn *column=_list.tableColumns[i];
        column.resizingMask=NSTableColumnNoResizing;
        column.width=floor(width*(i+1)/columns)-floor(width*i/columns);
    }
    if (reload) {
        [_list reloadData];
        if (selected>=0) [self selectItem:selected scroll:NO];
        if (first>=0) [_list scrollPoint:NSMakePoint(0,NSMinY([_list rectOfRow:[self tableRow:first]]))];
        if (showing) [_list scrollRowToVisible:[self tableRow:selected]];
    }
    _movingPreview=moving;
    _reflowing=NO;
    [self updateActions];
    [self appleViewportChanged];
}
- (NSMenu *)menuAtPoint:(NSPoint)point {
    NSInteger index=[self itemAtPoint:point];
    if (index<0) return nil;
    [self hidePreview];
    [self makeFirstResponder:_list];
    [self selectItem:index scroll:NO];
    MWRow *row=_rows[index];
    NSMenu *menu=[NSMenu new];
    menu.autoenablesItems=NO;
    NSMenuItem *look=[menu addItemWithTitle:MWL(@"Quick Look") action:@selector(quickLookItem:) keyEquivalent:@""];
    NSMenuItem *save=[menu addItemWithTitle:MWL(@"Save As…") action:@selector(saveItem:) keyEquivalent:@""];
    NSMenuItem *jump=[menu addItemWithTitle:MWL(@"Go to Message") action:@selector(openMessage:) keyEquivalent:@""];
    for (NSMenuItem *item in @[look,save,jump]) { item.target=self; item.representedObject=row; }
    look.enabled=[self canLook];
    save.enabled=!sharedPreviewOnly(row) && (look.enabled || [row[@"url"] length]>0);
    if (sharedPreviewOnly(row)) save.toolTip=sharedVideoStill(row) ?
        MWL(@"Original video unavailable on this Mac") : MWL(@"Full-size photo unavailable on this Mac");
    jump.enabled=[self canOpen];
    if (row[@"appleRefresh"] || sharedPreviewOnly(row)) {
        NSMenuItem *open=[menu addItemWithTitle:MWMessagesURL(row) ? MWL(@"Open in Messages") : MWL(@"Open Messages")
            action:@selector(showInMessages:) keyEquivalent:@""];
        open.target=self;
        open.representedObject=row;
        open.enabled=jump.enabled;
    }
    return menu;
}
- (NSInteger)targetItem:(id)sender {
    if ([sender isKindOfClass:NSMenuItem.class]) {
        NSUInteger index=[_rows indexOfObjectIdenticalTo:[sender representedObject]];
        return index==NSNotFound || !_rows ? -1 : (NSInteger)index;
    }
    return [self selectedItem];
}
- (void)quickLookItem:(id)sender { [self previewRow:[self targetItem:sender]]; }
// Only settled, visible Apple items are eligible. Cancel the previous pass
// as soon as the viewport changes, including in-flight reads after a jump.
- (BOOL)canCheckAppleItems {
    return _apple && _pager && _pager.section!=2 && !_failed && _owner && _rows.count &&
        self.visible && !self.miniaturized && (self.occlusionState & NSWindowOcclusionStateVisible);
}
- (void)clearApplePass {
    [_appleCheck cancel];
    _appleCheck=nil;
    _appleArrivals=nil;
    if (_applePublished) {
        _applePublished=NO;
        [self visibleAppleItemsSettled:@[]];
    }
    _appleOffset=_appleRounds=0;
}
- (void)stopAppleChecks {
    [_appleTimer invalidate];
    _appleTimer=nil;
    [self clearApplePass];
}
- (void)scheduleAppleCheck:(NSTimeInterval)delay {
    if (_appleTimer) {
        _appleTimer.fireDate=[NSDate dateWithTimeIntervalSinceNow:delay];
        return;
    }
    __weak typeof(self) weak=self;
    _appleTimer=[NSTimer scheduledTimerWithTimeInterval:delay repeats:NO block:^(NSTimer *timer) {
        MWSharedSheet *sheet=weak;
        if (!sheet || timer!=sheet->_appleTimer) return;
        sheet->_appleTimer=nil;
        [sheet checkVisibleAppleItems];
    }];
}
- (void)appleViewportChanged {
    if (!_apple) return;
    [self clearApplePass];
    if (!_busy && [self canCheckAppleItems]) [self scheduleAppleCheck:.45];
}
- (void)windowDidBecomeKey:(NSNotification *)notification { [self appleViewportChanged]; }
- (void)windowDidChangeOcclusionState:(NSNotification *)notification { [self appleViewportChanged]; }
- (void)windowDidMiniaturize:(NSNotification *)notification { [self stopAppleChecks]; }
- (void)windowDidDeminiaturize:(NSNotification *)notification { [self appleViewportChanged]; }

- (void)applyAppleUpdates:(NSDictionary<NSNumber *,NSDictionary *> *)records {
    NSMutableIndexSet *changes=[NSMutableIndexSet indexSet];
    BOOL galleryChanged=NO;
    for (NSNumber *number in records) {
        NSUInteger i=number.unsignedIntegerValue;
        MWRow *item=_results[i];
        MWRow *updated=sharedRow(records[number],_pager.section,_dates,_owner.store);
        if (!updated || [item isEqual:updated]) continue;
        _results[i]=updated;
        [changes addIndex:[self tableRow:i]];
        if ([_photoPreview.message isEqual:item]) {
            // A delivered movie is now eligible for native Quick Look on
            // the next Space press. Never start playback on arrival.
            if ([updated[@"kind"] isEqual:@"video"]) [self hidePreview];
            else [_photoPreview replaceMessage:updated];
        }
        if (_previewRows.count && updated[@"path"]) galleryChanged=YES;
    }
    if (!changes.count) return;
    BOOL moving=_movingPreview;
    _movingPreview=YES;
    [_list reloadDataForRowIndexes:changes columnIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0,_columns)]];
    if (galleryChanged) {
        // Newly available originals can sort before the open Quick Look item.
        NSNumber *current=_previewRows[_previewIndex];
        [_previewRows removeAllObjects];
        [self addPreviewRowsFrom:0];
        _previewIndex=[_previewRows indexOfObject:current];
        [self reloadPreview];
    }
    _movingPreview=moving;
    [self updateActions];
}

- (void)checkVisibleAppleItems {
    if (_busy || _appleCheck || ![self canCheckAppleItems]) return;
    // Delivery is a hint to reread that exact visible part once. It never
    // supplies a file path or starts a new round of download requests.
    NSDictionary *arrivals=_applePublished ? _appleArrivals : nil;
    if (arrivals) _appleArrivals=nil;
    NSRange visible=[_list rowsInRect:_list.visibleRect];
    NSMutableArray<MWRow *> *items=[NSMutableArray array];
    NSMutableArray<NSNumber *> *indexes=[NSMutableArray array];
    NSUInteger end=MIN(_rows.count,NSMaxRange(visible)*_columns);
    for (NSUInteger i=visible.location*_columns;i<end;i++) {
        MWRow *item=_rows[i];
        if (![item[@"apple"] boolValue] || !item[@"appleRefresh"] || !item[@"appleGUID"]) continue;
        if (arrivals) {
            if (arrivals[@(i)]!=item) continue;
            if (items.count==4) {
                if (!_appleArrivals) _appleArrivals=[NSMutableDictionary dictionary];
                _appleArrivals[@(i)]=item;
                continue;
            }
        }
        [items addObject:item];
        [indexes addObject:@(i)];
    }
    if (!arrivals) {
        _applePublished=items.count>0;
        [self visibleAppleItemsSettled:items.copy];
    }
    if (!items.count) return;

    // Rotate through at most four exact cursors at a time. The serial queue
    // gives paging priority and the timer backs off on an unchanged viewport.
    NSUInteger start=arrivals ? 0 : _appleOffset%items.count, count=MIN(items.count,4);
    if (!arrivals) _appleOffset=start+count;
    NSString *section=sharedKeys()[_pager.section];
    MWAppleHistory *history=_apple;
    NSBlockOperation *check=_appleCheck=[NSBlockOperation new];
    check.queuePriority=NSOperationQueuePriorityLow;
    __weak NSBlockOperation *weakCheck=check;
    __weak typeof(self) weak=self;
    [check addExecutionBlock:^{ @autoreleasepool {
        NSBlockOperation *work=weakCheck;
        NSMutableDictionary *changes=[NSMutableDictionary dictionary];
        for (NSUInteger n=0;n<count;n++) {
            if (work.cancelled) return;
            NSUInteger j=(start+n)%items.count;
            MWRow *item=items[j];
            NSDictionary *request=@{@"chat":item[@"chat"],@"section":section,@"limit":@1,
                                    @"older":@NO,@"cursor":item[@"appleRefresh"]};
            MWRow *record=[[history sharedPage:request][@"items"] firstObject];
            if (![record[@"apple"] boolValue] || ![record[@"chat"] isEqual:item[@"chat"]] ||
                ![record[@"id"] isEqual:item[@"id"]] || ![record[@"timestamp"] isEqual:item[@"timestamp"]] ||
                ![record[@"appleGUID"] isEqual:item[@"appleGUID"]] ||
                (record[@"appleRefresh"] && ![record[@"appleRefresh"] isEqual:item[@"appleRefresh"]])) continue;
            if (!record[@"content"][@"media"] || [record[@"content"] isEqual:item[@"content"]] ||
                !MWAppleAttachmentIsCurrent(record[@"content"])) continue;
            changes[indexes[j]]=record;
        }
        dispatch_async(dispatch_get_main_queue(),^{
            MWSharedSheet *sheet=weak;
            if (!sheet || sheet->_appleCheck!=work) return;
            sheet->_appleCheck=nil;
            if (sheet.apple!=history || sheet->_busy || ![sheet canCheckAppleItems]) return;
            // A prepend or reset can move an item while the reader is busy.
            for (NSUInteger n=0;n<count;n++) {
                NSUInteger j=(start+n)%items.count, i=indexes[j].unsignedIntegerValue;
                if (i>=sheet->_results.count || sheet->_results[i]!=items[j]) return;
            }
            [sheet applyAppleUpdates:changes];
            if (!arrivals) {
                if (changes.count) sheet->_appleRounds=0;
                [sheet scheduleAppleCheck:++sheet->_appleRounds<=20 ? 3 : 15];
            } else if (!sheet->_appleTimer) {
                // A scheduled passive check fired during the one-shot read.
                [sheet scheduleAppleCheck:sheet->_appleRounds<=20 ? 3 : 15];
            }
            if (sheet->_appleArrivals.count) [sheet checkVisibleAppleItems];
        });
    }}];
    [_queue addOperation:check];
}
- (void)showInMessages:(id)sender {
    NSInteger index=[self targetItem:sender];
    if (index<0 || index>=(NSInteger)_rows.count || !_owner || !_apple || _failed || !self.visible || !_rows[index][@"apple"]) return;
    MWOpenMessages(_rows[index]);
    [self appleViewportChanged];
}
- (void)saveItem:(id)sender {
    NSInteger index=[self targetItem:sender];
    if (index<0 || self.attachedSheet || _failed) return;
    MWRow *item=_rows[index];
    if (sharedPreviewOnly(item)) return;
    NSSavePanel *panel=[NSSavePanel savePanel];
    panel.nameFieldStringValue=MWSharedExportName(item);
    panel.canCreateDirectories=YES;
    __weak typeof(self) weak=self;
    [panel beginSheetModalForWindow:self completionHandler:^(NSModalResponse result) {
        MWSharedSheet *browser=weak;
        if (result!=NSModalResponseOK || !browser || !browser.owner || !browser.visible ||
            browser->_failed || ![browser->_rows containsObject:item]) return;
        NSURL *url=panel.URL;
        id access=browser.sessionLease;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
            NSError *error=nil;
            BOOL saved=MWExportSharedItem(item,url,&error);
            (void)access; // Hold the security scope through the copy.
            if (!saved) dispatch_async(dispatch_get_main_queue(),^{
                MWSharedSheet *window=weak;
                if (!window.visible || window.attachedSheet) return;
                NSAlert *alert=[NSAlert new];
                alert.messageText=MWL(@"Couldn’t save this item.");
                alert.informativeText=error.localizedDescription ?: MWL(@"The original may no longer be available.");
                [alert beginSheetModalForWindow:window completionHandler:nil];
            });
        });
    }];
}
