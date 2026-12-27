#import "MWSpotlight.h"
#import "MWSpotlightSources.h"
#import "MWLinkedChats.h"
#import "MWLocalization.h"
#import <CoreSpotlight/CoreSpotlight.h>
#import <Contacts/Contacts.h>

// Consent applies only to this local account and its current linked identity.
// Keep a removal marker until Core Spotlight acknowledges the purge, including
// when macOS terminates the app during a lock or an opt-out.
static NSString *const Enabled=@"SpotlightHistoryOwner";
static NSString *const Removal=@"SpotlightRemovalPending";

@interface MWSpotlightSession : NSObject
@property MWSpotlight *writer;
@property MWSpotlightSources *sources;
@property NSString *owner, *status;
@property NSDictionary *lookup, *marks;
@property NSMutableDictionary<NSString *,NSNumber *> *dirty, *activity;
@property NSTimer *flush, *monitor;
@property id contacts;
@property (atomic) BOOL cancelled;
@property BOOL checking, failed;
@end
@implementation MWSpotlightSession
- (instancetype)init {
    if ((self=[super init])) {
        _dirty=[NSMutableDictionary dictionary]; _activity=[NSMutableDictionary dictionary];
    }
    return self;
}
// Zero requires a replacement. A positive value requests an append from
// the earliest affected second and never supersedes a pending replacement.
- (void)changed:(NSString *)chat since:(int64_t)since {
    NSNumber *old=_dirty[chat];
    _dirty[chat]=@(old ? MIN(old.longLongValue,since) : since);
}
- (void)stop {
    self.cancelled=YES;
    [_flush invalidate]; [_monitor invalidate];
    if (_contacts) [NSNotificationCenter.defaultCenter removeObserver:_contacts];
    [_writer cancel];
}
@end

static BOOL Eligible(MWStore *store, NSString *jid) {
    return [store visible:jid] && ![store.chats[jid][@"locked"] boolValue] &&
        [store.chats[jid][@"ephemeral_expiration"] longLongValue]<=0;
}

// Never surface arbitrary error text or metadata from a private index.
static NSString *RemovalStatus(NSError *error) {
    if ([error.domain isEqual:NSPOSIXErrorDomain] && error.code==ETIMEDOUT)
        return MWL(@"Removal pending · Spotlight timed out");
    NSString *reason=@"Removal pending · Spotlight error {code}";
    if ([error.domain isEqual:CSIndexErrorDomain]) {
        if (error.code==CSIndexErrorCodeRemoteConnectionError) reason=@"Removal pending · Connection failed ({code})";
        if (error.code==CSIndexErrorCodeIndexUnavailableError) reason=@"Removal pending · Index unavailable ({code})";
        if (error.code==CSIndexErrorCodeIndexingUnsupported) reason=@"Removal pending · Unsupported ({code})";
    }
    return MWLFill(reason,@{@"code":@(error.code).stringValue});
}

@implementation MWApp (Spotlight)
- (NSString *)spotlightOwner {
    NSString *account=_store.me[@"id"];
    return account.length && _active.uid.length ? MWLinkID(account,_active.uid) : nil;
}
- (void)refreshSpotlightStatus {
    if (!_spotStatus) return;
    BOOL enabled=!_demo && [[self spotlightOwner] isEqual:[Prefs stringForKey:Enabled]];
    _spotStatus.stringValue=_spotRemovalError ?: (_spotRemoving ? MWL(@"Removing search results…") :
        _spotSession.status ?: (enabled ? MWL(@"Waiting for chat history") : MWL(@"History search is off")));
    _spotStatus.toolTip=_spotStatus.stringValue;
}
- (void)spotlightSettings:(id)sender {
    if (_demo || _locked || !_cover.hidden || !_preferences.visible) return;
    NSString *owner=[self spotlightOwner];
    if (!owner.length) return;
    BOOL on=[owner isEqual:[Prefs stringForKey:Enabled]];
    NSAlert *alert=[NSAlert new];
    alert.messageText=on ? MWL(@"Chat history in Spotlight") : MWL(@"Show chats in Spotlight?");
    alert.informativeText=MWL(@"Spotlight stores a separate copy of message text, contact names and attachment names from this account and its linked histories. Anyone using your Mac login can see matches, even when macWhatsApp is closed. Locked and disappearing chats are excluded. Turning this off removes the index.");
    if (_spotRemovalError) alert.informativeText=[NSString stringWithFormat:@"%@\n%@\n\n%@",_spotRemovalError,
        MWL(@"Old results may still appear in Spotlight. Retry removal to clear them before indexing resumes."),alert.informativeText];
    [alert addButtonWithTitle:MWL(on?@"Turn Off":@"Enable Spotlight")];
    [alert addButtonWithTitle:MWL(@"Cancel")];
    BOOL retry=[Prefs boolForKey:Removal];
    if (retry) [alert addButtonWithTitle:MWL(@"Retry Removal")].enabled=!_spotRemoving;
    else if (on) [alert addButtonWithTitle:MWL(@"Rebuild Index")];
    [alert beginSheetModalForWindow:_preferences completionHandler:^(NSModalResponse response) {
        if (self->_locked || !self->_cover.hidden || ![owner isEqual:[self spotlightOwner]]) return;
        if (response==NSAlertThirdButtonReturn && retry) {
            if ([Prefs boolForKey:Removal]) [self forgetSpotlight];
        } else if (response==NSAlertFirstButtonReturn && on) {
            [Prefs setBool:YES forKey:Removal];
            [Prefs removeObjectForKey:Enabled];
            self->_spotPending=nil;
            [self forgetSpotlight];
        } else if ((response==NSAlertFirstButtonReturn && !on) || (on && response==NSAlertThirdButtonReturn)) {
            if (![MWSpotlight isAvailable]) { [self toast:MWL(@"Spotlight indexing is unavailable on this Mac.")]; return; }
            [Prefs setObject:owner forKey:Enabled];
            [self forgetSpotlight];
        }
        [self refreshSpotlightStatus];
    }];
}
- (void)stopSpotlight {
    [_spotSession stop]; _spotSession=nil;
}
- (void)forgetSpotlight {
    if (_demo || (!_spotSession && ![Prefs objectForKey:Enabled] && ![Prefs objectForKey:Removal])) return;
    [self stopSpotlight];
    if (_spotRemoving) return;
    _spotRemoving=YES;
    _spotRemovalError=nil;
    [Prefs setBool:YES forKey:Removal];
    [self refreshSpotlightStatus];
    if (!_spotWriter) _spotWriter=[MWSpotlight new];
    [_spotWriter purge:^(NSError *failure) {
        self->_spotRemoving=NO;
        if (failure) {
            self->_spotRemovalError=RemovalStatus(failure);
            if (!self->_locked && self->_cover.hidden)
                [self toast:MWL(@"Spotlight removal pending. See Settings → Privacy → Spotlight.")];
        } else {
            [Prefs removeObjectForKey:Removal];
            // Re-evaluate opt-in, active account and lock after the asynchronous
            // removal. Never resume using the previous account's snapshot.
            [self updateSpotlight];
        }
        [self refreshSpotlightStatus];
    }];
}
- (void)rebuildSpotlight {
    if (!_spotSession) return;
    [self forgetSpotlight];
}
- (void)refreshIndexedChats:(MWSpotlightSession *)session {
    if (session!=_spotSession || !session.lookup || !session.dirty.count || session.flush || session.failed) return;
    __weak MWApp *weak=self;
    __weak MWSpotlightSession *pending=session;
    session.flush=[NSTimer scheduledTimerWithTimeInterval:2 repeats:NO block:^(NSTimer *timer) {
        MWApp *app=weak;
        MWSpotlightSession *current=pending;
        if (!app || !current || app->_spotSession!=current) return;
        current.flush=nil;
        NSMutableArray *changes=[NSMutableArray array];
        for (NSString *jid in current.dirty) {
            NSDictionary *source=current.lookup[jid];
            if (!source || !Eligible(app->_store,jid) || !Eligible(app->_store,source[@"primary"])) {
                [app rebuildSpotlight]; return;
            }
            NSMutableDictionary *change=source.mutableCopy;
            change[@"since"]=current.dirty[jid];
            [changes addObject:change];
        }
        [current.dirty removeAllObjects];
        [current.writer refreshChats:changes];
    }];
}
- (void)checkSpotlight:(MWSpotlightSession *)session {
    if (!session || session!=_spotSession || session.checking || !session.sources) return;
    session.checking=YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
        NSDictionary *marks=[session.sources appleRevisions];
        BOOL allowed=[session.sources isCurrent];
        dispatch_async(dispatch_get_main_queue(),^{
            if (session!=self->_spotSession) return;
            session.checking=NO;
            if (!allowed || (!marks && session.marks)) { [self rebuildSpotlight]; return; }
            if (!marks) return;
            for (NSString *key in marks) if (![marks[key] isEqual:session.marks[key]]) [session changed:key since:0];
            session.marks=marks;
            [self refreshIndexedChats:session];
        });
    });
}
- (void)startSpotlight:(MWSpotlightSession *)session {
    if (!session || session!=_spotSession) return;
    MWSpotlightSources *snapshot=[self spotlightSources];
    if (!snapshot) { [self forgetSpotlight]; return; }
    __weak MWApp *weak=self;
    __weak MWSpotlightSession *pending=session;
    session.contacts=[NSNotificationCenter.defaultCenter addObserverForName:CNContactStoreDidChangeNotification
        object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            MWApp *app=weak;
            if (app && app->_spotSession==pending) [app rebuildSpotlight];
        }];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
        if (session.cancelled) return;
        BOOL resolved=[snapshot resolve:^BOOL{ return session.cancelled; }];
        NSMutableDictionary *lookup=[NSMutableDictionary dictionary];
        for (NSDictionary *source in snapshot.chats) lookup[source[@"chat"]]=source;
        NSDictionary *marks=resolved ? [snapshot appleRevisions] : nil;
        dispatch_async(dispatch_get_main_queue(),^{
            MWApp *app=weak;
            if (!app || app->_spotSession!=session || session.cancelled) return;
            if (!resolved) { [app rebuildSpotlight]; return; }
            session.lookup=lookup.copy; session.sources=snapshot; session.marks=marks;
            for (NSString *jid in lookup) {
                if (!Eligible(app->_store,jid)) { [app rebuildSpotlight]; return; }
                session.activity[jid]=lookup[jid][@"stamp"];
            }
            MWEngine *engine=app->_active.engine;
            [session.writer setAuthorization:^BOOL{ return [snapshot isCurrent]; }];
            [session.writer replaceAccount:app->_store.me[@"id"] chats:snapshot.chats
                archive:^NSDictionary *(NSDictionary *request) { return MWClean([engine phoneArchive:request]); }
                apple:^MWAppleHistory *(NSString *chat) { return [snapshot appleForChat:chat]; }
                update:^(NSDictionary *progress) {
                    MWApp *owner=weak;
                    MWSpotlightSession *job=pending;
                    if (!owner || !job || owner->_spotSession!=job) return;
                    job.failed=[progress[@"failed"] boolValue];
                    if (progress[@"removalFailure"]) {
                        [Prefs setBool:YES forKey:Removal];
                        owner->_spotRemovalError=RemovalStatus(progress[@"removalFailure"]);
                        [owner stopSpotlight];
                    } else if (job.failed) job.status=MWL(@"Indexing interrupted · Rebuild Index");
                    else {
                        NSString *value=[NSNumberFormatter localizedStringFromNumber:progress[@"indexed"] numberStyle:NSNumberFormatterDecimalStyle];
                        job.status=[progress[@"done"] boolValue] ? MWLFill(@"Up to date · {n} items in last update",@{@"n":value}) :
                            MWLFill(@"Indexing · {n} items · {c} of {t} chats",@{@"n":value,@"c":[progress[@"chats"] stringValue],@"t":[progress[@"total"] stringValue]});
                    }
                    [owner refreshSpotlightStatus];
                }];
            session.monitor=[NSTimer scheduledTimerWithTimeInterval:60 repeats:YES block:^(NSTimer *timer) {
                [weak checkSpotlight:pending];
            }];
            [app refreshIndexedChats:session]; [app openSpotlightResult];
        });
    });
}
- (void)updateSpotlight {
    if (_demo) return;
    NSString *enabled=[Prefs stringForKey:Enabled];
    BOOL allowed=enabled && !_locked && _cover.hidden && [enabled isEqual:[self spotlightOwner]];
    if (_spotSession && (!allowed || ![_spotSession.owner isEqual:enabled])) [self forgetSpotlight];
    if (!allowed || !_store.chats.count || _spotRemoving || [Prefs boolForKey:Removal]) return;
    if (!_spotSession) {
        if (!_spotWriter) { [self forgetSpotlight]; return; }
        MWSpotlightSession *session=_spotSession=[MWSpotlightSession new];
        session.writer=_spotWriter;
        session.owner=enabled;
        session.status=MWL(@"Preparing chat history…");
        [self refreshSpotlightStatus];
        // Coalesce initial roster bursts before taking the authorized snapshot.
        __weak MWSpotlightSession *pending=session;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,750*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
            [self startSpotlight:pending];
        });
    }
    if (_spotPending && _spotSession.lookup) dispatch_async(dispatch_get_main_queue(),^{ [self openSpotlightResult]; });
}
- (void)spotlightEvent:(NSDictionary *)event {
    MWSpotlightSession *session=_spotSession;
    NSString *type=event[@"type"];
    if ([type isEqual:@"AccountRemoved"] || ([type isEqual:@"Link"] &&
        [@[@"LoggedOut",@"Unlinked"] containsObject:event[@"state"]])) {
        if (!session && ![[self spotlightOwner] isEqual:[Prefs stringForKey:Enabled]]) return;
        [Prefs setBool:YES forKey:Removal];
        [Prefs removeObjectForKey:Enabled]; _spotPending=nil; [self forgetSpotlight]; return;
    }
    if (!session) return;
    if ([type isEqual:@"ChatRemoved"] || [type isEqual:@"ChatCleared"] || [type isEqual:@"BlocklistMapped"]) {
        [self rebuildSpotlight]; return;
    }
    if ([type isEqual:@"Chats"]) {
        if (!session.lookup) return;
        for (NSString *jid in session.lookup) if (!Eligible(_store,jid)) { [self rebuildSpotlight]; return; }
        for (NSString *jid in _store.chats) {
            if (!Eligible(_store,jid)) continue;
            NSDictionary *old=session.lookup[jid];
            if (!old || ![old[@"name"] isEqual:MWName(_store.chats[jid])]) { [self rebuildSpotlight]; return; }
            NSNumber *stamp=_store.chats[jid][@"last_activity"] ?: @0;
            if (![session.activity[jid] isEqual:stamp]) {
                [session changed:jid since:0]; session.activity[jid]=stamp;
            }
        }
    } else {
        NSString *jid=event[@"chat"];
        if (!jid && [event[@"item"] isKindOfClass:NSDictionary.class]) jid=event[@"item"][@"chat"];
        if ([type isEqual:@"ChatUpdated"]) {
            jid=event[@"item"][@"id"];
            if (!jid) return;
            if (!Eligible(_store,jid)) {
                if (!session.lookup || session.lookup[jid]) [self rebuildSpotlight];
                return;
            }
            if (session.lookup && (!session.lookup[jid] || ![session.lookup[jid][@"name"] isEqual:MWName(_store.chats[jid])])) {
                [self rebuildSpotlight]; return;
            }
            NSNumber *stamp=_store.chats[jid][@"last_activity"] ?: @0;
            if ([session.activity[jid] isEqual:stamp]) return;
            session.activity[jid]=stamp;
            [session changed:jid since:stamp.longLongValue];
        } else if (jid && Eligible(_store,jid)) {
            if ([type isEqual:@"Incoming"]) [session changed:jid since:[event[@"message"][@"timestamp"] longLongValue]];
            else if ([@[@"MessageDeleted",@"MessageUpdated",@"AppleChanged"] containsObject:type]) [session changed:jid since:0];
            else return;
        } else return;
    }
    [self refreshIndexedChats:session];
}
- (BOOL)application:(NSApplication *)application willContinueUserActivityWithType:(NSString *)type {
    return !_demo && [type isEqual:CSSearchableItemActionType];
}
- (BOOL)application:(NSApplication *)application continueUserActivity:(NSUserActivity *)activity
 restorationHandler:(void (^)(NSArray<id<NSUserActivityRestoring>> *))restore {
    if (![self application:application willContinueUserActivityWithType:activity.activityType]) return NO;
    NSString *identifier=activity.userInfo[CSSearchableItemActivityIdentifier];
    if (![identifier isKindOfClass:NSString.class] || identifier.length>4096 || ![Prefs stringForKey:Enabled]) return NO;
    _spotPending=identifier.copy;
    [self showMain:nil]; [self updateSpotlight];
    return YES;
}
- (void)openSpotlightResult {
    if (!_spotPending || !_spotSession.lookup || _locked || !_cover.hidden) return;
    NSDictionary *hit=[MWSpotlight decodeIdentifier:_spotPending account:_store.me[@"id"]];
    NSString *source=hit[@"chat"], *primary=hit[@"primary"];
    if (!hit || ![_spotSession.lookup[source][@"primary"] isEqual:primary] ||
        !Eligible(_store,source) || !Eligible(_store,primary)) { _spotPending=nil; return; }
    if (![_store.selection isEqual:primary]) [self showChat:primary message:nil];
    if ([self resolvingHistoryLinks]) return;
    _spotPending=nil;
    if (([hit[@"apple"] boolValue] && ![self appleHistory]) ||
        (![source isEqual:primary] && ![[self linkedWhatsAppChats:primary] containsObject:source])) return;
    [self showSharedMessage:hit[@"id"] source:source primary:primary timestamp:[hit[@"timestamp"] longLongValue]];
}
@end
