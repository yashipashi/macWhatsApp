// The real Finder reader, ChatStorage parser, planner and copy path. Only the
// worker's private archive protocol is replaced. No device or account is used.
#import "MWPhoneBackup.h"
#import "MWPhoneImport.h"
#import <sqlite3.h>
#import <sys/stat.h>
#import <unistd.h>
#import <fcntl.h>

#define Check(...) do { if (!(__VA_ARGS__)) { fprintf(stderr, "Import failed at %d: %s\n", __LINE__, #__VA_ARGS__); exit(1); } } while(0)

static NSString *const Owner = @"15550001234@s.whatsapp.net";
static NSString *const PhotoID = @"d91b0038b673358029190d91ac0b9740154010f3";
static NSString *const MovieID = @"df0f0f86a130f1e202f70f1f56e5121f404a45b2";
static NSString *const DocumentID = @"6c378e52faa9cd0b3c8406d7c2efd61561f6dd7d";
static NSString *const StoreID = @"7c7fba66680ef796b916b067077cc246adacf01d";
static NSData *Bytes(NSString *text) { return [text dataUsingEncoding:NSUTF8StringEncoding]; }
static NSURL *Path(NSURL *directory, NSString *item) { return [directory URLByAppendingPathComponent:item]; }
static NSURL *File(NSURL *dir, NSString *identifier) {
    return Path(Path(dir,[identifier substringToIndex:2]),identifier);
}
static NSArray *Names(NSURL *dir) {
    NSArray *names = [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir.path error:nil];
    Check(names);
    return names;
}

static void SQL(sqlite3 *db, const char *sql) {
    Check(sqlite3_exec(db, sql, NULL, NULL, NULL) == SQLITE_OK);
}

// fileID values are the Finder SHA-1 names for domain + "-" + relativePath.
static NSURL *Add(sqlite3 *index, NSURL *dir, NSString *fileID, NSString *relativePath, NSData *data) {
    sqlite3_stmt *s = NULL;
    Check(!sqlite3_prepare_v2(index,
        "INSERT INTO Files VALUES (?, 'AppDomainGroup-group.net.whatsapp.WhatsApp.shared', ?, 1, NULL)",
        -1, &s, NULL));
    Check(!sqlite3_bind_text(s, 1, fileID.UTF8String, -1, SQLITE_TRANSIENT));
    Check(!sqlite3_bind_text(s, 2, relativePath.UTF8String, -1, SQLITE_TRANSIENT));
    Check(sqlite3_step(s) == SQLITE_DONE);
    sqlite3_finalize(s);
    NSURL *shard = Path(dir, [fileID substringToIndex:2]);
    Check([NSFileManager.defaultManager createDirectoryAtURL:shard withIntermediateDirectories:YES attributes:nil error:nil]);
    NSURL *file = Path(shard, fileID);
    if (data) Check([data writeToURL:file atomically:YES]);
    return file;
}

static NSURL *Fixture(NSURL *parent, BOOL registered) {
    NSURL *dir = Path(parent, NSUUID.UUID.UUIDString);
    Check(!mkdir(dir.fileSystemRepresentation, 0700));
    Check([@{@"IsEncrypted":@NO} writeToURL:Path(dir, @"Manifest.plist") error:nil]);
    Check([@{@"SnapshotState":@"finished"} writeToURL:Path(dir, @"Status.plist") error:nil]);
    // The SIM phone number is deliberately unrelated to the account.
    Check([@{@"Device Name":@"Mock iPhone", @"Phone Number":@"+15550009999"}
        writeToURL:Path(dir, @"Info.plist") error:nil]);
    sqlite3 *index, *db;
    Check(!sqlite3_open(Path(dir, @"Manifest.db").fileSystemRepresentation, &index));
    SQL(index, "CREATE TABLE Files(fileID TEXT PRIMARY KEY,domain TEXT,relativePath TEXT,flags INTEGER,file BLOB)");
    NSURL *store = Add(index, dir, StoreID, @"ChatStorage.sqlite", nil);
    if (registered) {
        NSData *data = [NSPropertyListSerialization dataWithPropertyList:@{@"OwnJabberID":Owner}
            format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
        Add(index,dir,@"be7e71b773c6d7d4114a8acf0529f623f3884bfb",
            @"Library/Preferences/group.net.whatsapp.WhatsApp.shared.plist",data);
    }
    Add(index,dir,PhotoID,@"Message/Media/111/a.jpg",Bytes(@"photo"));
    Add(index,dir,MovieID,@"Message/Media/111/b.mp4",Bytes(@"movie"));
    Add(index,dir,DocumentID,@"Message/Media/111/c.pdf",Bytes(@"paper"));
    Check(!sqlite3_close(index));
    Check(!sqlite3_open(store.fileSystemRepresentation, &db));
    SQL(db,
        "CREATE TABLE ZWACHATSESSION(Z_PK INTEGER PRIMARY KEY,ZCONTACTJID TEXT,ZPARTNERNAME TEXT);"
        "CREATE TABLE ZWAMESSAGE(Z_PK INTEGER PRIMARY KEY,ZCHATSESSION INTEGER,ZISFROMME INTEGER,"
        " ZMESSAGEDATE REAL,ZTEXT TEXT,ZMESSAGETYPE INTEGER,ZSTANZAID TEXT,ZMEDIAITEM INTEGER,ZISVIEWONCE INTEGER);"
        "CREATE TABLE ZWAMEDIAITEM(Z_PK INTEGER PRIMARY KEY,ZMEDIALOCALPATH TEXT,ZTITLE TEXT);"
        "INSERT INTO ZWACHATSESSION VALUES(1,'15550001235@c.us','Test');"
        "INSERT INTO ZWAMEDIAITEM VALUES (1,'Media/111/a.jpg','photo'),(2,'Message/Media/111/b.mp4','movie'),"
        " (3,'Media/111/c.pdf','copy'),(4,'Media/111/d.jpg','gone');"
        "INSERT INTO ZWAMESSAGE VALUES"
        " (1,1,0,750000001,'old',0,'existing',NULL,0),"
        " (2,1,1,750000002,'שלום 👋',0,'new',NULL,0),"
        " (3,1,0,750000003,NULL,1,'image',1,0),"
        " (4,1,0,750000004,NULL,2,'race',2,0),"
        " (5,1,0,750000005,NULL,8,'repair',3,0),"
        " (6,1,0,750000006,NULL,1,'unavailable',4,0),"
        " (7,1,0,750000007,'no id',0,NULL,NULL,0),"
        " (8,1,0,750000008,NULL,1,'view-once',1,1);"
        // Exceed a page and verify ordinals after the earlier skipped rows.
        "WITH RECURSIVE ints(n) AS (VALUES(100) UNION ALL SELECT n+1 FROM ints WHERE n<225)"
        " INSERT INTO ZWAMESSAGE SELECT n,1,0,750000000+n,'x',0,'txt-'||n,NULL,0 FROM ints;");
    Check(!sqlite3_close(db));
    return dir;
}

@interface Archive : NSObject
@property (strong) NSURL *cache;
@property (strong) NSMutableDictionary *rows;
@property (strong) NSMutableArray *calls;
@property (copy) void (^afterApply)(void);
@property BOOL reject;
- (MWPhoneImport *)job;
@end

@implementation Archive
- (NSDictionary *)reply:(NSDictionary *)request {
    Check([NSJSONSerialization isValidJSONObject:request]);
    NSString *op = request[@"op"];
    NSArray *page = request[@"rows"];
    [self.calls addObject:op];
    Check([request[@"account"] isEqual:Owner] && page.count <= 128);
    if ([op isEqual:@"begin"]) {
        Check([request[@"session"] isEqual:@0]);
        return @{@"session":@73};
    }
    Check([request[@"session"] isEqual:@73]);
    if ([op isEqual:@"cache"]) return @{@"cache":self.cache.path};
    if ([op isEqual:@"finish"]) return @{@"ok":@YES};
    BOOL write = [op isEqual:@"apply"];
    Check(write || [op isEqual:@"preview"]);
    if (write && self.reject) {
        Check(Names(self.cache).count == 3); // Already staged when account changes.
        return @{@"error":@"account"};
    }
    NSMutableArray *added = [NSMutableArray array], *files = [NSMutableArray array], *kept = [NSMutableArray array];
    for (NSUInteger i=0; i<page.count; ++i) {
        NSDictionary *row = page[i];
        NSString *key = row[@"id"];
        Check(![key isEqual:@"view-once"] && [row[@"chat"] isEqual:@"15550001235@s.whatsapp.net"]);
        if (!key.length) continue;
        NSDictionary *present = self.rows[key];
        if (present && ([row[@"kind"] isEqual:@"text"] || present[@"file"])) continue;
        if (!present) [added addObject:@(i)];
        if ([row[@"media"] length]) [files addObject:@(i)];
        if (!write) { Check(!row[@"file"]); continue; }
        NSMutableDictionary *stored = (present ?: row).mutableCopy;
        if (row[@"file"]) {
            Check([NSFileManager.defaultManager fileExistsAtPath:Path(self.cache,row[@"file"]).path]);
            stored[@"file"] = row[@"file"];
            [kept addObject:@(i)];
        }
        self.rows[key] = stored;
    }
    if (write && self.afterApply) self.afterApply();
    return @{@"new":added,@"files":files,@"kept":kept};
}
- (instancetype)initWithRoot:(NSURL *)root {
    if ((self=[super init])) {
        _cache = Path(root, NSUUID.UUID.UUIDString);
        Check(!mkdir(_cache.fileSystemRepresentation, 0700));
        _rows = [@{@"existing":@{@"text":@"edited wirelessly"}, @"repair":@{@"text":@"new caption"}} mutableCopy];
        _calls = [NSMutableArray array];
    }
    return self;
}
- (MWPhoneImport *)job {
    return [[MWPhoneImport alloc] initWithAccount:Owner archive:^NSDictionary *(NSDictionary *r) { return [self reply:r]; }];
}
@end

static void Merge(NSURL *parent, MWPhoneBackup *backup) {
    Archive *archive = [[Archive alloc] initWithRoot:parent];
    MWPhoneImport *job = [archive job];
    NSError *error = nil;
    Check(![job commit:&error] && error && !archive.calls.count);
    error = nil;
    Check([job inspect:backup error:&error] && !error && job.verified);
    Check([archive.calls isEqual:@[@"begin",@"preview",@"preview"]]);
    Check(!Names(archive.cache).count && archive.rows.count==2);
    Check(job.scanned==133 && job.messages==130 && job.attachments==3 && job.unavailable==1);
    Check(job.mediaBytes==15 && !job.imported && !job.copied);
    // 126 one-byte texts, a Hebrew text, three captions and three filenames.
    NSUInteger payload = 126 + Bytes(@"שלום 👋").length + 5 + 5 + 4 + 3*5;
    Check(job.estimatedBytes == 130*1024 + payload + 3*4096 + 15);

    // A wireless copy wins between the two scans. It must retain its own file.
    Check([Bytes(@"wireless") writeToURL:Path(archive.cache,@"original.mp4") atomically:YES]);
    archive.rows[@"race"] = @{@"file":@"original.mp4", @"text":@"fresh"};
    // 130 new messages and one repair, with two of the three files already
    // counted as new messages. The remaining database rows are outside the plan.
    NSMutableArray *snapshots=[NSMutableArray array];
    job.progress=^(NSUInteger scanned,NSUInteger total){ Check(NO); };
    job.commitProgress=^(NSUInteger done,NSUInteger total,NSUInteger added,NSUInteger files,BOOL finishing){
        Check(total==131 && [archive.calls.lastObject isEqual:done ? @"apply" : @"preview"]);
        [snapshots addObject:@[@(done),@(added),@(files),@(finishing)]];
    };
    // Simulate one slow first batch so its progress passes the throttle.
    __block NSUInteger batches=0;
    archive.afterApply=^{ if (++batches==1) [NSThread sleepForTimeInterval:0.16]; };
    Check([job commit:&error] && !error);
    Check([snapshots isEqual:@[@[@0,@0,@0,@NO], @[@128,@126,@2,@NO], @[@131,@129,@2,@YES]]]);
    archive.afterApply=nil;
    Check(job.imported==129 && job.copied==2 && job.unavailable==1);
    Check([archive.calls isEqual:@[@"begin",@"preview",@"preview",@"cache",@"apply",@"apply",@"finish"]]);
    Check(archive.rows.count==132 && [archive.rows[@"txt-225"][@"text"] isEqual:@"x"]);
    Check([archive.rows[@"existing"][@"text"] isEqual:@"edited wirelessly"]);
    Check([archive.rows[@"new"][@"text"] isEqual:@"שלום 👋"] && [archive.rows[@"new"][@"fromMe"] boolValue]);
    Check([archive.rows[@"repair"][@"text"] isEqual:@"new caption"]);
    Check(!archive.rows[@"unavailable"][@"file"]);
    Check(Names(archive.cache).count==3);
    for (NSString *key in @[@"image",@"repair",@"race"]) {
        NSString *file = archive.rows[key][@"file"];
        NSString *expected = [@{@"image":@"photo",@"repair":@"paper",@"race":@"wireless"} objectForKey:key];
        Check([[NSData dataWithContentsOfURL:Path(archive.cache,file)] isEqual:Bytes(expected)]);
    }
    Check(![job commit:nil]);
    [job close];
    [archive.calls removeAllObjects];
    job = [archive job];
    Check([job inspect:backup error:nil]);
    Check(!job.messages && !job.attachments && !job.estimatedBytes);
    Check([job commit:nil] && !job.imported && !job.copied && Names(archive.cache).count==3);
    Check([archive.calls isEqual:@[@"begin",@"preview",@"preview"]]);
    [job close];
}

static void Rejection(NSURL *parent, MWPhoneBackup *backup) {
    Archive *archive = [[Archive alloc] initWithRoot:parent];
    MWPhoneImport *other = [[MWPhoneImport alloc] initWithAccount:@"15550009999@s.whatsapp.net"
        archive:^NSDictionary *(NSDictionary *request) { return [archive reply:request]; }];
    NSError *error = nil;
    Check(![other inspect:backup error:&error] && error && !archive.calls.count);
    Check(![other commit:nil]);
    [other close];

    __block BOOL pending=YES;
    MWPhoneImport *retry=[[MWPhoneImport alloc] initWithAccount:Owner archive:^NSDictionary *(NSDictionary *r) {
        return pending ? @{@"error":@"privacy"} : [archive reply:r];
    }];
    error=nil;
    Check(![retry inspect:backup error:&error] && error.code==MWPhonePrivacyPending);
    Check(![retry commit:nil] && !archive.calls.count);
    pending=NO;
    Check([retry inspect:backup error:nil] && retry.messages==130);
    [retry close];

    MWPhoneImport *job = [archive job];
    MWPhoneBackup *unknown = [MWPhoneBackup openURL:Fixture(parent,NO) password:nil error:nil];
    Check(unknown && [job inspect:unknown error:nil] && !job.verified);
    [job cancel];
    Check(![job commit:nil] && !Names(archive.cache).count);
    [job close];
    [unknown close];

    job = [archive job];
    archive.reject = YES;
    Check([job inspect:backup error:nil]);
    error = nil;
    __block NSUInteger updates=0;
    job.commitProgress=^(NSUInteger done,NSUInteger total,NSUInteger added,NSUInteger files,BOOL finishing){
        Check(total==131 && !done && !added && !files && !finishing);
        ++updates;
    };
    Check(![job commit:&error] && error && !job.copied && !job.imported);
    Check(updates==1);
    Check(!Names(archive.cache).count && archive.rows.count==2 && [archive.calls.lastObject isEqual:@"apply"]);
    [job close];

    const unsigned long long GiB = 1ULL<<30;
    Check(MWImportHasRoom(GiB+3,3) && !MWImportHasRoom(GiB+2,3));
    Check(!MWImportHasRoom(0,0) && !MWImportHasRoom(ULLONG_MAX,ULLONG_MAX));
    job = [archive job];
    Check([job inspect:backup error:nil]);
    // Inflate only the estimate to simulate low capacity without consuming disk.
    [job setValue:@(ULLONG_MAX) forKey:@"estimatedBytes"];
    error = nil;
    Check(![job commit:&error] && error && !Names(archive.cache).count && [archive.calls.lastObject isEqual:@"preview"]);
    [job close];
}

static void Interrupted(NSURL *parent, MWPhoneBackup *backup) {
    Archive *archive = [[Archive alloc] initWithRoot:parent];
    MWPhoneImport *job = [archive job];
    __weak MWPhoneImport *active = job;
    job.progress = ^(NSUInteger scanned, NSUInteger total) {
        Check(!scanned && total==134);
        [active cancel];
    };
    Check(![job inspect:backup error:nil] && [archive.calls isEqual:@[@"begin"]]);
    [job close];

    job = [archive job];
    __weak MWPhoneImport *writing = job;
    archive.afterApply = ^{ [writing cancel]; };
    job.commitProgress=^(NSUInteger done,NSUInteger total,NSUInteger added,NSUInteger files,BOOL finishing){
        Check(!finishing && done<total);
    };
    Check([job inspect:backup error:nil] && ![job commit:nil]);
    Check(job.imported>0 && job.imported<130 && job.copied==3 && Names(archive.cache).count==3);
    Check([archive.calls.lastObject isEqual:@"finish"]);
    NSUInteger already = job.imported;
    [job close];
    archive.afterApply = nil;
    job = [archive job];
    Check([job inspect:backup error:nil] && job.messages==130-already && !job.attachments);
    Check([job commit:nil] && job.imported==130-already && !job.copied);
    Check(Names(archive.cache).count==3 && archive.rows.count==132);
    [job close];
}

@interface SizeOnly : NSObject <NSSecureCoding> @end
@implementation SizeOnly
+ (BOOL)supportsSecureCoding { return YES; }
- (instancetype)initWithCoder:(NSCoder *)coder { return nil; }
- (void)encodeWithCoder:(NSCoder *)coder { [coder encodeInt64:5 forKey:@"Size"]; }
@end

static void AddDuplicate(NSURL *folder) {
    sqlite3 *db;
    Check(!sqlite3_open(File(folder,StoreID).fileSystemRepresentation,&db));
    SQL(db,"INSERT INTO ZWAMESSAGE VALUES(226,1,0,750000226,NULL,1,'again',1,0)");
    Check(!sqlite3_close(db));
}

static void MissingMedia(NSURL *parent) {
    NSURL *folder=Fixture(parent,YES);
    AddDuplicate(folder);
    for (NSString *identifier in @[PhotoID,MovieID,DocumentID])
        Check(!unlink(File(folder,identifier).fileSystemRepresentation));
    sqlite3 *db;
    Check(!sqlite3_open(Path(folder,@"Manifest.db").fileSystemRepresentation,&db));
    NSKeyedArchiver *writer=[[NSKeyedArchiver alloc] initRequiringSecureCoding:YES];
    [writer setClassName:@"MBFile" forClass:SizeOnly.class];
    [writer encodeObject:[SizeOnly new] forKey:NSKeyedArchiveRootObjectKey];
    [writer finishEncoding];
    sqlite3_stmt *s;
    Check(!sqlite3_prepare_v2(db,"UPDATE Files SET file=? WHERE fileID=?",-1,&s,NULL));
    Check(!sqlite3_bind_blob(s,1,writer.encodedData.bytes,(int)writer.encodedData.length,SQLITE_TRANSIENT));
    Check(!sqlite3_bind_text(s,2,PhotoID.UTF8String,-1,SQLITE_TRANSIENT));
    Check(sqlite3_step(s)==SQLITE_DONE);
    sqlite3_finalize(s);
    Check(!sqlite3_close(db));
    MWPhoneBackup *backup=[MWPhoneBackup openURL:folder password:nil error:nil];
    Archive *archive=[[Archive alloc] initWithRoot:parent];
    archive.rows[@"repair"]=@{@"file":@"present.pdf"};
    archive.rows[@"race"]=@{@"file":@"present.mp4"};
    MWPhoneImport *job=[archive job];
    Check([job inspect:backup error:nil] && !job.missingFileIDs.count);
    [job close];
    job=[job freshPlan];
    job.selectiveUSB=YES;
    __block NSUInteger reports=0;
    job.progress=^(NSUInteger current,NSUInteger total){ ++reports; };
    Check([job inspect:backup error:nil] && job.messages==130);
    // The missing row without a manifest entry is not requested. Both records
    // referencing the same photo need only one file in the second transfer.
    Check([job.missingFileIDs isEqual:@[PhotoID]] && job.missingBytes==5 && !job.attachments);
    Check(job.additionalBytes==job.estimatedBytes && !Names(archive.cache).count);
    [job close];
    [archive.rows removeObjectForKey:@"race"];
    job=[job freshPlan];
    Check(job.selectiveUSB && [job inspect:backup error:nil] && reports>=2);
    Check([job.missingFileIDs isEqual:@[PhotoID,MovieID]] && !job.missingBytes);
    Check([job commit:nil] && job.imported==131 && !job.copied);
    [job close];
    [backup close];

    // A second snapshot is compared from scratch against the current archive.
    Check([Bytes(@"photo") writeToURL:File(folder,PhotoID) atomically:YES]);
    Check([Bytes(@"movie") writeToURL:File(folder,MovieID) atomically:YES]);
    backup=[MWPhoneBackup openURL:folder password:nil error:nil];
    __block NSUInteger mediaUpdates=0;
    job.commitProgress=^(NSUInteger done,NSUInteger total,NSUInteger added,NSUInteger files,BOOL finishing){
        Check(total==3 && !added && done==files && done==(finishing ? 3 : 0));
        ++mediaUpdates;
    };
    job=[job freshPlan];
    Check([job inspect:backup error:nil] && job.messages==0 && job.attachments==3);
    Check(job.additionalBytes==job.estimatedBytes && !job.missingFileIDs.count);
    Check([job commit:nil] && job.copied==3 && mediaUpdates==2);
    // Setting selectiveUSB alone must never permit deleting Finder payloads.
    Check([[NSData dataWithContentsOfURL:File(folder,PhotoID)] isEqual:Bytes(@"photo")]);
    Check([[NSData dataWithContentsOfURL:File(folder,MovieID)] isEqual:Bytes(@"movie")]);
    [job close];
    [backup close];
}

static void SelectiveUSB(NSURL *parent) {
    NSFileManager *fm=NSFileManager.defaultManager;
    NSURL *base=Path(fm.temporaryDirectory,@"org.macWhatsApp.native.USBBackups");
    BOOL created=!mkdir(base.fileSystemRepresentation,0700);
    Check(created || errno==EEXIST);
    NSURL *generation=Path(base,[@"Import-" stringByAppendingString:NSUUID.UUID.UUIDString]);
    Check(!mkdir(generation.fileSystemRepresentation,0700));
    NSURL *marker=Path(generation,@".temporary-phone-backup");
    int fd=open(marker.fileSystemRepresentation,O_CREAT|O_EXCL|O_WRONLY|O_CLOEXEC,0600);
    Check(fd>=0);
    close(fd);
    NSURL *folder=Path(generation,@"00008020-0123456789ABCDEF");
    Check([fm moveItemAtURL:Fixture(generation,YES) toURL:folder error:nil]);
    AddDuplicate(folder);
    MWPhoneBackup *backup=[MWPhoneBackup openURL:folder password:nil error:nil];
    Check(backup);
    // Linking or swapping a marker after inspection cannot authorize disposal.
    NSURL *movie=File(folder,MovieID), *link=Path(parent,@"linked-movie");
    Check(!linkat(AT_FDCWD,movie.fileSystemRepresentation,AT_FDCWD,link.fileSystemRepresentation,0));
    Check([backup copyMedia:@"111/b.mp4" toDirectory:parent consumeStagedFileID:MovieID error:nil]);
    Check([fm fileExistsAtPath:movie.path] && !unlink(link.fileSystemRepresentation));
    Check(!rename(marker.fileSystemRepresentation,link.fileSystemRepresentation));
    Check(!symlink(link.fileSystemRepresentation,marker.fileSystemRepresentation));
    Check([backup copyMedia:@"111/b.mp4" toDirectory:parent consumeStagedFileID:MovieID error:nil]);
    Check([fm fileExistsAtPath:movie.path]);
    Check(!unlink(marker.fileSystemRepresentation));
    Check(!rename(link.fileSystemRepresentation,marker.fileSystemRepresentation));

    Archive *archive=[[Archive alloc] initWithRoot:parent];
    MWPhoneImport *job=[archive job];
    job.selectiveUSB=YES;
    Check([job inspect:backup error:nil] && job.attachments==4 && job.mediaBytes==20);
    // Three distinct 5-byte sources, one of them referenced twice. Peak includes
    // the backup-independent duplicate plus one file being copied at a time.
    Check(job.additionalBytes+10==job.estimatedBytes);
    Check([job commit:nil] && job.copied==4 && !job.missingFileIDs.count);
    Check(![archive.rows[@"image"][@"file"] isEqual:archive.rows[@"again"][@"file"]]);
    for (NSString *key in @[@"image",@"again"]) {
        Check([[NSData dataWithContentsOfURL:Path(archive.cache,archive.rows[key][@"file"])] isEqual:Bytes(@"photo")]);
    }
    for (NSString *identifier in @[PhotoID,MovieID,DocumentID]) Check(![fm fileExistsAtPath:File(folder,identifier).path]);
    Check([fm fileExistsAtPath:File(folder,StoreID).path] && [fm fileExistsAtPath:marker.path]);
    [job close];
    [backup close];
    Check([fm removeItemAtURL:generation error:nil]);
    if (created) rmdir(base.fileSystemRepresentation);
}

int main(void) { @autoreleasepool {
    NSURL *parent = Path(NSFileManager.defaultManager.temporaryDirectory,NSUUID.UUID.UUIDString);
    Check(!mkdir(parent.fileSystemRepresentation,0700));
    NSURL *dir = Fixture(parent,YES);
    NSData *before = [NSData dataWithContentsOfURL:Path(dir,@"Manifest.db")];
    MWPhoneBackup *backup = [MWPhoneBackup openURL:dir password:nil error:nil];
    Check(backup && [backup.deviceName isEqual:@"Mock iPhone"]);
    NSURL *scratch = backup.databaseURL;
    Merge(parent,backup);
    Rejection(parent,backup);
    Interrupted(parent,backup);
    MissingMedia(parent);
    SelectiveUSB(parent);
    [backup close];
    Check(![NSFileManager.defaultManager fileExistsAtPath:scratch.path]);
    Check([[NSData dataWithContentsOfURL:Path(dir,@"Manifest.db")] isEqual:before]);
    Check([NSFileManager.defaultManager removeItemAtURL:parent error:nil]);
    puts("PASS synthetic Finder backup through import preview, merge, media, wireless conflicts, identity, cancellation and disk limits");
    puts("PASS import progress on acknowledged batches, wireless skips, repairs, rejection, cancellation and fresh plans");
    return 0;
}}
