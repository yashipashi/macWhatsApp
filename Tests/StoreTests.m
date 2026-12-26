#import "MWStore.h"
#import "MWEngine.h"
#include <assert.h>
#include <time.h>

static MWRow *row(NSString *identifier) {
    return @{@"chat":@"a",@"id":identifier,@"timestamp":@120};
}
static void testPruning(void) {
    MWStore *s=[MWStore new];
    [s apply:@{@"type":@"Chats",@"items":@[@{@"id":@"a"},@{@"id":@"b"},@{@"id":@"c",@"locked":@YES}]}];
    s.selection=@"a";
    s.search=@"needle";
    MWRow *first=row(@"same"), *old=row(@"old");
    MWRow *newer=@{@"chat":@"a",@"id":@"new",@"timestamp":@121};
    MWRow *other=@{@"chat":@"b",@"id":@"same",@"timestamp":@90};
    MWRow *otherNew=@{@"chat":@"b",@"id":@"new",@"timestamp":@91};
    MWRow *locked=@{@"chat":@"c",@"id":@"private",@"timestamp":@100};
    MWRow *search=@{@"type":@"SearchHits",@"query":s.search,@"messages":@[first,old,newer,other,otherNew,locked]};
    [s apply:search];
    [s apply:@{@"type":@"StarredList",@"items":@[@{@"message":first},@{@"message":old},@{@"message":newer},
                                                @{@"message":other},@{@"message":otherNew}]}];
    [s apply:@{@"type":@"Messages",@"chat":@"a",@"messages":@[first,old,newer]}];
    [s apply:@{@"type":@"Stars",@"chat":@"a",@"ids":@[@"same",@"old",@"new"]}];
    [s apply:@{@"type":@"Pins",@"chat":@"a",@"items":@[@{@"id":@"same"},@{@"id":@"old"},
                    @{@"id":@"new",@"sent_at":@121},@{@"id":@"unloaded",@"sent_at":@119,@"pinned_at":@125}]}];
    s.drafts[@"a"]=@"a draft"; s.drafts[@"b"]=@"b draft";
    assert(s.hits.count==5 && s.stars.count==5 && s.messages.count==3);
    [s apply:@{@"type":@"MessageDeleted",@"chat":@"b",@"id":@"same"}];
    assert(s.hits.count==4 && s.stars.count==4 && s.pins.count==4 && [s message:@"same"]);
    assert([s.hits.firstObject isEqual:first] && [s.stars.firstObject[@"message"] isEqual:first]);
    [s apply:@{@"type":@"MessageDeleted",@"chat":@"a",@"id":@"same"}];
    assert(s.hits.count==3 && s.stars.count==3 && s.pins.count==3 && ![s message:@"same"]);
    [s apply:@{@"type":@"ChatCleared",@"chat":@"a",@"through":@120}];
    assert(s.messages.count==1 && [s.messages[0][@"pinned"] boolValue] && [s.messages[0][@"starred"] boolValue]);
    assert(s.pins.count==1 && [s.pins[0][@"id"] isEqual:@"new"]);
    assert(s.hits.count==2 && s.stars.count==2 && !s.drafts[@"a"] && s.drafts[@"b"]);
    [s apply:search]; // A scan from before both deletions arrived late.
    assert(s.hits.count==2 && [s.hits[0] isEqual:newer] && [s.hits[1] isEqual:otherNew]);
    [s apply:@{@"type":@"ChatCleared",@"chat":@"b",@"through":@91}];
    assert(s.hits.count==1 && s.stars.count==1 && !s.drafts[@"b"] && s.messages.count==1);
    [s apply:@{@"type":@"ChatRemoved",@"chat":@"a"}];
    assert(!s.selection && !s.messages.count && !s.hits.count && !s.stars.count && !s.pins.count);
    [s apply:@{@"type":@"ChatUpdated",@"item":@{@"id":@"a"}}];
    [s apply:search];
    assert(!s.hits.count);
    s.search=@"fresh";
    [s apply:@{@"type":@"SearchHits",@"query":@"fresh",@"messages":@[newer]}];
    [s apply:search];
    assert(s.hits.count==1 && [s.hits[0] isEqual:newer]);
    [s apply:@{@"type":@"ChatRemoved",@"chat":@"a"}];
    assert(!s.hits.count);
    puts("PASS chat-scoped deletion, pins, stars, drafts, clear boundaries and late search results");
}
static void testSenderLabels(void) {
    MWStore *s=[MWStore new];
    NSString *jid=@"12025550101@s.whatsapp.net", *lid=@"555555555555555@lid";
    MWRow *p=@{@"sender":jid,@"sender_name":@"12025550101"};
    MWRow *hidden=@{@"sender":lid,@"sender_name":@"555555555555555"};
    assert([[s authorForMessage:hidden] isEqual:@"Unknown contact"]);
    assert([[s authorForMessage:p] isEqual:@"+12025550101"]);
    [s apply:@{@"type":@"ChatUpdated",@"item":@{@"id":jid,@"name":@"Alex"}}];
    assert([[s authorForMessage:p] isEqual:@"Alex"]);
    [s apply:@{@"type":@"Contacts",@"items":@[@{@"id":jid,@"push_name":@"~Al"}]}];
    assert([[s authorForMessage:p] isEqual:@"~Al"]);
    NSUInteger revision=s.nameRevision;
    [s apply:@{@"type":@"Contacts",@"items":@[@{@"id":jid,@"full_name":@"אלכס כהן"}]}];
    assert(s.nameRevision!=revision);
    assert([[s authorForMessage:p] isEqual:@"אלכס כהן"]);
    assert([[s authorForMessage:@{@"sender":@"12025550101:3@s.whatsapp.net"}] isEqual:@"אלכס כהן"]);
    assert([[s authorForMessage:hidden] isEqual:@"Unknown contact"]);
    [s apply:@{@"type":@"BlocklistMapped",@"from":lid,@"to":jid,@"chats":@[@{@"id":@"g@g.us",@"name":@"Team"}]}];
    assert([[s authorForMessage:hidden] isEqual:@"אלכס כהן"]);
    assert([[s copyNameForSender:lid hint:nil outgoing:NO] isEqual:@"אלכס כהן"]);
    assert([[s authorForMessage:@{@"sender":@"g@g.us"}] isEqual:@"Unknown contact"]);
    assert([[s authorForMessage:@{@"from_me":@YES}] isEqual:@"You"]);
    [s clear];
    assert([[s authorForMessage:hidden] isEqual:@"Unknown contact"]);
    puts("PASS group names, phone and privacy IDs, mapped contacts, device IDs, updates and account isolation");
}
static void testHeaderAndContacts(void) {
    MWStore *s=[MWStore new];
    NSString *jid=@"123456789012345@lid", *group=@"test@g.us";
    MWRow *direct=@{@"id":jid,@"kind":@"direct",@"name":@"דוגמה"};
    MWRow *room=@{@"id":group,@"kind":@"group",@"participants":@[@"a",@"b"]};
    [s apply:@{@"type":@"Chats",@"items":@[direct,room]}];
    s.selection=jid;
    assert([MWName(direct) isEqual:@"דוגמה"] && !s.selectedDetail.length);
    assert([MWName(@{@"id":jid}) isEqual:@"Unknown contact"]);
    assert([MWName(@{@"id":@"12125550123@s.whatsapp.net"}) isEqual:@"+12125550123"]);
    [s apply:@{@"type":@"Presence",@"id":jid,@"online":@YES}];
    assert([s.selectedDetail isEqual:@"Online"]);
    [s apply:@{@"type":@"Presence",@"id":jid,@"online":@NO,@"last_seen":@(NSDate.date.timeIntervalSince1970)}];
    assert([s.selectedDetail hasPrefix:@"Last seen today at "]);
    [s apply:@{@"type":@"Presence",@"id":jid,@"online":@NO,@"last_seen":@0}];
    assert(!s.selectedDetail.length);
    [s apply:@{@"type":@"Pins",@"chat":jid,@"items":@[@{@"id":@"test"}]}];
    assert([s.selectedDetail isEqual:@"1 pinned"]);
    [s apply:@{@"type":@"Contacts",@"items":@[@{@"id":jid},@{@"id":@"other"}]}];
    NSArray *before=s.contacts;
    [s apply:@{@"type":@"Contacts",@"items":@[@{@"id":jid,@"full_name":@"Updated"}]}];
    assert(s.contacts.count==2 && [s.contacts.firstObject[@"full_name"] isEqual:@"Updated"]);
    [s apply:@{@"type":@"Me",@"id":@"me",@"lid":@"mine@lid",@"name":@"Lee"}];
    assert([[s copyNameForSender:@"mine@lid" hint:nil outgoing:YES] isEqual:@"Lee"]);
    assert([[s copyNameForSender:@"me" hint:nil outgoing:NO] isEqual:@"You"]);
    assert([[s copyNameForSender:@"me" hint:@"" outgoing:NO] isEqual:@"Lee"]);
    assert([[s copyNameForSender:s.contacts.firstObject[@"id"] hint:@"Hint" outgoing:NO] isEqual:@"Updated"]);
    assert([[s copyNameForSender:@"new@lid" hint:@"דנה" outgoing:NO] isEqual:@"~דנה"]);
    assert([[s copyNameForSender:@"123456789@lid" hint:nil outgoing:NO] isEqual:@"Unknown"]);
    assert([s.contacts.lastObject[@"id"] isEqual:@"other"] && !before.firstObject[@"full_name"]);
    s.selection=group;
    assert([s.selectedDetail isEqual:@"2 members"]);
    MWRow *first=@{@"type":@"Typing",@"chat":group,@"sender":@"a",@"activity":@"Typing"};
    MWRow *again=first.mutableCopy;
    MWRow *second=@{@"type":@"Typing",@"chat":group,@"sender":@"b",@"activity":@"RecordingAudio"};
    [s apply:first]; [s apply:again]; [s apply:second];
    assert(![s expireTyping:first]);
    assert([s.selectedDetail hasPrefix:@"Recording"]);
    [s apply:@{@"type":@"Incoming",@"chat":group,@"message":@{@"sender":@"b"}}];
    assert([s.selectedDetail hasPrefix:@"Typing"]);
    assert([s expireTyping:again] && [s.selectedDetail isEqual:@"2 members"]);
    [s apply:first];
    [s apply:@{@"type":@"Link",@"state":@"Disconnected"}];
    assert(!s.presence.count && !s.activity.count && ![s expireTyping:first]);
    [s apply:@{@"type":@"Link",@"state":@"LoggedOut"}];
    assert(!s.contacts.count && !s.selectedDetail.length);
    puts("PASS contact updates, privacy IDs, localized last seen and per-sender typing expiration");
}
static void testArchiveCursor(void) {
    MWStore *s=[MWStore new];
    [s apply:@{@"type":@"Chats",@"items":@[@{@"id":@"a"},@{@"id":@"b"}]}];
    s.selection=@"a";
    // SQL row order differs from lexical ID order within one second.
    [s apply:@{@"type":@"Messages",@"chat":@"a",@"messages":@[row(@"z"),row(@"a")]}];
    assert([s.older[@"before"][1] isEqual:@"z"]);
    [s apply:@{@"type":@"Messages",@"chat":@"a",@"older":@YES,@"messages":@[row(@"y"),row(@"b"),row(@"z")]}];
    [s apply:@{@"type":@"MessageUpdated",@"item":row(@"y")}];
    [s apply:@{@"type":@"Incoming",@"chat":@"a",@"message":row(@"0")}];
    NSArray *expected=@[@"y",@"b",@"z",@"a",@"0"];
    assert([[s.messages valueForKey:@"id"] isEqual:expected]);
    assert([s.older[@"before"][1] isEqual:@"y"]);
    NSMutableDictionary *x=row(@"x").mutableCopy, *w=row(@"w").mutableCopy;
    x[@"history_order"]=@4; w[@"history_order"]=@4;
    [s apply:@{@"type":@"Messages",@"chat":@"a",@"older":@YES,@"complete":@YES,@"messages":@[x,w]}];
    assert([s.messages.firstObject[@"id"] isEqual:@"x"]);
    assert([s.older[@"type"] isEqual:@"FetchOlder"]);
    [s apply:@{@"type":@"OlderFetched",@"chat":@"b",@"silent":@YES}];
    assert(s.archiveExhausted);
    [s apply:@{@"type":@"OlderFetched",@"chat":@"a",@"silent":@YES,@"more":@NO}];
    assert(!s.archiveExhausted && [s.older[@"before"][1] isEqual:@"x"]);
    [s apply:@{@"type":@"MessageDeleted",@"chat":@"a",@"id":@"x"}];
    [s apply:@{@"type":@"Incoming",@"chat":@"a",@"message":x}];
    assert([s.older[@"before"][1] isEqual:@"w"]);
    [s apply:@{@"type":@"ChatCleared",@"chat":@"a",@"through":@120}];
    [s apply:@{@"type":@"Messages",@"chat":@"a",@"messages":@[row(@"a"),row(@"z")]}];
    assert([s.older[@"before"][1] isEqual:@"a"]);
    s.selection=@"b"; s.selection=@"a";
    [s apply:@{@"type":@"Messages",@"chat":@"a",@"messages":@[row(@"z"),row(@"a")]}];
    assert([s.older[@"before"][1] isEqual:@"z"]);
}
static void testMessageSnapshots(void) {
    MWStore *s=[MWStore new];
    [s apply:@{@"type":@"Chats",@"items":@[@{@"id":@"a"},@{@"id":@"b"}]}];
    s.selection=@"a";
    MWRow *photo=@{@"chat":@"a",@"id":@"photo",@"timestamp":@120,@"history_order":@2,
                   @"content":@{@"kind":@"image",@"media":@{@"size":@123}}};
    [s apply:@{@"type":@"Messages",@"chat":@"a",@"messages":@[row(@"z"),photo,row(@"a")]}];
    [s apply:@{@"type":@"Stars",@"chat":@"a",@"ids":@[@"photo",@"a"]}];
    [s apply:@{@"type":@"Pins",@"chat":@"a",@"items":@[@{@"id":@"photo"},@{@"id":@"unloaded"}]}];
    NSArray<MWRow *> *before=s.messages;
    assert([before[0][@"id"] isEqual:@"photo"] && [before[1][@"id"] isEqual:@"z"]);

    // The transcript may hold the previous snapshot throughout an event batch.
    for (NSString *status in @[@"delivered",@"read"]) {
        NSMutableDictionary *update=row(@"z").mutableCopy;
        update[@"status"]=status;
        [s apply:@{@"type":@"MessageUpdated",@"item":update}];
    }
    [s apply:@{@"type":@"Media",@"chat":@"a",@"message":@"photo",@"path":@"test.jpg"}];
    NSArray<MWRow *> *after=s.messages;
    assert(after==s.messages && before!=after && after.count==3);
    assert(!before[0][@"content"][@"media"][@"path"] && !before[1][@"status"]);
    assert([after[0][@"content"][@"media"][@"path"] isEqual:@"test.jpg"] && [after[1][@"status"] isEqual:@"read"]);
    assert([after[0][@"starred"] boolValue] && [after[0][@"pinned"] boolValue] && ![s message:@"photo"][@"starred"]);
    assert(after[2]==before[2]); // Untouched decorated rows survive a batch without being rebuilt.
    assert([after[2][@"starred"] boolValue] && ![after[2][@"pinned"] boolValue]);
    [s apply:@{@"type":@"StarChanged",@"chat":@"a",@"message":@"unloaded",@"starred":@YES}];
    assert(s.messages==after);
    [s apply:@{@"type":@"StarChanged",@"chat":@"a",@"message":@"photo",@"starred":@NO}];
    [s apply:@{@"type":@"Pins",@"chat":@"a",@"items":@[@{@"id":@"a"}]}];
    assert(!s.messages[0][@"pinned"] && !s.messages[0][@"starred"]);
    assert([s.messages[2][@"pinned"] boolValue] && [s.messages[2][@"starred"] boolValue]);
    assert([after[0][@"pinned"] boolValue] && [after[0][@"starred"] boolValue]);
    [s apply:@{@"type":@"Stars",@"chat":@"a",@"ids":@[@"z"]}];
    assert([s.messages[1][@"starred"] boolValue] && ![s.messages[2][@"starred"] boolValue]);

    // A changed phone rank or timestamp supersedes pending same-order updates.
    [s apply:@{@"type":@"Media",@"chat":@"a",@"message":@"photo",@"path":@"second.jpg"}];
    NSMutableDictionary *changed=row(@"a").mutableCopy;
    changed[@"history_order"]=@1;
    [s apply:@{@"type":@"MessageUpdated",@"item":changed.copy}];
    assert([s.older[@"before"][1] isEqual:@"a"] && [s.messages[1][@"content"][@"media"][@"path"] isEqual:@"second.jpg"]);
    changed[@"timestamp"]=@122;
    [s apply:@{@"type":@"MessageUpdated",@"item":changed.copy}];
    assert([s.older[@"before"][1] isEqual:@"photo"] && [s.messages.lastObject[@"id"] isEqual:@"a"]);
    [s apply:@{@"type":@"Media",@"chat":@"a",@"message":@"photo",@"path":@"old-chat.jpg"}];
    s.selection=@"b";
    [s apply:@{@"type":@"Messages",@"chat":@"b",@"messages":@[@{@"chat":@"b",@"id":@"photo",@"timestamp":@120}]}];
    assert(s.messages.count==1 && !s.messages.firstObject[@"content"] && !s.messages.firstObject[@"pinned"]);
    puts("PASS batched receipts, media, snapshot isolation, star/pin changes, reordering and chat switches");
}

// Run with MW_BENCH_STORE=1 to time event application plus one snapshot per batch.
// Keep timing assertions out of the functional tests, which also run under load.
static void benchmarkMessageUpdates(NSUInteger batch) {
    enum { count=4096, samples=100 };
    MWStore *s=[MWStore new];
    [s apply:@{@"type":@"Chats",@"items":@[@{@"id":@"a"}]}];
    s.selection=@"a";
    NSMutableArray *rows=[NSMutableArray arrayWithCapacity:count];
    for (NSUInteger i=0;i<count;i++)
        [rows addObject:@{@"chat":@"a",@"id":@(i).stringValue,@"timestamp":@(i/3),@"status":@"sent",
                          @"content":@{@"kind":@"image",@"media":@{@"size":@1024}}}];
    [s apply:@{@"type":@"Messages",@"chat":@"a",@"messages":rows}];
    assert(s.messages.count==count);
    NSMutableArray<NSNumber *> *times=[NSMutableArray arrayWithCapacity:samples];
    for (NSUInteger i=0;i<samples+5;i++) @autoreleasepool {
        NSMutableArray *events=[NSMutableArray arrayWithCapacity:batch];
        for (NSUInteger k=0;k<batch;k++) {
            NSUInteger j=i*batch+k;
            MWRow *m=rows[(j*73)%count];
            if (j%2) [events addObject:@{@"type":@"Media",@"chat":@"a",@"message":m[@"id"],@"path":@(j).stringValue}];
            else {
                NSMutableDictionary *update=m.mutableCopy;
                update[@"status"]=j<count ? @"delivered" : @"read";
                [events addObject:@{@"type":@"MessageUpdated",@"item":update}];
            }
        }
        uint64_t start=clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        for (MWRow *event in events) [s apply:event];
        NSArray *snapshot=s.messages;
        uint64_t elapsed=clock_gettime_nsec_np(CLOCK_UPTIME_RAW)-start;
        assert(snapshot.count==count && snapshot==s.messages);
        for (MWRow *event in events) {
            NSString *mid=event[@"message"] ?: event[@"item"][@"id"];
            MWRow *m=snapshot[mid.integerValue];
            if (event[@"path"]) assert([m[@"content"][@"media"][@"path"] isEqual:event[@"path"]]);
            else assert([m[@"status"] isEqual:event[@"item"][@"status"]]);
        }
        if (i>=5) [times addObject:@(elapsed / 1e6)];
    }
    [times sortUsingSelector:@selector(compare:)];
    printf("store rows=%d updates=%lu samples=%d median=%.4f ms p95=%.4f ms\n",
           count,(unsigned long)batch,samples,(times[49].doubleValue+times[50].doubleValue)/2,times[94].doubleValue);
}

int main(void) {
    @autoreleasepool {
        if ([NSProcessInfo.processInfo.environment[@"MW_BENCH_STORE"] boolValue]) {
            benchmarkMessageUpdates(1);
            benchmarkMessageUpdates(64);
            return 0;
        }
        testArchiveCursor();
        testMessageSnapshots();
        testPruning();
        testHeaderAndContacts();
        testSenderLabels();
        assert([MWPhone(@"+1 (212) 555-0123") isEqual:@"12125550123"]);
        assert(!MWPhone(@"2 not a phone") && !MWPhone(@"00123"));
        assert(!MWClean(@{@"x":NSNull.null})[@"x"]);
        MWStore *a=[MWStore new], *b=[MWStore new];
        [a apply:@{@"type":@"Chats",@"items":@[@{@"id":@"a",@"name":@"Garden"},@{@"id":@"b",@"name":@"Locked",@"locked":@YES}]}];
        NSArray *roster=[a list:@"All"]; assert(roster.count==1 && roster==[a list:@"All"]);
        [a apply:@{@"type":@"ChatUpdated",@"item":@{@"id":@"a",@"name":@"New garden",@"unread":@1}}];
        assert(roster!=[a list:@"All"] && [a list:@"Unread"].count==1);
        a.selection=@"b"; assert(!a.selection);
        a.search=@"Locked"; assert(![a list:@"All"].count);
        a.unlocked=YES; a.selection=@"b"; assert(a.selection);
        a.unlocked=NO; assert(!a.selection);
        a.selection=@"a"; b.selection=@"a"; assert(!b.selection);
        NSDictionary *first=@{@"chat":@"a",@"id":@"1",@"timestamp":@102}, *second=@{@"chat":@"a",@"id":@"2",@"timestamp":@99};
        [a apply:@{@"type":@"Messages",@"chat":@"a",@"messages":@[first,second,first]}];
        assert(a.messages.count==2 && [a.messages.firstObject isEqual:second]);
        assert([a.older[@"before"][1] isEqual:@"2"]);
        [a apply:@{@"type":@"MessageUpdated",@"item":@{@"chat":@"b",@"id":@"1",@"timestamp":@0}}];
        assert([a.messages.lastObject isEqual:first]);
        [a apply:@{@"type":@"MessageDeleted",@"chat":@"a",@"id":@"1"}];
        assert(a.messages.count==1);
        [a apply:@{@"type":@"SearchHits",@"query":@"stale",@"messages":@[second]}]; assert(!a.hits.count);
        [a apply:@{@"type":@"Link",@"state":@"LoggedOut"}];
        assert(!a.messages.count && !a.chats.count && !a.selection);
        puts("PASS isolated stores, lock filtering, same-second archive cursors, prefetch, page merge, stale search and logout");
    }
    return 0;
}
