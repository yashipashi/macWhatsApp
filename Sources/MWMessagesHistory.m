#import "MWLinkedChats.h"
#import "MWAppleContacts.h"
#import "MWEmailSuggestions.h"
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
NSString *MWHistoryKey(NSString *uid) { return [uid stringByAppendingString:@".MessagesHistory"]; }
static NSString *MWAddressID(NSString *text) {
    NSData *data=[text dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes,(CC_LONG)data.length,digest);
    return [[NSData dataWithBytes:digest length:sizeof(digest)] base64EncodedStringWithOptions:0];
}
NSString *MWAddressKey(NSString *jid) { return MWAddressID([@"chat/" stringByAppendingString:jid]); }
NSString *MWDecision(NSString *jid,NSString *handle) {
    return MWAddressID([NSString stringWithFormat:@"address/%@/%@",jid,handle]);
}
// Absence of the preference is intentional. Existing connections should
// get the same default as new ones without rewriting prior address choices.
BOOL MWAutoPair(NSDictionary *config) {
    return !config[@"autoPair"] || [config[@"autoPair"] boolValue];
}
NSDictionary *MWMatchedAddresses(NSDictionary *raw, BOOL enabled, NSString *name, NSArray *otherNames) {
    NSArray *additional=raw[@"automatic"];
    if (!enabled) {
        // A verified phone still identifies its own Messages thread. Other
        // numbers and emails on that card require a manual choice.
        NSMutableOrderedSet *suggestions=[NSMutableOrderedSet orderedSetWithArray:raw[@"suggested"]];
        [suggestions addObjectsFromArray:raw[@"matched"]];
        [suggestions removeObjectsInArray:raw[@"primary"]];
        NSMutableDictionary *result=raw.mutableCopy;
        result[@"matched"]=raw[@"primary"];
        result[@"suggested"]=suggestions.array;
        return result.copy;
    }
    if (!additional.count) return raw;
    // A unique Contacts card can still be ambiguous if two WhatsApp
    // conversations have that name. Leave the extra addresses for review.
    NSString *key=[MWAppleContacts normalizedName:name];
    if (key.length) for (NSString *other in otherNames)
        if ([key isEqual:[MWAppleContacts normalizedName:other]]) return raw;
    NSMutableOrderedSet *matched=[NSMutableOrderedSet orderedSetWithArray:raw[@"matched"]];
    [matched addObjectsFromArray:additional];
    NSMutableArray *remaining=[raw[@"suggested"] mutableCopy];
    [remaining removeObjectsInArray:additional];
    NSMutableDictionary *result=raw.mutableCopy;
    result[@"matched"]=matched.array;
    result[@"suggested"]=remaining.copy;
    return result.copy;
}
NSArray *MWIncluded(NSString *jid,NSArray *handles,NSArray *matched,NSDictionary *decisions) {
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

// One explicit Link Histories action can span several Contacts snapshots.
@interface MWHistoryReview : NSObject
@property NSUInteger lockGeneration;
@property BOOL awaitingPermission;
@end
@implementation MWHistoryReview
@end

@interface MWMessagesSession : NSObject
@property NSString *uid, *jid, *phone, *name, *owner;
@property MWTimeline *timeline;
@property MWAppleHistory *history;
@property NSArray *handles, *included, *stamp, *related;
@property BOOL cardsFailed;
@property MWAppleContacts *index;
@property NSDictionary *match, *config, *whatsAppMatch;
@property NSUInteger rosterRevision, rosterCount;
@property BOOL whatsAppOnly;
@property NSURL *folder;
@property NSTimer *timer;
@property BOOL accessing, busy, pendingOlder, failed, ready, announce, contactsAuthorized;
@property MWHistoryReview *review;
@property (readonly) BOOL showPicker;
@property NSUInteger generation;
@property NSTimeInterval lastMediaCheck, lastRead, retryAfter;
@property id contactObserver, reviewEndObserver;
@end
@implementation MWMessagesSession
- (BOOL)showPicker { return _review && !_review.awaitingPermission; }
- (void)dealloc {
    [_timer invalidate];
    if (_accessing) [_folder stopAccessingSecurityScopedResource];
    if (_contactObserver) [NSNotificationCenter.defaultCenter removeObserver:_contactObserver];
    if (_reviewEndObserver) [NSNotificationCenter.defaultCenter removeObserver:_reviewEndObserver];
}
@end

@interface MWApp (ApplePrivate)
- (void)loadMessagesSession:(MWMessagesSession *)s older:(BOOL)older poll:(BOOL)poll;
- (void)reviewAddresses:(MWMessagesSession *)s;
- (void)refreshHistoryContacts:(MWMessagesSession *)s;
- (void)chooseMessagesFolder:(MWAccount *)account options:(NSDictionary *)options;
@end

@implementation MWApp (MessagesHistory)
- (CNAuthorizationStatus)historyContactsStatus {
    return [CNContactStore authorizationStatusForEntityType:CNEntityTypeContacts];
}
- (void)requestHistoryContactsAccess:(void (^)(BOOL,NSError *))completion {
    [[CNContactStore new] requestAccessForEntityType:CNEntityTypeContacts completionHandler:completion];
}
- (NSArray *)historyContactCards { return [MWAppleContacts loadCards:NULL]; }

- (void)resetMessagesSession {
    if (_messagesSession) {
        _messagesSession.generation++;
        [_messagesSession.timer invalidate];
        _messagesSession=nil;
        _linkedChatCache=nil;
    }
}
- (BOOL)currentMessagesSession:(MWMessagesSession *)s {
    return s && s==_messagesSession && !_demo && !_locked && _cover.hidden &&
        [s.uid isEqual:_active.uid] && [s.owner isEqual:(_store.me[@"id"] ?: @"")] &&
        [s.jid isEqual:_store.selection] && [_store visible:s.jid] &&
        [_store.chats[s.jid][@"kind"] isEqual:@"direct"];
}
- (NSArray *)matchedWhatsAppChats:(NSString *)primary {
    MWMessagesSession *s=_messagesSession;
    if (![self currentMessagesSession:s] || ![s.jid isEqual:primary]) return @[];
    return s.whatsAppMatch[@"matched"] ?: @[];
}
- (BOOL)resolvingHistoryLinks {
    MWMessagesSession *s=_messagesSession;
    return [self currentMessagesSession:s] && !s.ready && !s.failed;
}
- (MWAppleHistory *)appleHistory {
    MWMessagesSession *s=_messagesSession;
    return s.ready && [self currentMessagesSession:s] ? s.history : nil;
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
    if (![self currentMessagesSession:s] || s.busy || (older && !s.ready)) return;
    s.busy=YES;
    NSUInteger token=++s.generation;
    NSString *jid=s.jid,*phone=s.phone,*name=s.name;
    NSDictionary *config=s.config,*match=s.match;
    NSURL *folder=s.folder;
    NSArray *handles=s.handles,*included=s.included,*stamp=s.stamp;
    MWAppleContacts *index=s.index;
    // Contacts, Messages handles and WhatsApp matches use one immutable
    // index. Snapshot chat identities only when a match needs recomputing.
    NSUInteger rosterRevision=_store.nameRevision, rosterCount=_store.chats.count;
    BOOL rosterChanged=rosterRevision!=s.rosterRevision || rosterCount!=s.rosterCount;
    BOOL needRoster=!older && (!poll || rosterChanged || !s.whatsAppMatch || !index);
    NSDictionary *roster=needRoster ? [self whatsAppCandidatesForChat:jid] : nil;
    NSString *savedName=roster ? [_store savedNameForDirectChat:jid] : nil;
    NSDictionary *previousMatch=s.whatsAppMatch;
    BOOL only=s.whatsAppOnly;
    NSMutableDictionary *otherNames=[NSMutableDictionary dictionary];
    if (!older && s.contactsAuthorized && MWAutoPair(config)) {
        for (NSDictionary *chat in _store.chats.allValues) {
            if ([chat[@"kind"] isEqual:@"direct"] && ![chat[@"id"] isEqual:jid] && [chat[@"name"] length])
                otherNames[chat[@"id"]]=chat[@"name"];
        }
    }
    NSDictionary *before=older ? s.timeline.apple.firstObject : nil;
    // Downloads can finish without an accompanying chat.db write. Check
    // only the visible rows and never do file I/O on the AppKit thread.
    NSArray *visible=nil;
    NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
    // Size and modification times are a fast hint, not a transaction ID.
    // Recheck the open chat periodically even when the WAL stamp is unchanged.
    BOOL recheck=now-s.lastRead>=30;
    if (poll && now-s.lastMediaCheck>=5) {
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
        NSURL *base=only ? nil : folder ?: [NSURL URLByResolvingBookmarkData:config[@"folder"]
            options:NSURLBookmarkResolutionWithoutUI | NSURLBookmarkResolutionWithoutMounting
            relativeToURL:nil bookmarkDataIsStale:NULL error:&error];
        if (!folder && base) {
            s.folder=base;
            s.accessing=[base startAccessingSecurityScopedResource];
        }
        NSURL *url=[base URLByAppendingPathComponent:@"chat.db"];
        NSArray *revision=url ? MWModification(url) : nil;
        if (poll && !needRoster && !recheck && revision.count && [stamp isEqual:revision]) {
            BOOL refresh=NO;
            for (NSDictionary *row in visible) {
                if (MWAppleAttachmentNeedsRefresh(row)) {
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
        NSArray *all=older ? handles : only ? @[] : [reader directHandles:&error];
        BOOL useContacts=s.contactsAuthorized;
        MWAppleContacts *matcher=index;
        // Reuse the immutable index for the next page. An address change
        // invalidates it. A new card must never inherit a previous match.
        BOOL cardsFailed=NO;
        if (!older && (!matcher || (all && ![all isEqual:handles]))) {
            NSArray *cards=useContacts ? [weak historyContactCards] : nil;
            cardsFailed=useContacts && !cards;
            matcher=[[MWAppleContacts alloc] initWithCards:cards ?: @[] handles:all ?: @[]];
        }
        NSDictionary *wa=roster ? [matcher whatsAppMatchesForPhone:phone name:name savedName:savedName chats:roster] : previousMatch;
        // A known former number is not a second person with the same name.
        // Unconfirmed lookalikes still block name-only Messages pairing.
        [otherNames removeObjectsForKeys:wa[@"matched"] ?: @[]];
        if (roster && !MWAutoPair(config)) {
            wa=@{@"matched":@[],@"suggested":[wa[@"matched"] arrayByAddingObjectsFromArray:wa[@"suggested"]]};
        }
        NSDictionary *decisions=config[MWAddressKey(jid)];
        // Resolve only positive user decisions in the currently visible
        // direct threads. No inferred or excluded link becomes evidence.
        NSArray *confirmed=older ? @[] : MWIncluded(jid,all,@[],decisions);
        NSDictionary *candidates=older ? match :
            MWMatchedAddresses([matcher matchPhone:phone name:name confirmedHandles:confirmed],
                               MWAutoPair(config),name,otherNames.allValues);
        NSArray *links=older ? included : MWIncluded(jid,all,candidates[@"matched"],decisions);
        NSArray *related=!older && (![links isEqual:included] || ![all isEqual:handles] || !s.related) ?
            MWRelatedEmailHandles(all,links) : s.related;
        NSUInteger limit=requested;
        NSArray *page=only ? @[] : all ? [reader messagesForHandles:links chat:jid before:before limit:limit+1 error:&error] : nil;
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
        BOOL sameHandles=[links isEqual:included];
        BOOL unchanged=poll && [previousMatch isEqual:wa] && sameHandles && more==previousMore && [previousPage isEqual:page];
        dispatch_async(dispatch_get_main_queue(),^{
            MWApp *app=weak;
            if (s.generation!=token || ![app currentMessagesSession:s]) return;
            if (!older) {
                // A new phone mapping or lock can arrive while SQLite is
                // reading. Never publish matches from an outdated roster.
                if (rosterRevision!=app->_store.nameRevision || rosterCount!=app->_store.chats.count) {
                    s.busy=NO;
                    [app loadMessagesSession:s older:NO poll:s.ready];
                    return;
                }
                s.cardsFailed=cardsFailed;
                s.related=related;
                s.whatsAppMatch=wa;
                s.rosterRevision=rosterRevision;
                s.rosterCount=rosterCount;
                if (!page && ![previousMatch isEqual:wa] && [app canLinkChat:jid]) [app render];
            }
            if (!page && (error.code==SQLITE_BUSY || error.code==SQLITE_LOCKED)) {
                // The local WhatsApp archive is independent of chat.db.
                if (s.showPicker && !s.ready && [app canLinkChat:jid]) [app reviewAddresses:s];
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
                // Drop potentially inaccessible data immediately. Resolve the
                // same bookmark again on the next visible poll. Back off and
                // avoid repeating the notice while the store stays unavailable.
                if (s.accessing) [s.folder stopAccessingSecurityScopedResource];
                s.accessing=NO; s.folder=nil;
                if (s.failed) { s.retryAfter=NSProcessInfo.processInfo.systemUptime+30; return; }
                s.failed=YES; s.ready=NO; s.stamp=nil; s.timeline=[MWTimeline new];
                s.index=nil; s.handles=nil; s.included=nil; s.match=nil; s.history=nil;
                [app render];
                if (s.showPicker) [app reviewAddresses:s];
                else [app toast:@"Can’t read chat.db. Check the folder in File → Messages History…"];
                return;
            }
            s.failed=NO; s.retryAfter=0;
            // A new identity invalidates outstanding jumps when participants
            // change. Ordinary polls must leave the user's reading place alone.
            if (!sameHandles) s.history=links.count ? [[MWAppleHistory alloc] initWithReader:reader handles:links chat:jid] : nil;
            // Don't cache a temporary Contacts failure as an empty address book.
            s.handles=all; s.index=cardsFailed ? nil : matcher; s.match=candidates; s.included=links;
            if (!older) { s.stamp=revision; s.lastRead=now; }
            if (older) s.pendingOlder=NO;
            if (!unchanged) [s.timeline setPage:page older:older more:more];
            [app finishMessagesRead:s];
            if (unchanged) {
                if (s.showPicker) [app reviewAddresses:s];
                return;
            }
            BOOL first=!s.ready; s.ready=YES;
            if (poll && !older && !first) {
                NSDictionary *change=@{@"type":@"AppleChanged",@"chat":jid};
                if (app->_spotSession) [app spotlightEvent:change];
                if (app->_chatScan) [app invalidateChatSearchForEvent:change];
            }
            BOOL atEnd=first && !app->_active.pendingMessage && [app->_transcript atBottom];
            [app render];
            if (atEnd && [app currentMessagesSession:s]) [app->_transcript scrollToBottom];
            if (s.showPicker) [app reviewAddresses:s];
            else if (!only && first && (s.announce || (!links.count && [candidates[@"suggested"] count]))) {
                if ([candidates[@"suggested"] count]) [app toast:@"Possible match. Choose Chats → Link Histories… to review."];
                else if (!links.count) [app toast:@"No automatic match. Use Chats → Link Histories… to link one."];
                else if (!page.count) [app toast:@"No Messages history for the linked addresses."];
            }
        });
    }});
}
- (void)refreshHistoryAfterSheet:(MWMessagesSession *)s {
    if (s.reviewEndObserver) return;
    __weak MWApp *owner=self;
    __weak MWMessagesSession *session=s;
    s.reviewEndObserver=[NSNotificationCenter.defaultCenter addObserverForName:NSWindowDidEndSheetNotification
        object:_window queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            dispatch_async(dispatch_get_main_queue(),^{ [owner refreshHistoryContacts:session]; });
        }];
}
- (void)refreshHistoryContacts:(MWMessagesSession *)s {
    if (![self currentMessagesSession:s]) return;
    BOOL allowed=[s.config[@"contacts"] boolValue] && [self historyContactsStatus]==CNAuthorizationStatusAuthorized;
    if (allowed==s.contactsAuthorized && [_window.attachedSheet isKindOfClass:MWAddressPicker.class]) {
        // A late store notification must not close the freshly opened sheet
        // or discard edits. Refresh after dismissal unless access changed.
        [self refreshHistoryAfterSheet:s];
        return;
    }
    if (allowed!=s.contactsAuthorized && _sidebarLinks) [self resetSidebarLinks];
    MWHistoryReview *review=s.review;
    [self resetMessagesSession];
    [self render];
    MWMessagesSession *next=_messagesSession;
    if (review && review.lockGeneration==_lockGeneration && [self currentMessagesSession:next] &&
        [next.uid isEqual:s.uid] && [next.owner isEqual:s.owner] && [next.jid isEqual:s.jid] &&
        [next.phone isEqual:s.phone]) {
        next.review=review;
        if (next.showPicker) [self reviewAddresses:next];
    }
}
- (void)pollMessagesHistory {
    MWMessagesSession *s=_messagesSession;
    // Messages may have keyboard focus while both windows are visible.
    if (![self currentMessagesSession:s] || !_window.visible || _window.miniaturized ||
        _locked) return;
    BOOL allowed=[s.config[@"contacts"] boolValue] && [self historyContactsStatus]==CNAuthorizationStatusAuthorized;
    if (s.contactsAuthorized!=allowed) {
        [self refreshHistoryContacts:s]; return;
    }
    if (s.retryAfter>NSProcessInfo.processInfo.systemUptime) return;
    if (_yearHistory) [self refreshYearAttachments];
    if (s.whatsAppOnly && s.ready && s.index && s.rosterRevision==_store.nameRevision &&
        s.rosterCount==_store.chats.count) return;
    [self loadMessagesSession:s older:NO poll:s.ready];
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
    NSString *owner=_store.me[@"id"] ?: @"";
    BOOL sameChat=[s.uid isEqual:_active.uid] && [s.owner isEqual:owner] && [s.jid isEqual:jid] && [s.phone isEqual:phone];
    if (!sameChat || ![s.name isEqual:name]) {
        // A direct chat switch can share a contact index but never shares messages,
        // suggestions, page cursors or decisions for another conversation.
        NSDictionary *config=[Prefs dictionaryForKey:MWHistoryKey(_active.uid)] ?: @{@"contacts":@YES};
        BOOL only=![config[@"folder"] isKindOfClass:NSData.class];
        BOOL useCards=[config[@"contacts"] boolValue] && [self historyContactsStatus]==CNAuthorizationStatusAuthorized;
        BOOL reuse=[s.uid isEqual:_active.uid] && [s.config isEqual:config] && s.contactsAuthorized==useCards;
        MWHistoryReview *review=sameChat ? s.review : nil;
        MWAppleContacts *cached=reuse ? s.index : nil;
        NSArray *addresses=reuse ? s.handles : nil;
        [self resetMessagesSession];
        if (only && ![self canLinkChat:jid]) return whatsapp;
        _messagesSession=s=[MWMessagesSession new];
        s.review=review;
        s.whatsAppOnly=only; s.owner=owner;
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
                    [weak refreshHistoryContacts:session];
                }];
        }
        [self loadMessagesSession:s older:NO poll:NO];
    } else if (s.ready && !s.busy && (s.rosterRevision!=_store.nameRevision || s.rosterCount!=_store.chats.count)) {
        [self loadMessagesSession:s older:NO poll:YES];
    }
    if (!s.timeline || !s.ready || s.whatsAppOnly) return whatsapp;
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
- (NSString *)contactsHintForSession:(MWMessagesSession *)s {
    if (![s.config[@"contacts"] boolValue]) return @"Contacts matching is off. Enable it in File → Messages History…";
    if (!s.contactsAuthorized) {
        CNAuthorizationStatus status=[self historyContactsStatus];
        if (status==CNAuthorizationStatusNotDetermined) return @"Contacts access is pending. Use File → Messages History… to enable it.";
        if (status==CNAuthorizationStatusRestricted) return @"This Mac restricts access to Contacts.";
        return @"Allow macWhatsApp in System Settings → Privacy & Security → Contacts.";
    }
    if (s.cardsFailed) return @"Couldn’t read Contacts. Use File → Messages History… to refresh.";
    if (!MWAutoPair(s.config)) return @"Automatic linking is off. Select individual histories or enable it in File → Messages History…";
    NSString *state=s.match[@"cardState"];
    if ([state isEqual:@"empty"]) return @"Contacts returned no usable addresses. Check access in System Settings.";
    if ([state isEqual:@"ambiguous"]) return @"Several contacts match. Select a known address and save to identify the right card.";
    if ([state isEqual:@"confirmed"]) return @"Matched through an address you selected in this chat.";
    if ([state isEqual:@"missing"]) return @"No matching contact found. Select a known address to help match this person.";
    if ([state isEqual:@"uncertain"]) return @"Possible contact found. Review the suggested addresses before linking.";
    return @"Using Contacts to match phone numbers and email addresses.";
}
- (void)reviewAddresses:(MWMessagesSession *)s {
    if (![self currentMessagesSession:s] || !s.showPicker) return;
    // AppKit may still be dismissing the permission sheet on callback.
    if (_window.attachedSheet) { [self refreshHistoryAfterSheet:s]; return; }
    if (s.review.lockGeneration!=_lockGeneration || ![self canReviewHistories]) { s.review=nil; return; }
    if (!s.ready && !s.failed && !(s.whatsAppMatch && [self canLinkChat:s.jid])) return;
    s.review=nil;
    NSDictionary *messages=s.whatsAppOnly || !s.ready ? nil :
        @{@"handles":s.handles ?: @[],@"matched":s.match[@"matched"] ?: @[],@"suggested":s.match[@"suggested"] ?: @[],
          @"noHistory":s.match[@"noHistory"] ?: @[],@"included":s.included ?: @[],
          @"related":s.related ?: @[],@"contactsHint":[self contactsHintForSession:s]};
    NSDictionary *whatsApp=[self whatsAppPickerForChat:s.jid matches:s.whatsAppMatch];
    if (!messages && !whatsApp) { [self messagesHistory:nil]; return; }
    if (whatsApp && !messages) {
        NSMutableDictionary *status=whatsApp.mutableCopy;
        status[@"contactsHint"]=[self contactsHintForSession:s];
        if (!s.whatsAppOnly) status[@"messagesHint"]=s.failed ? @"Messages is unavailable. Check File → Messages History…" :
            @"Messages is busy. Reopen Link Histories in a moment to include it.";
        whatsApp=status.copy;
    }
    NSMutableDictionary *mappings=[NSMutableDictionary dictionary];
    for (NSString *jid in whatsApp[@"labels"])
        if ([jid hasSuffix:@"@lid"]) mappings[jid]=[_store phoneForDirectChat:jid] ?: @"";
    NSUInteger generation=_lockGeneration;
    BOOL (^valid)(void)=^BOOL{
        if (generation!=self->_lockGeneration || ![self currentMessagesSession:s]) return NO;
        if (messages && !s.ready) return NO;
        if (whatsApp && (![self canLinkChat:s.jid] ||
            ![s.phone isEqual:([self->_store phoneForDirectChat:s.jid] ?: @"")])) return NO;
        for (NSString *other in whatsApp[@"labels"]) {
            if (![self canLinkChat:other]) return NO;
            if (mappings[other] && ![mappings[other] isEqual:([self->_store phoneForDirectChat:other] ?: @"")]) return NO;
        }
        return YES;
    };
    [MWAddressPicker presentIn:_window contact:whatsApp[@"title"] ?: s.name messages:messages whatsApp:whatsApp
        completion:^(NSArray *chosen, NSArray *chats) {
        if (!valid()) return;
        // Compare against the displayed snapshot. A new handle discovered
        // while the sheet was open must not be recorded as an exclusion.
        if (messages) {
            NSMutableDictionary *config=[[Prefs dictionaryForKey:MWHistoryKey(s.uid)] mutableCopy];
            if (!config[@"folder"]) return;
            NSString *key=MWAddressKey(s.jid);
            NSMutableDictionary *choices=[config[key] mutableCopy] ?: [NSMutableDictionary new];
            NSSet *selected=[NSSet setWithArray:chosen], *old=[NSSet setWithArray:messages[@"included"]];
            for (NSString *handle in messages[@"handles"]) {
                BOOL include=[selected containsObject:handle];
                if (include!=[old containsObject:handle]) choices[MWDecision(s.jid,handle)]=@(include);
            }
            config[key]=choices;
            [Prefs setObject:config forKey:MWHistoryKey(s.uid)];
        }
        if (self->_sidebarLinks) [self resetSidebarLinks];
        if (self->_spotSession) [self forgetSpotlight];
        if (whatsApp) [self recordLinkedChatChoices:chats previous:whatsApp[@"included"] forChat:s.jid];
        [self resetMessagesSession]; [self render];
    }];
    MWAddressPicker *sheet=(id)_window.attachedSheet;
    if ([sheet isKindOfClass:MWAddressPicker.class]) sheet.canRemainOpen=valid;
}
- (BOOL)canReviewHistories {
    NSString *jid=_store.selection;
    if (_demo || _locked || !_cover.hidden || !_active.uid.length || _window.attachedSheet ||
        !jid || [jid hasSuffix:@"@bot"] || [jid isEqual:_store.me[@"id"]] || [jid isEqual:_store.me[@"lid"]] ||
        ![_store visible:jid] || ![_store.chats[jid][@"kind"] isEqual:@"direct"]) return NO;
    return [self canLinkChat:jid] || [[Prefs dictionaryForKey:MWHistoryKey(_active.uid)][@"folder"] isKindOfClass:NSData.class];
}
- (void)messagesAddresses:(id)sender {
    if (![self canReviewHistories]) return;
    if (!_messagesSession) [self render];
    MWMessagesSession *session=_messagesSession;
    if (![self currentMessagesSession:session]) return;
    if (session.review && session.review.lockGeneration==_lockGeneration) return;
    MWHistoryReview *review=[MWHistoryReview new];
    review.lockGeneration=_lockGeneration;
    session.review=review;
    // A newly signed copy may not have a decision yet. Only request access
    // on explicit review when Contacts matching is enabled, never on a timer.
    if ([session.config[@"contacts"] boolValue] &&
        [self historyContactsStatus]==CNAuthorizationStatusNotDetermined) {
        review.awaitingPermission=YES;
        [self requestHistoryContactsAccess:^(BOOL granted,NSError *error){
            dispatch_async(dispatch_get_main_queue(),^{
                // Activation or a Contacts change can rebuild the session
                // before this callback. Resume only this original request.
                MWMessagesSession *current=self->_messagesSession;
                if (current.review!=review || review.lockGeneration!=self->_lockGeneration) return;
                review.awaitingPermission=NO;
                if (current.contactsAuthorized==([self historyContactsStatus]==CNAuthorizationStatusAuthorized))
                    [self reviewAddresses:current];
                else [self refreshHistoryContacts:current];
            });
        }];
        return;
    }
    [self reviewAddresses:session];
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
                if (self->_sidebarLinks) [self resetSidebarLinks];
                if (self->_spotSession) [self forgetSpotlight];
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
    NSDictionary *optionsSaved=[Prefs dictionaryForKey:key];
    NSDictionary *config=optionsSaved[@"folder"] ? optionsSaved : nil;
    NSAlert *alert=[NSAlert new];
    alert.messageText=!config ? @"Show Messages alongside WhatsApp?" :
        _messagesSession.failed ? @"Messages history is unavailable" : @"Messages history is connected";
    alert.informativeText=config ?
        @"Automatically pair matching Messages and WhatsApp histories. Review both in Chats → Link Histories. Disconnect removes the Messages connection and its address choices. WhatsApp links stay in place." :
        @"Connect to include read-only Messages history from this Mac, or apply these matching settings to WhatsApp alone. Replies always go through WhatsApp.";
    NSButton *contacts=[NSButton checkboxWithTitle:@"Use Contacts to match email addresses and other numbers" target:nil action:nil];
    contacts.state=(!optionsSaved || [optionsSaved[@"contacts"] boolValue]) ? NSControlStateValueOn : NSControlStateValueOff;
    NSButton *pair=[NSButton checkboxWithTitle:@"Automatically link additional matching addresses" target:nil action:nil];
    pair.state=MWAutoPair(optionsSaved) ? NSControlStateValueOn : NSControlStateValueOff;
    pair.toolTip=@"Includes former WhatsApp numbers on the same contact card. Shared or conflicting addresses stay separate.";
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
    if (!config) [alert addButtonWithTitle:@"Apply to WhatsApp Only"];
    [alert beginSheetModalForWindow:_window completionHandler:^(NSModalResponse response){
        if (account!=self->_active || self->_locked || !self->_cover.hidden) return;
        BOOL use=contacts.state==NSControlStateValueOn;
        NSDictionary *options=@{@"contacts":@(use),@"autoPair":@(pair.state==NSControlStateValueOn)};
        if (!config && response==NSAlertFirstButtonReturn) {
            [self connectMessagesFolder:[self defaultMessagesFolder] account:account options:options automatic:YES];
            return;
        }
        if (!config && response==NSAlertThirdButtonReturn) {
            [self requestMessagesFolder:account options:options];
            return;
        }
        BOOL disconnect=config && response==NSAlertThirdButtonReturn;
        BOOL refresh=config && response==NSAlertFirstButtonReturn;
        BOOL whatsAppOnly=!config && response==NSAlertThirdButtonReturn+1;
        if (!disconnect && !refresh && !whatsAppOnly) return;
        void (^apply)(void)=^{
            if (account!=self->_active || self->_locked || !self->_cover.hidden) return;
            NSMutableDictionary *updated=refresh ? config.mutableCopy : [NSMutableDictionary dictionary];
            [updated addEntriesFromDictionary:options];
            if (self->_sidebarLinks) [self resetSidebarLinks];
            if (self->_spotSession) [self forgetSpotlight];
            [Prefs setObject:updated forKey:key]; [self resetMessagesSession]; [self render];
            if (refresh) self->_messagesSession.announce=YES;
            if (disconnect) [self toast:@"Messages disconnected."];
            if (use && !disconnect && [CNContactStore authorizationStatusForEntityType:CNEntityTypeContacts]!=CNAuthorizationStatusAuthorized)
                [self toast:@"Contacts unavailable. Check System Settings → Privacy & Security → Contacts."];
            else if (whatsAppOnly) [self toast:@"WhatsApp matching settings saved."];
        };
        if (use && [CNContactStore authorizationStatusForEntityType:CNEntityTypeContacts]==CNAuthorizationStatusNotDetermined)
            [[CNContactStore new] requestAccessForEntityType:CNEntityTypeContacts completionHandler:^(BOOL granted,NSError *err){
                dispatch_async(dispatch_get_main_queue(),apply);
            }];
        else apply();
    }];
}
@end
