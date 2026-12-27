#import "MWSpotlightSources.h"
#import "MWLinkedChats.h"
#import "MWAppleContacts.h"
#import <Contacts/Contacts.h>
#import <sys/stat.h>

@interface MWSpotlightSources ()
- (instancetype)initWithUID:(NSString *)uid owner:(NSString *)owner store:(MWStore *)store inApp:(BOOL)inApp;
@end

@implementation MWApp (SpotlightSources)
- (MWSpotlightSources *)spotlightSources {
    return [self historySourcesForInAppSearch:NO];
}
- (MWSpotlightSources *)allChatSearchSources {
    return [self historySourcesForInAppSearch:YES];
}
- (MWSpotlightSources *)historySourcesForInAppSearch:(BOOL)inApp {
    if (_demo || _active.demo || _locked || !_cover.hidden || !_active.uid.length ||
        _store!=_active.store || ![_store.me[@"id"] length]) return nil;
    return [[MWSpotlightSources alloc] initWithUID:_active.uid owner:_store.me[@"id"] store:_store inApp:inApp];
}
@end

// The picker records directed edges. A -> B and B -> C never authorize A -> C.
// Prefer explicit destinations, then the newest automatically linked chat.
static NSDictionary *Destinations(NSArray *rows, NSDictionary *roster, NSDictionary *automatic,
                                  NSString *owner, NSDictionary *links) {
    NSMutableDictionary *choices=[NSMutableDictionary dictionary], *result=[NSMutableDictionary dictionary];
    if (links.count) {
        NSMutableDictionary *identity=[NSMutableDictionary dictionary];
        for (NSString *jid in roster) identity[MWLinkID(owner,jid)]=jid;
        for (NSString *key in links) {
            NSString *primary=identity[key];
            if (!primary) continue;
            NSDictionary *saved=MWLinkDecisions(links[key]);
            NSMutableDictionary *decoded=[NSMutableDictionary dictionary];
            for (NSString *other in saved) {
                NSString *jid=identity[other];
                if (jid && ![jid isEqual:primary]) decoded[jid]=saved[other];
            }
            choices[primary]=decoded;
        }
    }
    for (NSDictionary *row in rows) {
        NSString *primary=row[@"chat"];
        if (result[primary]) continue;
        for (NSString *jid in choices[primary]) if (!result[jid] && [choices[primary][jid] boolValue]) {
            result[primary]=primary;
            result[jid]=primary;
        }
    }
    for (NSDictionary *row in rows) {
        NSString *primary=row[@"chat"];
        if (result[primary] && ![result[primary] isEqual:primary]) continue;
        result[primary]=primary;
        for (NSString *jid in automatic[primary]) {
            // Do not silently undo a manual separation in the other direction.
            if (!result[jid] && !choices[primary][jid] && !choices[jid][primary]) result[jid]=primary;
        }
    }
    return result;
}

static BOOL ContactsAllowed(NSDictionary *config) {
    return [config[@"contacts"] boolValue] &&
        [CNContactStore authorizationStatusForEntityType:CNEntityTypeContacts]==CNAuthorizationStatusAuthorized;
}

static NSArray *DatabaseIdentity(NSURL *folder) {
    struct stat info;
    NSURL *file=[folder URLByAppendingPathComponent:@"chat.db" isDirectory:NO];
    if (!file || lstat(file.fileSystemRepresentation,&info) || !S_ISREG(info.st_mode)) return nil;
    return @[@(info.st_dev),@(info.st_ino)];
}

@implementation MWSpotlightSources {
    NSString *_uid, *_owner;
    NSDictionary *_config, *_links;
    NSArray *_pending;
    NSDictionary *_roster, *_otherNames, *_excluded;
    BOOL _useContacts, _accessing, _resolved, _missingDatabase, _inApp;
    NSURL *_folder;
    NSArray *_database;
    MWAppleReader *_reader;
    NSSet *_handles, *_duplicateNames;
    NSDictionary *_selections;
}

- (instancetype)initWithUID:(NSString *)uid owner:(NSString *)owner store:(MWStore *)store inApp:(BOOL)inApp {
    if (!(self=[super init])) return nil;
    _uid=uid.copy; _owner=owner.copy; _inApp=inApp;
    _config=[Prefs dictionaryForKey:MWHistoryKey(uid)] ?: @{@"contacts":@YES};
    _links=[Prefs dictionaryForKey:MWLinkKey(uid)] ?: @{};
    _chats=@[];
    // Snapshot only identity fields. No history rows, drafts, previews, or
    // references to the mutable main-thread store cross to the worker.
    NSMutableArray *rows=[NSMutableArray array];
    NSMutableDictionary *roster=[NSMutableDictionary dictionary], *names=[NSMutableDictionary dictionary];
    NSMutableDictionary *excluded=[NSMutableDictionary dictionary];
    for (NSString *jid in store.chats) {
        NSDictionary *chat=store.chats[jid];
        BOOL direct=[chat[@"kind"] isEqual:@"direct"];
        if (direct && [chat[@"name"] length]) names[jid]=chat[@"name"];
        BOOL eligible=![chat[@"locked"] boolValue] && (inApp || [chat[@"ephemeral_expiration"] longLongValue]<=0) &&
                      [store visible:jid];
        if (eligible) [rows addObject:@{@"chat":jid,@"name":MWName(chat),@"stamp":chat[@"last_activity"] ?: @0}];
        if (!direct || [jid isEqual:owner] || [jid isEqual:store.me[@"lid"]] ||
            (![jid hasSuffix:@"@s.whatsapp.net"] && ![jid hasSuffix:@"@lid"])) continue;
        NSDictionary *identity=@{@"name":MWName(chat),@"phone":[store phoneForDirectChat:jid] ?: @"",
                                 @"savedName":[store savedNameForDirectChat:jid] ?: @""};
        if (eligible) roster[jid]=identity;
        else excluded[jid]=identity;
    }
    _pending=rows.copy; _roster=roster.copy; _otherNames=names.copy; _excluded=excluded.copy;
    return self;
}

- (void)dealloc {
    if (_accessing) [_folder stopAccessingSecurityScopedResource];
}

- (BOOL)isCurrent {
    if (!_resolved || ![_config isEqual:([Prefs dictionaryForKey:MWHistoryKey(_uid)] ?: @{@"contacts":@YES})] ||
        ![_links isEqual:([Prefs dictionaryForKey:MWLinkKey(_uid)] ?: @{})] ||
        _useContacts!=ContactsAllowed(_config)) return NO;
    return !_reader || [_database isEqual:DatabaseIdentity(_folder)];
}

- (NSArray *)approvedHandles {
    NSData *bookmark=_config[@"folder"];
    if (!_roster.count || ![bookmark isKindOfClass:NSData.class]) return @[];
    _folder=[NSURL URLByResolvingBookmarkData:bookmark
        options:NSURLBookmarkResolutionWithoutUI|NSURLBookmarkResolutionWithoutMounting
        relativeToURL:nil bookmarkDataIsStale:NULL error:NULL];
    if (!_folder.isFileURL) return nil;
    _accessing=[_folder startAccessingSecurityScopedResource];
    _database=DatabaseIdentity(_folder);
    if (!_database) return nil;
    MWAppleReader *reader=[[MWAppleReader alloc] initWithURL:[_folder URLByAppendingPathComponent:@"chat.db"]];
    NSArray *handles=[reader directHandles:NULL];
    if (handles) { _reader=reader; _handles=[NSSet setWithArray:handles]; }
    return handles;
}

- (NSDictionary *)selectionsForHandles:(NSArray *)handles matcher:(MWAppleContacts *)matcher
                             cancelled:(BOOL (^)(void))cancelled {
    if (!handles.count) return @{};
    BOOL autoPair=MWAutoPair(_config);
    NSMutableDictionary *selections=[NSMutableDictionary dictionary];
    // An Apple handle approved for a private chat must not reappear through
    // a second number on the same card. Keep these vetoes in memory only.
    NSMutableSet *privateHandles=[NSMutableSet set];
    for (NSString *jid in _excluded) @autoreleasepool {
        if (cancelled()) return nil;
        NSDictionary *host=_excluded[jid], *choices=_config[MWAddressKey(jid)];
        NSArray *confirmed=MWIncluded(jid,handles,@[],choices);
        NSDictionary *match=[matcher matchPhone:host[@"phone"] name:host[@"name"] confirmedHandles:confirmed];
        [privateHandles addObjectsFromArray:confirmed];
        [privateHandles addObjectsFromArray:match[@"matched"]];
    }
    for (NSString *jid in _roster) @autoreleasepool {
        if (cancelled()) return nil;
        NSDictionary *host=_roster[jid];
        NSString *name=host[@"name"];
        NSDictionary *choices=_config[MWAddressKey(jid)];
        NSArray *confirmed=MWIncluded(jid,handles,@[],choices);
        NSDictionary *raw=[matcher matchPhone:host[@"phone"] name:name confirmedHandles:confirmed];
        NSDictionary *match=MWMatchedAddresses(raw,autoPair,name,[_duplicateNames containsObject:jid] ? @[name] : @[]);
        NSMutableOrderedSet *approved=[NSMutableOrderedSet orderedSetWithArray:MWIncluded(jid,handles,match[@"matched"],choices)];
        [approved minusSet:privateHandles];
        if (approved.count) selections[jid]=approved.array.copy;
    }
    return selections.copy;
}

- (NSArray *)sidebarDescriptors:(BOOL (^)(void))cancelled {
    return [self resolve:cancelled includeMessages:NO] ? self.chats : nil;
}
- (BOOL)resolve:(BOOL (^)(void))cancelled {
    return [self resolve:cancelled includeMessages:YES];
}
- (BOOL)resolve:(BOOL (^)(void))cancelled includeMessages:(BOOL)includeMessages {
    if (!_pending || cancelled()) return NO;
    _useContacts=ContactsAllowed(_config);
    NSArray *handles=includeMessages ? [self approvedHandles] : @[];
    _missingDatabase=handles==nil;
    if (cancelled()) return NO;
    NSArray *cards=_useContacts && _roster.count ? [MWAppleContacts loadCards:NULL] : nil;
    if (cancelled()) return NO;
    MWAppleContacts *matcher=[[MWAppleContacts alloc] initWithCards:cards ?: @[] handles:handles ?: @[]];
    BOOL autoPair=MWAutoPair(_config);
    NSDictionary *automatic=autoPair ? [matcher automaticWhatsAppLinks:_roster] : @{};
    NSArray *rows=[_pending sortedArrayUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"stamp" ascending:NO],
        [NSSortDescriptor sortDescriptorWithKey:@"chat" ascending:YES]]];
    NSDictionary *dest=Destinations(rows,_roster,automatic,_owner,_links);
    if (cancelled()) return NO;
    NSMutableArray *descriptors=[NSMutableArray array];
    NSMutableDictionary *names=[NSMutableDictionary dictionary];
    if (_reader && autoPair) for (NSString *jid in _otherNames) {
        NSString *key=[MWAppleContacts normalizedName:_otherNames[jid]];
        if (!key) continue;
        if (!names[key]) names[key]=[NSMutableSet set];
        [names[key] addObject:jid];
    }
    NSMutableDictionary *primaryRoster=[NSMutableDictionary dictionary];
    NSMutableSet *ambiguous=[NSMutableSet set];
    for (NSDictionary *row in rows) @autoreleasepool {
        if (cancelled()) return NO;
        NSString *jid=row[@"chat"], *primary=dest[jid];
        [descriptors addObject:@{@"chat":jid,@"name":row[@"name"],@"stamp":row[@"stamp"],@"primary":primary}];
        NSDictionary *host=_roster[jid];
        if (!_reader || !host || (!_inApp && ![jid isEqual:primary])) continue;
        primaryRoster[jid]=host;
        NSString *name=host[@"name"], *key=[MWAppleContacts normalizedName:name];
        NSMutableSet *duplicates=key ? [names[key] mutableCopy] : nil;
        [duplicates removeObject:jid];
        [duplicates minusSet:[NSSet setWithArray:automatic[jid] ?: @[]]];
        if (duplicates.count) [ambiguous addObject:jid];
    }
    _pending=nil; _roster=primaryRoster.copy; _otherNames=nil; _duplicateNames=ambiguous.copy;
    if (!_reader) _excluded=nil;
    _selections=[self selectionsForHandles:handles matcher:matcher cancelled:cancelled];
    if (!_selections) return NO;
    if (_inApp && _selections.count) {
        // A former number can have its own manually selected addresses.
        // Search those too, assigning overlapping handles to their primary
        // conversation first so a single Apple row never appears twice.
        NSMutableSet *seen=[NSMutableSet set];
        NSMutableDictionary *unique=[NSMutableDictionary dictionary];
        for (int pass=0;pass<2;pass++) for (NSDictionary *row in descriptors) {
            NSString *jid=row[@"chat"];
            if ([jid isEqual:row[@"primary"]]!=(pass==0) || !_selections[jid]) continue;
            NSMutableOrderedSet *owned=[NSMutableOrderedSet orderedSetWithArray:_selections[jid]];
            [owned minusSet:seen];
            if (owned.count) { unique[jid]=owned.array.copy; [seen addObjectsFromArray:owned.array]; }
        }
        _selections=unique.copy;
    }
    _resolved=YES;
    if (cancelled() || !self.isCurrent) { _resolved=NO; return NO; }
    _chats=descriptors.copy;
    return YES;
}

- (MWAppleHistory *)appleForChat:(NSString *)chat {
    NSArray *approved=_selections[chat];
    if (!approved.count || !self.isCurrent) return nil;
    return [[MWAppleHistory alloc] initWithReader:_reader handles:approved chat:chat];
}

- (NSDictionary *)appleRevisions {
    if (!self.isCurrent || _missingDatabase) return nil;
    if (!_reader) return @{};
    NSDictionary *marks=[_reader directRevisions:NULL];
    if (!marks || !self.isCurrent) return nil;
    NSSet *latest=[NSSet setWithArray:marks.allKeys];
    if (![_handles isEqualToSet:latest]) {
        // Unrelated SMS threads should not force a full archive reindex.
        // Re-evaluate address ownership only when the handle set changes.
        NSArray *addresses=[marks.allKeys sortedArrayUsingSelector:@selector(compare:)];
        NSArray *cards=_useContacts ? [MWAppleContacts loadCards:NULL] : nil;
        MWAppleContacts *matcher=[[MWAppleContacts alloc] initWithCards:cards ?: @[] handles:addresses];
        NSDictionary *updated=[self selectionsForHandles:addresses matcher:matcher cancelled:^BOOL{ return NO; }];
        if (![updated isEqual:_selections] || !self.isCurrent) return nil;
        _handles=latest;
    }
    NSMutableDictionary *chats=[NSMutableDictionary dictionary];
    for (NSString *jid in _selections) {
        NSMutableArray *stamp=[NSMutableArray array];
        for (NSString *handle in _selections[jid]) [stamp addObject:marks[handle]];
        chats[jid]=stamp.copy;
    }
    return chats.copy;
}
@end
