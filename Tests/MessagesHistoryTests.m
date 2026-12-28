#import "MWApp.h"
#import "MWAddressPicker.h"
#import "MWTimeline.h"
#import "MWAppleContacts.h"
#import "MWAppleReader.h"
#import <Contacts/Contacts.h>
#import <sqlite3.h>
#import <assert.h>

// Link the real history/session category to an isolated host. It can only see a
// caller-created SQLite fixture and never starts an account or opens Contacts.
static NSArray *screen;
static NSUInteger readErrors;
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
@property BOOL simulatedVisible;
@property NSUInteger presentations;
@property (copy) void (^respond)(NSModalResponse);
@end
@implementation MWHistoryHost
- (BOOL)isVisible { return _simulatedVisible || [super isVisible]; }
- (NSWindow *)attachedSheet { return _current; }
- (void)beginSheet:(NSWindow *)sheet completionHandler:(void (^)(NSModalResponse))completion {
    assert(!_current && !_respond);
    _presentations++;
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
    [self messagesHistory:nil];
    settings=_window.attachedSheet;
    pair=buttonNamed(settings.contentView,@"Automatically link additional matching addresses");
    pair.state=NSControlStateValueOn;
    [_window endSheet:settings returnCode:NSAlertThirdButtonReturn];
    assert(![Prefs dictionaryForKey:key][@"folder"] && [[Prefs dictionaryForKey:key][@"autoPair"] isEqual:@YES]);
    [self messagesHistory:nil];
    settings=_window.attachedSheet;
    assert(buttonNamed(settings.contentView,@"Apply to WhatsApp Only"));
    pair=buttonNamed(settings.contentView,@"Automatically link additional matching addresses");
    pair.state=NSControlStateValueOff;
    [_window endSheet:settings returnCode:NSAlertThirdButtonReturn+1];
    assert(![Prefs dictionaryForKey:key][@"folder"] && [[Prefs dictionaryForKey:key][@"autoPair"] isEqual:@NO]);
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
- (void)toast:(NSString *)label {
    if ([label containsString:@"chat.db"]) { readErrors++; return; }
    fprintf(stderr,"%s\n",label.UTF8String); abort();
}
- (void)exerciseVisiblePoll:(NSURL *)dir {
    id session=_messagesSession;
    [[session valueForKey:@"timer"] invalidate]; // Drive the timer callback deterministically.
    MWHistoryHost *host=(id)_window;
    assert(!NSApp.active && !host.visible && !readErrors);
    MWTimeline *timeline=[session valueForKey:@"timeline"];
    MWAppleHistory *snapshot=[self appleHistory];
    assert(snapshot);
    NSArray *initial=timeline.apple;
    NSURL *db=[dir URLByAppendingPathComponent:@"chat.db"];
    sqlite3 *writer=NULL;
    assert(sqlite3_open(db.fileSystemRepresentation,&writer)==SQLITE_OK);
    sql(writer,"PRAGMA journal_mode=WAL; BEGIN; INSERT INTO message VALUES(168,1,0,'Sent while inactive');"
               "INSERT INTO chat_message_join VALUES(1,last_insert_rowid()); COMMIT;");
    [self pollMessagesHistory]; // hidden
    assert(![[session valueForKey:@"busy"] boolValue]);
    host.simulatedVisible=YES;
    _locked=YES; [self pollMessagesHistory]; _locked=NO;
    assert(![[session valueForKey:@"busy"] boolValue]);
    void (^poll)(void)=^{
        [self pollMessagesHistory];
        assert([[session valueForKey:@"busy"] boolValue]);
        waitUntil(^BOOL{ return ![[session valueForKey:@"busy"] boolValue]; });
    };
    poll();
    assert(snapshot==[self appleHistory]);
    assert([screen.lastObject[@"content"][@"text"] isEqual:@"Sent while inactive"]);
    assert([screen.lastObject[@"from_me"] boolValue] && [screen.lastObject[@"medium"] isEqual:@"iMessage"]);
    // Simulate an old visible page with the same database and WAL stamp.
    [timeline setPage:initial older:NO more:YES];
    [self render];
    poll();
    assert(![screen.lastObject[@"from_me"] boolValue]);
    [session setValue:@(-31) forKey:@"lastRead"];
    poll();
    assert([screen.lastObject[@"content"][@"text"] isEqual:@"Sent while inactive"]);
    sqlite3_close(writer);
    NSURL *away=[dir URLByAppendingPathComponent:@"unavailable.db"];
    assert([NSFileManager.defaultManager moveItemAtURL:db toURL:away error:NULL]);
    poll(); poll();
    assert(readErrors==1 && !screen.count && [[session valueForKey:@"failed"] boolValue]);
    assert(![self appleHistory]);
    [self pollMessagesHistory]; // repeated failure backs off
    assert(![[session valueForKey:@"busy"] boolValue]);
    assert([NSFileManager.defaultManager moveItemAtURL:away toURL:db error:NULL]);
    [session setValue:@0 forKey:@"retryAfter"];
    poll();
    assert(![[session valueForKey:@"failed"] boolValue] && readErrors==1);
    assert([self appleHistory] && [self appleHistory]!=snapshot);
    assert([screen.lastObject[@"content"][@"text"] isEqual:@"Sent while inactive"]);
    host.simulatedVisible=NO;
    puts("PASS inactive visible outgoing iMessage, stale revision recovery, hidden and locked polls, automatic retry without repeated notices");
}
- (void)exerciseUnifiedLinks:(NSURL *)dir {
    _cover=(id)[NSView new]; _cover.hidden=YES;
    _active=[MWAccount new]; _active.uid=NSUUID.UUID.UUIDString; _store=[MWStore new];
    [_store apply:@{@"type":@"Me",@"id":@"owner@example.invalid"}];
    NSString *key=[_active.uid stringByAppendingString:@".MessagesHistory"];
    NSString *waKey=[_active.uid stringByAppendingString:@".WhatsAppHistoryLinks"];
    NSData *bookmark=[dir bookmarkDataWithOptions:NSURLBookmarkCreationMinimalBookmark includingResourceValuesForKeys:nil relativeToURL:nil error:NULL];
    // Never enumerate the real Contacts store. Inject a synthetic immutable index.
    NSDictionary *config=@{@"folder":bookmark,@"contacts":@NO};
    [Prefs setObject:config forKey:key];
    MWHistoryHost *host=[[MWHistoryHost alloc] initWithContentRect:NSMakeRect(0,0,820,600)
        styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    _window=host;
    NSString *third=@"12025550125@s.whatsapp.net", *unrelated=@"12025550126@s.whatsapp.net";
    for (NSString *jid in @[peer,other,third,unrelated])
        _store.chats[jid]=@{@"id":jid,@"kind":@"direct",@"name":[jid isEqual:unrelated] ? @"Other Person" : @"Jordan Kim"};
    _store.selection=peer;
    [self render];
    void (^waitReady)(void)=^{
        waitUntil(^BOOL{ return [[(id)self->_messagesSession valueForKey:@"ready"] boolValue] &&
            ![[(id)self->_messagesSession valueForKey:@"busy"] boolValue]; });
    };
    waitReady();
    NSArray *handles=[(id)_messagesSession valueForKey:@"handles"];
    MWAppleContacts *index=[[MWAppleContacts alloc] initWithCards:@[
        @{@"name":@"Jordan Kim",@"phones":@[@"+12025550123",@"+12025550124",@"+12025550125"],
          @"emails":@[@"work@example.invalid"]}] handles:handles];
    void (^rematch)(void)=^{
        id session=self->_messagesSession;
        [session setValue:index forKey:@"index"];
        [session setValue:@YES forKey:@"contactsAuthorized"];
        [self loadMessagesSession:session older:NO poll:NO];
        waitReady();
    };
    rematch();
    assert(([[self linkedWhatsAppChats:peer] isEqual:@[other,third]]));
    assert([[(id)_messagesSession valueForKey:@"included"] containsObject:@"work@example.invalid"]);
    assert(![Prefs objectForKey:waKey]);
    NSMutableDictionary *disabled=config.mutableCopy;
    disabled[@"autoPair"]=@NO;
    [(id)_messagesSession setValue:disabled forKey:@"config"];
    rematch();
    assert([self linkedWhatsAppChats:peer].count==0);
    assert(([[(id)_messagesSession valueForKey:@"included"] isEqual:@[@"+12025550123"]]));
    assert([[[(id)_messagesSession valueForKey:@"match"] objectForKey:@"suggested"] containsObject:@"work@example.invalid"]);
    [(id)_messagesSession setValue:config forKey:@"config"];
    rematch();
    [self messagesAddresses:nil];
    NSWindow *picker=host.current;
    NSTableView *table=[picker valueForKey:@"table"];
    assert([picker.title isEqual:@"Link Histories"] && table.numberOfRows>=5);
    NSButton *wa=nil,*apple=nil;
    for (NSInteger row=0;row<table.numberOfRows;row++) {
        NSView *cell=[table viewAtColumn:0 row:row makeIfNecessary:YES];
        for (NSView *view in cell.subviews) {
            if (![view isKindOfClass:NSButton.class]) continue;
            NSButton *button=(id)view;
            if ([[button.cell representedObject] isEqual:other]) wa=button;
            if ([button.title isEqual:@"work@example.invalid"]) apple=button;
        }
    }
    assert(apple && wa && wa.state==NSControlStateValueOn && apple.state==NSControlStateValueOn);
    [wa performClick:nil]; [apple performClick:nil];
    [buttonNamed(picker.contentView,@"Save") performClick:nil];
    if (host.current) [host endSheet:picker returnCode:NSModalResponseOK];
    waitReady(); rematch();
    assert([[self linkedWhatsAppChats:peer] isEqual:@[third]]);
    assert(![[(id)_messagesSession valueForKey:@"included"] containsObject:@"work@example.invalid"]);
    assert(![[[Prefs dictionaryForKey:waKey] description] containsString:@"1202555"]);
    assert(![[[Prefs dictionaryForKey:key] description] containsString:@"work@example.invalid"]);
    // Refreshing the Contacts index or applying the global toggle must not
    // turn a saved exclusion into a new automatic match.
    [(id)_messagesSession setValue:disabled forKey:@"config"];
    rematch();
    assert([self linkedWhatsAppChats:peer].count==0);
    NSDictionary *choices=[(id)_messagesSession valueForKey:@"whatsAppMatch"];
    assert([choices[@"suggested"] containsObject:other] && [choices[@"suggested"] containsObject:third]);
    [(id)_messagesSession setValue:config forKey:@"config"];
    rematch();
    assert([[self linkedWhatsAppChats:peer] isEqual:@[third]]);
    [_store apply:@{@"type":@"ChatUpdated",@"item":@{@"id":third,@"kind":@"direct",@"name":@"Jordan Kim",@"locked":@YES}}];
    [self render]; waitReady(); assert(![self linkedWhatsAppChats:peer].count);
    [_store apply:@{@"type":@"ChatUpdated",@"item":@{@"id":third,@"kind":@"direct",@"name":@"Jordan Kim"}}];
    [self render]; waitReady(); assert([[self linkedWhatsAppChats:peer] isEqual:@[third]]);
    // A remote profile cannot claim an old number by matching the name
    // on its card. A unique user-saved full name can identify that card.
    MWAppleContacts *former=[[MWAppleContacts alloc] initWithCards:@[
        @{@"name":@"Other Person",@"phones":@[@"+12025550123"]}] handles:handles];
    [(id)_messagesSession setValue:former forKey:@"index"];
    [_store apply:@{@"type":@"Contacts",@"items":@[@{@"id":unrelated,@"saved":@NO,@"push_name":@"Other Person"}]}];
    [self render]; waitReady();
    assert(![self linkedWhatsAppChats:peer].count);
    assert([[[(id)_messagesSession valueForKey:@"whatsAppMatch"] objectForKey:@"suggested"] containsObject:unrelated]);
    [_store apply:@{@"type":@"Contacts",@"items":@[@{@"id":unrelated,@"saved":@YES,@"full_name":@"Other Person"}]}];
    [self render]; waitReady();
    assert([[self linkedWhatsAppChats:peer] isEqual:@[unrelated]]);
    [self resetMessagesSession];
    // A busy Messages store must not block a review of WhatsApp numbers.
    sqlite3 *writer=NULL;
    assert(sqlite3_open([dir URLByAppendingPathComponent:@"chat.db"].fileSystemRepresentation,&writer)==SQLITE_OK);
    sql(writer,"BEGIN EXCLUSIVE");
    [self render]; [self messagesAddresses:nil];
    waitUntil(^BOOL{ return [host.current.title isEqual:@"Link Histories"]; });
    assert(![self appleHistory]);
    [host endSheet:host.current returnCode:NSModalResponseCancel];
    sql(writer,"ROLLBACK"); sqlite3_close(writer);
    waitForCount(160);
    [self resetMessagesSession];
    [Prefs setObject:@{@"contacts":@NO} forKey:key];
    [self render]; waitReady();
    assert(![self appleHistory] && !screen.count);
    NSString *lid=@"10001000@lid";
    [_store apply:@{@"type":@"ChatUpdated",@"item":@{@"id":lid,@"kind":@"direct",@"name":@"Prior chat"}}];
    [_store apply:@{@"type":@"BlocklistMapped",@"from":lid,@"to":peer}];
    [self render];
    // Change the mapping before the background match can reach the UI.
    [_store apply:@{@"type":@"BlocklistMapped",@"from":lid,@"to":other}];
    waitReady();
    assert(![self linkedWhatsAppChats:peer].count);
    [self messagesAddresses:nil];
    assert([host.current.title isEqual:@"Link Histories"]);
    MWAddressPicker *sheet=(id)host.current;
    assert(sheet.canRemainOpen());
    [_store apply:@{@"type":@"BlocklistMapped",@"from":lid,@"to":third}];
    assert(!sheet.canRemainOpen());
    [host endSheet:host.current returnCode:NSModalResponseCancel];
    [self resetMessagesSession];
    [Prefs removeObjectForKey:key]; [Prefs removeObjectForKey:waKey];
    screen=nil;
    puts("PASS combined history picker, two automatic former numbers, independent exclusions, opt-out, locking and WhatsApp without Messages");
}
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
    MWAppleHistory *direct=[self appleHistory];
    assert(direct);
    _locked=YES;
    assert(![self appleHistory]);
    _locked=NO;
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
    assert([self appleHistory]==direct);
    assert([screen[70][@"id"] isEqual:@"w"]);
    assert([screen[69][@"apple"] boolValue] && [screen[71][@"mediumStart"] isEqual:@"iMessage"]);
    assert([screen[70][@"mediumStart"] isEqual:@"WhatsApp"]);
    assert(!_store.older);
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
    MWAppleHistory *linked=[self appleHistory];
    assert(linked && linked!=direct);
    assert([[session valueForKey:@"included"] containsObject:@"work@example.invalid"]);
    NSDictionary *original=[session valueForKey:@"config"];
    NSMutableDictionary *off=original.mutableCopy;
    off[@"autoPair"]=@NO;
    [session setValue:off forKey:@"config"];
    refresh();
    assert(![[session valueForKey:@"included"] containsObject:@"work@example.invalid"]);
    assert([self appleHistory] && [self appleHistory]!=linked);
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
    [self exerciseVisiblePoll:dir];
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

// Emulate the permission prompt, activation and store-change notifications
// without requesting permission or consulting the user's address book.
@interface MWPermissionTestApp : MWApp
@property CNAuthorizationStatus permission;
@property (copy) void (^answer)(BOOL, NSError *);
@end
@implementation MWPermissionTestApp
- (CNAuthorizationStatus)historyContactsStatus { return _permission; }
- (void)requestHistoryContactsAccess:(void (^)(BOOL, NSError *))completion {
    assert(!_answer && _permission==CNAuthorizationStatusNotDetermined);
    _answer=completion;
}
- (NSArray *)historyContactCards {
    assert(self.permission==CNAuthorizationStatusAuthorized);
    return @[@{@"name":@"Jordan Kim",@"phones":@[@"+12025550123",@"+12025550124"]}];
}
- (void)exercisePermission:(NSURL *)dir {
    _cover=(id)[NSView new]; _cover.hidden=YES;
    _active=[MWAccount new]; _active.uid=NSUUID.UUID.UUIDString; _store=[MWStore new];
    [_store apply:@{@"type":@"Me",@"id":@"owner@example.invalid"}];
    for (NSString *jid in @[peer,other])
        _store.chats[jid]=@{@"id":jid,@"kind":@"direct",@"name":@"Jordan Kim"};
    MWHistoryHost *host=[[MWHistoryHost alloc] initWithContentRect:NSMakeRect(0,0,820,600)
        styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    _window=host;
    host.simulatedVisible=YES;
    void (^start)(void)=^{
        [self resetMessagesSession];
        self.permission=CNAuthorizationStatusNotDetermined;
        self->_store.selection=peer;
        [self render];
        assert(!self.answer && !host.current);
        [self messagesAddresses:nil];
        assert(self.answer && !host.current);
    };
    void (^finish)(void)=^{
        void (^completion)(BOOL,NSError *)=self.answer;
        self.answer=nil;
        completion(self.permission==CNAuthorizationStatusAuthorized,nil);
    };
    void (^changed)(void)=^{
        [NSNotificationCenter.defaultCenter postNotificationName:CNContactStoreDidChangeNotification object:nil];
    };
    for (NSUInteger i=0;i<3;i++) {
        start();
        BOOL granted=i!=2;
        self.permission=granted ? CNAuthorizationStatusAuthorized : CNAuthorizationStatusDenied;
        // Activation can refresh the current chat before the prompt returns.
        if (i==0) [self pollMessagesHistory];
        if (i==2) changed();
        finish();
        // Conversely a change can arrive while the approved index is loading.
        if (i==1) dispatch_async(dispatch_get_main_queue(),changed);
        waitUntil(^BOOL{ return host.current!=nil; });
        MWAddressPicker *picker=(id)host.current;
        assert([picker isKindOfClass:MWAddressPicker.class] && picker.canRemainOpen());
        NSTableView *table=[picker valueForKey:@"table"];
        assert(table.numberOfRows==1);
        assert([[self linkedWhatsAppChats:peer] containsObject:other]==granted);
        changed();
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.04]];
        assert(host.current==picker && picker.canRemainOpen());
        [host endSheet:picker returnCode:NSModalResponseCancel];
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.04]];
        assert(!host.current && host.presentations==i+1);
    }
    // A late reply must not open a sheet for a different person, or after
    // the lock cycle completed even if the same chat is visible again.
    for (NSUInteger i=0;i<2;i++) {
        start();
        if (i==0) _store.selection=other;
        else { _lockGeneration++; _locked=YES; [self render]; _locked=NO; }
        self.permission=CNAuthorizationStatusAuthorized;
        [self render];
        finish();
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.08]];
        assert(!host.current && host.presentations==3);
    }
    // A connected Messages database can finish loading before AppKit
    // detaches the prompt. Repeated actions must yield just one picker.
    NSString *key=[_active.uid stringByAppendingString:@".MessagesHistory"];
    NSData *bookmark=[dir bookmarkDataWithOptions:NSURLBookmarkCreationMinimalBookmark includingResourceValuesForKeys:nil relativeToURL:nil error:NULL];
    [Prefs setObject:@{@"folder":bookmark,@"contacts":@YES} forKey:key];
    start();
    [self messagesAddresses:nil];
    NSWindow *prompt=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,200,100)
        styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    [host beginSheet:prompt completionHandler:^(NSModalResponse result){}];
    self.permission=CNAuthorizationStatusAuthorized;
    finish();
    waitUntil(^BOOL{ return [self appleHistory] && [(id)self->_messagesSession valueForKey:@"reviewEndObserver"]; });
    assert(host.current==prompt);
    [host endSheet:prompt returnCode:NSModalResponseOK];
    waitUntil(^BOOL{ return [host.current isKindOfClass:MWAddressPicker.class]; });
    assert([self appleHistory] && host.presentations==5);
    assert([(NSTableView *)[host.current valueForKey:@"table"] numberOfRows]>=3);
    [host endSheet:host.current returnCode:NSModalResponseCancel];
    [self resetMessagesSession];
    [Prefs removeObjectForKey:key];
    screen=nil;
    puts("PASS first Link Histories click across Contacts approval, denial, activation, queued changes, chat switch and lock");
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
        [[MWPermissionTestApp new] exercisePermission:dir];
        [[MWFolderTestApp new] exerciseFolderTransition:dir];
        [[MWApp new] exerciseUnifiedLinks:dir];
        [[MWApp new] exerciseHistory:dir];
        [NSFileManager.defaultManager removeItemAtURL:dir error:NULL];
        puts("PASS opt-in, background reads, merge, two cursors, chat switch, pending load at lock and disconnect");
    }
    return 0;
}
