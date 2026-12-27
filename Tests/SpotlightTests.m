#import "MWSpotlight.h"
#import <CoreSpotlight/CoreSpotlight.h>
#import <assert.h>

// Never instantiate or submit to a system index in this test.
@interface MWSpotlight (Test)
- (instancetype)initWithIndex:(CSSearchableIndex *)index;
@end

@interface FakeIndex : NSObject
@property NSMutableDictionary<NSString *,CSSearchableItem *> *items;
@property NSUInteger writes, purges;
@property NSInteger failure;
@property NSUInteger rejections;
@property (copy) void (^lateReply)(NSError *);
@property BOOL deferReply;
@property BOOL discard;
@property (copy) void (^duringWrite)(void);
@end
@implementation FakeIndex
- (instancetype)init {
    if ((self=[super init])) _items=[NSMutableDictionary dictionary];
    return self;
}
- (void)deleteSearchableItemsWithDomainIdentifiers:(NSArray *)domains completionHandler:(void (^)(NSError *))done {
    assert(!NSThread.isMainThread && domains.count==1);
    NSString *root=domains.firstObject;
    if (![root containsString:@"."]) _purges++;
    if (_deferReply) { _lateReply=done; return; }
    if (_rejections) {
        _rejections--;
        done([NSError errorWithDomain:CSIndexErrorDomain code:_failure userInfo:nil]);
        return;
    }
    for (CSSearchableItem *item in _items.allValues) {
        if ([root isEqual:item.domainIdentifier] || [item.domainIdentifier hasPrefix:[root stringByAppendingString:@"."]])
            [_items removeObjectForKey:item.uniqueIdentifier];
    }
    done(nil);
}
- (void)indexSearchableItems:(NSArray *)batch completionHandler:(void (^)(NSError *))done {
    assert(!NSThread.isMainThread && batch.count<=256 && batch.count);
    _writes++;
    for (CSSearchableItem *item in batch) {
        CSSearchableItemAttributeSet *a=item.attributeSet;
        assert(!a.contentURL && !a.thumbnailURL && !a.thumbnailData);
        assert(![a.textContent containsString:@"secret"] && ![a.contentDescription containsString:@"secret"]);
        assert(a.title.length && a.textContent.length && a.contentCreationDate);
        if (!_discard) _items[item.uniqueIdentifier]=item;
    }
    if (_duringWrite) _duringWrite();
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{ done(nil); });
}
@end

static NSDictionary *Row(NSString *chat,NSString *mid,NSDictionary *body) {
    return @{@"chat":chat,@"id":mid,@"timestamp":@200,@"content":body};
}
static NSDictionary *Text(NSString *s) { return @{@"kind":@"text",@"text":s}; }
static NSDictionary *Chat(NSString *name) {
    return @{@"chat":name,@"name":@"Fixture",@"stamp":@200,@"primary":@"main"};
}
static void Wait(BOOL (^ready)(void)) {
    NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:10];
    while (!ready() && deadline.timeIntervalSinceNow>0) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.005]];
    assert(ready());
}

@interface FakeApple : NSObject
@end
@implementation FakeApple
- (NSDictionary *)pageAt:(int64_t)at older:(BOOL)older cursor:(NSDictionary *)cursor
                   limit:(NSUInteger)limit error:(NSError **)error {
    assert(!NSThread.isMainThread && !at && !older && !cursor);
    NSMutableDictionary *row=[Row(@"main",@"apple:1",Text(@"Part one")) mutableCopy];
    row[@"apple"]=@YES;
    row[@"medium"]=@"iMessage";
    row[@"appleParts"]=@[@{@"content":Text(@"Part one")},@{@"content":Text(@"Part two")}];
    return @{@"messages":@[row],@"more":@NO};
}
@end

// Optional workload probe with a generated, page-at-a-time archive and
// a sink that checks every item without retaining the synthetic dataset.
static void Stress(MWSpotlight *index,FakeIndex *store) {
    const NSInteger total=700000;
    store.discard=YES;
    __block BOOL complete=NO;
    [index replaceAccount:@"owner" chats:@[Chat(@"main")] archive:^NSDictionary *(NSDictionary *r){
        if ([r[@"op"] isEqual:@"begin"]) return @{@"session":@10};
        NSMutableArray *page=[NSMutableArray array];
        NSInteger next=[r[@"cursor"] integerValue]+1;
        while (next<=total && page.count<[r[@"limit"] unsignedIntegerValue]) {
            [page addObject:Row(@"main",[@(next++) stringValue],Text(@"A short synthetic text for the Spotlight test."))];
        }
        return @{@"messages":page,@"more":@(next<=total)};
    } apple:nil update:^(NSDictionary *p) {
        if ([p[@"done"] boolValue]) {
            assert(![p[@"failed"] boolValue] && [p[@"indexed"] integerValue]==total);
            complete=YES;
        }
    }];
    NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:120];
    while (!complete && deadline.timeIntervalSinceNow>0)
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
    assert(complete && !store.items.count);
    puts("Spotlight: processed 700,000 synthetic messages.");
}

int main(void) { @autoreleasepool {
    FakeIndex *store=[FakeIndex new];
    MWSpotlight *index=[[MWSpotlight alloc] initWithIndex:(id)store];
    NSMutableArray *rows=[NSMutableArray array];
    for (NSUInteger i=0;i<620;i++) {
        NSDictionary *content=Text(@"Visible text");
        if (i==254 || i==257) content=@{@"kind":@"disappearing_timer",@"seconds":i==254 ? @120 : @0};
        if (i==255 || i==256) content=Text(@"secret");
        [rows addObject:Row(@"main",[@(i) stringValue],content)];
    }
    [rows addObject:Row(@"main",@"once",@{@"kind":@"image",@"caption":@"secret",@"view_once":@YES})];
    [rows addObject:Row(@"main",@"expired",@{@"kind":@"text",@"text":@"secret",@"expires_at":@1})];
    [rows addObject:Row(@"main",@"revoked",@{@"kind":@"revoked",@"text":@"secret"})];
    [rows addObject:Row(@"main",@"file",@{@"kind":@"document",@"file_name":@"/secret/budget.pdf",
        @"caption":@"Team plan",@"media":@{@"path":@"/secret/file.txt"}})];
    __block NSUInteger primaryReads=0,appleCalls=0,completions=0;
    __block NSArray *older=@[Row(@"old",@"0",Text(@"From old number")),Row(@"old",@"delete",Text(@"Removed later"))];
    MWConversationArchive archive=^NSDictionary *(NSDictionary *r) {
        assert(!NSThread.isMainThread && [r[@"account"] isEqual:@"owner"]);
        if ([r[@"op"] isEqual:@"begin"]) return @{@"session":@10};
        assert([r[@"op"] isEqual:@"historyPage"] && [r[@"session"] isEqual:@10] &&
            [r[@"search"] boolValue] && ![r[@"older"] boolValue]);
        if ([r[@"chat"] isEqual:@"123@broadcast"]) return @{@"messages":@[],@"more":@NO};
        if ([r[@"chat"] isEqual:@"123@newsletter"]) {
            NSArray *news=@[Row(r[@"chat"],@"channel-1",Text(@"Channel post"))];
            return @{@"messages":news,@"more":@NO};
        }
        BOOL primary=[r[@"chat"] isEqual:@"main"];
        assert(primary || [r[@"chat"] isEqual:@"old"]);
        if (primary) primaryReads++;
        NSArray *all=primary ? rows : older;
        NSUInteger start=0;
        if (older.count==3 && !primary && !r[@"cursor"]) assert([r[@"at"] isEqual:@200]);
        if (r[@"cursor"]) {
            NSUInteger prev=[[all valueForKey:@"id"] indexOfObject:r[@"cursor"]];
            assert(prev!=NSNotFound && [r[@"at"] isEqual:@200]);
            start=prev+1;
        }
        NSUInteger count=MIN([r[@"limit"] unsignedIntegerValue],all.count-start);
        return @{@"messages":[all subarrayWithRange:NSMakeRange(start,count)],@"more":@(start+count<all.count)};
    };
    MWSpotlightApple apple=^MWAppleHistory *(NSString *chat){
        appleCalls++;
        assert(!NSThread.isMainThread && [chat isEqual:@"main"]);
        return (id)[FakeApple new];
    };
    __block NSDictionary *last=nil;
    MWSpotlightUpdate update=^(NSDictionary *p) {
        assert(NSThread.isMainThread);
        if ([p[@"done"] boolValue]) { last=p; completions++; }
    };
    [index replaceAccount:@"owner" chats:@[Chat(@"main"),Chat(@"old"),Chat(@"123@newsletter"),
        Chat(@"123@broadcast"),Chat(@"status@broadcast"),@{@"chat":@"locked",@"locked":@YES},
        @{@"chat":@"timed",@"ephemeral_expiration":@60}] archive:archive apple:apple update:update];
    Wait(^BOOL{ return completions==1; });
    // 620 minus 4 timed/notice rows, plus one file, two linked, one channel and two Apple parts.
    assert(![last[@"failed"] boolValue] && [last[@"indexed"] integerValue]==622);
    assert(store.items.count==622 && store.writes==3 && store.purges==1 && appleCalls==1 && primaryReads==3);
    NSString *oldID=nil;
    BOOL file=NO,part=NO;
    for (CSSearchableItem *item in store.items.allValues) {
        NSDictionary *d=[MWSpotlight decodeIdentifier:item.uniqueIdentifier account:@"owner"];
        assert([d[@"primary"] isEqual:@"main"] && [d[@"timestamp"] isEqual:@200]);
        if ([d[@"chat"] isEqual:@"old"] && [d[@"id"] isEqual:@"0"]) oldID=item.uniqueIdentifier;
        if ([d[@"apple"] boolValue] && [d[@"id"] isEqual:@"apple:1:part:1"]) part=YES;
        if ([d[@"id"] isEqual:@"file"]) file=[item.attributeSet.textContent containsString:@"budget.pdf"];
    }
    assert(file && part && oldID);
    assert(![MWSpotlight decodeIdentifier:oldID account:@"other"]);
    assert(![MWSpotlight decodeIdentifier:[oldID stringByAppendingString:@"!"] account:@"owner"]);
    assert(![MWSpotlight decodeIdentifier:@"mw1:YWJjZA==" account:@"owner"]);

    older=@[Row(@"old",@"0",Text(@"Edited")),Row(@"old",@"new",Text(@"Added"))];
    [index refreshChats:@[Chat(@"old"),Chat(@"old")] archive:archive apple:apple];
    Wait(^BOOL{ return completions==2; });
    assert([store.items[oldID].attributeSet.textContent isEqual:@"Edited"] && store.items.count==622);
    assert(primaryReads==3 && appleCalls==1);
    older=[older arrayByAddingObject:Row(@"old",@"tail",Text(@"Latest"))];
    NSMutableDictionary *newRows=Chat(@"old").mutableCopy;
    newRows[@"since"]=@201;
    [index refreshChats:@[newRows]];
    Wait(^BOOL{ return completions==3; });
    assert(store.items.count==623 && primaryReads==3 && appleCalls==1);
    [index refreshChats:@[@{@"chat":@"old",@"remove":@YES}]];
    Wait(^BOOL{ return completions==4; });
    assert(store.items.count==620 && !store.items[oldID]);

    [index setAuthorization:^BOOL{ return NO; }];
    [index refreshChats:@[Chat(@"main")]];
    Wait(^BOOL{ return completions==5; });
    assert([last[@"failed"] boolValue] && !store.items.count);

    // Race opt-out with a batch already handed to Spotlight. No late
    // completion may recreate its results or publish stale progress.
    [index setAuthorization:nil];
    __block BOOL purged=NO;
    store.duringWrite=^{
        dispatch_async(dispatch_get_main_queue(),^{
            [index purge:^(NSError *error) { assert(!error && NSThread.isMainThread); purged=YES; }];
        });
    };
    [index replaceAccount:@"owner" chats:@[Chat(@"main")] archive:archive apple:apple update:update];
    Wait(^BOOL{ return purged; });
    store.duringWrite=nil;
    assert(!store.items.count && completions==5);
    NSUInteger before=store.purges;
    store.failure=CSIndexErrorCodeRemoteConnectionError;
    store.rejections=1;
    __block int replies=0;
    for (int i=0;i<3;i++) [index purge:^(NSError *error) {
        assert(!error && NSThread.isMainThread); replies++;
    }];
    Wait(^BOOL{ return replies==3; });
    assert(store.purges==before+2);
    [index replaceAccount:@"owner" chats:@[Chat(@"main")] archive:archive apple:apple update:update];
    Wait(^BOOL{ return completions==6; });
    assert(store.purges==before+2 && store.items.count && ![last[@"failed"] boolValue]);
    store.failure=CSIndexErrorCodeIndexingUnsupported;
    store.rejections=1;
    [index purge:^(NSError *failure) {
        assert([failure.domain isEqual:CSIndexErrorDomain] && failure.code==CSIndexErrorCodeIndexingUnsupported);
        replies++;
    }];
    Wait(^BOOL{ return replies==4; });
    assert(store.purges==before+3 && store.items.count);
    store.deferReply=YES;
    NSUInteger writes=store.writes;
    [index purge:^(NSError *failure) { assert(failure.code==CSIndexErrorCodeQuotaExceeded); replies++; }];
    Wait(^BOOL{ return store.lateReply!=nil; });
    [index replaceAccount:@"owner" chats:@[Chat(@"main")] archive:archive apple:apple update:update];
    store.lateReply([NSError errorWithDomain:CSIndexErrorDomain code:CSIndexErrorCodeQuotaExceeded userInfo:nil]);
    store.lateReply=nil;
    store.deferReply=NO;
    Wait(^BOOL{ return replies==5; });
    [index purge:^(NSError *failure) { assert(!failure); replies++; }];
    Wait(^BOOL{ return replies==6; });
    assert(!store.items.count && store.writes==writes && store.purges==before+5);
    puts("PASS Spotlight removal coalescing, transient retry, exact errors and confirmed cleanup before rebuilding");
    puts("Spotlight: synthetic paging, privacy, incremental edits, linked locators and purge ordering passed.");
    if (getenv("MW_SPOTLIGHT_STRESS")) Stress(index,store);
} }
