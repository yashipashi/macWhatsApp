#import "MWPhoneBackup.h"
#import <CommonCrypto/CommonCryptor.h>
#import <CommonCrypto/CommonKeyDerivation.h>
#import <CommonCrypto/CommonSymmetricKeywrap.h>
#import <assert.h>
#import <fcntl.h>
#import <sqlite3.h>
#import <sys/stat.h>
#import <unistd.h>

// No connected device, user backup or Keychain item is consulted.
static NSString *const Secret = @"סוד🌱";
static NSString *const StoreID = @"7c7fba66680ef796b916b067077cc246adacf01d";
static NSString *const PhotoID = @"b888ec0490ebcb9cf5d0e44723a0729c6cb2bb7f";

static NSData *Plist(NSDictionary *object) {
    return [NSPropertyListSerialization dataWithPropertyList:object format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
}

static NSData *Bytes(unsigned char ch, size_t length) {
    NSMutableData *result = [NSMutableData dataWithLength:length];
    memset(result.mutableBytes, ch, length);
    return result;
}

static void Field(NSMutableData *bag, NSString *tag, NSData *value) {
    uint32_t length = htonl((uint32_t)value.length);
    [bag appendBytes:tag.UTF8String length:4];
    [bag appendBytes:&length length:4];
    [bag appendData:value];
}

static NSData *Num(uint32_t n) {
    n = htonl(n);
    return [NSData dataWithBytes:&n length:4];
}

static NSData *Wrap(NSData *key, NSData *payload, BOOL prefix) {
    uint32_t classID = CFSwapInt32HostToLittle(3);
    NSMutableData *result = [NSMutableData data];
    if (prefix) [result appendBytes:&classID length:4];
    uint8_t bytes[40];
    size_t count = sizeof(bytes);
    assert(CCSymmetricKeyWrap(kCCWRAPAES, CCrfc3394_iv, CCrfc3394_ivLen, key.bytes, key.length,
                              payload.bytes, payload.length, bytes, &count) == kCCSuccess);
    [result appendBytes:bytes length:count];
    return result;
}

static NSData *Keybag(NSData *classKey) {
    NSMutableData *bag = [NSMutableData data];
    Field(bag, @"TYPE", Num(1));
    Field(bag, @"UUID", Bytes(1, 16));
    NSData *dp = Bytes(4, 20), *salt = Bytes(2, 20);
    Field(bag, @"DPSL", dp);
    Field(bag, @"DPIC", Num(1024));
    Field(bag, @"SALT", salt);
    Field(bag, @"ITER", Num(2048));
    Field(bag, @"UUID", Bytes(2, 16));
    Field(bag, @"CLAS", Num(3));
    Field(bag, @"WRAP", Num(2));
    NSMutableData *key = [NSMutableData dataWithLength:32];
    NSData *password = [Secret dataUsingEncoding:NSUTF8StringEncoding];
    uint8_t pre[32];
    assert(!CCKeyDerivationPBKDF(kCCPBKDF2, password.bytes, password.length, dp.bytes, dp.length,
                                 kCCPRFHmacAlgSHA256, 1024, pre, 32));
    assert(!CCKeyDerivationPBKDF(kCCPBKDF2, (const char *)pre, 32, salt.bytes, salt.length,
                                 kCCPRFHmacAlgSHA1, 2048, key.mutableBytes, 32));
    Field(bag, @"WPKY", Wrap(key, classKey, NO));
    return bag;
}

static NSData *Seal(NSData *plain, NSData *key) {
    NSMutableData *data = [NSMutableData dataWithLength:plain.length + 16];
    size_t count;
    assert(!CCCrypt(kCCEncrypt, kCCAlgorithmAES, kCCOptionPKCS7Padding, key.bytes, key.length, NULL,
                    plain.bytes, plain.length, data.mutableBytes, data.length, &count));
    data.length = count;
    return data;
}

@interface FixtureFile : NSObject <NSSecureCoding>
@property (nonatomic) NSInteger size;
@property (nonatomic, strong) NSData *key;
@end

@implementation FixtureFile
+ (BOOL)supportsSecureCoding { return YES; }
- (instancetype)initWithCoder:(NSCoder *)coder { return nil; }
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeInt64:_size forKey:@"Size"];
    [coder encodeInteger:3 forKey:@"ProtectionClass"];
    if (_key) [coder encodeObject:[_key mutableCopy] forKey:@"EncryptionKey"];
}
@end

static NSURL *Shard(NSURL *root, NSString *fileID) {
    NSURL *dir = [root URLByAppendingPathComponent:[fileID substringToIndex:2]];
    assert([NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:NULL]);
    return [dir URLByAppendingPathComponent:fileID];
}

static void Insert(sqlite3 *db, NSURL *root, NSString *fileID, NSString *path, NSData *data, NSData *classKey) {
    sqlite3_stmt *s;
    assert(!sqlite3_prepare_v2(db,"INSERT INTO Files VALUES (?, 'AppDomainGroup-group.net.whatsapp.WhatsApp.shared', ?, 1, ?)",-1,&s,NULL));
    assert(!sqlite3_bind_text(s,1,fileID.UTF8String,-1,SQLITE_TRANSIENT));
    assert(!sqlite3_bind_text(s,2,path.UTF8String,-1,SQLITE_TRANSIENT));
    NSData *key = Bytes((unsigned char)path.length,32);
    FixtureFile *record = [FixtureFile new];
    record.size = data.length;
    if (classKey) record.key = Wrap(classKey,key,YES);
    NSKeyedArchiver *writer = [[NSKeyedArchiver alloc] initRequiringSecureCoding:YES];
    [writer setClassName:@"MBFile" forClass:FixtureFile.class];
    [writer encodeObject:record forKey:NSKeyedArchiveRootObjectKey];
    [writer finishEncoding];
    assert(!sqlite3_bind_blob(s,3,writer.encodedData.bytes,(int)writer.encodedData.length,SQLITE_TRANSIENT));
    if (classKey) data = Seal(data,key);
    assert(sqlite3_step(s) == SQLITE_DONE);
    sqlite3_finalize(s);
    assert([data writeToURL:Shard(root,fileID) atomically:YES]);
}

static void Fixture(NSURL *root, BOOL encrypted) {
    NSData *classKey = encrypted ? Bytes(5, 32) : nil;
    NSURL *manifest = [root URLByAppendingPathComponent:@"Manifest.db"];
    sqlite3 *db;
    assert(!sqlite3_open(manifest.fileSystemRepresentation, &db));
    assert(!sqlite3_exec(db,"CREATE TABLE Files(fileID TEXT PRIMARY KEY,domain TEXT,relativePath TEXT,flags INTEGER,file BLOB)",NULL,NULL,NULL));

    // Take a snapshot with an uncheckpointed table to exercise WAL recovery.
    NSURL *live = [root URLByAppendingPathComponent:@"fixture.sqlite"];
    sqlite3 *chat;
    assert(!sqlite3_open(live.fileSystemRepresentation, &chat));
    assert(!sqlite3_exec(chat,"PRAGMA journal_mode=WAL; CREATE TABLE hello(v TEXT); INSERT INTO hello VALUES ('🌍')",NULL,NULL,NULL));
    Insert(db,root,StoreID,@"ChatStorage.sqlite",[NSData dataWithContentsOfURL:live],classKey);
    Insert(db,root,@"5c4d7de09390070f38417f9be6946bcc823e1b2f",@"ChatStorage.sqlite-wal",
           [NSData dataWithContentsOfFile:[live.path stringByAppendingString:@"-wal"]],classKey);
    sqlite3_close(chat);
    Insert(db,root,PhotoID,@"Message/Media/1234/abc.jpg",Bytes(0x73, 512*1024+1),classKey);
    Insert(db,root,@"f4ce565310ac9c006de5a2cffa75e57bc069c439",@"Media/1234/def.txt",Bytes(0x32, 16),classKey);
    Insert(db,root,@"be7e71b773c6d7d4114a8acf0529f623f3884bfb",@"Library/Preferences/group.net.whatsapp.WhatsApp.shared.plist",
           Plist(@{@"OwnJabberID":@"15550001234:2@s.whatsapp.net"}),classKey);
    Insert(db,root,@"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",@"Message/Media/forged.jpg",Bytes(5,2),classKey);
    sqlite3_close(db);

    NSDictionary *header = @{@"IsEncrypted":@NO};
    if (classKey) {
        NSData *indexKey = Bytes(8, 32);
        header = @{@"IsEncrypted":@YES,@"BackupKeyBag":Keybag(classKey),@"ManifestKey":Wrap(classKey,indexKey,YES)};
        assert([Seal([NSData dataWithContentsOfURL:manifest],indexKey) writeToURL:manifest atomically:YES]);
    }
    assert([Plist(header) writeToURL:[root URLByAppendingPathComponent:@"Manifest.plist"] atomically:YES]);
    assert([Plist(@{@"SnapshotState":@"finished"}) writeToURL:[root URLByAppendingPathComponent:@"Status.plist"] atomically:YES]);
    assert([Plist(@{@"Device Name":@"Local fixture",@"Phone Number":@"+999999999"}) writeToURL:[root URLByAppendingPathComponent:@"Info.plist"] atomically:YES]);
}

static void Verify(NSURL *root, NSURL *output, BOOL encrypted) {
    NSError *error = nil;
    NSURL *manifest = [root URLByAppendingPathComponent:@"Manifest.db"];
    NSData *original = [NSData dataWithContentsOfURL:manifest];
    NSString *secret = encrypted ? Secret : nil;
    if (encrypted) {
        assert(![MWPhoneBackup openURL:manifest password:nil error:&error]);
        assert(error.code == MWPhonePasswordRequired && [error.domain isEqual:MWPhoneBackupErrorDomain]);
        assert(![MWPhoneBackup openURL:root password:@"wrong" error:&error]);
        assert(error.code == MWPhonePasswordRequired);
    }
    MWPhoneBackup *reader = [MWPhoneBackup openURL:encrypted ? manifest : root password:secret error:&error];
    if (!reader) NSLog(@"Synthetic fixture error %@",error);
    assert(reader && [reader.deviceName isEqual:@"Local fixture"]);
    assert([reader.accountPhone isEqual:@"15550001234"]);
    NSURL *working = reader.databaseURL.URLByDeletingLastPathComponent;
    struct stat st;
    NSURL *old = [working.URLByDeletingLastPathComponent URLByAppendingPathComponent:NSUUID.UUID.UUIDString];
    assert(!mkdir(old.fileSystemRepresentation,0700));
    int marker = open([old URLByAppendingPathComponent:@".reading"].fileSystemRepresentation,O_CREAT | O_EXCL | O_RDWR,0600);
    assert(marker >= 0);
    close(marker);
    [MWPhoneBackup cleanupAbandonedBackups];
    assert(![NSFileManager.defaultManager fileExistsAtPath:old.path]);
    assert(!stat(working.fileSystemRepresentation,&st) && (st.st_mode & 0777) == 0700);
    sqlite3 *chat;
    assert(!sqlite3_open_v2(reader.databaseURL.fileSystemRepresentation,&chat,SQLITE_OPEN_READONLY,NULL));
    sqlite3_stmt *s;
    assert(!sqlite3_prepare_v2(chat,"SELECT v FROM hello",-1,&s,NULL));
    assert(sqlite3_step(s) == SQLITE_ROW && !strcmp((const char *)sqlite3_column_text(s,0),"🌍"));
    sqlite3_finalize(s);
    sqlite3_close(chat);
    assert([reader mediaSize:@"1234/abc.jpg"] >= 512*1024+1);
    unsigned long long local, estimate, credit;
    NSString *identifier = [reader mediaID:@"1234/abc.jpg" localBytes:&local manifestBytes:&estimate reclaimableBytes:&credit];
    assert([identifier isEqual:PhotoID] && local >= 512*1024+1 && !estimate && !credit);
    NSURL *photo = [reader copyMedia:@"Media/1234/abc.jpg" toDirectory:output consumeStagedFileID:PhotoID error:&error];
    assert([NSFileManager.defaultManager fileExistsAtPath:Shard(root,PhotoID).path]);
    assert(photo && [photo.pathExtension isEqual:@"jpg"]);
    assert(!stat(photo.fileSystemRepresentation,&st) && (st.st_mode & 0777) == 0600);
    assert([[NSData dataWithContentsOfURL:photo] isEqual:Bytes(0x73,512*1024+1)]);
    NSURL *txt = [reader copyMedia:@"Message/Media/1234/def.txt" toDirectory:output error:&error];
    assert(txt && [[NSData dataWithContentsOfURL:txt] isEqual:Bytes(0x32,16)]);
    for (NSString *path in @[@"", @"../ChatStorage.sqlite", @"Media/1234/../../Manifest.db", @"/Media/1234/abc.jpg",
                             @"Media/1234/abc\\.jpg", @"forged.jpg", @"absent.jpg"]) {
        assert(![reader mediaSize:path]);
        assert(![reader mediaID:path localBytes:&local manifestBytes:&estimate reclaimableBytes:&credit]);
        assert(!local && !estimate && !credit);
        assert(![reader copyMedia:path toDirectory:output error:&error]);
    }
    NSURL *source = Shard(root,PhotoID);
    assert(!unlink(source.fileSystemRepresentation));
    identifier = [reader mediaID:@"1234/abc.jpg" localBytes:&local manifestBytes:&estimate reclaimableBytes:&credit];
    assert([identifier isEqual:PhotoID] && !local && estimate == 512*1024+1 && !credit);
    assert(!symlink(manifest.fileSystemRepresentation,source.fileSystemRepresentation));
    assert(![reader mediaID:@"1234/abc.jpg" localBytes:&local manifestBytes:&estimate reclaimableBytes:&credit]);
    assert(![reader mediaSize:@"Media/1234/abc.jpg"]);
    assert(![reader copyMedia:@"Media/1234/abc.jpg" toDirectory:output error:&error]);
    [reader close];
    [reader close];
    assert(![NSFileManager.defaultManager fileExistsAtPath:working.path]);
    assert([[NSData dataWithContentsOfURL:manifest] isEqual:original]);
    assert([NSFileManager.defaultManager fileExistsAtPath:photo.path]);
    assert(![reader mediaSize:@"1234/abc.jpg"]);
    if (!encrypted) {
        assert(!unlink(Shard(root,@"be7e71b773c6d7d4114a8acf0529f623f3884bfb").fileSystemRepresentation));
        reader = [MWPhoneBackup openURL:root password:nil error:&error];
        assert(reader && !reader.accountPhone.length); // Never trust the SIM number.
        [reader close];
    }
    NSURL *db = Shard(root,StoreID);
    assert(!unlink(db.fileSystemRepresentation));
    assert(![MWPhoneBackup openURL:root password:secret error:&error]);
    assert(error.code != MWPhonePasswordRequired);
    if (encrypted) {
        assert([Plist(@{@"IsEncrypted":@YES, @"BackupKeyBag":Bytes(0xff,20)})
                writeToURL:[root URLByAppendingPathComponent:@"Manifest.plist"] atomically:YES]);
        assert(![MWPhoneBackup openURL:root password:secret error:&error]);
        assert(error.code != MWPhonePasswordRequired);
    }
    assert([Plist(@{@"SnapshotState":@"started"}) writeToURL:[root URLByAppendingPathComponent:@"Status.plist"] atomically:YES]);
    assert(![MWPhoneBackup openURL:root password:nil error:&error]);
    assert(error.code != MWPhonePasswordRequired);
}

int main(void) {
    @autoreleasepool {
        NSURL *temp = [NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES];
        for (NSNumber *encrypted in @[@NO,@YES]) {
            NSURL *sandbox = [temp URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
            NSURL *root = [sandbox URLByAppendingPathComponent:@"phone" isDirectory:YES];
            assert([NSFileManager.defaultManager createDirectoryAtURL:root withIntermediateDirectories:YES attributes:nil error:NULL]);
            Fixture(root, encrypted.boolValue);
            Verify(root, sandbox, encrypted.boolValue);
            assert([NSFileManager.defaultManager removeItemAtURL:sandbox error:NULL]);
        }
        puts("PASS local iPhone backup, Finder password, WhatsApp identity, WAL, media, unsafe paths and cleanup");
    }
}
