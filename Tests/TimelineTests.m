// Synthetic snapshots, offscreen AppKit, no live accounts, permission prompts
// or system pasteboard access.
#import "MWTimeline.h"
#import "MWTranscript.h"
#import "MWFormatting.h"
#import <assert.h>

// Exercise the same dynamic symbol lookup as a release build. Returning
// NULL lets the detached test use the native formatter for WhatsApp rows.
static NSUInteger formatterCalls;
char *mw_copy_line(const char *json) { formatterCalls++; return NULL; }
void mw_free(char *json) { free(json); }

@interface NSTextView (TimelineTests)
- (NSCursor *)textCursorAtPoint:(NSPoint)local;
@end

@interface MWTranscript (TimelineTests)
- (void)notify:(NSString *)action message:(NSDictionary *)message value:(id)value;
- (void)selectFromRow:(NSUInteger)start offset:(NSUInteger)a toRow:(NSUInteger)end offset:(NSUInteger)b;
- (NSString *)textForSelection;
@end

static NSString *const peer=@"12025550123@s.whatsapp.net";
static NSDictionary *row(NSString *identifier, NSInteger second, NSString *medium, BOOL own, NSString *text) {
    NSMutableDictionary *m=[@{@"id":identifier, @"chat":peer, @"timestamp":@(second), @"from_me":@(own),
        @"sender":own ? (medium ? @"apple:self" : @"self") : peer, @"status":own ? @"delivered" : @"none",
        @"content":@{@"kind":@"text", @"text":text}} mutableCopy];
    if (medium) { m[@"medium"]=medium; m[@"apple"]=@YES; }
    return m.copy;
}

static void checkIDs(NSArray *rows, NSArray *ids) {
    assert([[rows valueForKey:@"id"] isEqual:ids]);
}

static void testPaging(void) {
    MWTimeline *timeline=[MWTimeline new];
    NSArray *wa=@[row(@"w1",10,nil,NO,@"A"),row(@"w2",20,nil,NO,@"B"),row(@"w3",40,nil,NO,@"C")];
    assert([timeline interleave:wa complete:NO]==wa);
    assert(![timeline needsApplePageBefore:nil complete:YES]);
    NSArray *newer=@[row(@"apple:2",20,@"iMessage",NO,@"D"),row(@"apple:3",30,@"SMS",NO,@"E")];
    [timeline setPage:newer older:NO more:YES];
    // WhatsApp already has older rows. Don't show them across an unresolved gap.
    assert([timeline needsApplePageBefore:wa[0] complete:NO]);
    assert([timeline needsApplePageBefore:wa[1] complete:NO]);
    assert(![timeline needsApplePageBefore:wa[2] complete:NO]);
    assert([timeline needsApplePageBefore:wa[2] complete:YES]);
    NSArray *visible=[timeline interleave:wa complete:NO];
    checkIDs(visible,@[@"w2",@"apple:2",@"apple:3",@"w3"]);
    assert([timeline interleave:wa complete:NO]==visible);
    [timeline setPage:@[row(@"apple:1",5,@"SMS",NO,@"F")] older:YES more:YES];
    assert(![timeline needsApplePageBefore:wa.firstObject complete:NO]);
    checkIDs([timeline interleave:wa complete:NO],@[@"w1",@"w2",@"apple:2",@"apple:3",@"w3"]);
    checkIDs([timeline interleave:wa complete:YES],@[@"apple:1",@"w1",@"w2",@"apple:2",@"apple:3",@"w3"]);
    [timeline setPage:@[] older:YES more:NO];
    assert(!timeline.more && timeline.apple.count==3);
    checkIDs([timeline interleave:@[] complete:YES],@[@"apple:1",@"apple:2",@"apple:3"]);
    [timeline setPage:@[] older:NO more:NO];
    assert([timeline interleave:wa complete:YES]==wa);
    for (NSDictionary *m in [wa arrayByAddingObjectsFromArray:newer]) assert(!m[@"mediumStart"]);

    // The two stores independently resolve ties. A page boundary may cut
    // right through a second, so equal timestamps must not deduplicate rows.
    NSArray *tied=@[row(@"z",20,nil,YES,@"A"),row(@"a",20,nil,YES,@"B")];
    [timeline setPage:@[row(@"apple:4",20,@"RCS",YES,@"C")] older:NO more:YES];
    [timeline setPage:@[row(@"apple:7",20,@"RCS",YES,@"D")] older:YES more:NO];
    NSArray *merged=[timeline interleave:tied complete:YES];
    checkIDs(merged,@[@"z",@"a",@"apple:7",@"apple:4"]);
    assert([merged[0][@"mediumStart"] isEqual:@"WhatsApp"] && !merged[1][@"mediumStart"]);
    assert([merged[2][@"mediumStart"] isEqual:@"RCS"] && !merged[3][@"mediumStart"]);
    puts("PASS independent timeline cursors, page boundaries, same-second order, cache invalidation and original snapshots");
}

static NSMenuItem *actionItem(NSMenu *menu,NSString *name) {
    for (NSMenuItem *item in menu.itemArray)
        if ([item.representedObject[@"action"] isEqual:name]) return item;
    return nil;
}

static NSPoint glyphCenter(NSTextView *body, NSUInteger offset) {
    NSLayoutManager *layout=body.layoutManager;
    [layout ensureLayoutForTextContainer:body.textContainer];
    NSUInteger glyph=[layout glyphIndexForCharacterAtIndex:offset];
    NSRect box=[layout boundingRectForGlyphRange:NSMakeRange(glyph,1) inTextContainer:body.textContainer];
    return NSMakePoint(body.textContainerOrigin.x+NSMidX(box),body.textContainerOrigin.y+NSMidY(box));
}

static void testTranscript(void) {
    NSRect bounds=NSMakeRect(0,0,690,920);
    NSWindow *window=[[NSWindow alloc] initWithContentRect:bounds styleMask:NSWindowStyleMaskBorderless
                                                  backing:NSBackingStoreBuffered defer:NO];
    MWTranscript *view=[[MWTranscript alloc] initWithFrame:bounds];
    window.contentView=view;
    NSTableView *table=[view valueForKey:@"table"];
    view.resolveName=^NSString *(NSString *sender, NSString *hint, BOOL own) { return own ? @"לי" : @"נועה"; };
    NSCalendar *calendar=[[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    calendar.timeZone=NSTimeZone.defaultTimeZone;
    NSInteger base=(NSInteger)[calendar dateWithEra:1 year:2026 month:8 day:18 hour:9 minute:8 second:0
                                        nanosecond:0].timeIntervalSince1970;
    NSArray *wa=@[row(@"w1",base,nil,NO,@"שלום"),row(@"w2",base+60,nil,NO,@"מה שלומך?"),
                  row(@"w3",base+360,nil,YES,@"בדרך")];
    NSArray *apple=@[row(@"apple:1",base+120,@"iMessage",NO,@"טוב"),row(@"apple:2",base+180,@"iMessage",NO,@"תודה"),
                     row(@"apple:3",base+240,@"SMS",NO,@"Meeting"),row(@"apple:4",base+300,@"SMS",YES,@"Soon")];
    MWTimeline *timeline=[MWTimeline new];
    void (^display)(NSArray *)=^(NSArray *messages) {
        [view showMessages:messages chat:@"account/direct"];
        [view layoutSubtreeIfNeeded];
        [view displayIfNeeded];
        assert((NSUInteger)table.numberOfRows==messages.count);
    };
    NSView *(^cell)(NSInteger)=^NSView *(NSInteger i) { return [table viewAtColumn:0 row:i makeIfNecessary:YES]; };
    id (^entry)(NSInteger)=^id(NSInteger i) { return [cell(i) valueForKey:@"entry"]; };
    display([timeline interleave:wa complete:YES]);
    NSString *ordinary=[entry(0) valueForKey:@"day"];
    assert(ordinary.length && ![ordinary containsString:@"WhatsApp"]);
    [timeline setPage:apple older:NO more:NO];
    NSArray *mixed=[timeline interleave:wa complete:YES];
    display(mixed);
    NSArray *starts=@[@"WhatsApp",@"",@"iMessage",@"",@"SMS",@"",@"WhatsApp"];
    for (NSUInteger i=0; i<starts.count; i++) {
        NSString *header=[entry(i) valueForKey:@"day"];
        NSString *medium=mixed[i][@"medium"];
        if (medium) {
            assert([cell(i).accessibilityLabel hasPrefix:medium] && [cell(i).toolTip hasPrefix:medium]);
            assert([cell(i).toolTip containsString:[entry(i) valueForKey:@"footer"]]);
        }
        if (![starts[i] length]) {
            assert(!header.length);
            continue;
        }
        assert([header hasPrefix:starts[i]] && [header containsString:[entry(i) valueForKey:@"footer"]]);
        assert(![[entry(i) valueForKey:@"grouped"] boolValue]);
        if (i) assert([[entry(i-1) valueForKey:@"endsGroup"] boolValue]);
    }
    assert([[entry(1) valueForKey:@"grouped"] boolValue] && [[entry(3) valueForKey:@"grouped"] boolValue]);
    assert(![[entry(5) valueForKey:@"grouped"] boolValue]); // same service, other sender
    [entry(2) setValue:@"stale" forKey:@"day"];
    [NSNotificationCenter.defaultCenter postNotificationName:NSCalendarDayChangedNotification object:nil];
    assert([[entry(2) valueForKey:@"day"] hasPrefix:@"iMessage"]);

    // The menu and the dispatch path each protect imported rows. An event
    // for pagination is allowed even if a Messages row is the first visible.
    NSMenu *local=[cell(5) valueForKey:@"actions"];
    assert(local.numberOfItems==1 && actionItem(local,@"copy"));
    __block NSMutableArray *events=[NSMutableArray array];
    view.action=^(NSString *action, NSDictionary *message, id value) { [events addObject:action]; };
    for (NSString *name in @[@"reply",@"react",@"edit",@"forward",@"star",@"pin",@"revoke",@"delete",@"download",@"played"])
        [view notify:name message:mixed[5] value:nil];
    assert(!events.count);
    [view notify:@"older" message:mixed[5] value:nil];
    [view notify:@"nearTop" message:mixed[5] value:nil];
    [view notify:@"reply" message:mixed[6] value:nil];
    assert(([events isEqual:@[@"older",@"nearTop",@"reply"]]));

    [view selectFromRow:6 offset:5 toRow:1 offset:0];
    NSString *log=@"[9:09, 8/18/2026] נועה: מה שלומך?\n[9:10, 8/18/2026] נועה: טוב\n"
                   "[9:11, 8/18/2026] נועה: תודה\n[9:12, 8/18/2026] נועה: Meeting\n"
                   "[9:13, 8/18/2026] לי: Soon\n[9:14, 8/18/2026] לי: בדרך";
    assert([view.textForSelection isEqual:log]);
    NSMenu *selected=[cell(2) valueForKey:@"actions"];
    assert(selected.numberOfItems==2 && actionItem(selected,@"copySelection") && actionItem(selected,@"copy"));
    NSMenuItem *forward=actionItem([cell(1) valueForKey:@"actions"],@"forward");
    assert(([forward.representedObject[@"value"] isEqual:@[@"w2",@"w3"]]));
    [timeline setPage:@[row(@"apple:0",base-60,@"iMessage",NO,@"Earlier")] older:YES more:NO];
    display([timeline interleave:wa complete:YES]);
    assert([view.textForSelection isEqual:log]);
    [timeline setPage:@[] older:NO more:NO];
    display([timeline interleave:wa complete:YES]);
    assert([[entry(0) valueForKey:@"day"] isEqual:ordinary] && !view.textForSelection.length);
    assert(actionItem([cell(1) valueForKey:@"actions"],@"reply"));

    // A direct thread can have a local Messages history before WhatsApp has
    // any rows. An hour gap gets a timestamp without repeating the medium.
    [timeline setPage:@[apple.firstObject,row(@"apple:5",base+7200,@"iMessage",YES,@"Late")]
                older:NO more:YES];
    display([timeline interleave:@[] complete:YES]);
    assert([[entry(0) valueForKey:@"day"] hasPrefix:@"iMessage"]);
    NSString *gap=[entry(1) valueForKey:@"day"];
    assert(gap.length && ![gap containsString:@"iMessage"]);
    assert(![[entry(1) valueForKey:@"grouped"] boolValue]);
    for (NSInteger i=0; i<2; i++) {
        NSMenu *menu=[cell(i) valueForKey:@"actions"];
        assert(menu.numberOfItems==1 && actionItem(menu,@"copy"));
    }
    [events removeAllObjects];
    [view historyKey:115]; // Home paginates even when the first row is read-only.
    assert([events isEqual:@[@"older"]]);
    puts("PASS medium and time headings, grouping, read-only menus, mixed forwarding, Hebrew selection and WhatsApp-only restore");

    [window setContentSize:NSMakeSize(390,940)];
    NSString *url=@"https://example.com/trails/long-coastal-route/meeting-place-and-walking-directions";
    NSString *raw=[@"*שלום* _styles_ ~text~ `code` @everyone\n- line\n> quote\n" stringByAppendingString:url];
    NSDictionary *literal=row(@"apple:99",base,@"RCS",NO,raw);
    NSDictionary *marked=row(@"bold",base+60,nil,YES,@"*Bold*");
    [timeline setPage:@[literal] older:NO more:NO];
    display([timeline interleave:@[marked] complete:YES]);
    NSTextView *body=[cell(0) valueForKey:@"body"];
    assert([body.string isEqual:raw] && [body.accessibilityLabel isEqual:@"RCS"]);
    NSParagraphStyle *style=[body.textStorage attribute:NSParagraphStyleAttributeName atIndex:0 effectiveRange:NULL];
    assert(style.alignment==NSTextAlignmentRight && style.baseWritingDirection==NSWritingDirectionRightToLeft);
    NSRange match=[raw rangeOfString:url];
    NSPoint first=glyphCenter(body,match.location+1), last=glyphCenter(body,NSMaxRange(match)-2);
    assert(last.y>first.y && [body textCursorAtPoint:first]==NSCursor.pointingHandCursor);
    assert([body textCursorAtPoint:last]==NSCursor.pointingHandCursor);
    assert([body textCursorAtPoint:glyphCenter(body,1)]==NSCursor.IBeamCursor);

    formatterCalls=0;
    assert([MWPlainBody(literal,view.resolveName) isEqual:raw]);
    assert([MWCopyLine(literal,@"*שלום*",view.resolveName) isEqual:@"[9:08, 8/18/2026] נועה: *שלום*"]);
    assert(!formatterCalls);
    [view selectFromRow:0 offset:0 toRow:1 offset:4];
    NSString *expected=[NSString stringWithFormat:@"[9:08, 8/18/2026] נועה: %@\n[9:09, 8/18/2026] לי: Bold",raw];
    assert([view.textForSelection isEqual:expected] && formatterCalls==1);
    NSMutableAttributedString *paste=[[NSMutableAttributedString alloc] initWithString:expected];
    MWApplyParagraphLayout(paste,NSMakeRange(0,paste.length));
    assert([paste.string isEqual:expected] && [paste attribute:NSWritingDirectionAttributeName atIndex:0 effectiveRange:NULL]);
    // Full-row copy includes the media marker and caption exactly once,
    // never a local path. A selection inside the caption stays literal.
    NSMutableDictionary *media=literal.mutableCopy;
    media[@"content"]=@{@"kind":@"image",@"caption":@"*שלום*",@"media":@{@"path":@"/private/photo.jpeg"}};
    assert([MWPlainBody(media,view.resolveName) isEqual:@"[photo] *שלום*"]);
    assert([MWCopyLine(media,nil,view.resolveName) isEqual:@"[9:08, 8/18/2026] נועה: [photo] *שלום*"]);
    assert([MWCopyLine(media,@"שלום",view.resolveName) isEqual:@"[9:08, 8/18/2026] נועה: שלום"]);
    media[@"content"]=@{@"kind":@"location",@"url":@"https://maps.apple.com/?q=Park",@"name":@"Park"};
    assert([MWMessageBody(media) isEqual:@"Park"] && [MWPlainBody(media,nil) isEqual:@"Park\nhttps://maps.apple.com/?q=Park"]);
    assert(formatterCalls==1);
    puts("PASS Apple literal text, deferred wrapped URL cursor, service accessibility, RTL log and WhatsApp-only bridge calls");
}

static void testStagedPrepend(void) {
    NSRect bounds=NSMakeRect(0,0,620,390);
    NSWindow *window=[[NSWindow alloc] initWithContentRect:bounds styleMask:NSWindowStyleMaskBorderless
                                                   backing:NSBackingStoreBuffered defer:NO];
    MWTranscript *view=[[MWTranscript alloc] initWithFrame:bounds];
    window.contentView=view;
    NSTableView *table=[view valueForKey:@"table"];
    NSScrollView *scroll=table.enclosingScrollView;
    MWTimeline *timeline=[MWTimeline new];
    NSMutableArray *wa=[NSMutableArray array], *apple=[NSMutableArray array];
    NSMutableArray *older=[NSMutableArray array], *oldest=[NSMutableArray array];
    for (NSInteger i=-96;i<64;i++) {
        NSString *identifier=[NSString stringWithFormat:@"item-%ld",(long)i];
        BOOL local=i<8 || i%4!=0;
        NSMutableArray *page=i<-48 ? oldest : i<0 ? older : local ? apple : wa;
        [page addObject:row(identifier,1700000000+30*i,local ? @"iMessage" : nil,i==60,
                            [@"Message number " stringByAppendingString:identifier])];
    }
    // Make the first synthetic name lookup exceed one preparation slice.
    // Even a very fast machine must yield with the old viewport still live.
    __block NSUInteger preparations=0;
    view.displayAuthor=^NSString *(NSDictionary *message) {
        if ([message[@"id"] isEqual:@"item--48"] || [message[@"id"] isEqual:@"item--96"]) {
            preparations++;
            [NSThread sleepForTimeInterval:.004];
        }
        return @"Robin";
    };
    [timeline setPage:apple older:NO more:YES];
    NSArray *initial=[timeline interleave:wa complete:YES];
    [view showTimeline:initial chat:@"A"];
    [view layoutSubtreeIfNeeded];
    assert(table.numberOfRows==64 && [initial.firstObject[@"mediumStart"] isEqual:@"iMessage"]);
    [timeline setPage:older older:YES more:YES];
    NSArray *extended=[timeline interleave:wa complete:YES];
    assert(extended.count==112 && !extended[older.count][@"mediumStart"]);
    [view showTimeline:extended chat:@"A"];
    assert(preparations==1 && table.numberOfRows==64);
    [view showTimeline:extended chat:@"A"];
    assert(preparations==1 && table.numberOfRows==64);

    // A simultaneous receipt should appear immediately, without forcing
    // synchronous sizing or restarting the unfinished prefix.
    NSMutableDictionary *read=[wa.lastObject mutableCopy];
    read[@"status"]=@"read";
    wa[wa.count-1]=read.copy;
    extended=[timeline interleave:wa.copy complete:YES];
    [view showTimeline:extended chat:@"A"];
    assert(preparations==1 && table.numberOfRows==64);
    assert([[[view valueForKey:@"snapshot"] objectAtIndex:60][@"status"] isEqual:@"read"]);

    // Simulate a trackpad move between preparation passes. The commit must
    // follow this new partial row and the user's newly selected text.
    CGFloat y=NSMinY([table rectOfRow:10])+7;
    [scroll.contentView scrollToPoint:NSMakePoint(0,y)];
    [scroll reflectScrolledClipView:scroll.contentView];
    [view selectFromRow:11 offset:3 toRow:13 offset:8];
    NSString *selection=view.textForSelection;
    assert(selection.length && table.selectedRowIndexes.count==3);
    assert([view.visibleMessages.firstObject[@"id"] isEqual:initial[10][@"id"]]);
    CGFloat offset=NSMinY(table.visibleRect)-NSMinY([table rectOfRow:10]);
    assert(offset>0);
    NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:3];
    while (table.numberOfRows==64 && deadline.timeIntervalSinceNow>0)
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.005]];
    [view layoutSubtreeIfNeeded];
    assert(table.numberOfRows==112 && preparations==1);
    assert([view.visibleMessages.firstObject[@"id"] isEqual:initial[10][@"id"]]);
    assert(fabs(NSMinY(table.visibleRect)-NSMinY([table rectOfRow:10+older.count])-offset)<1);
    assert([table.selectedRowIndexes isEqual:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(11+older.count,3)]]);
    assert([view.textForSelection isEqual:selection]);
    [view showTimeline:extended chat:@"A"];
    assert(preparations==1 && table.numberOfRows==112 && [view.textForSelection isEqual:selection]);

    // Revisit the inserted prefix in both directions. Every newly visible
    // cell must contain its own message even after AppKit recycles rows.
    for (NSNumber *target in @[@10,@0,@21,@46,@12]) {
        NSInteger index=target.integerValue;
        [scroll.contentView scrollToPoint:NSMakePoint(0,NSMinY([table rectOfRow:index])+1)];
        [scroll reflectScrolledClipView:scroll.contentView];
        [view layoutSubtreeIfNeeded];
        NSRange onscreen=[table rowsInRect:table.visibleRect];
        assert(onscreen.location==index);
        for (NSUInteger i=onscreen.location;i<NSMaxRange(onscreen);i++) {
            NSView *bound=[table viewAtColumn:0 row:i makeIfNecessary:YES];
            assert([[bound valueForKeyPath:@"entry.message"] isEqual:extended[i]]);
        }
    }

    // A queued pass from A must not repopulate B, even when row IDs collide.
    [timeline setPage:oldest older:YES more:NO];
    [view showTimeline:[timeline interleave:wa complete:YES] chat:@"A"];
    assert(preparations==2 && table.numberOfRows==112);
    NSArray *other=@[row(initial[11][@"id"],1700000010,nil,YES,@"Other account")];
    [view showTimeline:other chat:@"B"];
    assert(table.numberOfRows==1 && !table.selectedRowIndexes.count);
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.08]];
    assert([view.visibleMessages isEqual:other] && !view.textForSelection.length && preparations==2);
    puts("PASS staged history, duplicate snapshots, in-flight scrolling and selection, anchor preservation and chat switch");
}

int main(void) {
    @autoreleasepool {
        testPaging();
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        testTranscript();
        testStagedPrepend();
    }
    return 0;
}
