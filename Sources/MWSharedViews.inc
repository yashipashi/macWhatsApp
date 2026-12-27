// Shared list and thumbnail layouts use the same paged, newest-first result.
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
    if (old!=item && _previewRows && [self tableRow:old]==[self tableRow:item])
        [self previewRow:item];
}
- (BOOL)canOpen { return !_failed && [self selectedItem]>=0; }
- (BOOL)canLook { return [self canOpen] && localAttachment(_rows[[self selectedItem]])!=nil; }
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
    save.enabled=look.enabled || [row[@"url"] length]>0;
    jump.enabled=[self canOpen];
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
- (void)saveItem:(id)sender {
    NSInteger index=[self targetItem:sender];
    if (index<0 || self.attachedSheet || _failed) return;
    MWRow *item=_rows[index];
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
