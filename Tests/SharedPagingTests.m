#import "MWApp.h"
#import "MWYearDial.h"
#import "MWAppleAttachment.h"
#import <Quartz/Quartz.h>
#import <assert.h>

// Exercise the actual sheet against a deterministic, cursor-based archive.
// No live account, system Contacts, network access or user attachments.
@implementation MWApp
- (MWAppleHistory *)appleHistory { return nil; }
@end
@implementation MWAccount
- (void)send:(NSDictionary *)command { abort(); }
- (NSString *)name { return @"Fixture"; }
@end
@interface MWSharedSheet : NSWindow
- (instancetype)initForChat:(NSString *)chat owner:(MWAccount *)owner;
- (void)loadArchive:(NSArray *)chats account:(NSString *)account read:(NSDictionary *(^)(NSDictionary *))read;
- (void)changed:(id)sender;
- (void)readMore;
- (void)readDirection:(BOOL)newer;
- (NSInteger)selectedItem;
- (NSInteger)firstVisibleItem;
- (NSInteger)tableRow:(NSInteger)item;
- (void)selectItem:(NSInteger)item scroll:(BOOL)scroll;
- (void)layoutBrowser;
- (void)restoreSize;
- (void)openMessage:(id)sender;
- (void)previewRow:(NSInteger)row;
- (BOOL)previewPanel:(QLPreviewPanel *)panel handleEvent:(NSEvent *)event;
@property (readonly) NSString *messageID, *source;
@property (readonly) long long timestamp;
@property MWAppleHistory *apple;
@end

// No system popup during automated tests. Simulate Quick Look choosing the
// sheet through its responder chain and releasing the controller on close.
@interface MWTestQuickLook : NSObject
@property (weak) MWSharedSheet *sheet, *currentController;
@property (weak) id delegate;
@property (weak) id<QLPreviewPanelDataSource> dataSource;
@property NSInteger currentPreviewItemIndex;
@property BOOL visible, worksWhenModal;
@property (getter=isInFullScreenMode) BOOL inFullScreenMode;
@property NSUInteger count;
@end
@implementation MWTestQuickLook
- (void)reloadData { _count=[_dataSource numberOfPreviewItemsInPreviewPanel:(id)self]; }
- (void)updateController {
    BOOL accept=[_sheet acceptsPreviewPanelControl:(id)self];
    if (accept && !_currentController) {
        _currentController=_sheet;
        [_sheet beginPreviewPanelControl:(id)self];
    } else if (!accept && _currentController) {
        [_sheet endPreviewPanelControl:(id)self];
        _currentController=nil;
    }
}
- (void)makeKeyAndOrderFront:(id)sender { _visible=YES; [self updateController]; }
- (void)orderOut:(id)sender { _visible=NO; }
- (void)exitFullScreenModeWithOptions:(id)options { _inFullScreenMode=NO; }
- (void)key:(unsigned short)code {
    NSEvent *event=[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:0 windowNumber:0 context:nil characters:@"" charactersIgnoringModifiers:@"" isARepeat:NO keyCode:code];
    assert([_delegate previewPanel:(id)self handleEvent:event]);
}
@end
@interface MWTestSharedSheet : MWSharedSheet
@property MWTestQuickLook *popup;
@end
@implementation MWTestSharedSheet
- (BOOL)isVisible { return YES; }
- (QLPreviewPanel *)attachmentPanel { return (id)_popup; }
@end

static void waitFor(BOOL (^condition)(void)) {
    NSDate *end=[NSDate dateWithTimeIntervalSinceNow:6];
    while (!condition() && end.timeIntervalSinceNow>0)
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
    assert(condition());
}

static NSString *mainChat=@"primary@example.invalid", *other=@"prior@example.invalid";

static NSDictionary *page(NSDictionary *q, NSString *path) {
    assert(!NSThread.isMainThread && [q[@"account"] isEqual:@"test"]);
    if ([q[@"op"] isEqual:@"begin"]) return @{@"session":@77};
    NSInteger limit=[q[@"limit"] integerValue];
    BOOL newer=![q[@"older"] boolValue];
    assert([q[@"session"] isEqual:@77] && [q[@"op"] isEqual:@"sharedPage"] && (limit==100 || limit==1));
    assert(CFGetTypeID((__bridge CFTypeRef)q[@"older"])==CFBooleanGetTypeID());
    if (limit==1) assert(![q[@"posters"] boolValue]);
    assert(CFGetTypeID((__bridge CFTypeRef)q[@"posters"])==CFBooleanGetTypeID());
    BOOL old=[q[@"chat"] isEqual:other];
    assert(old || [q[@"chat"] isEqual:mainChat]);
    NSString *section=q[@"section"];
    BOOL docs=[section isEqual:@"docs"], links=[section isEqual:@"links"];
    NSString *cursor=q[@"cursor"];
    NSInteger count=docs ? (old ? 0 : 101) : 620;
    NSInteger start=0;
    if (cursor) {
        assert([cursor hasPrefix:newer ? @"new:" : @"old:"]);
        start=[cursor substringFromIndex:4].integerValue;
    } else if (q[@"at"]) {
        long long at=[q[@"at"] longLongValue];
        while (start<count && ((1700000000-(newer ? count-start-1 : start))>=at)!=newer) start++;
    }
    if (!cursor && old) return @{@"items":@[],@"more":@YES,
        @"cursor":[NSString stringWithFormat:@"%@:%ld",newer?@"new":@"old",(long)start]};
    NSInteger last=MIN(count,start+limit);
    NSMutableArray *items=[NSMutableArray array];
    for (NSInteger position=start;position<last;position++) {
        NSInteger i=newer ? count-position-1 : position;
        NSString *mid=[NSString stringWithFormat:@"m%ld",(long)i];
        NSString *caption=i==619 && old ? @"needle" : @"Trip";
        NSNumber *time=@(1700000000-i);
        if (links) [items addObject:@{@"message":mid,@"timestamp":time,@"title":caption,@"url":@"https://example.invalid"}];
        else [items addObject:@{@"id":mid,@"chat":q[@"chat"],@"timestamp":time,
            @"content":@{@"kind":docs ? @"document" : @"image",@"caption":caption,
                @"media":docs && i>=99 && path ? @{@"path":path} : @{}}}];
    }
    return @{@"items":items,@"cursor":[NSString stringWithFormat:@"%@:%ld",newer?@"new":@"old",(long)last],@"more":@(last<count)};
}

// Make the same 620 records span several years, with a tie at Jan 1.
static const long long boundary=1704067200;
static long long sharedDate(NSInteger i) { return boundary+(300-i)*172800LL; }
static NSDictionary *yearPage(NSDictionary *query) {
    if ([query[@"op"] isEqual:@"begin"]) return page(query,nil);
    assert(![query[@"cursor"] isEqual:@"apple-fixture"]);
    NSMutableDictionary *q=query.mutableCopy;
    if (q[@"at"]) {
        assert([q[@"at"] longLongValue]==boundary);
        q[@"at"]=@(1700000000-300);
    }
    NSMutableDictionary *result=[page(q,nil) mutableCopy];
    NSMutableArray *items=[NSMutableArray array];
    for (NSDictionary *item in result[@"items"]) {
        NSMutableDictionary *row=item.mutableCopy;
        row[@"timestamp"]=@(sharedDate(1700000000-[item[@"timestamp"] integerValue]));
        [items addObject:row];
    }
    result[@"items"]=items;
    return result;
}

@interface MWSharedAppleFixture : NSObject
@property NSDictionary *document;
@end
@implementation MWSharedAppleFixture
- (NSDictionary *)sharedPage:(NSDictionary *)request {
    assert(!NSThread.isMainThread && [request[@"chat"] isEqual:mainChat]);
    if (!request[@"cursor"]) return @{@"items":@[],@"more":@YES,@"cursor":@"apple-fixture"};
    assert([request[@"cursor"] isEqual:@"apple-fixture"]);
    if (request[@"at"] && [request[@"older"] boolValue]) return @{@"items":@[],@"more":@NO};
    NSMutableDictionary *row=[@{@"chat":mainChat,@"medium":@"iMessage",@"apple":@YES,
        @"timestamp":@(boundary),@"id":@"apple:42:part:1"} mutableCopy];
    if ([request[@"section"] isEqual:@"media"]) {
        row[@"content"]=@{@"kind":@"audio",@"voice_note":@YES};
    } else if ([request[@"section"] isEqual:@"docs"]) {
        row[@"content"]=_document;
    } else {
        row[@"message"]=@"apple:42";
        row[@"url"]=@"https://example.invalid/apple-link";
    }
    return @{@"items":@[row],@"more":@NO};
}
@end

static void checkMixedHistory(MWAccount *owner) {
    MWTestSharedSheet *sheet=[[MWTestSharedSheet alloc] initForChat:mainChat owner:owner];
    MWTestQuickLook *panel=[MWTestQuickLook new];
    panel.sheet=sheet;
    sheet.popup=panel;
    MWSharedAppleFixture *apple=[MWSharedAppleFixture new];
    sheet.apple=(id)apple;
    [sheet loadArchive:@[mainChat,other] account:@"test" read:^NSDictionary *(NSDictionary *q) {
        return yearPage(q);
    }];
    BOOL (^idle)(void)=^BOOL{ return ![[sheet valueForKey:@"busy"] boolValue] && ![sheet valueForKey:@"boundsPager"]; };
    MWYearDial *dial=[sheet valueForKey:@"yearDial"];
    waitFor(^BOOL{ return idle() && [[sheet valueForKey:@"rows"] count]==100; });
    NSEvent *jump=[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:NSEventModifierFlagCommand
        timestamp:0 windowNumber:0 context:nil characters:@"j" charactersIgnoringModifiers:@"j" isARepeat:NO keyCode:38];
    assert([sheet performKeyEquivalent:jump] && !dial.hidden && dial.onSelect);
    [dial dismiss];
    dial.onSelect(1);
    waitFor(idle);
    NSArray *rows=[sheet valueForKey:@"rows"];
    assert(rows.count==100 && [rows.lastObject[@"timestamp"] longLongValue]==sharedDate(619));
    assert([sheet selectedItem]==99 && [rows.lastObject[@"chat"] isEqual:other]);
    [sheet readDirection:YES];
    waitFor(idle);
    // A cursor can run dry in the middle of a tie. The merger yields
    // before emitting the next source's row out of order.
    rows=[sheet valueForKey:@"rows"];
    assert(rows.count>100 && rows.count<=200 && [sheet selectedItem]==(NSInteger)rows.count-1);

    dial.onSelect(boundary);
    waitFor(idle);
    rows=[sheet valueForKey:@"rows"];
    NSInteger i=[sheet selectedItem];
    assert(rows.count==200 && i==99);
    assert([rows[i-2][@"chat"] isEqual:mainChat] && [rows[i-1][@"chat"] isEqual:other]);
    assert([rows[i-2][@"timestamp"] longLongValue]==boundary && [rows[i-1][@"timestamp"] longLongValue]==boundary);
    assert([rows[i][@"apple"] boolValue] && [rows[i][@"medium"] isEqual:@"iMessage"]);
    assert([rows[i][@"heading"] isEqual:@"Voice message"] && [rows[i][@"kind"] isEqual:@"audio"]);
    assert([rows[i+1][@"timestamp"] longLongValue]<boundary);
    [sheet openMessage:nil];
    assert([sheet.messageID isEqual:@"apple:42:part:1"] && [sheet.source isEqual:mainChat] && sheet.timestamp==boundary);
    // Change layout without persisting any options. Scroll the actual grid
    // to its newer edge. Repacking a non-whole grid row must keep its first
    // visible item and the selected source, even if they change columns.
    NSSegmentedControl *mode=[sheet valueForKey:@"mode"];
    NSSlider *size=[sheet valueForKey:@"size"];
    NSTableView *grid=[sheet valueForKey:@"list"];
    mode.selectedSegment=1;
    [sheet restoreSize];
    size.doubleValue=104;
    [sheet layoutBrowser];
    assert(grid.numberOfColumns>1 && [sheet selectedItem]==i);
    NSInteger columns=grid.numberOfColumns;
    [grid scrollPoint:NSMakePoint(0,NSMinY([grid rectOfRow:1])+5)];
    NSInteger anchor=[sheet firstVisibleItem];
    assert(anchor>=0 && anchor<16);
    NSDictionary *topItem=rows[anchor], *selected=rows[i];
    CGFloat topOffset=NSMinY([grid rectOfRow:[sheet tableRow:anchor]])-NSMinY(grid.visibleRect);
    NSUInteger before=rows.count;
    waitFor(^BOOL{ return idle() && [[sheet valueForKey:@"rows"] count]>before; });
    rows=[sheet valueForKey:@"rows"];
    // Layout can also request an older page. Only prepended items shift the
    // anchor, so locate its original row object rather than using total growth.
    NSInteger shifted=[rows indexOfObjectIdenticalTo:topItem];
    assert(shifted>anchor && shifted<(NSInteger)rows.count && rows[[sheet selectedItem]]==selected);
    assert([sheet tableRow:shifted]==[sheet tableRow:[sheet firstVisibleItem]]);
    assert(fabs(NSMinY([grid rectOfRow:[sheet tableRow:shifted]])-NSMinY(grid.visibleRect)-topOffset)<1.5);
    before=rows.count;
    waitFor(idle);
    [sheet readMore];
    waitFor(idle);
    rows=[sheet valueForKey:@"rows"];
    assert(rows.count>before && rows[[sheet selectedItem]]==selected);
    assert(grid.numberOfRows==(NSInteger)(rows.count+columns-1)/columns);
    size.doubleValue=208;
    [sheet layoutBrowser];
    assert(grid.numberOfColumns<columns && rows[[sheet selectedItem]]==selected);
    mode.selectedSegment=0;
    [sheet restoreSize];
    [sheet layoutBrowser];
    assert(grid.numberOfColumns==1 && rows[[sheet selectedItem]]==selected);
    puts("PASS grid prepend preserves visible anchor and selection, trailing partial row and size changes");
    NSMutableSet *seen=[NSMutableSet set];
    long long previous=INT64_MAX;
    for (NSDictionary *row in rows) {
        assert([row[@"timestamp"] longLongValue]<=previous);
        previous=[row[@"timestamp"] longLongValue];
        NSArray *identity=@[row[@"chat"],row[@"id"]];
        assert(![seen containsObject:identity]);
        [seen addObject:identity];
    }
    dial.onSelect(0);
    waitFor(idle);
    rows=[sheet valueForKey:@"rows"];
    assert([sheet selectedItem]==0 && [rows.firstObject[@"timestamp"] longLongValue]==sharedDate(0));
    puts("PASS bounded Beginning, Jan 1 and Latest, three-source ties, voice messages, two-sided paging and Apple targets");

    NSSearchField *filter=[sheet valueForKey:@"filter"];
    NSSegmentedControl *tabs=[sheet valueForKey:@"tabs"];
    tabs.selectedSegment=2;
    filter.stringValue=@"apple-link";
    [sheet changed:nil];
    waitFor(^BOOL{ return idle() && ![[sheet valueForKey:@"more"] boolValue]; });
    rows=[sheet valueForKey:@"rows"];
    assert(rows.count==1 && [rows.firstObject[@"id"] isEqual:@"apple:42"]);
    NSURL *folder=[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
    NSURL *attachments=[folder URLByAppendingPathComponent:@"Attachments"];
    assert([NSFileManager.defaultManager createDirectoryAtURL:attachments withIntermediateDirectories:YES attributes:nil error:NULL]);
    NSURL *document=[attachments URLByAppendingPathComponent:@"fixture.txt"];
    assert([@"fixture" writeToURL:document atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    apple.document=MWAppleAttachment(folder,document.path,@"fixture.txt",@"text/plain",nil);
    assert(MWAppleAttachmentIsCurrent(apple.document));
    tabs.selectedSegment=1;
    filter.stringValue=@"iMessage";
    [sheet changed:nil];
    waitFor(^BOOL{ return idle() && ![[sheet valueForKey:@"more"] boolValue]; });
    assert([[sheet valueForKey:@"rows"] count]==1 && [[sheet valueForKey:@"canLook"] boolValue]);
    [sheet previewRow:0];
    assert([panel.dataSource previewPanel:(id)panel previewItemAtIndex:0]);
    assert([@"replaced" writeToURL:document atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert(![panel.dataSource previewPanel:(id)panel previewItemAtIndex:0]);
    [sheet close];
    assert([NSFileManager.defaultManager removeItemAtURL:folder error:NULL]);
    puts("PASS Apple links, service search, document preview and replacement rejection");
}

int main(void) {
    @autoreleasepool {
        [NSUserDefaults.standardUserDefaults removeVolatileDomainForName:NSArgumentDomain];
        [NSUserDefaults.standardUserDefaults setVolatileDomain:@{@"SharedGridView":@NO} forName:NSArgumentDomain];
        [NSApplication sharedApplication];
        MWAccount *owner=[MWAccount new];
        owner.store=[MWStore new];
        owner.store.chats[mainChat]=@{@"id":mainChat,@"kind":@"direct",@"name":@"Fixture"};
        NSURL *file=[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:
            [NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"txt"]]];
        assert([@"Fixture" writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
        MWTestSharedSheet *sheet=[[MWTestSharedSheet alloc] initForChat:mainChat owner:owner];
        MWTestQuickLook *panel=[MWTestQuickLook new];
        panel.sheet=sheet;
        sheet.popup=panel;
        [sheet loadArchive:@[mainChat,other,mainChat] account:@"test" read:^NSDictionary *(NSDictionary *q) {
            return page(q,file.path);
        }];
        NSTableView *table=[sheet valueForKey:@"list"];
        NSSearchField *filter=[sheet valueForKey:@"filter"];
        NSSegmentedControl *tabs=[sheet valueForKey:@"tabs"];
        waitFor(^BOOL{ return table.numberOfRows==100; });
        assert(table.selectedRow==0);
        while ([[sheet valueForKey:@"more"] boolValue]) {
            [sheet readMore];
            waitFor(^BOOL{ return ![[sheet valueForKey:@"busy"] boolValue]; });
        }
        NSArray *rows=[sheet valueForKey:@"rows"];
        assert(rows.count==1240 && table.numberOfRows==1240);
        for (NSUInteger i=0;i<rows.count;i++) {
            assert([rows[i][@"chat"] isEqual:i%2 ? other : mainChat]);
            assert([rows[i][@"timestamp"] longLongValue]==1700000000-i/2);
            assert(!rows[i][@"record"]);
        }
        filter.stringValue=@"needle";
        [sheet changed:nil];
        waitFor(^BOOL{ return ![[sheet valueForKey:@"more"] boolValue]; });
        assert(table.numberOfRows==1);
        [sheet openMessage:nil];
        assert([sheet.source isEqual:other] && [sheet.messageID isEqual:@"m619"] && sheet.timestamp==1699999381);
        tabs.selectedSegment=2;
        [sheet changed:nil];
        waitFor(^BOOL{ return ![[sheet valueForKey:@"more"] boolValue]; });
        assert(table.numberOfRows==1 && [[sheet valueForKey:@"rows"][0][@"chat"] isEqual:other]);
        filter.stringValue=@"";
        tabs.selectedSegment=1;
        [sheet changed:nil];
        waitFor(^BOOL{ return table.numberOfRows==100; });
        [sheet previewRow:99];
        assert(panel.visible && panel.currentController==sheet && panel.count==1 && panel.worksWhenModal);
        assert(!table.hiddenOrHasHiddenAncestor && !filter.hidden);
        [panel key:124];
        waitFor(^BOOL{ return table.numberOfRows==101 && table.selectedRow==100; });
        assert(panel.count==2 && panel.currentPreviewItemIndex==1);
        assert([[[panel.dataSource previewPanel:(id)panel previewItemAtIndex:1] previewItemURL].path isEqual:file.path]);
        panel.currentPreviewItemIndex=0;
        assert(table.selectedRow==99);
        [panel key:125];
        assert(table.selectedRow==100);
        [panel key:53];
        assert(!panel.visible && !panel.dataSource && !panel.delegate && !panel.currentController && table.selectedRow==100);
        [sheet previewRow:100];
        assert(panel.visible && panel.currentPreviewItemIndex==1);
        panel.inFullScreenMode=YES;
        [sheet close];
        assert(!panel.visible && !panel.inFullScreenMode && !panel.dataSource && !panel.delegate && !panel.worksWhenModal);
        assert([NSFileManager.defaultManager removeItemAtURL:file error:NULL]);
        puts("PASS shared archive beyond 500, linked chat ties, sparse pages, cross-page search, source jumps and Quick Look paging");

        MWSharedSheet *late=[[MWSharedSheet alloc] initForChat:mainChat owner:owner];
        dispatch_semaphore_t started=dispatch_semaphore_create(0),release=dispatch_semaphore_create(0);
        [late loadArchive:@[mainChat,other] account:@"test" read:^NSDictionary *(NSDictionary *q) {
            if ([q[@"op"] isEqual:@"sharedPage"] && [q[@"chat"] isEqual:mainChat]) {
                dispatch_semaphore_signal(started);
                dispatch_semaphore_wait(release,dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC));
            }
            return page(q,nil);
        }];
        assert(!dispatch_semaphore_wait(started,dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC)));
        [late loadArchive:@[mainChat] account:@"test" read:^NSDictionary *(NSDictionary *q) {
            if ([q[@"op"] isEqual:@"begin"]) return @{@"session":@42};
            return @{@"items":@[@{@"id":@"foreign",@"chat":other},@{@"id":@"fresh",@"chat":mainChat}],@"more":@NO};
        }];
        dispatch_semaphore_signal(release);
        waitFor(^BOOL{ return ![[late valueForKey:@"more"] boolValue]; });
        rows=[late valueForKey:@"rows"];
        assert(rows.count==1 && [rows.firstObject[@"id"] isEqual:@"fresh"]);
        [late loadArchive:@[mainChat] account:@"test" read:^NSDictionary *(NSDictionary *q) {
            if ([q[@"op"] isEqual:@"begin"]) return @{@"session":@42};
            return @{@"items":@[],@"more":@YES,@"cursor":@"nonadvancing"};
        }];
        waitFor(^BOOL{ return [[late valueForKey:@"failed"] boolValue]; });
        assert(![[late valueForKey:@"rows"] count]);
        [late loadArchive:@[mainChat] account:@"test" read:^NSDictionary *(NSDictionary *q) {
            if (q[@"cursor"]) return @{@"error":@"privacy"};
            return page(q,nil);
        }];
        waitFor(^BOOL{ return [[late valueForKey:@"rows"] count]==100; });
        [late readMore];
        waitFor(^BOOL{ return [[late valueForKey:@"failed"] boolValue]; });
        assert(![[late valueForKey:@"rows"] count] && ![[late valueForKey:@"canOpen"] boolValue]);
        [late close];
        puts("PASS late linked page discarded, foreign chat rejected, invalid continuation stopped and access revocation clears prior pages");
        checkMixedHistory(owner);
    }
    return 0;
}
