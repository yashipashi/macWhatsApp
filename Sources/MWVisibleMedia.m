#import "MWApp.h"
#import "MWAppleDownloads.h"
#import "MWLocalization.h"
#import <objc/runtime.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>
#import <errno.h>

// The worker owns decryption, streaming size enforcement, file destinations,
// archive repair and duplicate transfers. Only viewport policy lives here.
static BOOL MWMediaChat(MWRow *chat) {
    return ([chat[@"kind"] isEqual:@"direct"] || [chat[@"kind"] isEqual:@"group"]) &&
        ![chat[@"locked"] boolValue] && ![chat[@"archived"] boolValue] && ![chat[@"left"] boolValue];
}
static BOOL MWMediaRow(MWRow *row) {
    if ([row[@"apple"] boolValue]) return NO;
    MWRow *content=row[@"content"];
    NSString *kind=content[@"kind"];
    return content[@"media"] && ([kind isEqual:@"image"] || [kind isEqual:@"video"] ||
        [kind isEqual:@"audio"] || [kind isEqual:@"sticker"] || [kind isEqual:@"document"]) &&
        ![row[@"view_once"] boolValue] && ![content[@"view_once"] boolValue] &&
        ![row[@"status"] isEqual:@"pending"] && ![row[@"status"] isEqual:@"failed"];
}

static BOOL MWCanAutoLoad(MWRow *row, BOOL enabled) {
    return MWMediaRow(row) && (enabled || [row[@"content"][@"kind"] isEqual:@"sticker"]);
}

// Only small, known-size visuals are worth requesting during a flick.
// Treat an unknown size, a document or audio as a deliberate stop.
static BOOL MWLightVisual(MWRow *row) {
    MWRow *content=row[@"content"];
    NSString *kind=content[@"kind"];
    unsigned long long size=[content[@"media"][@"size"] unsignedLongLongValue];
    return size && size<=5ULL*1024*1024 &&
        ([kind isEqual:@"image"] || [kind isEqual:@"sticker"] || [kind isEqual:@"video"]);
}

static BOOL MWAllowedMedia(MWRow *row, NSString *chat, NSArray *blocked) {
    return [row[@"chat"] isEqual:chat] && [row[@"id"] length] && MWMediaRow(row) &&
        ![blocked containsObject:row[@"sender"]];
}

// Never put a transport diagnostic, path, URL or signed reference in a toast.
// The Rust worker already requests a fresh direct path from the phone once.
static NSString *MWDownloadNotice(NSString *error) {
    // The worker emits localized failure_text for known download statuses
    // and raw diagnostics for transport failures. Only allow listed strings
    // through, including messages localized before crossing the bridge.
    for (NSString *key in @[@"Download timed out", @"This attachment is no longer in the archive",
                            @"Could not record the downloaded file in the archive. The file has been kept",
                            @"Could not create a unique attachment staging file",
                            @"No longer available on WhatsApp's servers",
                            @"Still fetching from your phone. Try again in a moment",
                            @"Attachment download keys are missing", @"Not connected to WhatsApp",
                            @"This card has no downloadable image", @"Too many requests. Try again later."]) {
        NSString *translated=MWL(key);
        if ([error isEqual:key] || [error isEqual:translated]) return translated;
    }
    static NSRegularExpression *gone;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        gone=[NSRegularExpression regularExpressionWithPattern:@"(?i)(?:http_status:\\s*Some\\(|(?:status|code|HTTP)[: =]+|^)(?:403|404|410)(?!\\d)" options:0 error:NULL];
    });
    if ([error containsString:@"No longer available"] ||
        [gone firstMatchInString:error options:0 range:NSMakeRange(0,error.length)])
        return MWL(@"No longer available on WhatsApp's servers");
    if ([error containsString:@"429"]) return MWL(@"Too many requests. Try again later.");
    if ([error containsString:@"download keys"]) return MWL(@"Attachment download keys are missing");
    if ([error containsString:@"Still fetching from your phone"]) return MWL(@"Still fetching from your phone. Try again in a moment");
    if ([error containsString:@"Not connected"]) return MWL(@"Not connected to WhatsApp");
    return MWL(@"Download failed. Click to retry.");
}

// Keep paths from external download folders and other accounts untouched.
// A permission failure, a symlink or an unreadable file is not a missing file.
static BOOL MWCacheFileMissing(NSString *cache, NSString *path) {
    if (!cache.isAbsolutePath || !path.isAbsolutePath) return NO;
    NSString *directory=path.stringByDeletingLastPathComponent, *name=path.lastPathComponent;
    if (![directory isEqual:[cache stringByAppendingPathComponent:@"media"]] &&
        ![directory isEqual:[cache stringByAppendingPathComponent:@"stickers"]]) return NO;
    if (!name.length || [name isEqual:@"."] || [name isEqual:@".."] ||
        ![path isEqual:[directory stringByAppendingPathComponent:name]]) return NO;
    int fd=open(directory.fileSystemRepresentation,O_RDONLY|O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW_ANY);
    if (fd<0) return errno==ENOENT;
    struct stat info;
    BOOL missing=fstatat(fd,name.fileSystemRepresentation,&info,AT_SYMLINK_NOFOLLOW)<0 && errno==ENOENT;
    close(fd);
    return missing;
}

// Main-thread state is per account. Message IDs are unique only within chats.
@interface MWMediaQueue : NSObject
@property (nonatomic, weak) MWEngine *engine;
@property NSMutableSet<NSArray *> *running;
@property NSMutableOrderedSet<NSArray *> *attempted;
@property NSCache<NSArray *, NSNumber *> *checked;
@property NSString *clearedChat;
@property (copy) NSString *scheduledChat;
@property NSUInteger generation;
@property (copy) NSArray *viewport;
@property NSTimeInterval settleAt;
@property BOOL warmed, deferred;
@end
@implementation MWMediaQueue
- (instancetype)init {
    if ((self=[super init])) {
        _running=[NSMutableSet new];
        _attempted=[NSMutableOrderedSet new];
        _checked=[NSCache new]; _checked.countLimit=256;
    }
    return self;
}
// Keep one pending pass per chat. A busy scroll updates the live viewport
// without continually pushing the deadline back. Switching chats invalidates
// the old pass, including a quick switch back to the first chat.
- (void)scheduleForChat:(NSString *)chat perform:(dispatch_block_t)work {
    if ([_scheduledChat isEqual:chat]) return;
    _scheduledChat=chat;
    NSUInteger ticket=++_generation;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,50*NSEC_PER_MSEC), dispatch_get_main_queue(),^{
        if (ticket!=self.generation) return;
        self.scheduledChat=nil;
        work();
    });
}
- (void)markAttempted:(NSArray *)key {
    [_attempted addObject:key];
    if (_attempted.count>256) [_attempted removeObjectAtIndex:0];
}
- (MWRow *)request:(MWRow *)row chat:(NSString *)chat {
    MWRow *media=row[@"content"][@"media"];
    unsigned long long size=[media[@"size"] unsignedLongLongValue];
    if (!MWMediaRow(row) || ![chat isEqual:row[@"chat"]] || ![row[@"id"] length] ||
        [chat isEqual:_clearedChat] || [media[@"path"] length] || size>64ULL*1024*1024 ||
        _running.count>=2) return nil;
    NSArray *key=@[chat,row[@"id"]];
    if ([_attempted containsObject:key] || [_running containsObject:key]) return nil;
    [self markAttempted:key];
    [_running addObject:key];
    // The bridge defaults an omitted "manual" to true (unlimited size).
    return @{@"type":@"Download",@"chat":chat,@"message":row[@"id"],@"manual":@NO};
}
// Peeks at the next rows are lazy. Do not even ask AppKit for adjacent rows
// when ineligible, busy or already warmed at this viewport. Only identifiers
// are retained between passes, never an old snapshot of a message.
- (NSArray<MWRow *> *)planForChat:(NSString *)chat visible:(NSArray<MWRow *> *)visible
                           nearby:(NSArray<MWRow *> *(^)(void))nearby
                          enabled:(BOOL)enabled blocked:(NSArray *)blocked now:(NSTimeInterval)now
                           lookup:(MWRow *(^)(NSString *mid))lookup paths:(NSMutableArray *)paths {
    _deferred=NO;
    NSArray *viewport=@[chat, visible.firstObject[@"id"] ?: @"", visible.lastObject[@"id"] ?: @""];
    if (![viewport isEqual:_viewport]) {
        _viewport=viewport;
        _settleAt=now+.20;
        _warmed=NO;
    }
    NSMutableArray *requests=[NSMutableArray arrayWithCapacity:2];
    for (MWRow *item in visible) {
        if ([item[@"apple"] boolValue] || ![chat isEqual:item[@"chat"]] || ![item[@"id"] length]) continue;
        MWRow *row=lookup(item[@"id"]);
        if (!MWAllowedMedia(row,chat,blocked)) continue;
        NSString *path=row[@"content"][@"media"][@"path"];
        if (path.isAbsolutePath) {
            NSArray *key=@[chat,row[@"id"],path];
            if ([[_checked objectForKey:key] doubleValue]>now) continue;
            [_checked setObject:@(now+10) forKey:key];
            [paths addObject:key];
        } else if (MWCanAutoLoad(row,enabled)) {
            if (now<_settleAt && !MWLightVisual(row)) {
                _deferred=YES;
                continue;
            }
            MWRow *request=[self request:row chat:chat];
            if (request) [requests addObject:request];
        }
    }
    // Keep one of the two worker slots free for the next visible row. Never
    // cascade through an entire chat on completion of an offscreen request.
    if (visible.count && enabled && blocked && !_warmed && !_deferred && !_running.count &&
        ![chat isEqual:_clearedChat] && nearby) {
        NSUInteger inspected=0;
        for (MWRow *item in nearby()) {
            if (++inspected>8) break;
            if ([item[@"apple"] boolValue] || ![chat isEqual:item[@"chat"]] || ![item[@"id"] length]) continue;
            MWRow *row=lookup(item[@"id"]);
            if (!MWAllowedMedia(row,chat,blocked) || !MWLightVisual(row)) continue;
            MWRow *request=[self request:row chat:chat];
            if (!request) continue;
            [requests addObject:request];
            _warmed=YES;
            break;
        }
    }
    return requests;
}
- (BOOL)finish:(MWRow *)event {
    if (event[@"card"] || !event[@"message"] || !event[@"chat"]) return NO;
    NSArray *key=@[event[@"chat"],event[@"message"]];
    BOOL ours=[_running containsObject:key];
    [_running removeObject:key];
    if (event[@"error"]) {
        // A manual failure must not turn into a second background request.
        [self markAttempted:key];
    } else if (event[@"path"]) {
        [_attempted removeObject:key];
        [_checked removeObjectForKey:@[event[@"chat"],event[@"message"],event[@"path"]]];
    }
    return ours;
}
@end

#ifndef MW_MEDIA_POLICY_TEST
static char MWMediaKey;
static MWMediaQueue *MWQueueForAccount(MWAccount *account) {
    MWMediaQueue *queue=objc_getAssociatedObject(account,&MWMediaKey);
    // A restarted engine can no longer complete the previous worker’s slots.
    if (!queue || queue.engine!=account.engine) {
        queue=[MWMediaQueue new];
        queue.engine=account.engine;
        objc_setAssociatedObject(account,&MWMediaKey,queue,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return queue;
}

@implementation MWApp (VisibleMedia)
- (BOOL)mediaEvent:(MWRow *)event account:(MWAccount *)account {
    NSString *type=event[@"type"];
    if ([type isEqual:@"Link"]) {
        if ([event[@"state"] isEqual:@"LoggedOut"] || [event[@"state"] isEqual:@"Unlinked"])
            objc_setAssociatedObject(account,&MWMediaKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return NO;
    }
    MWMediaQueue *queue=MWQueueForAccount(account);
    BOOL automatic=NO;
    BOOL ownChat=account==_active && [event[@"chat"] isEqual:_shownChat] && !event[@"card"];
    if ([type isEqual:@"DownloadProgress"]) {
        // A manual transfer may have started between viewport passes.
        if (!event[@"card"] && event[@"chat"] && event[@"message"])
            [queue markAttempted:@[event[@"chat"],event[@"message"]]];
        if (ownChat) [_transcript transfer:event[@"message"] state:event[@"percent"] ?: @0];
        return YES;
    }
    if ([event[@"type"] isEqual:@"StorageStats"] && [event[@"cleared"] boolValue]) {
        // Don't immediately refill a cache the reader just emptied.
        queue.clearedChat=account.store.selection;
        [queue.checked removeAllObjects];
        [queue.attempted removeAllObjects];
    } else if ([event[@"type"] isEqual:@"Media"]) {
        automatic=[queue finish:event];
        NSString *notice=event[@"error"] ? MWDownloadNotice(event[@"error"]) : nil;
        if (ownChat) [_transcript transfer:event[@"message"] state:notice];
        if (notice && !automatic && ownChat && !_locked) [self toast:notice];
        automatic=YES; // Both manual and automatic errors have been handled.
    } else if ([type isEqual:@"Motion"] && event[@"error"]) {
        if (ownChat && !_locked) [self toast:MWDownloadNotice(event[@"error"])];
        return YES;
    }
    if (account==_active) [self scheduleVisibleMedia];
    return automatic;
}

- (BOOL)canCheckMedia:(MWAccount *)account chat:(NSString *)chat {
    // Date jumps are local browsing. A flick through old years must not
    // enqueue automatic downloads for every missing historical attachment.
    return !_demo && !_locked && !_transcript.browsingHistory && _cover.hidden && NSApp.active && _window.keyWindow &&
        _window.visible && !_window.miniaturized && !_transcript.hiddenOrHasHiddenAncestor &&
        account==_active && account.store==_store && [chat isEqual:_store.selection] &&
        [chat isEqual:_shownChat] && [_store.link[@"state"] isEqual:@"Connected"] &&
        MWMediaChat(_store.chats[chat]) && ![account.blocked containsObject:chat];
}

- (void)checkMediaPaths:(NSArray<NSArray *> *)paths account:(MWAccount *)account queue:(MWMediaQueue *)queue {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
        NSURL *support=[NSFileManager.defaultManager URLForDirectory:NSApplicationSupportDirectory
            inDomain:NSUserDomainMask appropriateForURL:nil create:NO error:NULL];
        NSString *cache=[[[support.path stringByAppendingPathComponent:@"org.macWhatsApp.native/Accounts"]
            stringByAppendingPathComponent:account.uid] stringByAppendingPathComponent:@"cache"];
        NSMutableArray *missing=[NSMutableArray new];
        for (NSArray *key in paths) if (MWCacheFileMissing(cache,key[2])) [missing addObject:key];
        if (!missing.count) return;
        dispatch_async(dispatch_get_main_queue(),^{
            if (queue!=objc_getAssociatedObject(account,&MWMediaKey) || queue.engine!=account.engine ||
                ![self canCheckMedia:account chat:paths.firstObject[0]]) {
                for (NSArray *key in missing) [queue.checked removeObjectForKey:key];
                return;
            }
            BOOL redraw=NO;
            for (NSArray *key in missing) {
                MWRow *row=[account.store message:key[1]];
                if (!MWAllowedMedia(row,key[0],account.blocked) ||
                    ![row[@"content"][@"media"][@"path"] isEqual:key[2]]) continue;
                [account send:@{@"type":@"AttachmentMissing",@"chat":key[0],@"message":key[1],@"path":key[2]}];
                // ClearMediaCache can already have repaired the archive, in
                // which case the worker sends no further MessageUpdated event.
                NSMutableDictionary *item=row.mutableCopy, *content=[row[@"content"] mutableCopy];
                NSMutableDictionary *media=[content[@"media"] mutableCopy];
                [media removeObjectForKey:@"path"]; content[@"media"]=media; item[@"content"]=content;
                [account.store apply:@{@"type":@"MessageUpdated",@"item":item}];
                redraw=YES;
            }
            if (redraw) [self render];
        });
    });
}

- (void)scheduleVisibleMedia {
    MWAccount *account=_active;
    NSString *chat=_store.selection;
#if !MW_DEMO
    // Apple transfers are independent of WhatsApp connectivity and can be
    // requested in a historical window. Never offer prefetched or hidden rows.
    [self scheduleTranscription];
    MWAppleHistory *history=[self appleHistory];
    __weak typeof(self) weak=self;
    __weak MWAccount *origin=account;
    __weak MWAppleHistory *source=history;
    BOOL (^allowed)(void)=^BOOL{
        MWApp *app=weak;
        return app && !app->_demo && !app->_locked && app->_cover.hidden &&
            source && source==[app appleHistory] && origin && origin==app->_active &&
            [app->_store.selection isEqual:chat] && [app->_store visible:chat] &&
            ![app->_store.chats[chat][@"locked"] boolValue] && ![origin.blocked containsObject:chat] &&
            !app->_transcript.hiddenOrHasHiddenAncestor && MWAutoMediaEnabled(Prefs,origin.uid);
    };
    MWAppleVisibleDownloads(_window,allowed() ? _transcript.visibleMessages : @[],allowed);
#endif
    if (_demo || !account || !chat.length) return;
    MWMediaQueue *queue=MWQueueForAccount(account);
    if (![queue.clearedChat isEqual:chat]) queue.clearedChat=nil;
    if ([queue.scheduledChat isEqual:chat]) return;
    [queue scheduleForChat:chat perform:^{
        // Read live state after coalescing. Settings, sessions, chat privacy,
        // sender blocks, message edits and direction can change mid-scroll.
        if (queue!=objc_getAssociatedObject(account,&MWMediaKey) || account.engine!=queue.engine ||
            ![self canCheckMedia:account chat:chat]) return;
        BOOL enabled=MWAutoMediaEnabled(Prefs,account.uid);
        NSMutableArray *paths=[NSMutableArray new];
        NSArray *requests=[queue planForChat:chat visible:self->_transcript.visibleMessages
            nearby:^NSArray *{ return [self->_transcript nearbyMessages]; }
            enabled:enabled blocked:account.blocked now:NSProcessInfo.processInfo.systemUptime
            lookup:^MWRow *(NSString *mid){ return [account.store message:mid]; } paths:paths];
        for (MWRow *request in requests) {
            [self->_transcript transfer:request[@"message"] state:@0];
            [account send:request];
        }
        if (paths.count) [self checkMediaPaths:paths account:account queue:queue];
        if (queue.deferred) [self scheduleVisibleMedia];
    }];
}
@end
#endif
