// A restricted MobileBackup2 destination. Device paths are keys in memory,
// never filesystem paths. Only recognized backup IDs get an output descriptor.
// Existing Finder backups and the user's account archive are not reachable.
#import "MWBackupSink.h"
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/mount.h>
#include <sys/clonefile.h>
#include <sys/stat.h>
#include <unistd.h>

// Finder IDs for AppDomainGroup-group.net.whatsapp.WhatsApp.shared plus
// ChatStorage.sqlite, its WAL, and the shared account preferences respectively.
static NSString *const ChatID = @"7c7fba66680ef796b916b067077cc246adacf01d";
static NSString *const WalID = @"5c4d7de09390070f38417f9be6946bcc823e1b2f";
static NSString *const PrefID = @"be7e71b773c6d7d4114a8acf0529f623f3884bfb";
enum { Chunk = 128 * 1024, MaxName = 16384 };

@interface MWPart : NSObject
@property (copy) NSString *name, *key;
@property uint64_t size, charge;
@end
@implementation MWPart
@end

static BOOL Private(int fd) {
    struct stat st;
    return fd >= 0 && !fstat(fd, &st) && S_ISDIR(st.st_mode) &&
        st.st_uid == geteuid() && !(st.st_mode & 0077);
}
static BOOL Word(MWBackupRead read, uint32_t *n) {
    if (!read(n, 4)) return NO;
    *n = ntohl(*n);
    return YES;
}
static BOOL Emit(MWBackupWrite write, uint32_t n) {
    n = htonl(n);
    return write(&n, 4);
}
static BOOL Frame(MWBackupWrite write, uint8_t code, const void *data, uint32_t n) {
    return Emit(write,n+1) && write(&code,1) && (!n || write(data,n));
}

static BOOL Hex(NSString *s, NSUInteger count) {
    if (s.length!=count) return NO;
    for (NSUInteger i=0;i<count;i++) {
        unichar c=[s characterAtIndex:i];
        if ((c<'0' || c>'9') && (c<'a' || c>'f')) return NO;
    }
    return YES;
}

@implementation MWBackupSink {
    int _dir;
    NSString *_device;
    NSSet<NSString *> *_core, *_extra;
    NSMutableSet<NSString *> *_folders;
    NSMutableDictionary<NSString *, MWPart *> *_parts;
    // iOS checks the manifest against directory listings after the upload.
    // This in-memory catalogue records completed transfers, including filtered
    // file IDs. Only _parts can supply bytes or be published for import.
    NSMutableDictionary<NSString *, NSMutableDictionary<NSString *, NSNumber *> *> *_inventory;
    uint64_t _limit, _charged, _untilCheck;
    BOOL _published;
    NSMutableData *_buffer;
}

- (instancetype)initWithRoot:(NSURL *)session device:(NSString *)udid
                       limit:(uint64_t)limit extra:(NSArray<NSString *> *)extra {
    if (!(self=[super init])) return nil;
    _dir=-1;
    if (!limit || !session.isFileURL ||
        [udid rangeOfString:@"\\A(?:[0-9a-fA-F]{40}|[0-9a-fA-F]{8}-[0-9a-fA-F]{16})\\z"
                    options:NSRegularExpressionSearch].location==NSNotFound || !udid.length) return nil;
    _core=[NSSet setWithArray:@[ChatID,WalID,PrefID,@"Manifest.db",@"Manifest.db-wal",
                                @"Status.plist",@"Manifest.plist"]];
    NSCharacterSet *invalid=[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"].invertedSet;
    for (NSString *s in extra)
        if (![s isKindOfClass:NSString.class] || s.length!=40 ||
            [s rangeOfCharacterFromSet:invalid].length) return nil;
    _extra=[NSSet setWithArray:extra ?: @[]];
    int parent=open(session.fileSystemRepresentation,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
    if (Private(parent) && !mkdirat(parent,udid.UTF8String,0700))
        _dir=openat(parent,udid.UTF8String,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
    if (parent>=0) close(parent);
    if (!Private(_dir)) return nil;
    _device=udid.copy;
    _parts=[NSMutableDictionary dictionary];
    _inventory=[NSMutableDictionary dictionary];
    _folders=[NSMutableSet setWithObject:_device];
    _limit=limit;
    _buffer=[NSMutableData dataWithLength:Chunk];
    return self;
}
- (void)dealloc { if (_dir>=0) close(_dir); }

// A device can refer to the same file as UDID/Snapshot/Manifest.db on one
// operation and Snapshot/Manifest.db on another. All operations must resolve
// to the same virtual key. Only the device identifier is case-insensitive.
- (NSString *)path:(id)p {
    if (![p isKindOfClass:NSString.class] || [p length]>MaxName ||
        [p rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].length ||
        [p containsString:@"\\"] || [p containsString:@"//"]) return nil;
    if ([p hasSuffix:@"/"]) p=[p substringToIndex:[p length]-1];
    if (![p length] || [p isEqual:@"."]) return @"";
    if ([p hasPrefix:@"/"]) return nil;
    NSArray<NSString *> *parts=[p componentsSeparatedByString:@"/"];
    if ([parts containsObject:@"."] || [parts containsObject:@".."]) return nil;
    NSString *head=parts.firstObject;
    if ([head isEqual:_device]) return p;
    if (head.length==_device.length && [head canBeConvertedToEncoding:NSASCIIStringEncoding] &&
        [head caseInsensitiveCompare:_device]==NSOrderedSame)
        return [_device stringByAppendingString:[p substringFromIndex:head.length]];

    // Permit only defined relative backup paths. Do not silently re-root a
    // different UDID, arbitrary path or filename that merely ends in a key.
    NSUInteger offset=[head isEqual:@"Snapshot"] ? 1 : 0;
    NSUInteger depth=parts.count-offset;
    if (depth>2) return nil;
    if (depth==1) {
        NSString *leaf=parts.lastObject;
        if (!Hex(leaf,2) && !Hex(leaf,40) && ![_core containsObject:leaf] &&
            ![leaf isEqual:@"Info.plist"] && ![leaf isEqual:@"Manifest.db-shm"]) return nil;
    } else if (depth==2) {
        NSString *shard=parts[offset], *fileID=parts.lastObject;
        if (!Hex(shard,2) || !Hex(fileID,40) || ![fileID hasPrefix:shard]) return nil;
    }
    return [_device stringByAppendingFormat:@"/%@",p];
}

- (void)rememberParent:(NSString *)path {
    NSString *parent=path.stringByDeletingLastPathComponent;
    while (parent.length && ![_folders containsObject:parent]) {
        [_folders addObject:parent];
        parent=parent.stringByDeletingLastPathComponent;
    }
}

- (BOOL)hasBackupLayout:(NSString *)path {
    // Both snapshot paths and final sharded paths end in the backup ID.
    // Never use the descriptive device-side name to authorize a write.
    NSString *key=path.lastPathComponent;
    NSString *parent=path.stringByDeletingLastPathComponent;
    if (key.length==40 && [parent.lastPathComponent isEqual:[key substringToIndex:2]])
        parent=parent.stringByDeletingLastPathComponent;
    if ([parent.lastPathComponent isEqual:@"Snapshot"]) parent=parent.stringByDeletingLastPathComponent;
    return [parent isEqual:_device];
}

- (NSString *)keyForPath:(NSString *)path {
    NSString *key=path.lastPathComponent;
    return ([_core containsObject:key] || [_extra containsObject:key]) &&
        [self hasBackupLayout:path] ? key : nil;
}

- (void)record:(NSString *)path size:(uint64_t)size {
    NSString *directory=path.stringByDeletingLastPathComponent;
    NSMutableDictionary *entries=_inventory[directory];
    if (!entries) {
        _inventory[directory]=entries=[NSMutableDictionary dictionary];
        [self rememberParent:path];
    }
    entries[path.lastPathComponent]=@(size);
}

- (BOOL)charge:(uint64_t)n part:(MWPart *)part {
    // Leave room to open the database and manifest in the private reader.
    // Media are released as the import progresses, not copied all at once.
    uint64_t cost=[_core containsObject:part.key] ? 2*n : n;
    if (cost>_limit-_charged) { _outOfSpace=YES; return NO; }
    if (cost>=_untilCheck) {
        struct statfs volume;
        if (fstatfs(_dir,&volume) || (uint64_t)volume.f_bavail*volume.f_bsize < (1ULL<<30)+cost) {
            _outOfSpace=YES; return NO;
        }
        _untilCheck=8*1024*1024;
    }
    _untilCheck-=MIN(_untilCheck,cost);
    part.charge+=cost;
    _charged+=cost;
    return YES;
}

- (BOOL)discard:(NSString *)path {
    MWPart *p=_parts[path];
    if (p) {
        if (unlinkat(_dir,p.name.UTF8String,0)) return NO;
        _charged-=p.charge;
        _retainedBytes-=p.size;
        [_parts removeObjectForKey:path];
    }
    [_inventory[path.stringByDeletingLastPathComponent] removeObjectForKey:path.lastPathComponent];
    return YES;
}

- (BOOL)payload:(MWBackupRead)read path:(NSString *)path end:(BOOL *)end {
    NSString *key=[self keyForPath:path];
    MWPart *part=nil;
    int fd=-1;
    BOOL saved=NO;
    uint64_t bytes=0;
    if (key) {
        part=[MWPart new];
        part.key=key;
        part.name=NSUUID.UUID.UUIDString;
        if (![self discard:path]) return NO;
        fd=openat(_dir,part.name.UTF8String,O_CREAT|O_EXCL|O_WRONLY|O_CLOEXEC|O_NOFOLLOW,0600);
        if (fd<0) { _outOfSpace=errno==ENOSPC; return NO; }
    }
    @try {
        BOOL hadData=NO;
        for (;;) {
            uint32_t n;
            uint8_t code;
            if (!Word(read,&n)) return NO;
            if (!n) {
                if (!hadData) return NO;
                *end=YES;
                break;
            }
            if (!read(&code,1) || (code!=0x0c && code!=0 && code!=0x0b)) return NO;
            --n;
            if (!code && n) return NO;
            while (n) {
                uint32_t count=MIN(n,Chunk);
                void *buffer=_buffer.mutableBytes;
                if (!read(buffer,count)) return NO;
                if (code==0x0c) {
                    _payloadBytes+=count;
                    bytes+=count;
                }
                if (part && code==0x0c) {
                    // Charge at least one allocation block for small files.
                    uint64_t size=part.size+count;
                    uint64_t rounded=(size+4095)&~4095ULL;
                    if (![self charge:rounded-((part.size+4095)&~4095ULL) part:part]) return NO;
                    for (uint32_t written=0; written<count; ) {
                        ssize_t m=write(fd,(char *)buffer+written,count-written);
                        if (m<0 && errno==EINTR) continue;
                        if (m<=0) { _outOfSpace=errno==ENOSPC; return NO; }
                        written+=(uint32_t)m;
                    }
                    part.size=size;
                    _retainedBytes+=count;
                }
                n-=count;
            }
            // Some versions terminate a data sequence with a remote status.
            // An error without data means this file was unavailable.
            if (code==0x0b && !hadData) return YES;
            if (code!=0x0c) break;
            hadData=YES;
        }
        if (part) {
            int rc=close(fd);
            fd=-1;
            if (rc) return NO;
            _parts[path]=part;
            saved=YES;
        }
        // Never index a descriptive device path, an arbitrary filename or a
        // partial transfer. An empty regular file still has a directory entry.
        if (part || (Hex(path.lastPathComponent,40) && [self hasBackupLayout:path]))
            [self record:path size:bytes];
        _completedFiles++;
        return YES;
    } @finally {
        if (fd>=0) close(fd);
        if (part && !saved) {
            unlinkat(_dir,part.name.UTF8String,0);
            _charged-=part.charge;
            _retainedBytes-=part.size;
        }
    }
}

- (BOOL)receiveFiles:(MWBackupRead)read {
    if (_published) return NO;
    for (;;) @autoreleasepool {
        uint32_t n;
        if (!Word(read,&n)) return NO;
        if (!n) return YES;
        void *buffer=_buffer.mutableBytes;
        if (n>MaxName || !read(buffer,n) || !Word(read,&n) || !n || n>MaxName || !read(buffer,n)) return NO;
        NSString *path=[self path:[[NSString alloc] initWithBytes:buffer length:n encoding:NSUTF8StringEncoding]];
        BOOL end=NO;
        if (!path.length || ![self payload:read path:path end:&end]) return NO;
        if (end) return YES;
    }
}

- (NSDictionary *)sendFiles:(NSArray *)array write:(MWBackupWrite)write {
    if (_published || array.count<2 || ![array[1] isKindOfClass:NSArray.class]) return nil;
    NSMutableDictionary *errors=[NSMutableDictionary dictionary];
    for (NSString *raw in array[1]) @autoreleasepool {
        NSString *path=[self path:raw];
        if (!path.length) return nil;
        NSData *name=[raw dataUsingEncoding:NSUTF8StringEncoding];
        if (!Emit(write,(uint32_t)name.length) || !write(name.bytes,(uint32_t)name.length)) return nil;
        MWPart *p=_parts[path];
        if (p) {
            int fd=openat(_dir,p.name.UTF8String,O_RDONLY|O_CLOEXEC|O_NOFOLLOW);
            if (fd<0) return nil;
            @try {
                uint64_t sent=0;
                while (sent<p.size) {
                    ssize_t n=read(fd,_buffer.mutableBytes,MIN(p.size-sent,Chunk));
                    if (n<0 && errno==EINTR) continue;
                    if (n<=0 || !Frame(write,0x0c,_buffer.bytes,(uint32_t)n)) return nil;
                    sent+=n;
                }
            } @finally { close(fd); }
        } else if ([path isEqual:[_device stringByAppendingString:@"/Info.plist"]]) {
            NSDictionary *meta=@{@"Target Identifier":_device,@"Target Type":@"Device",
                @"Unique Identifier":_device.uppercaseString,@"Device Name":@"iPhone",
                @"Display Name":@"iPhone",@"Last Backup Date":[NSDate date]};
            NSData *info=[NSPropertyListSerialization dataWithPropertyList:meta format:NSPropertyListXMLFormat_v1_0 options:0 error:nil];
            if (!info || !Frame(write,0x0c,info.bytes,(uint32_t)info.length)) return nil;
        } else {
            if (_inventory[path.stringByDeletingLastPathComponent][path.lastPathComponent])
                _filteredReadback=YES;
            errors[raw]=@{@"DLFileErrorCode":@(-6),@"DLFileErrorString":@"File not found"};
            if (!Frame(write,6,"File not found",14)) return nil;
            continue;
        }
        if (!Frame(write,0,NULL,0)) return nil;
    }
    return Emit(write,0) ? errors : nil;
}

- (BOOL)relocate:(NSString *)old to:(NSString *)dest copy:(BOOL)copy {
    if ([old isEqual:dest]) return YES;
    MWPart *p=_parts[old];
    NSNumber *size=_inventory[old.stringByDeletingLastPathComponent][old.lastPathComponent];
    if (!p) {
        // Snapshot moves also apply to files whose contents were discarded.
        // Never let one replace a retained file or turn into a selected ID.
        if ([self keyForPath:dest]) return NO;
        if (!size) return YES;
        if (![old.lastPathComponent isEqual:dest.lastPathComponent] || ![self hasBackupLayout:dest]) return NO;
        [self record:dest size:size.unsignedLongLongValue];
        return copy || [self discard:old];
    }
    if (![p.key isEqual:[self keyForPath:dest]]) return NO;
    if (![self discard:dest]) return NO;
    if (copy) {
        MWPart *clone=[MWPart new];
        clone.name=NSUUID.UUID.UUIDString;
        clone.key=p.key;
        clone.size=p.size;
        // Local copies are rare for a fresh backup. Never permit hard links
        // to survive in the working tree consumed by the archive reader.
        if (![self charge:((p.size+4095)&~4095ULL) part:clone] ||
            clonefileat(_dir,p.name.UTF8String,_dir,clone.name.UTF8String,CLONE_NOFOLLOW)) return NO;
        _retainedBytes+=clone.size;
        p=clone;
    } else {
        [_parts removeObjectForKey:old];
        [_inventory[old.stringByDeletingLastPathComponent] removeObjectForKey:old.lastPathComponent];
    }
    _parts[dest]=p;
    [self record:dest size:p.size];
    return YES;
}

- (BOOL)change:(NSString *)old to:(NSString *)dest copy:(BOOL)copy {
    if (!old.length || (dest && !dest.length)) return NO;
    if (![_folders containsObject:old])
        return dest ? [self relocate:old to:dest copy:copy] : [self discard:old];
    NSString *prefix=[old stringByAppendingString:@"/"];
    if ([old isEqual:dest]) return YES;
    if ([dest hasPrefix:prefix]) return NO;
    for (NSString *dir in _inventory.allKeys) @autoreleasepool {
        if (![dir isEqual:old] && ![dir hasPrefix:prefix]) continue;
        for (NSString *leaf in _inventory[dir].allKeys) @autoreleasepool {
            NSString *key=[dir stringByAppendingPathComponent:leaf];
            if (dest) {
                NSString *next=[dest stringByAppendingString:[key substringFromIndex:old.length]];
                if (![self relocate:key to:next copy:copy]) return NO;
            } else if (![self discard:key]) return NO;
        }
        if (!copy) [_inventory removeObjectForKey:dir];
    }
    for (NSString *key in _folders.allObjects) {
        if (![key hasPrefix:prefix] && ![key isEqual:old]) continue;
        if (!copy) [_folders removeObject:key];
        if (dest) [_folders addObject:[dest stringByAppendingString:[key substringFromIndex:old.length]]];
    }
    return YES;
}

- (id)handleMessage:(NSArray *)a {
    if (_published || !a.count || ![a[0] isKindOfClass:NSString.class]) return nil;
    NSString *op=a[0];
    // Logical capacity of a streaming destination. The physical write cap
    // applies only to retained data, not to the whole incoming device stream.
    if ([op isEqual:@"DLMessageGetFreeDiskSpace"]) return @(1ULL<<44);
    if ([op isEqual:@"DLMessagePurgeDiskSpace"]) return NSNull.null;
    if (a.count<2) return nil;
    id arg=a[1];
    if ([op isEqual:@"DLMessageCreateDirectory"]) {
        NSString *path=[self path:arg];
        if (!path) return nil;
        [self rememberParent:path];
        [_folders addObject:path];
        return @YES;
    }
    if ([op isEqual:@"DLContentsOfDirectory"] || [op isEqual:@"DLMessageContentsOfDirectory"]) {
        NSString *path=[self path:arg];
        if (!path) return nil;
        NSMutableDictionary *list=[NSMutableDictionary dictionary];
        NSDate *now=NSDate.date;
        for (NSString *dir in _folders)
            if (dir.length && [dir.stringByDeletingLastPathComponent isEqual:path])
                list[dir.lastPathComponent]=@{@"DLFileType":@"DLFileTypeDirectory",@"DLFileSize":@0,@"DLFileModificationDate":now};
        NSDictionary *entries=_inventory[path];
        for (NSString *leaf in entries)
            list[leaf]=@{@"DLFileType":@"DLFileTypeRegular",@"DLFileSize":entries[leaf],@"DLFileModificationDate":now};
        return list;
    }
    if ([op isEqual:@"DLMessageMoveFiles"] || [op isEqual:@"DLMessageMoveItems"]) {
        if (![arg isKindOfClass:NSDictionary.class]) return nil;
        for (NSString *key in arg) @autoreleasepool {
            NSString *dest=[self path:arg[key]];
            if (!dest.length || ![self change:[self path:key] to:dest copy:NO]) return nil;
        }
    } else if ([op isEqual:@"DLMessageRemoveFiles"] || [op isEqual:@"DLMessageRemoveItems"]) {
        if (![arg isKindOfClass:NSArray.class]) return nil;
        for (NSString *key in arg) @autoreleasepool {
            if (![self change:[self path:key] to:nil copy:NO]) return nil;
        }
    } else if ([op isEqual:@"DLMessageCopyItem"]) {
        NSString *dest=a.count>=3 ? [self path:a[2]] : nil;
        if (!dest.length || ![self change:[self path:arg] to:dest copy:YES]) return nil;
    } else return NSNull.null;
    return @{};
}

- (BOOL)finished {
    if (_published) return YES;
    // Publish only local constants and validated IDs. An unfinished snapshot
    // can never supply a file instead of the final version of that file.
    NSMutableDictionary<NSString *,MWPart *> *ready=[NSMutableDictionary dictionary];
    for (NSString *path in _parts) @autoreleasepool {
        MWPart *p=_parts[path];
        NSString *direct=[_device stringByAppendingPathComponent:p.key];
        NSString *sharded=p.key.length==40 ? [[_device stringByAppendingPathComponent:[p.key substringToIndex:2]]
                                             stringByAppendingPathComponent:p.key] : nil;
        if ([path isEqual:direct] || [path isEqual:sharded]) {
            if (ready[p.key]) return NO;
            ready[p.key]=p;
        }
    }
    for (NSString *required in @[ChatID,@"Manifest.db",@"Manifest.plist",@"Status.plist"])
        if (!ready[required].size) return NO;
    for (NSString *path in _parts.allKeys) @autoreleasepool {
        MWPart *p=_parts[path];
        if (p!=ready[p.key] && ![self discard:path]) return NO;
    }
    for (NSString *key in ready) @autoreleasepool {
        int dir=_dir;
        if (key.length==40) {
            const char *shard=[key substringToIndex:2].UTF8String;
            if (mkdirat(_dir,shard,0700) && errno!=EEXIST) return NO;
            dir=openat(_dir,shard,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
            if (!Private(dir)) { if (dir>=0) close(dir); return NO; }
        }
        int rc=renameatx_np(_dir,ready[key].name.UTF8String,dir,key.UTF8String,RENAME_EXCL);
        if (dir!=_dir) close(dir);
        if (rc) return NO;
    }
    _published=YES;
    _inventory=nil;
    return YES;
}
@end
