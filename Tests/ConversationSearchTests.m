#import "MWConversationSearch.h"
#import "MWAppleReader.h"
#import <assert.h>

// No access to an account, Contacts, Messages, network or user files.
static NSDictionary *Message(NSString *chat, NSString *mid, NSInteger date, NSDictionary *content) {
    return @{@"chat":chat,@"id":mid,@"timestamp":@(date),@"content":content};
}
static NSDictionary *Text(NSString *string) { return @{@"kind":@"text",@"text":string}; }
static NSDictionary *Page(NSArray *rows, NSString *before, int64_t at, NSUInteger limit) {
    assert(!NSThread.isMainThread && limit>0 && limit<=256);
    NSUInteger end=rows.count;
    if (before) {
        end=[[rows valueForKey:@"id"] indexOfObject:before];
        assert(end!=NSNotFound && [rows[end][@"timestamp"] longLongValue]==at);
    } else assert(at==INT64_MAX);
    NSUInteger count=MIN(end,limit);
    return @{@"messages":[rows subarrayWithRange:NSMakeRange(end-count,count)],@"more":@(end>count)};
}

@interface FixtureMessages : NSObject
@property NSArray *rows;
@property NSUInteger calls;
@end
@implementation FixtureMessages
- (NSDictionary *)pageAt:(int64_t)at older:(BOOL)older cursor:(NSDictionary *)cursor
                   limit:(NSUInteger)limit error:(NSError **)error {
    assert(older);
    if (_calls++) assert(cursor[@"appleRow"] && cursor[@"appleDate"] && ![cursor[@"id"] containsString:@":part:"]);
    return Page(_rows,cursor[@"id"],at,limit);
}
@end

static void Wait(BOOL (^finished)(void)) {
    NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:10];
    while (!finished() && deadline.timeIntervalSinceNow>0)
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.005]];
    assert(finished());
}

static NSArray *Search(MWConversationSearch *scanner, NSString *query, NSArray *fixture,
                       NSDictionary **stats) {
    NSMutableArray *hits=[NSMutableArray array];
    __block NSDictionary *last=nil;
    MWConversationSearchUpdate update=^(NSArray *batch, NSDictionary *progress){
        assert(NSThread.isMainThread && batch.count<=96);
        assert(![last[@"done"] boolValue] && [last[@"checked"] unsignedIntegerValue]<=[progress[@"checked"] unsignedIntegerValue]);
        [hits addObjectsFromArray:batch];
        last=progress;
    };
    if (fixture) [scanner startQuery:query messages:fixture update:update];
    else [scanner startQuery:query update:update];
    Wait(^BOOL{ return [last[@"done"] boolValue]; });
    if (stats) *stats=last;
    return hits;
}

static void TestPaging(NSString *file) {
    // Entire pages share a timestamp. Original WhatsApp IDs may be identical
    // between phone numbers. Apple album parts own their own jump IDs.
    NSMutableArray *current=[NSMutableArray array], *linked=[NSMutableArray array], *apple=[NSMutableArray array];
    for (int n=0;n<621;n++) {
        NSString *mid=[NSString stringWithFormat:@"m%d",n];
        [current addObject:Message(@"current",mid,100,Text(@"MÉMO"))];
        [linked addObject:Message(@"previous",mid,100,@{@"kind":@"image",@"caption":@"Ｍｅｍｏ"})];
        NSMutableDictionary *row=[Message(@"current",[@"apple:" stringByAppendingString:mid],
            100,Text(@"memo")) mutableCopy];
        [row addEntriesFromDictionary:@{@"apple":@YES,@"appleDate":@(100000+n),@"appleRow":@(n+1),@"medium":@"iMessage"}];
        row[@"appleParts"]=@[@{@"content":Text(@"Memo")},@{@"content":@{@"kind":@"document",@"file_name":@"memo.pdf"}}];
        [apple addObject:row];
    }
    [linked insertObject:Message(@"previous",@"doc",10,@{@"kind":@"document",@"file_name":@"letters.txt",
        @"media":@{@"path":file}}) atIndex:0];
    FixtureMessages *reader=[FixtureMessages new];
    reader.rows=apple;
    __block NSUInteger calls=0;
    MWConversationSearch *scanner=[[MWConversationSearch alloc] initWithChat:@"current" account:@"test"
        linkedChats:@[@"previous",@"current",@"previous"] apple:(id)reader archive:^NSDictionary *(NSDictionary *r){
        assert(!NSThread.isMainThread && [r[@"account"] isEqual:@"test"]);
        if ([r[@"op"] isEqual:@"begin"]) return @{@"session":@37};
        assert([r[@"op"] isEqual:@"historyPage"] && [r[@"older"] boolValue] && [r[@"session"] isEqual:@37]);
        assert([r[@"chat"] isEqual:@"current"] || [r[@"chat"] isEqual:@"previous"]);
        calls++;
        return Page([r[@"chat"] isEqual:@"current"] ? current : linked,r[@"cursor"],
            [r[@"at"] longLongValue],[r[@"limit"] unsignedIntegerValue]);
    }];
    NSDictionary *stats=nil;
    NSArray *hits=Search(scanner,@"  memo  ",nil,&stats);
    assert(calls>=6 && reader.calls>=3 && hits.count==4*621+1);
    assert(![stats[@"failed"] boolValue] && [stats[@"checked"] integerValue]==hits.count);
    assert([stats[@"documents"] isEqual:@1] && [stats[@"scannedDocuments"] isEqual:@1]);
    assert([hits[0][@"id"] isEqual:@"apple:m620:part:1"] && [hits[0][@"medium"] isEqual:@"iMessage"]);
    assert([hits[1][@"id"] isEqual:@"apple:m620"] && [hits[1][@"apple"] boolValue]);
    assert([hits[2*621][@"chat"] isEqual:@"previous"] && [hits[2*621][@"id"] isEqual:@"m620"]);
    assert([hits[3*621][@"chat"] isEqual:@"current"] && [hits[3*621][@"id"] isEqual:@"m620"]);
    assert([hits.lastObject[@"inside"] boolValue] && [hits.lastObject[@"chat"] isEqual:@"previous"]);
    assert([hits.lastObject[@"snippet"] containsString:@"memo"] && [hits.lastObject[@"fileName"] isEqual:@"letters.txt"]);
    NSMutableSet *seen=[NSMutableSet set];
    for (NSDictionary *m in hits) {
        assert(!m[@"content"] && !m[@"media"] && !m[@"path"]);
        [seen addObject:@[m[@"chat"],m[@"id"]]];
    }
    assert(seen.count==hits.count);
}

static void TestMetadata(NSString *file) {
    MWConversationSearch *scanner=[[MWConversationSearch alloc] initWithChat:@"a" account:@"demo"
        linkedChats:@[] apple:nil archive:^NSDictionary *(NSDictionary *r){ abort(); }];
    NSArray *fixture=@[
        Message(@"a",@"1",1,Text(@"שלום  \n  עולם")),
        Message(@"a",@"2",2,@{@"kind":@"video",@"caption":@"  memo! "}),
        Message(@"a",@"3",3,@{@"kind":@"text",@"preview":@{@"title":@"Memo"}}),
        Message(@"a",@"4",4,@{@"kind":@"poll",@"options":@[@"vote",@"Memo"]}),
        Message(@"a",@"5",5,@{@"kind":@"location",@"address":@"Memo St."}),
        Message(@"a",@"6",6,@{@"kind":@"document",@"file_name":@"memo.txt",@"media":@{@"path":file}}),
        Message(@"a",@"7",7,@{@"kind":@"document",@"file_name":@"lost.pdf"}),
        Message(@"a",@"8",8,@{@"kind":@"audio",@"media":@{@"path":@"/memo/secrets-only"}}),
        Message(@"b",@"9",9,Text(@"Memo")),
        Message(@"a",@"10",10,@{@"kind":@"revoked",@"text":@"Memo"}),
        Message(@"a",@"11",11,@{@"kind":@"image",@"view_once":@YES,@"caption":@"Memo"}),
    ];
    NSDictionary *stats=nil;
    NSArray *hits=Search(scanner,@"memo",fixture,&stats);
    assert(([[hits valueForKey:@"id"] isEqual:@[@"6",@"5",@"4",@"3",@"2"]]));
    assert([stats[@"checked"] isEqual:@8] && [stats[@"unavailable"] isEqual:@1]);
    assert(Search(scanner,@"שלום עולם",fixture,NULL).count==1);
    assert(Search(scanner,@"secrets-only",fixture,NULL).count==0);
    assert(Search(scanner,@"  \t\n",nil,NULL).count==0);
}

static void TestCancellationAndFailures(void) {
    NSDictionary *hit=Message(@"a",@"row",10,Text(@"ok"));
    MWConversationSearch *scanner=[[MWConversationSearch alloc] initWithChat:@"a" account:@"test"
        linkedChats:@[] apple:nil archive:^NSDictionary *(NSDictionary *r){
        if ([r[@"op"] isEqual:@"begin"]) return @{@"session":@42};
        if (r[@"cursor"]) return @{@"error":@"account"};
        return @{@"messages":@[hit],@"more":@YES};
    }];
    NSDictionary *stats=nil;
    Search(scanner,@"ok",nil,&stats);
    assert([stats[@"failed"] boolValue]);
    [scanner startQuery:@"old" messages:@[hit] update:^(NSArray *batch, NSDictionary *progress){ abort(); }];
    assert(Search(scanner,@"ok",@[hit],NULL).count==1);
    __block BOOL cancelled=NO;
    __weak MWConversationSearch *weak=scanner;
    [scanner startQuery:@"ok" update:^(NSArray *batch, NSDictionary *progress){
        assert(!cancelled && ![progress[@"done"] boolValue]);
        [weak cancel];
        cancelled=YES;
    }];
    Wait(^BOOL{ return cancelled; });
    assert(Search(scanner,@"ok",@[hit],NULL).count==1);
    for (NSDictionary *row in @[hit,Message(@"other",@"row",10,Text(@"ok"))]) {
        MWConversationSearch *bad=[[MWConversationSearch alloc] initWithChat:@"a" account:@"test"
            linkedChats:@[] apple:nil archive:^NSDictionary *(NSDictionary *r){
            if ([r[@"op"] isEqual:@"begin"]) return @{@"session":@42};
            return @{@"messages":@[row],@"more":@YES}; // wrong source or stalled cursor
        }];
        Search(bad,@"ok",nil,&stats);
        assert([stats[@"failed"] boolValue]);
    }
}

int main(void) { @autoreleasepool {
    NSString *file=[NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"txt"]];
    assert([@"This memo is inside a document" writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    TestPaging(file);
    TestMetadata(file);
    TestCancellationAndFailures();
    assert([NSFileManager.defaultManager removeItemAtPath:file error:NULL]);
    puts("Conversation search: linked paging, attachments, metadata, privacy and cancellation passed.");
} }
