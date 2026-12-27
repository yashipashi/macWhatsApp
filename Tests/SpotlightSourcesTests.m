#import "MWSpotlightSources.h"
#import "MWAppleContacts.h"
#import "MWLinkedChats.h"
#import "MWSpotlight.h"
#import <CoreSpotlight/CoreSpotlight.h>
#import <assert.h>
#import <sqlite3.h>

// No Spotlight framework calls, UI, Contacts reads, or dependency on a live
// account. Use a unique preference namespace and generated SQLite rows.
@implementation MWAccount
- (void)send:(NSDictionary *)command { abort(); }
- (NSString *)name { return @"Test"; }
@end
@interface TestCover : NSObject
@end
@implementation TestCover
- (BOOL)isHidden { return YES; }
@end

@interface TestWriter : NSObject
@property NSUInteger purges;
@property (copy) void (^reply)(NSError *);
@end
@implementation TestWriter
- (void)cancel {}
- (void)purge:(void (^)(NSError *))done {
    _purges++;
    self.reply=done;
}
@end

static void sql(sqlite3 *db, const char *text) {
    assert(sqlite3_exec(db,text,NULL,NULL,NULL)==SQLITE_OK);
}
static MWSpotlightSources *resolve(MWSpotlightSources *snapshot) {
    assert(snapshot);
    dispatch_sync(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
        assert([snapshot resolve:^BOOL{ return NO; }] && snapshot.isCurrent);
    });
    return snapshot;
}

static void bulkMatches(void) {
    NSArray *cards=@[@{@"name":@"Alex Cole",@"phones":@[@"+12025550123",@"+442079460012"]},
                     @{@"name":@"Drew Cole",@"phones":@[@"+12025550124"]}];
    NSDictionary *roster=@{@"1":@{@"phone":@"12025550123"},@"2":@{@"phone":@"442079460012"},
        @"3":@{@"phone":@"12025550125",@"name":@"Alex Cole",@"savedName":@"Álex Cole"},
        @"4":@{@"phone":@"12025550124"},@"5":@{@"phone":@"12025550123",@"name":@"Drew Cole"},
        @"6":@{@"phone":@"12025550126"},@"7":@{@"phone":@"12025550126"},
        @"8":@{@"phone":@"",@"name":@"Unknown"}};
    MWAppleContacts *matcher=[[MWAppleContacts alloc] initWithCards:cards handles:@[]];
    NSDictionary *links=[matcher automaticWhatsAppLinks:roster];
    for (NSString *jid in roster) {
        NSMutableDictionary *peers=roster.mutableCopy;
        [peers removeObjectForKey:jid];
        NSDictionary *item=roster[jid];
        NSDictionary *picker=[matcher whatsAppMatchesForPhone:item[@"phone"] name:item[@"name"]
                                                  savedName:item[@"savedName"] chats:peers];
        assert([(links[jid] ?: @[]) isEqual:picker[@"matched"]]);
    }
    assert(([links[@"1"] isEqual:@[@"2",@"3"]]));
    assert([links[@"6"] isEqual:@[@"7"]] && !links[@"4"] && !links[@"5"]);
}

@implementation MWApp
- (void)toast:(NSString *)message { assert([message containsString:@"Spotlight"]); }
- (void)testRemoval {
    // The standalone test executable has its own defaults domain.
    NSString *pending=@"SpotlightRemovalPending", *enabled=@"SpotlightHistoryOwner";
    NSString *owner=MWLinkID(_store.me[@"id"],_active.uid);
    TestWriter *writer=[TestWriter new];
    _spotWriter=(id)writer;
    [Prefs setObject:owner forKey:enabled];
    [self forgetSpotlight];
    [self updateSpotlight];
    [self forgetSpotlight];
    assert(_spotRemoving && !_spotSession && writer.purges==1 && [Prefs boolForKey:pending]);
    writer.reply([NSError errorWithDomain:CSIndexErrorDomain code:CSIndexErrorCodeRemoteConnectionError userInfo:nil]);
    [self updateSpotlight];
    assert(!_spotRemoving && !_spotSession && [_spotRemovalError containsString:@"-1003"] &&
           [Prefs boolForKey:pending] && writer.purges==1);
    [self forgetSpotlight];
    _locked=YES;
    writer.reply(nil);
    assert(!_spotSession && !_spotRemovalError && ![Prefs boolForKey:pending]);
    _locked=NO;
    [self updateSpotlight];
    assert(_spotSession && writer.purges==2);
    [self forgetSpotlight];
    [self spotlightEvent:@{@"type":@"Link",@"state":@"LoggedOut"}];
    assert(![Prefs objectForKey:enabled] && [Prefs boolForKey:pending] && writer.purges==3);
    writer.reply(nil);
    writer.reply=nil;
    assert(!_spotSession && ![Prefs boolForKey:pending]);
    puts("PASS Spotlight pending removal, retry on lock, consent revocation during cleanup and no stale restart");
}
- (void)testSources:(NSURL *)folder db:(sqlite3 *)db {
    NSString *uid=NSUUID.UUID.UUIDString;
    NSString *owner=@"12025550100@s.whatsapp.net", *a=@"12025550123@s.whatsapp.net";
    NSString *b=@"12025550124@s.whatsapp.net", *c=@"12025550125@s.whatsapp.net";
    NSString *hidden=@"12025550126@s.whatsapp.net", *temporary=@"12025550127@s.whatsapp.net";
    NSString *group=@"880@g.us", *alias=@"900@lid";
    _active=[MWAccount new]; _active.uid=uid;
    _active.store=_store=[MWStore new]; _cover=(id)[TestCover new];
    assert(!self.spotlightSources);
    [_store apply:@{@"type":@"Me",@"id":owner}];
    _locked=YES; assert(!self.spotlightSources); _locked=NO;
    _demo=YES; assert(!self.spotlightSources); _demo=NO;
    _store.unlocked=YES; // even a temporarily unlocked chat must be excluded
    for (NSString *jid in @[a,b,c,alias,group,hidden,temporary]) {
        _store.chats[jid]=@{@"id":jid,@"kind":[jid isEqual:group] ? @"group" : @"direct",
            @"name":@"Chat",@"locked":@([jid isEqual:hidden]),@"archived":@([jid isEqual:b]),
            @"ephemeral_expiration":@([jid isEqual:temporary] ? 60 : 0),
            @"last_activity":@([jid isEqual:a] ? 100 : [jid isEqual:b] ? 80 : 10)};
    }
    [_store apply:@{@"type":@"BlocklistMapped",@"from":alias,@"to":a}];
    NSString *configKey=MWHistoryKey(uid), *linksKey=MWLinkKey(uid);
    NSData *bookmark=[folder bookmarkDataWithOptions:NSURLBookmarkCreationMinimalBookmark
        includingResourceValuesForKeys:nil relativeToURL:nil error:NULL];
    assert(bookmark);
    NSDictionary *config=@{@"contacts":@NO,@"folder":bookmark,MWAddressKey(a):@{
        MWDecision(a,@"work@example.invalid"):@YES,MWDecision(a,@"+12025550126"):@YES,
        MWDecision(a,@"+12025550127"):@YES}};
    [Prefs setObject:config forKey:configKey];
    [Prefs setObject:@{MWLinkID(owner,a):@{MWLinkID(owner,b):@YES,MWLinkID(owner,hidden):@YES,
        MWLinkID(owner,temporary):@YES},MWLinkID(owner,b):@[MWLinkID(owner,c)]} forKey:linksKey];
    MWSpotlightSources *cancel=self.spotlightSources;
    assert(![cancel resolve:^BOOL{ return YES; }] && !cancel.chats.count);
    MWSpotlightSources *snapshot=resolve(self.spotlightSources);
    MWSpotlightSources *search=resolve(self.allChatSearchSources);
    assert(search.chats.count==6 && ![[search.chats valueForKey:@"chat"] containsObject:hidden]);
    assert([search appleForChat:a] && ![search appleForChat:alias] && ![search appleForChat:hidden]);
    assert([[[search appleForChat:a] pageAt:INT64_MAX older:YES cursor:nil limit:10 error:NULL][@"messages"] count]==3);
    assert(snapshot.chats.count==5 && [snapshot.chats.firstObject[@"chat"] isEqual:a]);
    for (NSDictionary *row in snapshot.chats) {
        NSString *jid=row[@"chat"];
        assert(![jid isEqual:hidden] && ![jid isEqual:temporary]);
        assert([row[@"primary"] isEqual:([jid isEqual:alias] || [jid isEqual:b] ? a : jid)]);
    }
    assert(![snapshot appleForChat:b] && ![snapshot appleForChat:group] && ![snapshot appleForChat:alias]);
    MWAppleHistory *history=[snapshot appleForChat:a];
    NSDictionary *page=[history pageAt:INT64_MAX older:YES cursor:nil limit:10 error:NULL];
    assert([page[@"messages"] count]==2);
    NSDictionary *first=snapshot.appleRevisions;
    assert(first.count==1 && first[a]);
    sql(db,"INSERT INTO message VALUES(6,1,0,'outgoing'); INSERT INTO chat_message_join VALUES(2,6);");
    NSDictionary *second=snapshot.appleRevisions;
    assert(second[a] && ![first isEqual:second]);
    sql(db,"DELETE FROM chat_message_join WHERE message_id=6;");
    assert([snapshot.appleRevisions isEqual:first]);
    sql(db,"INSERT INTO chat VALUES(45); INSERT INTO handle VALUES('55555');"
           "INSERT INTO chat_handle_join VALUES(6,6);");
    assert([snapshot.appleRevisions isEqual:first]); // unrelated SMS
    sql(db,"INSERT INTO chat VALUES(45); INSERT INTO handle VALUES('+12025550125');"
           "INSERT INTO chat_handle_join VALUES(7,7);");
    assert(!snapshot.appleRevisions);
    [Prefs setObject:@{MWLinkID(owner,a):@{MWLinkID(owner,alias):@NO}} forKey:linksKey];
    assert(!search.isCurrent);
    assert(!snapshot.isCurrent && ![snapshot appleForChat:a]);
    snapshot=resolve(self.spotlightSources);
    for (NSDictionary *row in snapshot.chats) assert([row[@"primary"] isEqual:row[@"chat"]]);
    assert([snapshot appleForChat:c]); // newly seen direct handle
    [Prefs setObject:@{@"contacts":@NO,@"autoPair":@NO} forKey:configKey];
    assert(!snapshot.isCurrent && ![snapshot appleForChat:a]);
    [Prefs removeObjectForKey:linksKey];
    snapshot=resolve(self.spotlightSources);
    assert(![snapshot appleForChat:a] && snapshot.appleRevisions.count==0 && snapshot.chats.count==5);
    for (NSDictionary *row in snapshot.chats) assert([row[@"primary"] isEqual:row[@"chat"]]);
    [Prefs setObject:@{@"contacts":@NO,@"folder":bookmark} forKey:configKey];
    sql(db,"DROP TABLE chat_message_join;");
    snapshot=resolve(self.spotlightSources);
    assert(snapshot.chats.count==5 && !snapshot.appleRevisions && ![snapshot appleForChat:a]);
    [Prefs removeObjectForKey:configKey];
    [self testRemoval];
}
@end

int main(void) {
    @autoreleasepool {
        bulkMatches();
        NSURL *folder=[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]
                               isDirectory:YES];
        assert([NSFileManager.defaultManager createDirectoryAtURL:folder withIntermediateDirectories:NO attributes:nil error:NULL]);
        sqlite3 *db=NULL;
        assert(sqlite3_open([folder URLByAppendingPathComponent:@"chat.db"].fileSystemRepresentation,&db)==SQLITE_OK);
        sql(db,"PRAGMA journal_mode=WAL; BEGIN; CREATE TABLE chat(style INTEGER);"
            "INSERT INTO chat VALUES(45),(45),(45),(45),(43);"
            "CREATE TABLE handle(id TEXT); INSERT INTO handle VALUES('+12025550123'),('work@example.invalid'),"
            "('+12025550126'),('+12025550127'),('+12025550123');"
            "CREATE TABLE chat_handle_join(chat_id INTEGER,handle_id INTEGER);"
            "INSERT INTO chat_handle_join VALUES(1,1),(2,2),(3,3),(4,4),(5,5);"
            "CREATE TABLE chat_message_join(chat_id INTEGER,message_id INTEGER);"
            "INSERT INTO chat_message_join VALUES(1,1),(2,2),(3,3),(4,4),(5,5);"
            "CREATE TABLE message(date INTEGER,is_from_me INTEGER,handle_id INTEGER,text TEXT);"
            "INSERT INTO message VALUES(1,0,1,'main'),(2,0,2,'alias'),(3,0,3,'private'),"
            "(4,0,4,'temporary'),(5,0,5,'group'); COMMIT;");
        [[MWApp new] testSources:folder db:db];
        sqlite3_close(db);
        assert([NSFileManager.defaultManager removeItemAtURL:folder error:NULL]);
        puts("PASS Spotlight eligibility, shared matching, non-transitive links, revocation and Apple revisions");
    }
}
