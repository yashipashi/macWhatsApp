#import "MWPhoneImport.h"
#import "MWPhoneBackup.h"
#import "MWPhoneChats.h"

NSErrorDomain const MWPhoneImportDomain=@"org.macWhatsApp.PhoneImport";

unsigned long long MWImportFreeBytes(void) {
    return [[NSFileManager.defaultManager attributesOfFileSystemForPath:NSHomeDirectory() error:nil][NSFileSystemFreeSize] unsignedLongLongValue];
}
BOOL MWImportHasRoom(unsigned long long available, unsigned long long bytes) {
    // Leave room for write-ahead logging, concurrent sync and the OS.
    return available>bytes && available-bytes >= (1ULL<<30);
}
static BOOL Fail(NSError **error, NSString *reason) {
    if (error) *error=[NSError errorWithDomain:MWPhoneImportDomain code:1
        userInfo:@{NSLocalizedDescriptionKey:reason}];
    return NO;
}

@interface MWPhoneImport ()
@property (atomic) BOOL cancelled;
@end

@implementation MWPhoneImport {
    NSString *_account;
    NSDictionary *(^_archive)(NSDictionary *);
    NSNumber *_session;
    MWPhoneChats *_chats;
    MWPhoneBackup *_backup;
    NSMutableIndexSet *_selected,*_media;
    NSMutableOrderedSet<NSString *> *_missing;
    NSMutableDictionary<NSString *,NSNumber *> *_lastUse;
    NSMutableDictionary<NSNumber *,NSString *> *_consume;
    unsigned long long _reclaimable, _largestCopy;
    BOOL _unknownSize;
    NSURL *_cache;
    BOOL _planned;
    NSUInteger _processed, _totalSelected;
    double _lastUpdate;
}

- (instancetype)initWithAccount:(NSString *)account archive:(NSDictionary *(^)(NSDictionary *))archive {
    if ((self=[super init])) {
        _account=account.copy; _archive=[archive copy];
        _selected=[NSMutableIndexSet indexSet]; _media=[NSMutableIndexSet indexSet];
    }
    return self;
}
- (void)cancel { self.cancelled=YES; }
- (void)close { [_chats close]; _chats=nil; _backup=nil; _planned=NO; }

- (MWPhoneImport *)freshPlan {
    MWPhoneImport *next=[[MWPhoneImport alloc] initWithAccount:_account archive:_archive];
    next.selectiveUSB=self.selectiveUSB;
    next.progress=self.progress;
    next.commitProgress=self.commitProgress;
    return next;
}

- (unsigned long long)additionalBytes {
    // A file stays on disk until its last occurrence has been copied. Duplicate
    // references incur multiple final copies, but can reclaim only one source.
    return _estimatedBytes - (_reclaimable - _largestCopy);
}

- (NSDictionary *)request:(NSString *)op rows:(NSArray *)rows error:(NSError **)error {
    NSDictionary *result=_archive(@{@"op":op,@"rows":rows ?: @[],@"session":_session ?: @0,@"account":_account});
    if (result && !result[@"error"]) return result;
    if ([result[@"error"] isEqual:@"privacy"]) {
        if (error) *error=[NSError errorWithDomain:MWPhoneImportDomain code:MWPhonePrivacyPending userInfo:@{
            NSLocalizedDescriptionKey:@"Keep your iPhone online. WhatsApp is still confirming which chats are locked. Try again in a moment."}];
        return nil;
    }
    Fail(error,[result[@"error"] isEqual:@"account"] ?
         @"The account is locked, changed or still syncing privacy settings. Unlock it and try again." :
         @"Couldn’t access the local message archive. Check free storage and the linked account, then try again.");
    return nil;
}

- (BOOL)inspect:(MWPhoneBackup *)backup error:(NSError **)error {
    if (_chats || self.cancelled || ![_account hasSuffix:@"@s.whatsapp.net"])
        return Fail(error,@"Link a WhatsApp account before importing.");
    _backup=backup;
    _missingFileIDs=@[];
    _missingBytes=_reclaimable=_largestCopy=0;
    _unknownSize=NO;
    if (self.selectiveUSB) {
        _missing=[NSMutableOrderedSet orderedSet];
        _lastUse=[NSMutableDictionary dictionary];
        _consume=[NSMutableDictionary dictionary];
    }
    _chats=[MWPhoneChats openURL:backup.databaseURL error:error];
    if (!_chats) return NO;
    NSString *number=[_account componentsSeparatedByString:@"@"].firstObject;
    for (NSString *source in @[backup.accountPhone ?: @"",_chats.accountPhone ?: @""]) {
        if (!source.length) continue;
        if (![source isEqual:number])
            return Fail(error,@"This backup belongs to a different WhatsApp number. Switch accounts or choose another backup.");
        _verified=YES;
    }
    _session=[self request:@"begin" rows:nil error:error][@"session"];
    if (!_session || ![self scan:NO error:error]) {
        // A retry can reuse this exact backup after privacy sync completes.
        [self close];
        _verified=NO;
        _scanned=_messages=_attachments=_unavailable=0;
        _estimatedBytes=_mediaBytes=0;
        _missingBytes=_reclaimable=_largestCopy=0;
        _missing=nil; _lastUse=nil; _consume=nil;
        [_selected removeAllIndexes]; [_media removeAllIndexes];
        return NO;
    }
    if (self.selectiveUSB) {
        _missingFileIDs=_missing.array.copy;
        if (_unknownSize) _missingBytes=0;
        for (NSString *fileID in _lastUse) _consume[_lastUse[fileID]]=fileID;
        _missing=nil; _lastUse=nil;
    }
    _estimatedBytes+=_mediaBytes;
    _planned=YES;
    return YES;
}

- (BOOL)commit:(NSError **)error {
    if (!_planned || self.cancelled) return Fail(error,@"Inspect the backup before importing.");
    _planned=NO;
    _processed=0;
    _totalSelected=_selected.count;
    _lastUpdate=NSProcessInfo.processInfo.systemUptime;
    if (self.commitProgress) self.commitProgress(0,_totalSelected,0,0,NO);
    if (self.cancelled) return NO;
    if (!MWImportHasRoom(MWImportFreeBytes(),self.additionalBytes))
        return Fail(error,@"There isn’t enough free space on this Mac. Free up storage and try again.");
    if (_attachments) {
        NSString *folder=[self request:@"cache" rows:nil error:error][@"cache"];
        if (!folder.isAbsolutePath) return NO;
        _cache=[NSURL fileURLWithPath:folder isDirectory:YES];
    }
    BOOL ok=[self scan:YES error:error] && !self.cancelled;
    if (ok && self.commitProgress) self.commitProgress(_processed,_totalSelected,_imported,_copied,YES);
    // Refresh even after a partial commit. Each page is independently atomic.
    if (_imported || _copied) [self request:@"finish" rows:nil error:NULL];
    return ok;
}

- (BOOL)scan:(BOOL)apply error:(NSError **)error {
    NSMutableArray *page=[NSMutableArray arrayWithCapacity:128];
    __block NSError *pageError=nil;
    __block NSUInteger pageBytes=0;
    _scanned=0;
    BOOL ok=[_chats enumerateMessages:^BOOL(NSDictionary *row){
        if (self.cancelled) return NO;
        NSUInteger index=self->_scanned++;
        if (!apply && self.progress && NSProcessInfo.processInfo.systemUptime-self->_lastUpdate>.15) {
            self->_lastUpdate=NSProcessInfo.processInfo.systemUptime;
            self.progress(index,self->_chats.messageCount);
        }
        if (apply && ![self->_selected containsIndex:index]) return YES;
        NSMutableDictionary *record=row.mutableCopy;
        record[@"ordinal"]=@(index);
        [page addObject:record];
        pageBytes+=[row[@"text"] lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
        if (page.count<128 && pageBytes<1024*1024) return YES;
        BOOL succeeded=[self process:page apply:apply error:&pageError];
        [page removeAllObjects]; pageBytes=0;
        return succeeded;
    } error:error];
    if (!ok && pageError && error) *error=pageError;
    if (!ok || self.cancelled) return NO;
    return !page.count || [self process:page apply:apply error:error];
}

- (BOOL)process:(NSArray<NSMutableDictionary *> *)page apply:(BOOL)apply error:(NSError **)error {
    if (!apply) {
        NSDictionary *result=[self request:@"preview" rows:page error:error];
        if (!result) return NO;
        for (NSNumber *position in result[@"new"]) {
            NSDictionary *row=page[position.unsignedIntegerValue];
            [_selected addIndex:[row[@"ordinal"] unsignedIntegerValue]];
            // SQLCipher pages, per-record headers, JIDs and indexes. Reuse of
            // free pages and compression make the final allocation variable.
            _estimatedBytes+=1024+[row[@"text"] lengthOfBytesUsingEncoding:NSUTF8StringEncoding]+
                [row[@"name"] lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
            ++_messages;
            if (![row[@"kind"] isEqual:@"text"] && ![row[@"media"] length]) ++_unavailable;
        }
        for (NSNumber *position in result[@"files"]) {
            NSDictionary *row=page[position.unsignedIntegerValue];
            unsigned long long size;
            if (self.selectiveUSB) {
                unsigned long long reported, credit;
                NSString *fileID=[_backup mediaID:row[@"media"] localBytes:&size manifestBytes:&reported
                                 reclaimableBytes:&credit];
                if (fileID && !size && ![_missing containsObject:fileID]) {
                    [_missing addObject:fileID];
                    if (!reported || LLONG_MAX-_missingBytes<reported) _unknownSize=YES;
                    else _missingBytes+=reported;
                }
                if (fileID && size) {
                    if (!_lastUse[fileID]) {
                        _reclaimable+=credit;
                        _largestCopy=MAX(_largestCopy,credit);
                    }
                    _lastUse[fileID]=row[@"ordinal"];
                }
            } else size=[_backup mediaSize:row[@"media"]];
            if (!size) {++_unavailable; continue;}
            NSUInteger i=[row[@"ordinal"] unsignedIntegerValue];
            [_selected addIndex:i]; [_media addIndex:i];
            _mediaBytes+=size;
            _estimatedBytes+=4096;
            ++_attachments;
        }
        return YES;
    }
    NSMutableDictionary<NSNumber *,NSURL *> *staged=[NSMutableDictionary dictionary];
    NSDictionary *result=nil;
    @try {
        if (!MWImportHasRoom(MWImportFreeBytes(),0))
            return Fail(error,@"Storage is running low. Free up space before continuing.");
        for (NSUInteger i=0;i<page.count;i++) {
            if (self.cancelled) return NO;
            NSMutableDictionary *row=page[i];
            if (![_media containsIndex:[row[@"ordinal"] unsignedIntegerValue]]) continue;
            if (!MWImportHasRoom(MWImportFreeBytes(),[_backup mediaSize:row[@"media"]]))
                return Fail(error,@"There isn’t enough space to copy the next attachment.");
            NSURL *url=[_backup copyMedia:row[@"media"] toDirectory:_cache
                       consumeStagedFileID:_consume[row[@"ordinal"]] error:NULL];
            if (!url) {++_unavailable; continue;}
            staged[@(i)]=url;
            row[@"file"]=url.lastPathComponent;
        }
        if (self.cancelled) return NO;
        result=[self request:@"apply" rows:page error:error];
        if (!result) return NO;
        _imported+=[result[@"new"] count];
        _copied+=[result[@"kept"] count];
        // A wireless update can win a race and leave a row with no new writes.
        // Wait for the scan to succeed before reporting the final batch.
        _processed+=page.count;
        if (self.commitProgress && _processed<_totalSelected && !self.cancelled) {
            double now=NSProcessInfo.processInfo.systemUptime;
            if (now-_lastUpdate>=.15) {
                _lastUpdate=now;
                self.commitProgress(_processed,_totalSelected,_imported,_copied,NO);
            }
        }
        return YES;
    } @finally {
        // The worker resolves conflicts again after the scan. If wireless
        // sync won the race, discard only this job's unused staged files.
        for (NSNumber *i in staged) if (![result[@"kept"] containsObject:i])
            [NSFileManager.defaultManager removeItemAtURL:staged[i] error:NULL];
    }
}
@end
