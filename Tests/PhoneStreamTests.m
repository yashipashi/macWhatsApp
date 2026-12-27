// Replay synthetic MobileBackup2 payloads. Check the directory during reads
// so merely deleting an unrelated file at the end cannot pass this test.
#import "MWBackupSink.h"
#include <arpa/inet.h>
#include <assert.h>
#include <sys/stat.h>

static NSString *const device=@"11111111-2222ABCDEF222222";
static NSString *const chat=@"7c7fba66680ef796b916b067077cc246adacf01d";
static NSString *const wal=@"5c4d7de09390070f38417f9be6946bcc823e1b2f";
static NSString *const media=@"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
static NSURL *root;
static void word(NSMutableData *d,uint32_t n) {
    uint32_t v=htonl(n);
    [d appendBytes:&v length:4];
}
static NSString *path(NSString *leaf) {
    return [device stringByAppendingPathComponent:leaf];
}
static NSMutableData *frame(NSString *name,NSData *body) {
    NSMutableData *d=[NSMutableData data];
    // Spoof a plausible source label on every file, including non-WhatsApp.
    for (NSString *s in @[@"AppDomainGroup-group.net.whatsapp.WhatsApp.shared/ChatStorage.sqlite",name]) {
        NSData *b=[s dataUsingEncoding:NSUTF8StringEncoding];
        word(d,(uint32_t)b.length); [d appendData:b];
    }
    word(d,(uint32_t)body.length+1); [d appendBytes:"\x0c" length:1]; [d appendData:body];
    word(d,1); [d appendBytes:"\x0b" length:1]; word(d,0);
    return d;
}
static BOOL replay(MWBackupSink *sink,NSData *data,BOOL checkEmpty) {
    __block NSUInteger offset=0;
    return [sink receiveFiles:^BOOL(void *out,uint32_t length) {
        if (length>data.length-offset) return NO;
        if (checkEmpty) {
            NSArray *names=[NSFileManager.defaultManager contentsOfDirectoryAtPath:root.path error:nil];
            assert(names && !names.count);
        }
        assert(length<=128*1024);
        [data getBytes:out range:NSMakeRange(offset,length)];
        offset+=length;
        return YES;
    }];
}
static MWBackupSink *fresh(NSURL *base,NSUInteger cap,NSArray *extra) {
    NSURL *session=[base URLByAppendingPathComponent:NSUUID.UUID.UUIDString];
    assert(!mkdir(session.fileSystemRepresentation,0700));
    root=[session URLByAppendingPathComponent:device];
    return [[MWBackupSink alloc] initWithRoot:session device:device limit:cap extra:extra];
}

static NSDictionary *listing(MWBackupSink *sink,NSString *directory) {
    NSDictionary *files=[sink handleMessage:@[@"DLContentsOfDirectory",directory]];
    assert([files isKindOfClass:NSDictionary.class]);
    return files;
}

static void filteredInventory(NSURL *base,NSData *body) {
    MWBackupSink *s=fresh(base,65536,@[]);
    NSString *empty=[media stringByReplacingCharactersInRange:NSMakeRange(39,1) withString:@"0"];
    NSString *failed=[media stringByReplacingCharactersInRange:NSMakeRange(39,1) withString:@"1"];
    NSString *snap=@"Snapshot/bb", *file=[snap stringByAppendingPathComponent:media];
    NSString *final=[@"bb" stringByAppendingPathComponent:media];
    NSData *large=[NSMutableData dataWithLength:300001];
    assert(replay(s,frame(path(file),large),YES));
    assert(replay(s,frame([snap stringByAppendingPathComponent:empty],NSData.data),YES));
    NSMutableData *partial=frame([snap stringByAppendingPathComponent:failed],body);
    partial.length-=6;
    assert(!replay(s,partial,YES));
    assert(replay(s,frame(path(@"Snapshot/bb/Private.txt"),body),YES));
    NSDictionary *files=listing(s,snap);
    assert(files.count==2 && !files[failed] && !files[@"Private.txt"]);
    assert([files[media][@"DLFileType"] isEqual:@"DLFileTypeRegular"]);
    assert([files[media][@"DLFileSize"] isEqual:@(large.length)] && [files[empty][@"DLFileSize"] isEqual:@0]);
    assert([listing(s,path(@"Snapshot"))[@"bb"][@"DLFileType"] isEqual:@"DLFileTypeDirectory"]);

    // A replacement changes only the size, even with a different spelling of the device prefix.
    assert(replay(s,frame(file,body),YES));
    assert(replay(s,frame([device.lowercaseString stringByAppendingPathComponent:file],body),YES));
    files=[s handleMessage:@[@"DLMessageContentsOfDirectory",path(snap)]];
    assert(files.count==2 && [files[media][@"DLFileSize"] isEqual:@(body.length)]);
    assert(([s handleMessage:@[@"DLMessageMoveItems",@{path(snap):@"bb"}]]));
    assert(!listing(s,snap).count && !listing(s,@"Snapshot")[@"bb"]);
    assert([listing(s,path(@"bb"))[media][@"DLFileSize"] isEqual:@(body.length)]);
    assert(([s handleMessage:@[@"DLMessageCopyItem",@"bb",path(snap)]]));
    assert(([s handleMessage:@[@"DLMessageRemoveFiles",@[file]]]));
    assert(listing(s,snap).count==1 && [listing(s,snap)[empty][@"DLFileSize"] isEqual:@0]);
    assert(([s handleMessage:@[@"DLMessageRemoveItems",@[path(@"Snapshot")]]]));
    assert(!listing(s,snap).count && !listing(s,device)[@"Snapshot"] && listing(s,@"bb").count==2);

    // Directory metadata is visible to the phone. The bytes cannot be read back or promoted.
    assert(!([s handleMessage:@[@"DLMessageCopyItem",final,chat]]));
    assert(!([s handleMessage:@[@"DLMessageMoveFiles",@{final:@"Manifest.db"}]]));
    assert(!s.outOfSpace && !s.retainedBytes && !s.finished);
    assert(![NSFileManager.defaultManager contentsOfDirectoryAtPath:root.path error:nil].count);
    NSMutableData *reply=[NSMutableData data];
    NSDictionary *errors=[s sendFiles:@[@"DLMessageDownloadFiles",@[final]] write:^BOOL(const void *data,uint32_t n) {
        [reply appendBytes:data length:n];
        return YES;
    }];
    assert([errors[final][@"DLFileErrorCode"] isEqual:@(-6)]);
    assert(![reply rangeOfData:body options:0 range:NSMakeRange(0,reply.length)].length);
    for (NSString *key in @[chat,@"Manifest.db",@"Manifest.plist",@"Status.plist"])
        assert(replay(s,frame(path(key),body),NO));
    assert(!([s handleMessage:@[@"DLMessageMoveItems",@{final:chat}]]));
    assert(s.retainedBytes==4*body.length && s.finished);
    assert(![NSFileManager.defaultManager fileExistsAtPath:[root URLByAppendingPathComponent:@"bb"].path]);
    puts("PASS selective backup directory verification, snapshot moves and filtered-file isolation");
}

static void relativePaths(NSURL *base,NSData *body) {
    MWBackupSink *s=fresh(base,100000,@[]);
    NSString *other=@"cc/cccccccccccccccccccccccccccccccccccccccc";
    assert(replay(s,frame(other,body),YES));
    assert(replay(s,frame([@"Snapshot/" stringByAppendingString:other],body),YES));
    assert(replay(s,frame(@"Manifest.db-shm",body),YES)); // never keep transient SQLite state
    assert(replay(s,frame(@"Info.plist",body),YES));
    assert(([s handleMessage:@[@"DLMessageCreateDirectory",@"Snapshot/"]]));
    assert(([s handleMessage:@[@"DLMessageCreateDirectory",@"7c/"]]));
    NSString *shard=[@"7c/" stringByAppendingString:chat];
    NSString *snapshot=[@"Snapshot/" stringByAppendingString:shard];
    NSString *lower=[device.lowercaseString stringByAppendingString:@"/"];
    assert(replay(s,frame(snapshot,body),NO));
    assert(replay(s,frame(@"Snapshot/Manifest.db",body),NO));
    assert(replay(s,frame([lower stringByAppendingString:@"Status.plist"],body),NO));
    assert(replay(s,frame(@"Manifest.plist",body),NO));
    assert(replay(s,frame(wal,body),NO));
    NSDictionary *moves=@{@"Snapshot/Manifest.db":@"Manifest.db",
                          [lower stringByAppendingString:snapshot]:shard};
    assert(([s handleMessage:@[@"DLMessageMoveItems",moves]]));
    NSDictionary *list=[s handleMessage:@[@"DLContentsOfDirectory",[lower stringByAppendingString:@"7c/"]]];
    assert(list.count==1 && [list[chat][@"DLFileSize"] unsignedIntegerValue]==body.length);
    assert(([s handleMessage:@[@"DLMessageCopyItem",@"Manifest.plist",path(@"Snapshot/Manifest.plist")]]));
    assert(([s handleMessage:@[@"DLMessageRemoveFiles",@[@"Snapshot/Manifest.plist",other]]]));
    NSMutableData *reply=[NSMutableData data];
    NSDictionary *errors=[s sendFiles:@[@"DLMessageDownloadFiles",@[shard,@"Manifest.db",@"Info.plist",other]]
                               write:^BOOL(const void *data,uint32_t length) {
        [reply appendBytes:data length:length];
        return YES;
    }];
    assert(errors.count==1 && errors[other] && [reply rangeOfData:body options:0 range:NSMakeRange(0,reply.length)].length);
    for (NSString *bad in @[@"../Manifest.db",@"Snapshot/../Manifest.db",@"Snapshot/./Status.plist",
                             @"Snapshot//Manifest.db",@"Snapshot\\Manifest.db",@"/Manifest.db",
                             @"22222222-2222ABCDEF222222/Manifest.db",@"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/Status.plist",
                             @"AnotherApp/Manifest.db",@"7c/not-an-id",[@"dd/" stringByAppendingString:chat]]) {
        assert(!replay(s,frame(bad,body),NO));
        assert(!([s handleMessage:@[@"DLMessageRemoveItems",@[bad]]]));
        assert(!([s handleMessage:@[@"DLMessageMoveItems",@{@"Manifest.db":bad}]]));
    }
    assert(s.finished);
    assert([[NSData dataWithContentsOfURL:[root URLByAppendingPathComponent:shard]] isEqual:body]);
    assert([NSFileManager.defaultManager contentsOfDirectoryAtPath:root.path error:nil].count==5);
}
int main(void) { @autoreleasepool {
    NSURL *base=[NSFileManager.defaultManager.temporaryDirectory URLByAppendingPathComponent:NSUUID.UUID.UUIDString];
    assert(!mkdir(base.fileSystemRepresentation,0700));
    NSData *photo=[@"attachment" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *body=[@"database" dataUsingEncoding:NSUTF8StringEncoding];
    filteredInventory(base,body);
    relativePaths(base,body);
    for (int pass=1; pass<=2; pass++) {
        MWBackupSink *sink=fresh(base,53248,pass==1 ? @[] : @[media]);
        assert(sink);
        assert(replay(sink,frame(path(@"cc/cccccccccccccccccccccccccccccccccccccccc"),[NSMutableData dataWithLength:8000000]),YES));
        assert(sink.payloadBytes==8000000 && sink.completedFiles==1 && !sink.retainedBytes);
        assert(replay(sink,frame(path(@"OtherApp/Manifest.db"),body),YES));
        assert(replay(sink,frame(path([@"bb" stringByAppendingPathComponent:media]),photo),pass==1));
        assert(!sink.finished);
        for (NSString *key in @[chat,wal,@"Manifest.db",@"Manifest.plist",@"Status.plist"]) {
            NSString *src=path([@"Snapshot" stringByAppendingPathComponent:key]);
            assert(replay(sink,frame(src,body),NO));
            assert(([sink handleMessage:@[@"DLMessageMoveFiles",@{src:path(key)}]]));
        }
        uint64_t kept=5*body.length+(pass==1 ? 0 : photo.length);
        assert(sink.completedFiles==8 && sink.retainedBytes==kept);
        NSString *copy=path(@"Snapshot/Manifest.plist");
        assert(([sink handleMessage:@[@"DLMessageCopyItem",path(@"Manifest.plist"),copy]]));
        assert(sink.retainedBytes==kept+body.length);
        NSDictionary *directory=[sink handleMessage:@[@"DLContentsOfDirectory",path(@"Snapshot")]];
        assert(directory.count==1 && [directory[@"Manifest.plist"][@"DLFileSize"] unsignedLongLongValue]==body.length);
        assert(([sink handleMessage:@[@"DLMessageRemoveItems",@[copy]]]));
        assert(sink.retainedBytes==kept);
        assert(!([sink handleMessage:@[@"DLMessageRemoveItems",@[@"../Manifest.plist"]]]));
        assert(!sink.outOfSpace && sink.finished);
        for (NSString *key in @[chat,wal,media]) {
            NSURL *file=[[root URLByAppendingPathComponent:[key substringToIndex:2]] URLByAppendingPathComponent:key];
            NSData *payload=[NSData dataWithContentsOfURL:file];
            if (![key isEqual:media]) assert([payload isEqual:body]);
            else if (pass==1) assert(!payload);
            else assert([payload isEqual:photo]);
        }
    }
    MWBackupSink *small=fresh(base,8191,@[]);
    assert(!replay(small,frame(path(chat),body),NO) && small.outOfSpace && !small.finished);
    assert(![NSFileManager.defaultManager contentsOfDirectoryAtPath:root.path error:nil].count);
    MWBackupSink *sink=fresh(base,100000,@[]);
    NSMutableData *partial=frame(path(chat),body);
    partial.length-=6;
    assert(!replay(sink,partial,NO) && !sink.finished);
    assert(sink.payloadBytes==body.length && !sink.completedFiles && !sink.retainedBytes);
    assert(![NSFileManager.defaultManager contentsOfDirectoryAtPath:root.path error:nil].count);
    assert(!replay(sink,frame(path(@"../Manifest.db"),body),YES));
    assert(!replay(sink,frame(@"/tmp/Manifest.db",body),YES));
    assert(!replay(sink,frame(@"77777777-2222222222222222/Status.plist",body),YES));
    assert(!fresh(base,100000,@[@"../invalid"]));
    assert([NSFileManager.defaultManager removeItemAtURL:base error:nil]);
    puts("PASS selective snapshots, discarded data never staged, bounded memory, caps and traversal rejection");
    return 0;
}}
