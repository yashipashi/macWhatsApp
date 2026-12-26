#import "MWApp.h"
#import "MWTimeline.h"
#import "MWAppleContacts.h"
#import <sqlite3.h>
#import <assert.h>

// Link the real history/session category to an isolated host. It can only see a
// caller-created SQLite fixture and never starts an account or opens Contacts.
static NSArray *screen;
static NSString *peer=@"12025550123@s.whatsapp.net";
static NSString *other=@"12025550124@s.whatsapp.net";
static void sql(sqlite3 *db, const char *statement) { assert(sqlite3_exec(db,statement,NULL,NULL,NULL)==SQLITE_OK); }
static void waitForCount(NSUInteger expected) {
    NSDate *until=[NSDate dateWithTimeIntervalSinceNow:6];
    while (screen.count!=expected && until.timeIntervalSinceNow>0)
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
    if (screen.count!=expected) fprintf(stderr,"Expected %lu rows, found %lu\n",expected,screen.count);
    assert(screen.count==expected);
}
@implementation MWAccount
- (void)send:(NSDictionary *)command { abort(); }
- (NSString *)name { return @"Synthetic"; }
@end

// Host AppKit's real NSAlert without ordering a window on screen. In the
// regression the completion ran while attachedSheet still named the alert.
@interface MWHistoryHost : NSWindow
@property NSWindow *current;
@property (copy) void (^respond)(NSModalResponse);
@end
@implementation MWHistoryHost
- (NSWindow *)attachedSheet { return _current; }
- (void)beginSheet:(NSWindow *)sheet completionHandler:(void (^)(NSModalResponse))completion {
    assert(!_current && !_respond);
    _current=sheet;
    _respond=completion;
}
- (void)endSheet:(NSWindow *)sheet returnCode:(NSModalResponse)response {
    assert(sheet==_current && _respond);
    void (^completion)(NSModalResponse)=_respond;
    _respond=nil;
    completion(response);
    _current=nil;
    [NSNotificationCenter.defaultCenter postNotificationName:NSWindowDidEndSheetNotification object:self];
}
@end

// Only the system file browser is replaced. Never return a selection when
// cancelling or aborting, and keep every URL inside the generated fixture.
@interface MWFolderSpy : NSObject
@property BOOL canChooseDirectories,canChooseFiles,canCreateDirectories,allowsMultipleSelection;
@property NSString *title,*prompt,*message;
@property NSURL *directoryURL, *selection;
@property NSUInteger presentations;
@property (weak) NSWindow *host;
@property (copy) void (^reply)(NSModalResponse);
- (void)finish:(NSModalResponse)response;
@end
@implementation MWFolderSpy
- (void)beginSheetModalForWindow:(NSWindow *)host completionHandler:(void (^)(NSModalResponse))callback {
    assert(!_reply && callback && host && !host.attachedSheet);
    _host=host; _reply=callback; _presentations++;
}
- (NSURL *)URL { assert(_selection); return _selection; }
- (void)finish:(NSModalResponse)response {
    assert(_reply);
    void (^completion)(NSModalResponse)=_reply;
    _reply=nil;
    completion(response);
}
@end

static NSButton *buttonNamed(NSView *view, NSString *title) {
    if ([view isKindOfClass:NSButton.class] && [[(NSButton *)view title] isEqual:title]) return (NSButton *)view;
    for (NSView *child in view.subviews) {
        NSButton *button=buttonNamed(child,title);
        if (button) return button;
    }
    return nil;
}

static void waitUntil(BOOL (^ready)(void)) {
    NSDate *until=[NSDate dateWithTimeIntervalSinceNow:2];
    while (!ready() && until.timeIntervalSinceNow>0)
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
    assert(ready());
}

@interface MWFolderTestApp : MWApp
@property NSURL *fixture;
@property MWFolderSpy *spy;
@property NSString *fixtureNotice;
@end
@implementation MWFolderTestApp
- (NSOpenPanel *)messagesFolderPanel { return (id)_spy; }
- (NSURL *)defaultMessagesFolder { return _fixture; }
- (void)toast:(NSString *)label { _fixtureNotice=label; }
- (void)respondToSetup:(NSModalResponse)response {
    [self messagesHistory:nil];
    NSWindow *alert=_window.attachedSheet;
    assert(alert && buttonNamed(alert.contentView,@"Connect") && buttonNamed(alert.contentView,@"Cancel"));
    assert(buttonNamed(alert.contentView,@"Choose Folder…"));
    NSButton *contacts=buttonNamed(alert.contentView,@"Use Contacts to match email addresses and other numbers");
    NSButton *pair=buttonNamed(alert.contentView,@"Automatically link additional matching addresses");
    assert(contacts && pair && pair.state==NSControlStateValueOn);
    contacts.state=NSControlStateValueOff;
    [_window endSheet:alert returnCode:response];
}
- (void)checkConnectionAndReset:(NSString *)key {
    waitUntil(^BOOL{ return self->_fixtureNotice!=nil; });
    NSDictionary *config=[Prefs dictionaryForKey:key];
    assert([config[@"folder"] isKindOfClass:NSData.class] && [config[@"contacts"] isEqual:@NO]);
    assert([_fixtureNotice containsString:@"Messages connected"] && _messagesSession);
    assert([config[@"autoPair"] isEqual:@YES]);
    waitForCount(160);
    assert([screen.firstObject[@"apple"] boolValue] && [screen.firstObject[@"chat"] isEqual:peer]);
    [self messagesHistory:nil];
    NSWindow *settings=_window.attachedSheet;
    NSButton *pair=buttonNamed(settings.contentView,@"Automatically link additional matching addresses");
    assert(pair && pair.state==NSControlStateValueOn);
    pair.state=NSControlStateValueOff;
    [_window endSheet:settings returnCode:NSAlertFirstButtonReturn];
    assert([[Prefs dictionaryForKey:key][@"autoPair"] isEqual:@NO]);
    waitForCount(160);
    [self messagesHistory:nil];
    settings=_window.attachedSheet;
    pair=buttonNamed(settings.contentView,@"Automatically link additional matching addresses");
    assert(pair && pair.state==NSControlStateValueOff);
    [_window endSheet:settings returnCode:NSAlertSecondButtonReturn];
    [self resetMessagesSession];
    [Prefs removeObjectForKey:key];
    screen=nil;
    _fixtureNotice=nil;
    _spy.selection=nil;
}
- (void)exerciseFolderTransition:(NSURL *)dir {
    assert([MWApp instancesRespondToSelector:@selector(messagesFolderPanel)]);
    assert([MWApp instancesRespondToSelector:@selector(defaultMessagesFolder)]);
    _fixture=dir;
    _spy=[MWFolderSpy new];
    _cover=(id)[NSView new]; _cover.hidden=YES;
    _active=[MWAccount new]; _active.uid=NSUUID.UUID.UUIDString;
    NSString *key=[_active.uid stringByAppendingString:@".MessagesHistory"];
    MWHistoryHost *host=[[MWHistoryHost alloc] initWithContentRect:NSMakeRect(0,0,800,600)
        styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    _window=host;
    _store=[MWStore new];
    _store.chats[peer]=@{@"id":peer,@"kind":@"direct",@"name":@"Jordan"};
    _store.selection=peer;
    [self respondToSetup:NSAlertSecondButtonReturn];
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
    assert(!_spy.presentations && ![Prefs objectForKey:key] && !_fixtureNotice);

    // The primary button reads the injected default directory directly.
    [self respondToSetup:NSAlertFirstButtonReturn];
    [self checkConnectionAndReset:key];
    assert(!_spy.presentations && !_spy.reply && !host.current);

    [self respondToSetup:NSAlertThirdButtonReturn];
    waitUntil(^BOOL{ return self->_spy.presentations>0; });
    assert(_spy.presentations==1 && _spy.host==host && _spy.reply);
    assert(_spy.canChooseDirectories && !_spy.canChooseFiles && !_spy.canCreateDirectories && !_spy.allowsMultipleSelection);
    assert([_spy.directoryURL isEqual:dir]);
    [_spy finish:NSModalResponseCancel];
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
    assert(!_messagesSession && ![Prefs objectForKey:key] && _spy.presentations==1 && !host.current);

    // An aborted system panel must produce a visible recovery path. Exercise
    // both choices without ever giving production code a selected URL.
    [self respondToSetup:NSAlertThirdButtonReturn];
    waitUntil(^BOOL{ return self->_spy.presentations==2; });
    [_spy finish:NSModalResponseAbort];
    waitUntil(^BOOL{ return host.current!=nil; });
    assert(buttonNamed(host.current.contentView,@"Choose Again…") && buttonNamed(host.current.contentView,@"Cancel"));
    [host endSheet:host.current returnCode:NSAlertFirstButtonReturn];
    waitUntil(^BOOL{ return self->_spy.presentations==3; });
    [_spy finish:NSModalResponseAbort];
    waitUntil(^BOOL{ return host.current!=nil; });
    [host endSheet:host.current returnCode:NSAlertSecondButtonReturn];
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
    assert(!_messagesSession && ![Prefs objectForKey:key] && _spy.presentations==3 && !host.current && !_fixtureNotice);

    // Locking while the old alert is closing cancels the pending transition,
    // even if the window is unlocked again before the next main-queue turn.
    [self respondToSetup:NSAlertThirdButtonReturn];
    _lockGeneration++;
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
    assert(_spy.presentations==3 && !_messagesSession && ![Prefs objectForKey:key]);

    [self respondToSetup:NSAlertThirdButtonReturn];
    waitUntil(^BOOL{ return self->_spy.presentations==4; });
    _spy.selection=dir;
    [_spy finish:NSModalResponseOK];
    [self checkConnectionAndReset:key];

    // A missing store must never be created or marked connected. The error
    // sheet should let the user recover by choosing another local directory.
    _fixture=[dir URLByAppendingPathComponent:@"empty" isDirectory:YES];
    assert([NSFileManager.defaultManager createDirectoryAtURL:_fixture withIntermediateDirectories:NO attributes:nil error:NULL]);
    [self respondToSetup:NSAlertFirstButtonReturn];
    waitUntil(^BOOL{ return host.current!=nil; });
    assert(buttonNamed(host.current.contentView,@"Choose Again…") && buttonNamed(host.current.contentView,@"Cancel"));
    assert(_spy.presentations==4 && !_messagesSession && ![Prefs objectForKey:key] && !_fixtureNotice);
    assert(![NSFileManager.defaultManager fileExistsAtPath:[_fixture URLByAppendingPathComponent:@"chat.db"].path]);
    [host endSheet:host.current returnCode:NSAlertFirstButtonReturn];
    waitUntil(^BOOL{ return self->_spy.presentations==5; });
    _spy.selection=dir;
    [_spy finish:NSModalResponseOK];
    [self checkConnectionAndReset:key];
    assert(_spy.presentations==5 && !host.current);
    puts("PASS direct Messages connection without picker, missing database recovery, manual choice, cancel, abort, retry and lock");
}
@end

@interface MWApp (HistoryPollTest)
- (void)loadMessagesSession:(id)session older:(BOOL)older poll:(BOOL)poll;
@end
@interface MWHistoryViewport : NSObject
@end
@implementation MWHistoryViewport
- (NSArray *)visibleMessages { return @[screen.lastObject]; }
- (BOOL)atBottom { return NO; }
@end

@implementation MWApp
- (void)render { screen=[self combinedMessages:_store.messages]; }
- (void)toast:(NSString *)label { fprintf(stderr,"%s\n",label.UTF8String); abort(); }
- (void)exerciseHistory:(NSURL *)dir {
    _cover=(id)[NSView new]; _cover.hidden=YES;
    _active=[MWAccount new]; _active.uid=NSUUID.UUID.UUIDString; _store=[MWStore new];
    NSString *key=[_active.uid stringByAppendingString:@".MessagesHistory"];
    NSData *bookmark=[dir bookmarkDataWithOptions:NSURLBookmarkCreationMinimalBookmark includingResourceValuesForKeys:nil relativeToURL:nil error:NULL];
    assert(bookmark);
    _store.chats[peer]=@{@"id":peer,@"kind":@"direct",@"name":@"Jordan Kim"};
    _store.chats[other]=@{@"id":other,@"kind":@"direct",@"name":@"Alex"};
    _store.selection=peer;
    NSDictionary *wa=@{@"id":@"w",@"timestamp":@978307271,@"chat":peer,@"sender":peer,@"content":@{@"kind":@"text",@"text":@"WhatsApp text"}};
    [_store apply:@{@"type":@"Messages",@"chat":peer,@"messages":@[wa],@"complete":@YES}];
    [self render]; assert(screen.count==1 && !_messagesSession);
    [Prefs setObject:@{@"folder":bookmark,@"contacts":@NO} forKey:key];
    [self render]; waitForCount(161);
    // Issue scroll requests before the main queue can receive the poll's
    // completion. Cover both unchanged-stamp and identical-page fast paths.
    id paging=_messagesSession;
    for (NSUInteger pass=0; pass<2; pass++) {
        if (pass) {
            [self loadMessagesSession:paging older:NO poll:NO];
            waitForCount(161);
            [paging setValue:nil forKey:@"stamp"];
        }
        NSUInteger token=[[paging valueForKey:@"generation"] unsignedIntegerValue];
        [self loadMessagesSession:paging older:NO poll:YES];
        assert([[paging valueForKey:@"busy"] boolValue]);
        assert([self pageMessagesHistory] && [self pageMessagesHistory]);
        waitForCount(166);
        assert(![[paging valueForKey:@"busy"] boolValue]);
        assert([[paging valueForKey:@"generation"] unsignedIntegerValue]==token+2);
    }
    // Make an actual poll install a changed page before draining the request.
    [self loadMessagesSession:paging older:NO poll:NO];
    waitForCount(161);
    sqlite3 *writer=NULL;
    assert(sqlite3_open([dir URLByAppendingPathComponent:@"chat.db"].fileSystemRepresentation,&writer)==SQLITE_OK);
    sql(writer,"UPDATE message SET text='Updated during poll' WHERE ROWID=71");
    [paging setValue:nil forKey:@"stamp"];
    [self loadMessagesSession:paging older:NO poll:YES];
    assert([self pageMessagesHistory]);
    waitForCount(166);
    assert([screen[71][@"content"][@"text"] isEqual:@"Updated during poll"]);
    [self loadMessagesSession:paging older:NO poll:NO];
    waitForCount(161);
    // Hold the synthetic database past SQLite's 600 ms busy timeout.
    sql(writer,"BEGIN EXCLUSIVE");
    assert([self pageMessagesHistory]);
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.8]];
    assert(screen.count==161);
    sql(writer,"ROLLBACK");
    sqlite3_close(writer);
    waitForCount(166);
    puts("PASS older page queued during unchanged and changed polls, duplicate requests coalesced, SQLite lock retry");
    assert(![self pageMessagesHistory] && _store.messages.count==1);
    assert([screen[70][@"id"] isEqual:@"w"]);
    assert([screen[69][@"apple"] boolValue] && [screen[71][@"mediumStart"] isEqual:@"iMessage"]);
    assert([screen[70][@"mediumStart"] isEqual:@"WhatsApp"]);
    assert([_store.older[@"type"] isEqual:@"FetchOlder"]);
    // No DB change. A newly downloaded file must replace the visible
    // placeholder, without a new contact lookup, chat switch or page reset.
    assert([screen.lastObject[@"appleUnavailable"] boolValue]);
    _transcript=(id)[MWHistoryViewport new];
    NSURL *base=[dir URLByAppendingPathComponent:@"Attachments"];
    assert([NSFileManager.defaultManager createDirectoryAtURL:base withIntermediateDirectories:NO attributes:nil error:NULL]);
    NSURL *doc=[base URLByAppendingPathComponent:@"file.txt"];
    assert([@"fixture" writeToURL:doc atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    // Simulate the next media-check interval after the paging polls above.
    [(id)_messagesSession setValue:@0 forKey:@"lastMediaCheck"];
    [self loadMessagesSession:_messagesSession older:NO poll:YES];
    waitUntil(^BOOL{ return [screen.lastObject[@"content"][@"kind"] isEqual:@"document"]; });
    assert(screen.count==166 && !screen.lastObject[@"appleUnavailable"] && _store.messages.count==1);
    assert([NSFileManager.defaultManager removeItemAtURL:doc error:NULL]);
    [(id)_messagesSession setValue:@0 forKey:@"lastMediaCheck"];
    [self loadMessagesSession:_messagesSession older:NO poll:YES];
    waitUntil(^BOOL{ return [screen.lastObject[@"appleUnavailable"] boolValue]; });
    _transcript=nil;
    // Inject an in-memory index, never request or enumerate macOS Contacts.
    // With the preference absent in an existing connection, an email-only
    // contact goes directly into the timeline on a unique full name.
    id session=_messagesSession;
    NSArray *handles=[session valueForKey:@"handles"];
    assert([handles containsObject:@"work@example.invalid"]);
    MWAppleContacts *index=[[MWAppleContacts alloc] initWithCards:@[
        @{@"name":@"Jordan Kim",@"given":@"Jordan",@"family":@"Kim",@"emails":@[@"work@example.invalid"]}]
        handles:handles];
    [session setValue:index forKey:@"index"];
    [session setValue:@YES forKey:@"contactsAuthorized"];
    void (^refresh)(void)=^{
        [self loadMessagesSession:session older:NO poll:NO];
        waitUntil(^BOOL{ return ![[session valueForKey:@"busy"] boolValue]; });
    };
    refresh();
    assert([screen.lastObject[@"content"][@"text"] isEqual:@"Email alias"]);
    assert([[session valueForKey:@"included"] containsObject:@"work@example.invalid"]);
    NSDictionary *original=[session valueForKey:@"config"];
    NSMutableDictionary *off=original.mutableCopy;
    off[@"autoPair"]=@NO;
    [session setValue:off forKey:@"config"];
    refresh();
    assert(![[session valueForKey:@"included"] containsObject:@"work@example.invalid"]);
    [session setValue:original forKey:@"config"];
    _store.chats[other]=@{@"id":other,@"kind":@"direct",@"name":@"Jordán Kim"};
    refresh();
    assert(![[session valueForKey:@"included"] containsObject:@"work@example.invalid"]);
    _store.chats[other]=@{@"id":other,@"kind":@"direct",@"name":@"Alex"};
    refresh();
    assert([[session valueForKey:@"included"] containsObject:@"work@example.invalid"]);
    // Use the real picker on an offscreen sheet. Unchecking a new
    // automatic alias must survive a new session and a fresh match.
    MWHistoryHost *host=[[MWHistoryHost alloc] initWithContentRect:NSMakeRect(0,0,800,600)
        styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    _window=host;
    [self messagesAddresses:nil];
    NSWindow *picker=host.current;
    NSTableView *table=[picker valueForKey:@"table"];
    assert(table.numberOfRows==2);
    NSButton *alias=nil;
    for (NSInteger i=0;i<table.numberOfRows;i++) {
        NSView *cell=[table viewAtColumn:0 row:i makeIfNecessary:YES];
        NSButton *button=buttonNamed(cell,@"work@example.invalid");
        if (button) { alias=button; break; }
    }
    assert(alias && alias.state==NSControlStateValueOn);
    [alias performClick:nil];
    assert(alias.state==NSControlStateValueOff);
    [buttonNamed(picker.contentView,@"Save") performClick:nil];
    if (host.current) [host endSheet:picker returnCode:NSModalResponseOK];
    waitUntil(^BOOL{ return self->_messagesSession!=session && [[(id)self->_messagesSession valueForKey:@"ready"] boolValue]; });
    id reopened=_messagesSession;
    [reopened setValue:index forKey:@"index"];
    [reopened setValue:@YES forKey:@"contactsAuthorized"];
    [self loadMessagesSession:reopened older:NO poll:NO];
    waitUntil(^BOOL{ return ![[reopened valueForKey:@"busy"] boolValue]; });
    assert(![[reopened valueForKey:@"included"] containsObject:@"work@example.invalid"]);
    assert([[[reopened valueForKey:@"match"] objectForKey:@"matched"] containsObject:@"work@example.invalid"]);
    assert(![[[Prefs dictionaryForKey:key] description] containsString:@"work@example.invalid"]);
    [reopened setValue:@NO forKey:@"contactsAuthorized"];
    puts("PASS automatic additional addresses on existing connections, opt-out, persistent exclusions and duplicate WhatsApp names");
    puts("PASS automatic visible attachment refresh after download or removal without any chat.db changes");
    _store.selection=other; [self render]; assert(!screen.count);
    _store.selection=peer; [self render]; waitForCount(160);
    assert([screen.firstObject[@"chat"] isEqual:peer]);
    // A queued scroll must also be discarded if the conversation locks
    // before the overlapping poll returns. Check a direct request below.
    [self loadMessagesSession:_messagesSession older:NO poll:YES];
    assert([self pageMessagesHistory]); _locked=YES; [self render]; assert(!screen.count && !_messagesSession);
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.07]];
    assert(!screen.count);
    _locked=NO; [self render]; waitForCount(160);
    assert([self pageMessagesHistory]); _locked=YES; [self render]; assert(!screen.count && !_messagesSession);
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.07]];
    assert(!screen.count);
    _locked=NO; [Prefs removeObjectForKey:key];
    [self render]; assert(!screen.count && !_messagesSession);
}
@end
int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        NSURL *dir=[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString] isDirectory:YES];
        assert([NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:NO attributes:nil error:NULL]);
        sqlite3 *db=NULL;
        assert(sqlite3_open([dir URLByAppendingPathComponent:@"chat.db"].fileSystemRepresentation,&db)==SQLITE_OK);
        sql(db,"BEGIN; CREATE TABLE handle(id TEXT); INSERT INTO handle VALUES('+12025550123');"
            "CREATE TABLE chat(style INTEGER, service_name TEXT); INSERT INTO chat VALUES(45,'iMessage');"
            "CREATE TABLE chat_handle_join(chat_id INTEGER,handle_id INTEGER); INSERT INTO chat_handle_join VALUES(1,1);"
            "CREATE TABLE chat_message_join(chat_id INTEGER,message_id INTEGER);"
            "CREATE TABLE message(date INTEGER,is_from_me INTEGER,handle_id INTEGER,text TEXT);"
            "WITH RECURSIVE series(n) AS(SELECT 1 UNION ALL SELECT n+1 FROM series WHERE n<165) "
            "INSERT INTO message SELECT n,0,1,'Apple text' FROM series;"
            "INSERT INTO chat_message_join SELECT 1,ROWID FROM message;"
            "CREATE TABLE attachment(filename TEXT,transfer_name TEXT);"
            "INSERT INTO attachment VALUES('~/Library/Messages/Attachments/file.txt','file.txt');"
            "CREATE TABLE message_attachment_join(message_id INTEGER,attachment_id INTEGER);"
            "INSERT INTO message_attachment_join VALUES (165,1);"
            "INSERT INTO handle VALUES('work@example.invalid'); INSERT INTO chat VALUES(45,'iMessage');"
            "INSERT INTO chat_handle_join VALUES(2,2); INSERT INTO message VALUES(167,0,2,'Email alias');"
            "INSERT INTO chat_message_join VALUES(2,166); COMMIT;");
        sqlite3_close(db);
        [[MWFolderTestApp new] exerciseFolderTransition:dir];
        [[MWApp new] exerciseHistory:dir];
        [NSFileManager.defaultManager removeItemAtURL:dir error:NULL];
        puts("PASS opt-in, background reads, merge, two cursors, chat switch, pending load at lock and disconnect");
    }
    return 0;
}
