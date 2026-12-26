#import "MWApp.h"
#import "MWAppleContacts.h"
#import "MWAppleReader.h"
#import "MWAppleAttachment.h"
#import "MWAddressPicker.h"
#import "MWTimeline.h"
#import <Contacts/Contacts.h>
#import <CommonCrypto/CommonDigest.h>
#import <sys/stat.h>
#import <sqlite3.h>

// Defaults contain only a folder bookmark and opaque decisions. Never persist
// contact cards, handle strings, Apple message text or temporary SQL results.
static NSString *MWHistoryKey(NSString *uid) { return [uid stringByAppendingString:@".MessagesHistory"]; }
static NSString *MWAddressID(NSString *text) {
    NSData *data=[text dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes,(CC_LONG)data.length,digest);
    return [[NSData dataWithBytes:digest length:sizeof(digest)] base64EncodedStringWithOptions:0];
}
static NSString *MWAddressKey(NSString *jid) { return MWAddressID([@"chat/" stringByAppendingString:jid]); }
static NSString *MWDecision(NSString *jid,NSString *handle) {
    return MWAddressID([NSString stringWithFormat:@"address/%@/%@",jid,handle]);
}
// Absence of the preference is intentional. Existing connections should
// get the same default as new ones without rewriting prior address choices.
static BOOL MWAutoPair(NSDictionary *config) {
    return !config[@"autoPair"] || [config[@"autoPair"] boolValue];
}
static NSDictionary *MWMatchedAddresses(NSDictionary *raw, BOOL enabled, NSString *name, NSArray *otherNames) {
    NSArray *additional=raw[@"automatic"];
    if (!enabled || !additional.count) return raw;
    // A unique Contacts card can still be ambiguous if two WhatsApp
    // conversations have that name. Leave the extra addresses for review.
    NSString *key=[MWAppleContacts normalizedName:name];
    if (key.length) for (NSString *other in otherNames)
        if ([key isEqual:[MWAppleContacts normalizedName:other]]) return raw;
    NSMutableOrderedSet *matched=[NSMutableOrderedSet orderedSetWithArray:raw[@"matched"]];
    [matched addObjectsFromArray:additional];
    NSMutableArray *remaining=[raw[@"suggested"] mutableCopy];
    [remaining removeObjectsInArray:additional];
    return @{@"matched":matched.array,@"suggested":remaining.copy};
}
static NSArray *MWIncluded(NSString *jid,NSArray *handles,NSArray *matched,NSDictionary *decisions) {
    if (!decisions.count) return matched;
    NSMutableOrderedSet *set=[NSMutableOrderedSet orderedSetWithArray:matched];
    for (NSString *address in handles) {
        NSNumber *choice=decisions[MWDecision(jid,address)];
        if (choice.boolValue) [set addObject:address];
        else if (choice) [set removeObject:address];
    }
    return set.array;
}
static NSArray *MWModification(NSURL *url) {
    NSMutableArray *stamp=[NSMutableArray array];
    for (NSString *suffix in @[@"",@"-wal"]) {
        struct stat sb;
        if (!stat([url.path stringByAppendingString:suffix].fileSystemRepresentation,&sb))
            [stamp addObjectsFromArray:@[@(sb.st_ino),@(sb.st_size),@(sb.st_mtimespec.tv_sec),@(sb.st_mtimespec.tv_nsec)]];
    }
    return stamp;
}
static dispatch_queue_t MWSourcesQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once,^{ queue=dispatch_queue_create("org.macWhatsApp.Messages.read",DISPATCH_QUEUE_SERIAL); });
    return queue;
}
static const NSUInteger MWApplePage=160;

@interface MWMessagesSession : NSObject
@property NSString *uid, *jid, *phone, *name;
@property MWTimeline *timeline;
@property NSArray *handles, *included, *stamp;
@property MWAppleContacts *index;
@property NSDictionary *match, *config;
@property NSURL *folder;
@property NSTimer *timer;
@property BOOL accessing, busy, pendingOlder, failed, ready, showPicker, announce, contactsAuthorized;
@property NSUInteger generation;
@property NSTimeInterval lastMediaCheck;
@property id contactObserver;
@end
@implementation MWMessagesSession
- (void)dealloc {
    [_timer invalidate];
    if (_accessing) [_folder stopAccessingSecurityScopedResource];
    if (_contactObserver) [NSNotificationCenter.defaultCenter removeObserver:_contactObserver];
}
@end

@interface MWApp (ApplePrivate)
- (void)loadMessagesSession:(MWMessagesSession *)s older:(BOOL)older poll:(BOOL)poll;
- (void)reviewAddresses:(MWMessagesSession *)s;
- (void)chooseMessagesFolder:(MWAccount *)account options:(NSDictionary *)options;
@end

@implementation MWApp (MessagesHistory)
- (void)resetMessagesSession {
    if (_messagesSession) {
        _messagesSession.generation++;
        [_messagesSession.timer invalidate];
        _messagesSession=nil;
    }
}
- (BOOL)currentMessagesSession:(MWMessagesSession *)s {
    return s && s==_messagesSession && !_demo && !_locked && _cover.hidden &&
        [s.uid isEqual:_active.uid] && [s.jid isEqual:_store.selection] && [_store visible:s.jid] &&
        [_store.chats[s.jid][@"kind"] isEqual:@"direct"];
}
- (void)finishMessagesRead:(MWMessagesSession *)s {
    s.busy=NO;
    // A scroll or search jump can overlap even a no-change poll. Recheck
    // the active chat and both cursors after the poll's result is installed.
    if (s.pendingOlder && [self currentMessagesSession:s]) {
        s.pendingOlder=NO;
        [self pageMessagesHistory];
    }
}
- (void)loadMessagesSession:(MWMessagesSession *)s older:(BOOL)older poll:(BOOL)poll {
    if (![self currentMessagesSession:s] || s.busy || s.failed) return;
    s.busy=YES;
    NSUInteger token=++s.generation;
    NSString *jid=s.jid,*phone=s.phone,*name=s.name;
    NSDictionary *config=s.config,*match=s.match;
    NSURL *folder=s.folder;
    NSArray *handles=s.handles,*included=s.included,*stamp=s.stamp;
    MWAppleContacts *index=s.index;
    // Snapshot just the labels on the UI thread. Name folding and address
    // matching belong on the history queue, never in the scroll path.
    NSMutableArray *otherNames=nil;
    if (!older && s.contactsAuthorized && MWAutoPair(config)) {
        otherNames=[NSMutableArray array];
        for (NSDictionary *chat in _store.chats.allValues) {
            if ([chat[@"kind"] isEqual:@"direct"] && ![chat[@"id"] isEqual:jid] && [chat[@"name"] length])
                [otherNames addObject:chat[@"name"]];
        }
    }
    NSDictionary *before=older ? s.timeline.apple.firstObject : nil;
    // Downloads can finish without an accompanying chat.db write. Check
    // only the visible rows and never do file I/O on the AppKit thread.
    NSArray *visible=nil;
    NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
    if (poll && now-s.lastMediaCheck>=15) {
        visible=_transcript.visibleMessages;
        s.lastMediaCheck=now;
    }
    NSArray *previousPage=poll ? s.timeline.apple : nil;
    BOOL previousMore=s.timeline.more;
    NSUInteger count=s.timeline.apple.count;
    NSUInteger requested=poll ? MAX(MWApplePage,count+32) : MWApplePage;
    NSDictionary *oldest=s.timeline.apple.firstObject;
    __weak typeof(self) weak=self;
    dispatch_async(MWSourcesQueue(), ^{ @autoreleasepool {
        if (s.generation!=token) return;
        NSError *error=nil;
        NSURL *base=folder ?: [NSURL URLByResolvingBookmarkData:config[@"folder"]
            options:NSURLBookmarkResolutionWithoutUI | NSURLBookmarkResolutionWithoutMounting
            relativeToURL:nil bookmarkDataIsStale:NULL error:&error];
        if (!folder && base) {
            s.folder=base;
            s.accessing=[base startAccessingSecurityScopedResource];
        }
        NSURL *url=[base URLByAppendingPathComponent:@"chat.db"];
        NSArray *revision=url ? MWModification(url) : nil;
        if (poll && revision.count && [stamp isEqual:revision]) {
            BOOL refresh=NO;
            for (NSDictionary *row in visible) {
                if (![row[@"apple"] boolValue]) continue;
                NSDictionary *content=row[@"content"];
                if ([row[@"appleUnavailable"] boolValue] ||
                    (content[@"media"] && !MWAppleAttachmentIsCurrent(content))) {
                    refresh=YES;
                    break;
                }
            }
            if (!refresh) {
                dispatch_async(dispatch_get_main_queue(),^{ if (s.generation==token) [weak finishMessagesRead:s]; });
                return;
            }
        }
        MWAppleReader *reader=url ? [[MWAppleReader alloc] initWithURL:url] : nil;
        NSArray *all=older ? handles : [reader directHandles:&error];
        BOOL useContacts=s.contactsAuthorized;
        MWAppleContacts *matcher=index;
        // Reuse the immutable index for the next page. An address change
        // invalidates it. A new card must never inherit a previous match.
        if (all && (!matcher || ![all isEqual:handles])) {
            NSArray *cards=useContacts ? [MWAppleContacts loadCards:NULL] : nil;
            matcher=[[MWAppleContacts alloc] initWithCards:cards ?: @[] handles:all];
        }
        NSDictionary *candidates=older ? match :
            MWMatchedAddresses([matcher matchPhone:phone name:name],MWAutoPair(config),name,otherNames);
        NSArray *links=older ? included : MWIncluded(jid,all,candidates[@"matched"],config[MWAddressKey(jid)]);
        NSUInteger limit=requested;
        NSArray *page=all ? [reader messagesForHandles:links chat:jid before:before limit:limit+1 error:&error] : nil;
        // Keep the original scroll boundary during a refresh that also
        // brought new messages. Do not grow the window on unrelated writes.
        if (poll && page.count>count && count>=MWApplePage && [links isEqual:included]) {
            NSUInteger start=[page indexOfObjectPassingTest:^BOOL(NSDictionary *item, NSUInteger i, BOOL *stop) {
                return [item[@"id"] isEqual:oldest[@"id"]];
            }];
            if (start!=NSNotFound) limit=MAX(count,page.count-start);
        }
        BOOL more=page.count>limit;
        if (more) page=[page subarrayWithRange:NSMakeRange(page.count-limit,limit)];
        BOOL unchanged=poll && more==previousMore && [previousPage isEqual:page];
        dispatch_async(dispatch_get_main_queue(),^{
            MWApp *app=weak;
            if (s.generation!=token || ![app currentMessagesSession:s]) return;
            if (!page && (error.code==SQLITE_BUSY || error.code==SQLITE_LOCKED)) {
                // Preserve a requested page across a transient database lock.
                // Keep busy until the retry so timer ticks cannot supersede it.
                if (!s.ready || s.pendingOlder) {
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC),dispatch_get_main_queue(),^{
                        if (s.generation!=token || ![weak currentMessagesSession:s]) return;
                        [weak finishMessagesRead:s];
                        if (!s.ready) [weak loadMessagesSession:s older:NO poll:NO];
                    });
                } else s.busy=NO;
                return;
            }
            if (!page) {
                s.busy=NO; s.pendingOlder=NO;
                s.failed=YES; s.timeline=nil; s.index=nil; s.handles=nil; s.included=nil; s.match=nil;
                [app render];
                [app toast:@"Can’t read chat.db. Check the folder in File → Messages History…"];
                return;
            }
            s.handles=all; s.index=matcher; s.match=candidates; s.included=links;
            if (!older) s.stamp=revision;
            if (older) s.pendingOlder=NO;
            if (!unchanged) [s.timeline setPage:page older:older more:more];
            [app finishMessagesRead:s];
            if (unchanged) return;
            BOOL first=!s.ready; s.ready=YES;
            BOOL atEnd=first && !app->_active.pendingMessage && [app->_transcript atBottom];
            [app render];
            if (atEnd && [app currentMessagesSession:s]) [app->_transcript scrollToBottom];
            if (s.showPicker) [app reviewAddresses:s];
            else if (first && (s.announce || (!links.count && [candidates[@"suggested"] count]))) {
                if ([candidates[@"suggested"] count]) [app toast:@"Possible match. Choose Chats → Messages Addresses… to review."];
                else if (!links.count) [app toast:@"No automatic match. Use Chats → Messages Addresses… to link one."];
                else if (!page.count) [app toast:@"No Messages history for the linked addresses."];
            }
        });
    }});
}
- (void)pollMessagesHistory {
    MWMessagesSession *s=_messagesSession;
    if (![self currentMessagesSession:s] || !s.ready || !_window.visible || !NSApp.active) return;
    BOOL allowed=[s.config[@"contacts"] boolValue] && [CNContactStore authorizationStatusForEntityType:CNEntityTypeContacts]==CNAuthorizationStatusAuthorized;
    if (s.contactsAuthorized!=allowed) {
        [self resetMessagesSession]; [self render]; return;
    }
    [self loadMessagesSession:s older:NO poll:YES];
}
- (NSArray *)combinedMessages:(NSArray *)whatsapp {
    NSString *jid=_store.selection;
    if (_demo || !_active.uid.length || !jid || _locked || !_cover.hidden || ![_store visible:jid] ||
        ![_store.chats[jid][@"kind"] isEqual:@"direct"] || [jid isEqual:_store.me[@"id"]] ||
        [jid isEqual:_store.me[@"lid"]] || [jid hasSuffix:@"@bot"]) {
        [self resetMessagesSession]; return whatsapp;
    }
    MWMessagesSession *s=_messagesSession;
    NSString *phone=[_store phoneForDirectChat:jid] ?: @"";
    NSString *name=MWName(_store.chats[jid]);
    if (![s.uid isEqual:_active.uid] || ![s.jid isEqual:jid] || ![s.phone isEqual:phone] || ![s.name isEqual:name]) {
        // A direct chat switch can share a contact index but never shares messages,
        // suggestions, page cursors or decisions for another conversation.
        NSDictionary *config=[Prefs dictionaryForKey:MWHistoryKey(_active.uid)];
        BOOL useCards=[config[@"contacts"] boolValue] && [CNContactStore authorizationStatusForEntityType:CNEntityTypeContacts]==CNAuthorizationStatusAuthorized;
        BOOL reuse=[s.uid isEqual:_active.uid] && [s.config isEqual:config] && s.contactsAuthorized==useCards;
        MWAppleContacts *cached=reuse ? s.index : nil;
        NSArray *addresses=reuse ? s.handles : nil;
        [self resetMessagesSession];
        if (![config[@"folder"] isKindOfClass:NSData.class]) return whatsapp;
        _messagesSession=s=[MWMessagesSession new];
        s.uid=_active.uid; s.jid=jid; s.phone=phone; s.name=name; s.timeline=[MWTimeline new];
        s.config=config;
        s.contactsAuthorized=useCards;
        s.index=cached; s.handles=addresses;
        __weak typeof(self) weak=self;
        s.timer=[NSTimer scheduledTimerWithTimeInterval:5 repeats:YES block:^(NSTimer *timer){ [weak pollMessagesHistory]; }];
        s.timer.tolerance=1;
        if ([config[@"contacts"] boolValue]) {
            __weak MWMessagesSession *session=s;
            s.contactObserver=[NSNotificationCenter.defaultCenter addObserverForName:CNContactStoreDidChangeNotification
                object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
                    MWApp *app=weak;
                    if ([app currentMessagesSession:session]) { [app resetMessagesSession]; [app render]; }
                }];
        }
        [self loadMessagesSession:s older:NO poll:NO];
    }
    if (!s.timeline || !s.ready) return whatsapp;
    return [s.timeline interleave:whatsapp complete:_store.archiveExhausted];
}
- (BOOL)pageMessagesHistory {
    MWMessagesSession *s=_messagesSession;
    if (![self currentMessagesSession:s] || !s.ready ||
        ![s.timeline needsApplePageBefore:_store.messages.firstObject complete:_store.archiveExhausted]) return NO;
    // Coalesce repeated wheel events until a page succeeds. If a poll
    // owns the reader, its completion will dispatch this request.
    s.pendingOlder=YES;
    if (!s.busy) [self loadMessagesSession:s older:YES poll:NO];
    return YES;
}
- (void)reviewAddresses:(MWMessagesSession *)s {
    if (![self currentMessagesSession:s] || _window.attachedSheet) return;
    if (s.failed) { [self messagesHistory:nil]; return; }
    if (!s.ready) { s.showPicker=YES; return; }
    s.showPicker=NO;
    [MWAddressPicker presentIn:_window contact:s.name handles:s.handles matched:s.match[@"matched"]
        suggested:s.match[@"suggested"] included:s.included completion:^(NSArray *chosen) {
        if (![self currentMessagesSession:s]) return;
        NSMutableDictionary *config=[[Prefs dictionaryForKey:MWHistoryKey(s.uid)] mutableCopy];
        if (!config) return;
        NSString *key=MWAddressKey(s.jid);
        NSMutableDictionary *choices=[config[key] mutableCopy] ?: [NSMutableDictionary new];
        NSSet *selected=[NSSet setWithArray:chosen], *old=[NSSet setWithArray:s.included];
        for (NSString *handle in s.handles) {
            BOOL include=[selected containsObject:handle];
            if (include!=[old containsObject:handle]) choices[MWDecision(s.jid,handle)]=@(include);
        }
        config[key]=choices;
        [Prefs setObject:config forKey:MWHistoryKey(s.uid)];
        [self resetMessagesSession]; [self render];
    }];
}
- (void)messagesAddresses:(id)sender {
    if (_demo || _locked || !_cover.hidden || _window.attachedSheet) return;
    if (!_messagesSession) [self messagesHistory:nil];
    else [self reviewAddresses:_messagesSession];
}
- (NSOpenPanel *)messagesFolderPanel { return [NSOpenPanel openPanel]; }
- (NSURL *)defaultMessagesFolder {
    return [NSURL fileURLWithPath:[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Messages"] isDirectory:YES];
}
- (void)requestMessagesFolder:(MWAccount *)account options:(NSDictionary *)options {
    // AppKit can still report the outgoing NSAlert as attachedSheet in its
    // completion. Let it finish dismissing before presenting the open panel.
    NSUInteger generation=_lockGeneration;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (generation==self->_lockGeneration) [self chooseMessagesFolder:account options:options];
    });
}
- (void)messagesFolderError:(NSString *)title detail:(NSString *)detail account:(MWAccount *)account options:(NSDictionary *)options {
    if (_locked || !_cover.hidden || account!=_active) return;
    NSAlert *alert=[NSAlert new];
    alert.messageText=title;
    alert.informativeText=detail;
    [alert addButtonWithTitle:@"Choose Again…"];
    [alert addButtonWithTitle:@"Cancel"];
    [alert beginSheetModalForWindow:_window completionHandler:^(NSModalResponse response) {
        if (response==NSAlertFirstButtonReturn) [self requestMessagesFolder:account options:options];
    }];
}
- (void)chooseMessagesFolder:(MWAccount *)account options:(NSDictionary *)options {
    if (_demo || _locked || !_cover.hidden || account!=_active || !_active.uid.length) return;
    NSUInteger generation=_lockGeneration;
    NSOpenPanel *panel=[self messagesFolderPanel];
    panel.allowsMultipleSelection=NO;
    panel.canChooseDirectories=YES; panel.canChooseFiles=NO; panel.canCreateDirectories=NO;
    panel.title=@"Choose Messages Folder"; panel.prompt=@"Connect";
    panel.message=@"Open ~/Library/Messages and click Connect. You can also choose a local folder containing a copy of chat.db.";
    panel.directoryURL=[self defaultMessagesFolder];
    [panel beginSheetModalForWindow:_window completionHandler:^(NSModalResponse result){
        if (result==NSModalResponseCancel || account!=self->_active || self->_locked ||
            generation!=self->_lockGeneration || !self->_cover.hidden) return;
        NSURL *folder=result==NSModalResponseOK ? panel.URL : nil;
        if (!folder.isFileURL) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (generation!=self->_lockGeneration) return;
                [self messagesFolderError:@"Couldn’t open the folder picker"
                    detail:@"Try again to choose your Messages folder. Nothing was connected."
                    account:account options:options];
            });
            return;
        }
        [self connectMessagesFolder:folder account:account options:options automatic:NO];
    }];
}
- (void)connectMessagesFolder:(NSURL *)folder account:(MWAccount *)account options:(NSDictionary *)options automatic:(BOOL)automatic {
    if (_demo || _locked || !_cover.hidden || account!=_active || !_active.uid.length) return;
    NSUInteger generation=_lockGeneration;
    BOOL contacts=[options[@"contacts"] boolValue];
    dispatch_async(MWSourcesQueue(),^{
        NSError *error=nil;
        NSURL *db=[folder URLByAppendingPathComponent:@"chat.db" isDirectory:NO];
        BOOL reachable=[db checkResourceIsReachableAndReturnError:&error];
        NSData *bookmark=reachable ? [folder bookmarkDataWithOptions:NSURLBookmarkCreationMinimalBookmark includingResourceValuesForKeys:nil relativeToURL:nil error:&error] : nil;
        NSArray *addresses=bookmark ? [[[MWAppleReader alloc] initWithURL:db] directHandles:&error] : nil;
        dispatch_async(dispatch_get_main_queue(),^{
            if (self->_active!=account || self->_locked || generation!=self->_lockGeneration || !self->_cover.hidden) return;
            if (!addresses) {
                NSString *detail=automatic ?
                    @"macOS couldn’t open the Messages folder automatically. Choose the folder to confirm access, or choose a readable copy containing chat.db." :
                    @"Choose a readable local copy or review Privacy & Security → Full Disk Access for macWhatsApp. That permission also covers unrelated files. Reopen the app after a permission change.";
                if ([error.domain isEqual:NSCocoaErrorDomain] &&
                    (error.code==NSFileReadNoSuchFileError || error.code==NSFileNoSuchFileError))
                    detail=automatic ?
                        @"No local Messages history was found. Open Messages on this Mac to sync it, or choose a folder containing a copy of chat.db." :
                        @"This folder doesn’t contain chat.db. Press ⇧⌘G in the picker, enter ~/Library/Messages and click Connect.";
                else if ([error.domain isEqual:@"org.macWhatsApp.native.Messages"] &&
                    ![@[@(SQLITE_CANTOPEN), @(SQLITE_PERM), @(SQLITE_AUTH)] containsObject:@(error.code & 255)])
                    detail=error.localizedDescription;
                [self messagesFolderError:@"Couldn’t read Messages history" detail:detail account:account options:options];
                return;
            }
            void (^connect)(void)=^{
                if (self->_active!=account || self->_locked || generation!=self->_lockGeneration || !self->_cover.hidden) return;
                BOOL allowed=contacts && [CNContactStore authorizationStatusForEntityType:CNEntityTypeContacts]==CNAuthorizationStatusAuthorized;
                NSMutableDictionary *connection=options.mutableCopy;
                connection[@"folder"]=bookmark;
                [Prefs setObject:connection forKey:MWHistoryKey(account.uid)];
                [self resetMessagesSession]; [self render]; self->_messagesSession.announce=YES;
                [self toast:contacts&&!allowed ? @"Contacts unavailable. Matching phone numbers only." : @"Messages connected. Replies still go through WhatsApp."];
            };
            if (contacts && [CNContactStore authorizationStatusForEntityType:CNEntityTypeContacts]==CNAuthorizationStatusNotDetermined) {
                [[CNContactStore new] requestAccessForEntityType:CNEntityTypeContacts completionHandler:^(BOOL granted,NSError *err) {
                    dispatch_async(dispatch_get_main_queue(),connect);
                }];
            } else connect();
        });
    });
}
- (void)messagesHistory:(id)sender {
    if (_demo || _locked || !_cover.hidden || _window.attachedSheet || !_active.uid) return;
    MWAccount *account=_active;
    NSString *key=MWHistoryKey(account.uid);
    NSDictionary *config=[Prefs dictionaryForKey:key];
    NSAlert *alert=[NSAlert new];
    alert.messageText=config ? @"Messages history is connected" : @"Show Messages alongside WhatsApp?";
    alert.informativeText=config ?
        @"Matching one-to-one messages appear together. Review matches in Chats → Messages Addresses. Disconnecting removes your links and leaves both histories intact." :
        @"macWhatsApp will find your Messages history on this Mac and show one-to-one conversations together. Messages history is read-only. Replies go through WhatsApp.";
    NSButton *contacts=[NSButton checkboxWithTitle:@"Use Contacts to match email addresses and other numbers" target:nil action:nil];
    contacts.state=(!config || [config[@"contacts"] boolValue]) ? NSControlStateValueOn : NSControlStateValueOff;
    NSButton *pair=[NSButton checkboxWithTitle:@"Automatically link additional matching addresses" target:nil action:nil];
    pair.state=MWAutoPair(config) ? NSControlStateValueOn : NSControlStateValueOff;
    pair.toolTip=@"Includes unique full names and matching local numbers. Shared or conflicting addresses stay separate.";
    [contacts sizeToFit]; [pair sizeToFit];
    CGFloat height=NSHeight(pair.frame)+7;
    NSView *choices=[[NSView alloc] initWithFrame:NSMakeRect(0,0,MAX(NSWidth(contacts.frame),NSWidth(pair.frame)),height+NSHeight(contacts.frame))];
    [contacts setFrameOrigin:NSMakePoint(0,height)];
    [pair setFrameOrigin:NSZeroPoint];
    [choices addSubview:contacts]; [choices addSubview:pair];
    alert.accessoryView=choices;
    [alert addButtonWithTitle:config ? @"Apply & Refresh" : @"Connect"];
    [alert addButtonWithTitle:@"Cancel"];
    [alert addButtonWithTitle:config ? @"Disconnect" : @"Choose Folder…"];
    [alert beginSheetModalForWindow:_window completionHandler:^(NSModalResponse response){
        if (account!=self->_active || self->_locked || !self->_cover.hidden) return;
        BOOL use=contacts.state==NSControlStateValueOn;
        NSDictionary *options=@{@"contacts":@(use),@"autoPair":@(pair.state==NSControlStateValueOn)};
        if (!config) {
            if (response==NSAlertFirstButtonReturn)
                [self connectMessagesFolder:[self defaultMessagesFolder] account:account options:options automatic:YES];
            else if (response==NSAlertThirdButtonReturn)
                [self requestMessagesFolder:account options:options];
            return;
        }
        if (response==NSAlertThirdButtonReturn) {
            [Prefs removeObjectForKey:key]; [self resetMessagesSession]; [self render];
            [self toast:@"Messages disconnected."];
        } else if (response==NSAlertFirstButtonReturn) {
            void (^apply)(void)=^{
                if (account!=self->_active || self->_locked || !self->_cover.hidden) return;
                NSMutableDictionary *updated=config.mutableCopy;
                [updated addEntriesFromDictionary:options];
                [Prefs setObject:updated forKey:key]; [self resetMessagesSession]; [self render];
                self->_messagesSession.announce=YES;
            };
            if (use && [CNContactStore authorizationStatusForEntityType:CNEntityTypeContacts]==CNAuthorizationStatusNotDetermined)
                [[CNContactStore new] requestAccessForEntityType:CNEntityTypeContacts completionHandler:^(BOOL granted,NSError *err){
                    dispatch_async(dispatch_get_main_queue(),apply);
                }];
            else apply();
        }
    }];
}
@end
