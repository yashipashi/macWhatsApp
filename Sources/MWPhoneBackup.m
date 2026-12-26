#define __STDC_WANT_LIB_EXT1__ 1
#import "MWPhoneBackup.h"
#import <CommonCrypto/CommonCryptor.h>
#import <CommonCrypto/CommonDigest.h>
#import <CommonCrypto/CommonKeyDerivation.h>
#import <CommonCrypto/CommonSymmetricKeywrap.h>
#import <fcntl.h>
#import <sqlite3.h>
#import <sys/file.h>
#import <sys/stat.h>
#import <sys/mount.h>
#import <unistd.h>

NSErrorDomain const MWPhoneBackupErrorDomain = @"org.macWhatsApp.native.phone-backup";
NSInteger const MWPhonePasswordRequired = 1;
static NSString *const WhatsAppGroup = @"AppDomainGroup-group.net.whatsapp.WhatsApp.shared";
static NSString *const ChatStore = @"ChatStorage.sqlite";

static BOOL Failure(NSError **error, NSInteger code, NSString *message) {
    if (error) *error = [NSError errorWithDomain:MWPhoneBackupErrorDomain code:code
                                       userInfo:@{NSLocalizedDescriptionKey:message}];
    return NO;
}

// Every input path is relative to the selected backup's open directory.
// O_NOFOLLOW_ANY rejects both symlinked shards and symlinked payloads.
static int Input(int root, NSString *name, struct stat *st) {
    int fd = openat(root, name.fileSystemRepresentation, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY);
    if (fd < 0) return -1;
    if (fstat(fd, st) != 0 || !S_ISREG(st->st_mode)) {
        close(fd);
        errno = EINVAL;
        return -1;
    }
    return fd;
}

static NSDictionary *ReadPlist(int root, NSString *name, size_t limit) {
    struct stat st;
    int fd = Input(root, name, &st);
    if (fd < 0) return nil;
    NSMutableData *data = nil;
    if (st.st_size > 0 && (uint64_t)st.st_size <= limit) {
        data = [NSMutableData dataWithLength:st.st_size];
        size_t cursor = 0;
        while (cursor < data.length) {
            ssize_t n = read(fd, (uint8_t *)data.mutableBytes + cursor, data.length - cursor);
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) { data = nil; break; }
            cursor += n;
        }
    }
    close(fd);
    if (!data) return nil;
    id value = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL];
    return [value isKindOfClass:NSDictionary.class] ? value : nil;
}

static void Forget(NSMutableData *key) {
    if (key.length) memset_s(key.mutableBytes, key.length, 0, key.length);
}

// Finder uses RFC 3394 with the default IV for both class and file keys.
// Only CommonCrypto receives the keys. No backup password is persisted.
static NSMutableData *Unwrap(NSData *key, NSData *wrapped) {
    if (key.length != 32 || wrapped.length != 40) return nil;
    size_t length = 32;
    NSMutableData *result = [NSMutableData dataWithLength:length];
    if (CCSymmetricKeyUnwrap(kCCWRAPAES, CCrfc3394_iv, CCrfc3394_ivLen,
                             key.bytes, key.length, wrapped.bytes, wrapped.length,
                             result.mutableBytes, &length) != kCCSuccess || length != 32) {
        Forget(result);
        return nil;
    }
    return result;
}

static uint32_t Integer(NSData *field) {
    return field.length == 4 ? OSReadBigInt32(field.bytes, 0) : 0;
}

// The first UUID belongs to the backup. Later UUIDs begin class records.
// Accept password-wrapped classes only, using the parameters in the keybag.
static NSDictionary *Unlock(NSData *bag, NSString *password) {
    if (![bag isKindOfClass:NSData.class] || bag.length > 1024 * 1024) return nil;
    NSMutableDictionary *header = [NSMutableDictionary dictionary];
    NSMutableDictionary *record = header;
    NSMutableArray *classes = [NSMutableArray array];
    for (NSUInteger i = 0; i < bag.length;) {
        if (bag.length - i < 8) return nil;
        NSString *tag = [[NSString alloc] initWithBytes:(const uint8_t *)bag.bytes + i
                                                 length:4 encoding:NSASCIIStringEncoding];
        NSUInteger len = OSReadBigInt32(bag.bytes, i + 4);
        i += 8;
        if (!tag || len > bag.length - i) return nil;
        if ([tag isEqual:@"UUID"] && header[tag]) {
            if (classes.count >= 64) return nil;
            record = [NSMutableDictionary dictionary];
            [classes addObject:record];
        }
        record[tag] = [bag subdataWithRange:NSMakeRange(i, len)];
        i += len;
    }
    NSData *salt = header[@"SALT"], *extra = header[@"DPSL"];
    uint32_t rounds = Integer(header[@"ITER"]), preRounds = Integer(header[@"DPIC"]);
    if (Integer(header[@"TYPE"]) != 1 || !classes.count || !salt.length || !rounds || rounds > 50000000 ||
        ((extra || header[@"DPIC"]) && (!extra.length || !preRounds || preRounds > 50000000))) return nil;

    const char *bytes = password.UTF8String;
    size_t length = [password lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    if (!bytes) return nil;
    NSMutableData *stage = [NSMutableData dataWithLength:32];
    if (extra) {
        if (CCKeyDerivationPBKDF(kCCPBKDF2, bytes, length, extra.bytes, extra.length,
                                 kCCPRFHmacAlgSHA256, preRounds, stage.mutableBytes, 32) != kCCSuccess) {
            Forget(stage);
            return nil;
        }
        bytes = stage.bytes;
        length = stage.length;
    }
    NSMutableData *derived = [NSMutableData dataWithLength:32];
    int status = CCKeyDerivationPBKDF(kCCPBKDF2, bytes, length, salt.bytes, salt.length,
                                       kCCPRFHmacAlgSHA1, rounds, derived.mutableBytes, 32);
    Forget(stage);
    NSMutableDictionary *keys = [NSMutableDictionary dictionary];
    if (status == kCCSuccess) {
        for (NSDictionary *item in classes) {
            uint32_t identifier = Integer(item[@"CLAS"]);
            if (!identifier || !(Integer(item[@"WRAP"]) & 2) || keys[@(identifier)]) continue;
            NSMutableData *key = Unwrap(derived, item[@"WPKY"]);
            if (key) keys[@(identifier)] = key;
        }
    }
    Forget(derived);
    return keys;
}

static NSMutableData *FileKey(NSDictionary *classes, NSData *wrapped, NSInteger protectionClass) {
    if (![wrapped isKindOfClass:NSData.class] || wrapped.length != 44) return nil;
    // ManifestKey includes its class as a little-endian prefix. For a backup
    // file use the explicit ProtectionClass in its MBFile when available.
    if (!protectionClass) protectionClass = OSReadLittleInt32(wrapped.bytes, 0);
    return Unwrap(classes[@(protectionClass)], [wrapped subdataWithRange:NSMakeRange(4, 40)]);
}

// Decode only the two fields required for a backup payload. Never instantiate
// an arbitrary archived class from a user-supplied Files.file column.
@interface MWBackupFile : NSObject <NSSecureCoding>
@property (readonly) int64_t size;
@property (readonly) NSInteger protectionClass;
@property (readonly) NSData *wrappedKey;
@end

@implementation MWBackupFile
+ (BOOL)supportsSecureCoding { return YES; }
- (instancetype)initWithCoder:(NSCoder *)coder {
    if ((self = [super init])) {
        if (![coder containsValueForKey:@"Size"]) return nil;
        _size = [coder decodeInt64ForKey:@"Size"];
        if ([coder containsValueForKey:@"ProtectionClass"])
            _protectionClass = [coder decodeIntegerForKey:@"ProtectionClass"];
        if ([coder containsValueForKey:@"EncryptionKey"])
            _wrappedKey = [coder decodeObjectOfClass:NSData.class forKey:@"EncryptionKey"];
    }
    return self;
}
- (void)encodeWithCoder:(NSCoder *)coder { [self doesNotRecognizeSelector:_cmd]; }
@end

static MWBackupFile *Metadata(NSData *blob) {
    if (!blob.length || blob.length > 1024 * 1024) return nil;
    @try {
        NSKeyedUnarchiver *unarchiver = [[NSKeyedUnarchiver alloc] initForReadingFromData:blob error:NULL];
        unarchiver.requiresSecureCoding = YES;
        unarchiver.decodingFailurePolicy = NSDecodingFailurePolicySetErrorAndReturn;
        [unarchiver setClass:MWBackupFile.class forClassName:@"MBFile"];
        MWBackupFile *value = [unarchiver decodeObjectOfClass:MWBackupFile.class forKey:NSKeyedArchiveRootObjectKey];
        [unarchiver finishDecoding];
        return unarchiver.error ? nil : value;
    } @catch (NSException *exception) {
        return nil;
    }
}

// Stream even multi-gigabyte stores. Backup files may have up to one extra
// AES block of padding. The archived size is authoritative for those files.
static BOOL Stream(int input, int output, int64_t size, NSData *key) {
    CCCryptorRef decryptor = NULL;
    if (key && CCCryptorCreate(kCCDecrypt, kCCAlgorithmAES, 0, key.bytes, key.length,
                               NULL, &decryptor) != kCCSuccess) return NO;
    const size_t chunk = 128 * 1024;
    uint8_t *buffer = malloc(chunk * 2 + kCCBlockSizeAES128);
    BOOL ok = buffer != NULL;
    int64_t total = 0;
    while (ok) {
        ssize_t n = read(input, buffer, chunk);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0) { ok = NO; break; }
        size_t count = n;
        uint8_t *bytes = buffer;
        if (decryptor) {
            bytes += chunk;
            CCCryptorStatus rc = n ? CCCryptorUpdate(decryptor, buffer, n, bytes, chunk + 16, &count)
                                  : CCCryptorFinal(decryptor, bytes, chunk + 16, &count);
            if (rc != kCCSuccess) { ok = NO; break; }
        }
        total += count;
        if (total > size) {
            if (total - size > (decryptor ? 16 : 0)) { ok = NO; break; }
            count -= MIN((size_t)(total - size), count);
        }
        while (count) {
            ssize_t written = write(output, bytes, count);
            if (written < 0 && errno == EINTR) continue;
            if (written <= 0) { ok = NO; break; }
            bytes += written;
            count -= written;
        }
        if (!n) break;
    }
    if (decryptor) CCCryptorRelease(decryptor);
    free(buffer);
    return ok && total >= size;
}

static BOOL Transfer(int root, NSString *source, NSURL *destination, NSMutableData *key,
                     int64_t size, BOOL optional, struct stat *copied, NSError **error) {
    struct stat st;
    int input = Input(root, source, &st);
    if (input < 0 && optional && errno == ENOENT) {
        Forget(key);
        return YES;
    }
    BOOL ok = NO;
    if (input >= 0) {
        if (size == -1) size = st.st_size;
        if (size >= 0 && size <= st.st_size && st.st_size - size <= (key ? 16 : 0)) {
            int out = open(destination.fileSystemRepresentation, O_WRONLY | O_CLOEXEC | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
            if (out >= 0) {
                struct statfs volume;
                uint64_t free = fstatfs(out, &volume) ? 0 : (uint64_t)volume.f_bavail * volume.f_bsize;
                ok = free > (uint64_t)size && free - size >= (512ULL << 20) && Stream(input, out, size, key);
                if (close(out) != 0) ok = NO;
                if (!ok) unlink(destination.fileSystemRepresentation);
            }
        }
        close(input);
    }
    Forget(key);
    if (ok && copied) *copied = st;
    return ok || Failure(error, 2, @"Could not copy a backup file. Check the backup, file permissions and available disk space.");
}

// SHA-1 is Finder's filename convention, never a content authenticity check.
// Verify the manifest's fileID so another backup domain cannot be substituted.
static NSString *FileID(NSString *relativePath) {
    NSData *data = [[NSString stringWithFormat:@"%@-%@", WhatsAppGroup, relativePath]
                    dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA1_DIGEST_LENGTH];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    CC_SHA1(data.bytes, (CC_LONG)data.length, digest);
#pragma clang diagnostic pop
    char hex[CC_SHA1_DIGEST_LENGTH * 2 + 1];
    for (unsigned i = 0; i < sizeof(digest); i++) snprintf(hex + 2*i, 3, "%02x", digest[i]);
    return [NSString stringWithUTF8String:hex];
}

static NSString *PhoneNumber(NSDictionary *preferences) {
    NSString *jid = preferences[@"OwnJabberID"];
    if (![jid isKindOfClass:NSString.class] || jid.length > 48) return @"";
    NSRange match = [jid rangeOfString:@"^[0-9]{5,15}(:[0-9]+)?@s\\.whatsapp\\.net$" options:NSRegularExpressionSearch];
    if (match.length != jid.length || !jid.length) return @"";
    return [[jid componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@":@"]] firstObject];
}

typedef NS_ENUM(NSInteger, Lookup) { Absent, Found, Damaged };

static NSURL *ScratchArea(void) {
    return [NSFileManager.defaultManager.temporaryDirectory URLByAppendingPathComponent:
            @"org.macWhatsApp.native.PhoneReader" isDirectory:YES];
}

static BOOL PrivateDirectory(NSURL *url) {
    struct stat st;
    return lstat(url.fileSystemRepresentation, &st) == 0 && S_ISDIR(st.st_mode) &&
           st.st_uid == geteuid() && !(st.st_mode & 0077);
}

// A caller-supplied flag or a marker next to a Finder backup is insufficient.
// Walk the fixed USB workspace with directory descriptors, and verify that its
// current generation still contains the very same open backup directory.
static int PrivateChild(int parent, NSString *name) {
    int fd = openat(parent, name.fileSystemRepresentation, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW);
    if (fd < 0) return -1;
    struct stat st;
    if (!fstat(fd, &st) && st.st_uid == geteuid() && (st.st_mode & 0777) == 0700) return fd;
    close(fd);
    return -1;
}

static BOOL OwnedUSB(NSURL *url, int root) {
    NSString *session = url.URLByDeletingLastPathComponent.lastPathComponent;
    NSString *device = url.lastPathComponent;
    if (root < 0 || ![session hasPrefix:@"Import-"] ||
        ![[NSUUID alloc] initWithUUIDString:[session substringFromIndex:7]] ||
        [device rangeOfString:@"\\A(?:[0-9a-fA-F]{40}|[0-9a-fA-F]{8}-[0-9a-fA-F]{16})\\z"
                      options:NSRegularExpressionSearch].location == NSNotFound) return NO;
    NSString *basePath = [NSFileManager.defaultManager.temporaryDirectory.path
                          stringByAppendingPathComponent:@"org.macWhatsApp.native.USBBackups"];
    int base = PrivateChild(AT_FDCWD, basePath);
    if (base < 0) return NO;
    int folder = PrivateChild(base, session);
    close(base);
    if (folder < 0) return NO;
    struct stat marker, original, current;
    int child = PrivateChild(folder, device);
    BOOL ok = child >= 0 && !fstat(root, &original) && !fstat(child, &current) &&
        original.st_dev == current.st_dev && original.st_ino == current.st_ino &&
        !fstatat(folder, ".temporary-phone-backup", &marker, AT_SYMLINK_NOFOLLOW) &&
        S_ISREG(marker.st_mode) && marker.st_uid == geteuid() && marker.st_nlink == 1 && !(marker.st_mode & 0077);
    if (child >= 0) close(child);
    close(folder);
    return ok;
}

static void Consume(NSURL *url, int root, NSString *fileID, struct stat copied) {
    if (!url || copied.st_nlink != 1 || copied.st_uid != geteuid() || !OwnedUSB(url, root)) return;
    int shard = openat(root, [fileID substringToIndex:2].UTF8String, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW);
    if (shard < 0) return;
    struct stat file;
    if (!fstatat(shard, fileID.UTF8String, &file, AT_SYMLINK_NOFOLLOW) && S_ISREG(file.st_mode) &&
        file.st_nlink == 1 && file.st_uid == geteuid() &&
        file.st_ino == copied.st_ino && file.st_dev == copied.st_dev)
        unlinkat(shard, fileID.UTF8String, 0);
    close(shard);
}

@implementation MWPhoneBackup {
    int _root, _lease;
    NSURL *_work, *_usbRoot;
    dev_t _homeVolume;
    NSDictionary<NSNumber *, NSMutableData *> *_classes;
    sqlite3 *_manifest;
    sqlite3_stmt *_lookup;
}

- (instancetype)initForReading {
    if ((self = [super init])) _root = _lease = -1;
    return self;
}

// The decrypted SQLite copies can outlive normal cleanup if the process is
// killed. Reclaim only our marked UUID directories, never another live job.
+ (void)cleanupAbandonedBackups {
    NSURL *base = ScratchArea();
    if (!PrivateDirectory(base)) return;
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSURL *dir in [fm contentsOfDirectoryAtURL:base includingPropertiesForKeys:nil options:0 error:NULL]) {
        if (![[NSUUID alloc] initWithUUIDString:dir.lastPathComponent] || !PrivateDirectory(dir)) continue;
        struct stat st;
        int fd = open([dir URLByAppendingPathComponent:@".reading"].fileSystemRepresentation,
                      O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
        if (fd < 0) continue;
        if (!fstat(fd, &st) && S_ISREG(st.st_mode) && st.st_uid == geteuid() && st.st_nlink == 1 &&
            !(st.st_mode & 0077) && !flock(fd, LOCK_EX | LOCK_NB))
            [fm removeItemAtURL:dir error:NULL];
        close(fd);
    }
}

+ (instancetype)openURL:(NSURL *)url password:(NSString *)password error:(NSError **)error {
    MWPhoneBackup *backup = [[self alloc] initForReading];
    if (![backup prepare:url password:password error:error]) {
        [backup close];
        return nil;
    }
    return backup;
}

- (void)close {
    if (_lookup) { sqlite3_finalize(_lookup); _lookup = NULL; }
    if (_manifest) { sqlite3_close_v2(_manifest); _manifest = NULL; }
    if (_root >= 0) { close(_root); _root = -1; }
    for (NSMutableData *key in _classes.allValues) Forget(key);
    _classes = nil;
    if (_work) {
        [NSFileManager.defaultManager removeItemAtURL:_work error:NULL];
        _work = nil;
    }
    if (_lease >= 0) { close(_lease); _lease = -1; }
}

- (void)dealloc { [self close]; }

- (BOOL)prepare:(NSURL *)url password:(NSString *)password error:(NSError **)error {
    if ([url.lastPathComponent isEqual:@"Manifest.db"]) url = url.URLByDeletingLastPathComponent;
    if (!url.isFileURL || (_root = open(url.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)) < 0)
        return Failure(error, 2, @"Choose a readable iPhone backup folder containing Manifest.db.");
    struct stat home;
    if (OwnedUSB(url, _root) && !stat(NSHomeDirectory().fileSystemRepresentation, &home)) {
        _usbRoot = url;
        _homeVolume = home.st_dev;
    }
    NSDictionary *status = ReadPlist(_root, @"Status.plist", 1024 * 1024);
    if (![status[@"SnapshotState"] isEqual:@"finished"])
        return Failure(error, 2, @"Choose a completed iPhone backup. If a backup is running, wait until it finishes.");
    NSDictionary *plist = ReadPlist(_root, @"Manifest.plist", 32 * 1024 * 1024);
    if (![plist[@"IsEncrypted"] isKindOfClass:NSNumber.class])
        return Failure(error, 2, @"Could not read Manifest.plist. Choose the folder for a single Finder backup.");
    NSDictionary *lockdown = plist[@"Lockdown"];
    NSString *name = [lockdown isKindOfClass:NSDictionary.class] ? lockdown[@"DeviceName"] : nil;
    if (![name isKindOfClass:NSString.class] || !name.length)
        name = ReadPlist(_root, @"Info.plist", 32 * 1024 * 1024)[@"Device Name"];
    _deviceName = [name isKindOfClass:NSString.class] && name.length && name.length <= 120 &&
        ![name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].length ? name : @"iPhone";

    if ([plist[@"IsEncrypted"] boolValue]) {
        if (!password) return Failure(error, MWPhonePasswordRequired, @"Enter this local iPhone backup’s password.");
        _classes = Unlock(plist[@"BackupKeyBag"], password);
        if (!_classes) return Failure(error, 2, @"This backup’s encryption settings are unavailable or unsupported.");
        if (!_classes.count) return Failure(error, MWPhonePasswordRequired, @"Could not unlock the backup. Check its backup password.");
    }

    NSURL *base = ScratchArea();
    NSURL *work = [base URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
    if ((mkdir(base.fileSystemRepresentation, 0700) && errno != EEXIST) || !PrivateDirectory(base) ||
        mkdir(work.fileSystemRepresentation, 0700))
        return Failure(error, 2, @"Could not prepare a private folder for the import.");
    _work = work;
    _lease = open([work URLByAppendingPathComponent:@".reading"].fileSystemRepresentation,
                  O_CREAT | O_EXCL | O_RDWR | O_EXLOCK | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0600);
    if (_lease < 0) return Failure(error, 2, @"Could not lock the import folder.");
    [work setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:NULL];
    if (![self openManifest:plist error:error]) return NO;

    // The SIM's phone number can differ from WhatsApp's registered number.
    // Read only WhatsApp's shared preferences and immediately discard the copy.
    _accountPhone = @"";
    NSURL *prefs = [_work URLByAppendingPathComponent:@"account.plist"];
    if ([self extract:@"Library/Preferences/group.net.whatsapp.WhatsApp.shared.plist" to:prefs error:NULL] == Found) {
        int workFD = open(_work.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
        if (workFD >= 0) {
            _accountPhone = PhoneNumber(ReadPlist(workFD, @"account.plist", 16 * 1024 * 1024));
            close(workFD);
        }
        unlink(prefs.fileSystemRepresentation);
    }

    _databaseURL = [_work URLByAppendingPathComponent:ChatStore];
    Lookup db = [self extract:ChatStore to:_databaseURL error:error];
    if (db == Absent)
        return Failure(error, 2, @"This backup does not contain a supported WhatsApp Messenger chat database.");
    if (db == Damaged) return NO;
    // Copy a listed WAL with the database. SQLite rebuilds its transient
    // shared-memory index in the private folder, never in the source backup.
    NSString *wal = [ChatStore stringByAppendingString:@"-wal"];
    return [self extract:wal to:[_work URLByAppendingPathComponent:wal] error:error] != Damaged;
}

- (BOOL)openManifest:(NSDictionary *)plist error:(NSError **)error {
    NSMutableData *key = _classes ? FileKey(_classes, plist[@"ManifestKey"], 0) : nil;
    if (_classes && !key) return Failure(error, 2, @"The iPhone backup index key is unavailable.");
    NSURL *index = [_work URLByAppendingPathComponent:@"Manifest.db"];
    if (!Transfer(_root, @"Manifest.db", index, key, -1, NO, NULL, error)) return NO;
    if (_classes) {
        struct stat st;
        if (fstatat(_root, "Manifest.db-wal", &st, AT_SYMLINK_NOFOLLOW) == 0 && st.st_size)
            return Failure(error, 2, @"Choose a completed encrypted backup with a finalized index.");
    } else if (!Transfer(_root, @"Manifest.db-wal", [_work URLByAppendingPathComponent:@"Manifest.db-wal"],
                         nil, -1, YES, NULL, error)) return NO;
    // Foundation shortens /private/var to /var, a symlink on macOS. Resolve the
    // private temporary path before enabling SQLite's no-symlink option.
    char canonical[PATH_MAX];
    if (!realpath(index.fileSystemRepresentation, canonical) ||
        sqlite3_open_v2(canonical, &_manifest, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW, NULL) != SQLITE_OK)
        return Failure(error, 2, @"Could not open the local backup index.");
    sqlite3_db_config(_manifest, SQLITE_DBCONFIG_DEFENSIVE, 1, NULL);
    sqlite3_db_config(_manifest, SQLITE_DBCONFIG_TRUSTED_SCHEMA, 0, NULL);
    sqlite3_db_config(_manifest, SQLITE_DBCONFIG_ENABLE_VIEW, 0, NULL);
    sqlite3_limit(_manifest, SQLITE_LIMIT_LENGTH, 2 * 1024 * 1024);
    const char *query = _classes || sqlite3_table_column_metadata(_manifest, NULL, "Files", "file",
                                                                  NULL, NULL, NULL, NULL, NULL) == SQLITE_OK ?
        "SELECT file FROM Files WHERE fileID=?1 AND domain=?2 AND relativePath=?3 AND flags=1" :
        "SELECT NULL FROM Files WHERE fileID=?1 AND domain=?2 AND relativePath=?3 AND flags=1";
    if (sqlite3_prepare_v3(_manifest, query, -1, SQLITE_PREPARE_NO_VTAB, &_lookup, NULL) != SQLITE_OK ||
        sqlite3_bind_text(_lookup, 2, WhatsAppGroup.UTF8String, -1, SQLITE_TRANSIENT) != SQLITE_OK)
        return Failure(error, 2, @"The backup index is damaged or this backup format is unsupported.");
    return YES;
}

// Use Finder's indexed key for each exact match. No full manifest scan for
// each photo, no basename-only matches, and no paths outside WhatsApp.
- (Lookup)lookup:(NSString *)relative source:(NSString **)source metadata:(NSData **)metadata {
    if (!_lookup) return Damaged;
    NSString *fileID = FileID(relative);
    if (sqlite3_bind_text(_lookup, 1, fileID.UTF8String, -1, SQLITE_TRANSIENT) != SQLITE_OK ||
        sqlite3_bind_text(_lookup, 3, relative.UTF8String, -1, SQLITE_TRANSIENT) != SQLITE_OK) return Damaged;
    int result = sqlite3_step(_lookup);
    if (result == SQLITE_ROW) {
        *source = [[fileID substringToIndex:2] stringByAppendingPathComponent:fileID];
        if (metadata) {
            const void *blob = sqlite3_column_blob(_lookup, 0);
            if (blob) *metadata = [NSData dataWithBytes:blob length:sqlite3_column_bytes(_lookup, 0)];
        }
    }
    sqlite3_reset(_lookup);
    return result == SQLITE_ROW ? Found : (result == SQLITE_DONE ? Absent : Damaged);
}

- (Lookup)extract:(NSString *)relative to:(NSURL *)destination error:(NSError **)error {
    return [self extract:relative to:destination consume:nil error:error];
}

- (Lookup)extract:(NSString *)relative to:(NSURL *)destination consume:(NSString *)fileID error:(NSError **)error {
    NSString *source;
    NSData *blob;
    Lookup lookup = [self lookup:relative source:&source metadata:_classes ? &blob : NULL];
    if (lookup == Damaged) Failure(error, 2, @"Could not read a file from the backup index.");
    if (lookup != Found) return lookup;
    NSMutableData *key = nil;
    int64_t size = -1;
    if (_classes) {
        MWBackupFile *file = Metadata(blob);
        if (!file || file.size < 0 || !(key = FileKey(_classes, file.wrappedKey, file.protectionClass))) {
            Failure(error, 2, @"A WhatsApp file in this backup could not be unlocked.");
            return Damaged;
        }
        size = file.size;
    }
    struct stat copied;
    if (!Transfer(_root, source, destination, key, size, NO, &copied, error)) return Damaged;
    if ([fileID isEqual:source.lastPathComponent]) Consume(_usbRoot, _root, fileID, copied);
    return Found;
}

static NSArray<NSString *> *Candidates(NSString *path) {
    if (![path isKindOfClass:NSString.class] || !path.length || path.length > 4096 || path.isAbsolutePath ||
        [path containsString:@"\\"] || [path rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].length)
        return @[];
    for (NSString *part in [path componentsSeparatedByString:@"/"])
        if (!part.length || [part isEqual:@"."] || [part isEqual:@".."]) return @[];
    if ([path hasPrefix:@"Message/Media/"]) path = [path substringFromIndex:8];
    if (![path hasPrefix:@"Media/"]) path = [@"Media/" stringByAppendingString:path];
    return @[[@"Message/" stringByAppendingString:path], path];
}

- (unsigned long long)mediaSize:(NSString *)relativePath {
    for (NSString *candidate in Candidates(relativePath)) {
        NSString *source;
        if ([self lookup:candidate source:&source metadata:NULL] != Found) continue;
        struct stat st;
        int fd = Input(_root, source, &st);
        if (fd >= 0) {
            close(fd);
            return st.st_size;
        }
    }
    return 0;
}

- (NSString *)mediaID:(NSString *)path localBytes:(unsigned long long *)local
         manifestBytes:(unsigned long long *)estimate reclaimableBytes:(unsigned long long *)reclaimable {
    *local = *estimate = *reclaimable = 0;
    NSString *missing = nil;
    for (NSString *candidate in Candidates(path)) {
        NSString *source;
        NSData *blob = nil;
        if ([self lookup:candidate source:&source metadata:&blob] != Found) continue;
        struct stat st;
        int fd = Input(_root, source, &st);
        if (fd >= 0) {
            close(fd);
            if (st.st_size <= 0) continue;
            *local = st.st_size;
            *estimate = 0;
            if (_usbRoot && st.st_dev == _homeVolume && st.st_uid == geteuid() && st.st_nlink == 1 && st.st_blocks > 0)
                *reclaimable = MIN(*local, (unsigned long long)st.st_blocks * 512);
            return source.lastPathComponent;
        }
        if (errno == ENOENT && !missing) {
            missing = source.lastPathComponent;
            int64_t size = Metadata(blob).size;
            if (size > 0) *estimate = size;
        }
    }
    return missing;
}

- (NSURL *)copyMedia:(NSString *)relativePath toDirectory:(NSURL *)directory error:(NSError **)error {
    return [self copyMedia:relativePath toDirectory:directory consumeStagedFileID:nil error:error];
}

- (NSURL *)copyMedia:(NSString *)relativePath toDirectory:(NSURL *)directory
  consumeStagedFileID:(NSString *)fileID error:(NSError **)error {
    struct stat st;
    if (!directory.isFileURL || lstat(directory.fileSystemRepresentation, &st) || !S_ISDIR(st.st_mode)) {
        Failure(error, 2, @"Choose an existing folder for imported media.");
        return nil;
    }
    // Preserve common attachment formats without accepting executable or
    // bundle extensions from an untrusted phone database.
    static NSSet *types;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        types = [NSSet setWithArray:[@"jpg jpeg png gif heic heif webp avif tiff bmp mp4 mov m4v 3gp webm ogg opus m4a mp3 aac wav flac amr pdf txt csv rtf doc docx xls xlsx ppt pptx zip vcf" componentsSeparatedByString:@" "]];
    });
    NSError *failure = nil;
    for (NSString *candidate in Candidates(relativePath)) {
        NSString *ext = candidate.pathExtension.lowercaseString;
        NSURL *target = [[directory URLByAppendingPathComponent:NSUUID.UUID.UUIDString]
                         URLByAppendingPathExtension:[types containsObject:ext] ? ext : @"bin"];
        // A manifest may list both Media/ and Message/Media/ while only one
        // payload was present in this transfer. Try both exact paths.
        Lookup result = [self extract:candidate to:target consume:fileID error:&failure];
        if (result == Found) return target;
    }
    if (failure) {
        if (error) *error = failure;
    } else Failure(error, 3, @"This attachment is unavailable in the selected backup.");
    return nil;
}
@end
