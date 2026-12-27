// Generated chat histories only. No engine, live databases or network.
#import "MWYearHistory.h"
#import "MWYearDial.h"
#import "MWTimeline.h"
#import "MWLinkedChats.h"
#import <assert.h>

static NSString *const chat=@"sample@example.invalid";
static NSString *const account=@"reader@example.invalid";
static NSDictionary *fixture(BOOL apple, int i, long long t) {
    NSString *mid=[NSString stringWithFormat:@"%@%d",apple?@"apple:":@"w",i];
    NSMutableDictionary *m=[@{@"id":mid,@"chat":chat,@"timestamp":@(t),@"content":@{@"kind":@"text",@"text":mid}} mutableCopy];
    if (apple) {
        m[@"apple"]=@YES;
        m[@"medium"]=@"iMessage";
        if (i==40) m[@"appleParts"]=@[@{@"content":m[@"content"]},@{@"content":m[@"content"]}];
    }
    return m.copy;
}
static NSDictionary *range(NSArray *messages) {
    assert(!NSThread.isMainThread);
    return @{@"first":[messages.firstObject objectForKey:@"timestamp"] ?: @0,
             @"last":[messages.lastObject objectForKey:@"timestamp"] ?: @0};
}
static NSDictionary *page(NSArray *all, long long at, BOOL older, NSString *cursor, NSUInteger limit) {
    assert(!NSThread.isMainThread && limit>0 && limit<=100);
    NSUInteger pivot=0;
    if (cursor) {
        pivot=[[all valueForKey:@"id"] indexOfObject:cursor];
        assert(pivot!=NSNotFound && [all[pivot][@"timestamp"] longLongValue]==at);
        if (!older) pivot++;
    } else {
        while (pivot<all.count && [all[pivot][@"timestamp"] longLongValue]<at) pivot++;
    }
    NSUInteger available=older ? pivot : all.count-pivot;
    NSUInteger count=MIN(available,limit);
    return @{@"messages":[all subarrayWithRange:NSMakeRange(older?pivot-count:pivot,count)],@"more":@(count<available)};
}
@interface FixtureApple : NSObject
@property NSArray *messages;
@end
@implementation FixtureApple
- (NSDictionary *)bounds:(NSError **)error { return range(_messages); }
- (NSDictionary *)pageAt:(int64_t)at older:(BOOL)older cursor:(NSDictionary *)cursor
                   limit:(NSUInteger)limit error:(NSError **)error {
    if (cursor[@"appleRow"] && !cursor[@"id"])
        return page(_messages,at,older,[NSString stringWithFormat:@"apple:%@",cursor[@"appleRow"]],limit);
    return page(_messages,at,older,cursor[@"id"],limit);
}
@end
#define until(done) waitForCondition(done,__LINE__)
static void waitForCondition(BOOL (^done)(void),int line) {
    NSDate *limit=[NSDate dateWithTimeIntervalSinceNow:4];
    while (!done() && limit.timeIntervalSinceNow>0)
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.002]];
    if (!done()) { fprintf(stderr,"Timeout waiting on line %d\n",line); abort(); }
}
// Exercise the actual AppKit jump and return callbacks with a stub archive.
// No engine handle, application startup, account directories or permissions.
@interface FixtureArchive : NSObject
@property NSArray *rows;
@property NSDictionary *byChat;
@property NSDictionary *recovery;
@end
@implementation FixtureArchive
- (NSDictionary *)phoneArchive:(NSDictionary *)r {
    assert(!NSThread.isMainThread && [r[@"account"] isEqual:account]);
    if ([r[@"op"] isEqual:@"begin"]) return @{@"session":@1};
    NSArray *rows=_byChat ? _byChat[r[@"chat"]] : _rows;
    assert(rows && (_byChat || [r[@"chat"] isEqual:chat]) && [r[@"session"] isEqual:@1]);
    if ([r[@"op"] isEqual:@"historyBounds"]) return range(rows);
    if ([r[@"op"] isEqual:@"backupMediaCheck"]) {
        assert([r[@"chat"] isEqual:_recovery[@"chat"]] && [r[@"message"] isEqual:_recovery[@"id"]]);
        return @{@"available":@YES,@"item":_recovery};
    }
    assert([r[@"op"] isEqual:@"historyPage"]);
    return page(rows,[r[@"at"] longLongValue],[r[@"older"] boolValue],r[@"cursor"],[r[@"limit"] unsignedIntegerValue]);
}
@end
@implementation MWAccount
- (void)send:(MWRow *)command { assert(NO); }
- (NSString *)name { return @"Test"; }
@end
@interface MWApp (YearTest)
- (void)verify:(NSArray *)records;
- (void)verifyLinks;
- (void)saveLinkedChats:(NSArray *)chosen forChat:(NSString *)primary;
@end
static NSEvent *wheelEvent(CGScrollEventUnit unit,int delta,NSTimeInterval timestamp) {
    CGEventRef wheel=CGEventCreateScrollWheelEvent(NULL,unit,1,delta);
    CGEventSetTimestamp(wheel,(CGEventTimestamp)(timestamp*NSEC_PER_SEC));
    NSEvent *event=[NSEvent eventWithCGEvent:wheel];
    CFRelease(wheel);
    return event;
}
static void checkDial(MWTranscript *view) {
    MWYearDial *dial=[view valueForKey:@"yearDial"];
    NSCalendar *calendar=[[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    long long (^jan)(NSInteger)=^long long(NSInteger year) {
        return (long long)[calendar dateWithEra:1 year:year month:1 day:1 hour:0 minute:0 second:0 nanosecond:0].timeIntervalSince1970;
    };
    __block long long selection=-1, calls=0;
    view.yearSelection=^(long long timestamp){ selection=timestamp; calls++; };
    [view setHistoryFirst:jan(2014)+86400 last:jan(2026)+86400];
    [view showYearDial];
    [dial noteScrollEvent:wheelEvent(kCGScrollEventUnitPixel,2,1)];
    assert(view.window.firstResponder==dial && !dial.hidden);
    void (^key)(unsigned short)=^(unsigned short code) {
        [dial keyDown:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
            modifierFlags:0 timestamp:1 windowNumber:view.window.windowNumber context:nil
            characters:@"" charactersIgnoringModifiers:@"" isARepeat:NO keyCode:code]];
    };
    key(115); key(125); key(125); key(125);
    assert(!calls && [dial.accessibilityValueDescription isEqual:@"2016"]);
    key(36);
    assert(calls==1 && selection==jan(2016));
    [view showYearDial]; key(119); key(36);
    assert(calls==2 && selection==0);
    [view showYearDial]; key(115); key(36);
    assert(calls==3 && selection==1);
    [view showYearDial]; key(53);
    assert(dial.hidden && calls==3);
    [view historyKey:116];
    assert(dial.hidden);
    // Slow continuous input must never accumulate into a false reveal.
    for (int i=0;i<100;i++) {
        [dial noteScrollEvent:wheelEvent(kCGScrollEventUnitPixel,-4,2+i*.008)];
        assert(dial.hidden);
    }
    for (int i=0;i<8;i++) [dial noteScrollEvent:wheelEvent(kCGScrollEventUnitPixel,-24,3+i*.008)];
    assert(!dial.hidden);
    [dial noteScrollEvent:wheelEvent(kCGScrollEventUnitLine,-1,4)];
    assert(dial.hidden);
    [dial noteScrollEvent:wheelEvent(kCGScrollEventUnitLine,10,5)];
    assert(!dial.hidden);
    assert(calls==3);
    // The visible band bends left in the middle. Its empty margins stay
    // transparent to clicks, including the concave edge by the scrollbar.
    NSPoint p=NSMakePoint(NSWidth(dial.frame)-38,NSMidY(dial.bounds));
    assert([dial hitTest:[dial convertPoint:p toView:view]]==dial);
    assert(![dial hitTest:[dial convertPoint:NSMakePoint(1,p.y) toView:view]]);
    NSPoint margin=NSMakePoint(NSWidth(dial.frame)-20,p.y);
    assert(![dial hitTest:[dial convertPoint:margin toView:view]]);
    margin.y=20;
    assert([dial hitTest:[dial convertPoint:margin toView:view]]==dial);
    NSEvent *(^mouse)(NSEventType,CGFloat)=^NSEvent *(NSEventType type,CGFloat y) {
        return [NSEvent mouseEventWithType:type location:[dial convertPoint:NSMakePoint(p.x,y) toView:nil]
            modifierFlags:0 timestamp:1 windowNumber:view.window.windowNumber context:nil eventNumber:1 clickCount:1 pressure:1];
    };
    [dial mouseDown:mouse(NSEventTypeLeftMouseDown,p.y)];
    [dial mouseDragged:mouse(NSEventTypeLeftMouseDragged,p.y-96)];
    assert(calls==3);
    [dial mouseUp:mouse(NSEventTypeLeftMouseUp,p.y-96)];
    assert(calls==4 && selection==jan(2016));
    [view setHistoryFirst:0 last:0];
    assert(dial.hidden && !view.hasHistoryRange);
    puts("PASS year dial speed, keyboard and drag, curved hit testing, Gregorian year jumps, endpoints and cancel");
}
static NSString *const mainNumber=@"12025550100@s.whatsapp.net";
static NSString *const firstNumber=@"12025550101@s.whatsapp.net";
static NSString *const otherNumber=@"12025550102@s.whatsapp.net";
static NSDictionary *numberRow(NSString *source,int i,long long time) {
    NSMutableDictionary *message=[fixture(NO,i,time) mutableCopy];
    message[@"chat"]=source;
    return message.copy;
}
static void checkMixedPages(void) {
    // Three WhatsApp histories with colliding IDs and an Apple history.
    // A single second crosses many complete pages in both directions.
    NSMutableDictionary *data=[NSMutableDictionary dictionary];
    NSMutableArray *expected=[NSMutableArray array], *apple=[NSMutableArray array];
    long long t=1590000000;
    for (NSString *source in @[mainNumber,firstNumber,otherNumber]) {
        NSMutableArray *rows=[NSMutableArray array];
        for (int i=0;i<185;i++) {
            [rows addObject:numberRow(source,i,t)];
            NSString *mid=rows.lastObject[@"id"];
            [expected addObject:[source isEqual:mainNumber] ? mid :
                [NSString stringWithFormat:@"linked:%@:%@",source,mid]];
        }
        data[source]=rows;
    }
    for (int i=0;i<86;i++) { [apple addObject:fixture(YES,i,t)]; [expected addObject:apple.lastObject[@"id"]]; }
    FixtureApple *reader=[FixtureApple new]; reader.messages=apple;
    FixtureArchive *archive=[FixtureArchive new]; archive.byChat=data;
    MWYearHistory *h=[[MWYearHistory alloc] initWithChat:mainNumber account:account
        linkedChats:@[firstNumber,mainNumber,otherNumber,firstNumber] apple:(id)reader
        archive:^NSDictionary *(NSDictionary *r){return [archive phoneArchive:r];}];
    // Use the real target chat as the displayed chat for Messages rows.
    NSMutableArray *renamed=[NSMutableArray array];
    for (NSDictionary *m in apple) {
        NSMutableDictionary *copy=m.mutableCopy;
        copy[@"chat"]=mainNumber;
        if ([copy[@"id"] isEqual:@"apple:40"]) {
            copy[@"appleRow"]=@40; copy[@"appleDate"]=@(t);
            copy[@"appleParts"]=@[@{@"content":copy[@"content"]},@{@"content":copy[@"content"],@"appleUnavailable":@YES}];
        }
        [renamed addObject:copy];
    }
    reader.messages=renamed;
    __block NSUInteger failures=0;
    h.failed=^{ failures++; };
    [h jumpToMessage:@"w179" source:otherNumber time:t];
    until(^BOOL{ return failures || h.highlight; });
    assert(!failures && [h.highlight isEqual:expected[549]] && [[h.rows valueForKey:@"id"] containsObject:h.highlight]);
    [h returnToLive];
    [h refreshLatest:@[]];
    until(^BOOL{ return !h.busy; });
    assert(!h.browsing && h.hasOlder && !h.hasNewer && h.rows.count==80);
    for (int pass=0;pass<2;pass++) {
        BOOL older=!pass;
        for (int n=0;;n++) {
            NSArray *ids=[h.rows valueForKey:@"id"];
            NSUInteger offset=[expected indexOfObject:ids.firstObject];
            assert(n<12 && ids.count<=400 && offset!=NSNotFound && ids.count);
            assert([ids isEqual:[expected subarrayWithRange:NSMakeRange(offset,ids.count)]]);
            assert(h.hasOlder==(offset>0) && h.hasNewer==(offset+ids.count<expected.count));
            if (!(older?h.hasOlder:h.hasNewer)) break;
            [h pageOlder:older];
            until(^BOOL{ return !h.busy; });
        }
    }
    assert(!failures && h.browsing);
    [h jumpToMessage:@"missing" source:firstNumber time:t];
    until(^BOOL{ return !h.busy; });
    assert(failures==1);
    // An album behind several pages of same-second rows needs one source
    // cursor and a separate exact target for the selected attachment.
    __block NSString *anchor=nil;
    h.changed=^(NSString *mid){ anchor=mid; };
    for (NSString *mid in @[@"apple:40",@"apple:40:part:1"]) {
        [h jumpToMessage:mid source:mainNumber time:t];
        until(^BOOL{ return !h.busy; });
        assert(failures==1 && [h.highlight isEqual:mid] && [anchor isEqual:mid]);
        assert([[h.rows valueForKey:@"id"] containsObject:@"apple:40"]);
        assert([[MWExpandTimeline(h.rows) valueForKey:@"id"] containsObject:mid]);
    }
    NSDictionary *stale=nil;
    for (NSDictionary *row in MWExpandTimeline(h.rows))
        if ([row[@"id"] isEqual:@"apple:40:part:1"]) stale=row;
    assert([stale[@"appleUnavailable"] boolValue]);
    NSMutableDictionary *downloaded=[renamed[40] mutableCopy];
    downloaded[@"appleParts"]=@[@{@"content":downloaded[@"content"]},@{@"content":@{@"kind":@"image"}}];
    renamed[40]=downloaded;
    NSArray *before=[h.rows valueForKey:@"id"];
    [h refreshVisibleAttachments:@[stale]];
    until(^BOOL{ return anchor==nil; });
    assert(h.browsing && [before isEqual:[h.rows valueForKey:@"id"]]);
    NSUInteger repaired=[[h.rows valueForKey:@"id"] indexOfObject:@"apple:40"];
    assert([h.rows[repaired][@"appleParts"][1][@"content"][@"kind"] isEqual:@"image"]);
    puts("PASS refreshed downloaded photo in a historical album without moving the view");
    NSArray *prior=h.rows;
    [h jumpToMessage:@"apple:40:part:2" source:mainNumber time:t];
    until(^BOOL{ return !h.busy; });
    assert(failures==2 && prior==h.rows);
    [h jumpToMessage:@"apple:40" source:otherNumber time:t];
    assert(!h.busy && prior==h.rows);
    puts("PASS exact Messages album jumps, missing parts and wrong-source rejection");
    puts("PASS exact source jumps and stable bidirectional paging across 641 same-second rows, three numbers and Messages");
}
@implementation MWApp
- (MWAppleHistory *)appleHistory { return nil; }
- (void)read {}
- (NSArray *)matchedWhatsAppChats:(NSString *)primary { return @[]; }
- (void)saveLinkedChats:(NSArray *)chosen forChat:(NSString *)primary {
    [self recordLinkedChatChoices:chosen previous:[self linkedWhatsAppChats:primary] forChat:primary];
    [self resetYearHistory]; [self render];
}
- (void)render {
    [_transcript showTimeline:[self timelineWithHistory:_store.messages] chat:chat];
    [_transcript layoutSubtreeIfNeeded];
}
- (void)verifyLinks {
    _active=[MWAccount new]; _active.uid=NSUUID.UUID.UUIDString;
    _active.store=_store=[MWStore new];
    _cover=(id)[NSView new]; _cover.hidden=YES;
    _transcript=[[MWTranscript alloc] initWithFrame:NSMakeRect(0,0,700,480)];
    [_store apply:@{@"type":@"Me",@"id":account,@"lid":@"self@lid"}];
    NSString *locked=@"hidden@lid", *group=@"sample@g.us";
    [_store apply:@{@"type":@"Chats",@"items":@[
        @{@"id":mainNumber,@"kind":@"direct"},@{@"id":firstNumber,@"kind":@"direct"},
        @{@"id":otherNumber,@"kind":@"direct"},@{@"id":@"self@lid",@"kind":@"direct"},
        @{@"id":locked,@"kind":@"direct",@"locked":@YES},@{@"id":group,@"kind":@"group"}]}];
    _store.selection=mainNumber;
    long long t=1546300800;
    FixtureArchive *archive=[FixtureArchive new];
    NSMutableDictionary *missing=numberRow(firstNumber,1,t-100).mutableCopy;
    missing[@"backupMissing"]=@YES;
    archive.byChat=@{mainNumber:@[numberRow(mainNumber,1,t+100)],
                     firstNumber:@[missing.copy],otherNumber:@[numberRow(otherNumber,1,t)]};
    _active.engine=(id)archive;
    [_store apply:@{@"type":@"Messages",@"chat":mainNumber,@"messages":archive.byChat[mainNumber]}];
    [self saveLinkedChats:@[mainNumber,@"self@lid",locked,group,firstNumber,otherNumber,firstNumber] forChat:mainNumber];
    until(^BOOL{ return self->_yearHistory.rows.count==3; });
    assert(_yearHistory.first==t-100 && _yearHistory.last==t+100 && _store.messages.count==1);
    assert(_transcript.linkedHistory && !_transcript.browsingHistory);
    NSArray *shown=[self timelineWithHistory:_store.messages];
    assert([shown.firstObject[@"mediumStart"] hasSuffix:@"+12025550101"] && [shown.lastObject[@"mediumStart"] isEqual:@"WhatsApp"]);
    assert(![_store message:shown.firstObject[@"id"]] && [[_store message:@"w1"][@"chat"] isEqual:mainNumber]);
    NSString *key=[_active.uid stringByAppendingString:@".WhatsAppHistoryLinks"];
    NSDictionary *links=[Prefs dictionaryForKey:key];
    assert(links.count==1 && ![links.description containsString:@"@"] && ![links.description containsString:@"1202555"]);
    // Restore the inclusion-only format from build 23, then edit it below.
    NSString *primaryID=links.allKeys.firstObject;
    [Prefs setObject:@{primaryID:[links[primaryID] allKeys]} forKey:key];
    _linkedChatCache=nil;
    assert([self linkedWhatsAppChats:mainNumber].count==2 && ![self linkedWhatsAppChats:firstNumber].count);
    [self showSharedMessage:@"w1" source:firstNumber primary:mainNumber timestamp:t-100];
    until(^BOOL{ return self->_transcript.browsingHistory; });
    assert([_yearHistory.highlight isEqual:shown.firstObject[@"id"]] && [_store.selection isEqual:mainNumber]);
    NSMutableDictionary *repaired=numberRow(firstNumber,1,t-100).mutableCopy;
    repaired[@"content"]=@{@"kind":@"document",@"file_name":@"note.txt",@"media":@{@"path":@"/fixture/note.txt"}};
    archive.recovery=repaired.copy;
    assert([_yearHistory.rows.firstObject[@"backupMissing"] boolValue]);
    [self refreshBackupMedia:@{@"chat":firstNumber,@"message":@"w1"}];
    until(^BOOL{ return !self->_yearHistory.rows.firstObject[@"backupMissing"]; });
    assert([_yearHistory.rows.firstObject[@"content"][@"kind"] isEqual:@"document"]);
    assert([_yearHistory.rows.firstObject[@"id"] isEqual:shown.firstObject[@"id"]] &&
           [[_store message:@"w1"][@"content"][@"kind"] isEqual:@"text"]);
    puts("PASS restored file replaces only the linked placeholder with the correct source and original ID");
    [_store apply:@{@"type":@"ChatUpdated",@"item":@{@"id":firstNumber,@"kind":@"direct",@"locked":@YES}}];
    _store.unlocked=YES;
    [self render];
    until(^BOOL{ return self->_yearHistory.rows.count==2; });
    assert([[self linkedWhatsAppChats:mainNumber] isEqual:@[otherNumber]]);
    NSString *uid=_active.uid;
    _active.uid=NSUUID.UUID.UUIDString;
    assert(![self linkedWhatsAppChats:mainNumber].count);
    _active.uid=uid; _locked=YES;
    assert(![self linkedWhatsAppChats:mainNumber].count);
    _locked=NO;
    [self saveLinkedChats:@[] forChat:mainNumber];
    assert(![self linkedWhatsAppChats:mainNumber].count && !_transcript.linkedHistory);
    // Hidden rows aren't choices on the sheet. Saving a visible chat
    // must leave the hidden manual decision intact until explicitly changed.
    [_store apply:@{@"type":@"ChatUpdated",@"item":@{@"id":firstNumber,@"kind":@"direct"}}];
    assert([[self linkedWhatsAppChats:mainNumber] isEqual:@[firstNumber]]);
    [self saveLinkedChats:@[] forChat:mainNumber];
    assert(![self linkedWhatsAppChats:mainNumber].count && !_transcript.linkedHistory && _store.messages.count==1);
    NSDictionary *saved=[Prefs dictionaryForKey:key][primaryID];
    assert(saved.count==2 && ![saved.allValues containsObject:@YES]);
    [Prefs removeObjectForKey:key];
    [self resetYearHistory];
    puts("PASS reversible account-specific links, locked chat removal, distinct medium headings, current recipient and local archive isolation");
}
- (void)verify:(NSArray *)records {
    _active=[MWAccount new]; _active.uid=@"test";
    _active.store=_store=[MWStore new];
    FixtureArchive *archive=[FixtureArchive new]; archive.rows=records;
    _active.engine=(id)archive;
    _cover=(id)[NSView new]; _cover.hidden=YES;
    [_store apply:@{@"type":@"Me",@"id":account}];
    [_store apply:@{@"type":@"Chats",@"items":@[@{@"id":chat}]}];
    _store.selection=chat;
    [_store apply:@{@"type":@"Messages",@"chat":chat,@"messages":@[records.lastObject]}];
    NSRect rect=NSMakeRect(0,0,700,520);
    _window=[[NSWindow alloc] initWithContentRect:rect styleMask:NSWindowStyleMaskBorderless
        backing:NSBackingStoreBuffered defer:NO];
    _window.contentView=_transcript=[[MWTranscript alloc] initWithFrame:rect];
    __weak typeof(self) weak=self;
    _transcript.yearSelection=^(long long at){ [weak selectHistoryTime:at]; };
    _transcript.pageHistory=^(BOOL older){ [weak pageYearHistory:older]; };
    [self render];
    until(^BOOL{ return self->_transcript.hasHistoryRange; });
    [_transcript historyKey:115];
    until(^BOOL{ return self->_transcript.browsingHistory; });
    assert([_transcript.visibleMessages.firstObject[@"id"] isEqual:@"w1"]);
    assert(_store.messages.count==1);
    NSTableView *table=[_transcript valueForKey:@"table"];
    assert(table.numberOfRows==80 && NSMinY(table.visibleRect)<1);
    // An anchor change never opens the dial. At the top edge a quick flick
    // can still reveal it even though the clip can't move any further.
    MWYearDial *dial=[_transcript valueForKey:@"yearDial"];
    assert(dial.hidden);
    [table.enclosingScrollView scrollWheel:wheelEvent(kCGScrollEventUnitPixel,3,1)];
    assert(dial.hidden);
    [table.enclosingScrollView scrollWheel:wheelEvent(kCGScrollEventUnitPixel,185,2)];
    assert(!dial.hidden);
    [table.enclosingScrollView scrollWheel:wheelEvent(kCGScrollEventUnitPixel,2,3)];
    assert(dial.hidden);
    [_transcript historyKey:121];
    assert(NSMinY(table.visibleRect)>0);
    [_transcript scrollToBottom];
    NSString *visible=_transcript.visibleMessages.firstObject[@"id"];
    [self pageYearHistory:NO];
    until(^BOOL{ return table.numberOfRows==160; });
    assert(dial.hidden && [visible isEqual:_transcript.visibleMessages.firstObject[@"id"]]);
    [_transcript historyKey:119];
    assert(!_transcript.browsingHistory && [_transcript.visibleMessages isEqual:_store.messages]);
    [_transcript historyKey:115];
    [self resetYearHistory];
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
    assert(!_transcript.hasHistoryRange && !_transcript.browsingHistory && table.numberOfRows==1);
    checkDial(_transcript);
    puts("PASS beginning, wheel reveal at edge, Page Down, bounded app page append preserves anchor, End and stale chat rejection");
}
@end

int main(void) {
    @autoreleasepool {
        NSMutableArray *whatsapp=[NSMutableArray array], *apple=[NSMutableArray array];
        long long start=1420070400, target=1483228800;
        [apple addObject:fixture(YES,0,start)];
        for (int i=1;i<=675;i++) {
            // Hundreds of messages share the same second and cross page edges.
            long long t=target+((i-1)/183)*86400;
            [whatsapp addObject:fixture(NO,i,t)];
            [apple addObject:fixture(YES,i,t)];
        }
        [whatsapp addObject:fixture(NO,676,1704067200)];
        NSArray *expected=MWMergeTimeline(whatsapp,apple,0);
        FixtureApple *reader=[FixtureApple new];
        reader.messages=apple;
        __block NSUInteger reads=0, failures=0;
        __block BOOL rejected=NO;
        __block NSString *anchor=nil;
        MWYearHistory *h=[[MWYearHistory alloc] initWithChat:chat account:account apple:(id)reader
            archive:^NSDictionary *(NSDictionary *r) {
                assert([r[@"account"] isEqual:account] && !NSThread.isMainThread);
                if ([r[@"op"] isEqual:@"begin"]) return @{@"session":@0};
                assert([r[@"session"] isEqual:@0] && [r[@"chat"] isEqual:chat]);
                if ([r[@"op"] isEqual:@"historyBounds"]) return range(whatsapp);
                assert([r[@"op"] isEqual:@"historyPage"]);
                reads++;
                if (rejected) return @{@"error":@"privacy"};
                return page(whatsapp,[r[@"at"] longLongValue],[r[@"older"] boolValue],r[@"cursor"],[r[@"limit"] unsignedIntegerValue]);
            }];
        h.failed=^{ failures++; };
        h.changed=^(NSString *mid){ assert(NSThread.isMainThread); anchor=mid; };
        [h readRange];
        until(^BOOL{ return h.first>0; });
        assert(h.first==start && h.last==1704067200 && !reads);
        [h jump:target];
        until(^BOOL{ return !h.busy; });
        assert(reads==2 && [anchor isEqual:@"w1"] && !h.hasOlder);
        [h jump:1];
        until(^BOOL{ return !h.busy; });
        assert([anchor isEqual:@"apple:0"] && reads==3 && !h.hasOlder);
        BOOL multipart=NO;
        for (int pass=0;pass<2;pass++) {
            for (int turns=0;;turns++) {
                NSArray *rows=h.rows;
                NSUInteger offset=[expected indexOfObject:rows.firstObject];
                assert(offset!=NSNotFound && rows.count<=400 && rows.count && turns<30);
                assert([rows isEqual:[expected subarrayWithRange:NSMakeRange(offset,rows.count)]]);
                assert(h.hasOlder==(offset>0) && h.hasNewer==(offset+rows.count<expected.count));
                if ([[rows valueForKey:@"id"] containsObject:@"apple:40"]) {
                    assert(MWExpandTimeline(rows).count==rows.count+1);
                    multipart=YES;
                }
                if (!(pass?h.hasOlder:h.hasNewer)) break;
                [h pageOlder:pass==1];
                until(^BOOL{ return !h.busy; });
            }
        }
        assert(multipart && !failures);
        [h jump:target+5*86400]; // Empty years lead to the next available row.
        until(^BOOL{ return !h.busy; });
        assert([anchor isEqual:@"w676"] && !h.hasNewer);
        NSArray *prior=h.rows;
        rejected=YES;
        [h jump:target];
        until(^BOOL{ return !h.busy; });
        assert(failures==1 && h.rows==prior);
        rejected=NO;
        [h jump:1]; [h jump:target]; [h returnToLive];
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
        assert(!h.rows && !h.busy);

        MWStore *store=[MWStore new];
        [store apply:@{@"type":@"Chats",@"items":@[@{@"id":chat}]}];
        store.selection=chat;
        [store apply:@{@"type":@"Messages",@"chat":chat,@"messages":@[whatsapp.lastObject]}];
        [store installHistoryRows:@[apple.firstObject,whatsapp.firstObject]];
        assert(![store message:@"apple:0"] && [store message:@"w1"] && store.messages.count==1);
        NSDictionary *edit=@{@"id":@"w1",@"chat":chat,@"timestamp":@(target),@"content":@{@"text":@"edited"}};
        [store apply:@{@"type":@"MessageUpdated",@"item":edit}];
        assert([store message:@"w1"]==edit && store.messages.count==1);
        [store installHistoryRows:nil];
        assert(![store message:@"w1"] && [store.messages.firstObject[@"id"] isEqual:@"w676"]);
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        checkMixedPages();
        [[MWApp new] verifyLinks];
        [[MWApp new] verify:whatsapp];
        puts("PASS local year navigation, whole range, sparse years, same-second bidirectional paging, bounded windows, cancellation, live isolation");
    }
}
