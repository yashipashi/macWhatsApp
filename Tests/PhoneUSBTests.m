// No device or installed libimobiledevice executable is touched in this test.
#import "MWPhoneUSB.h"
#include <sys/stat.h>
#include <unistd.h>

#define Check(...) do { if (!(__VA_ARGS__)) { fprintf(stderr, "USB test failed at %d: %s\n", __LINE__, #__VA_ARGS__); exit(1); } } while (0)

static NSURL *base, *work;
static uint64_t space = 8ULL << 30;
static NSString *device = @"12345678-1234567890ABCDEF";

@interface FixtureUSB : MWPhoneUSB
@end
@implementation FixtureUSB
+ (NSString *)tools { return base.path; }
+ (NSString *)receiver { return [base.path stringByAppendingPathComponent:@"MWSelectiveBackup"]; }
- (NSURL *)workspace { return work; }
- (uint64_t)freeBytes { return space; }
@end

static void script(NSString *tool, NSString *body) {
    NSURL *url = [base URLByAppendingPathComponent:tool];
    NSString *file = [@"#!/bin/sh\nset -eu\n" stringByAppendingString:body];
    Check([file writeToURL:url atomically:YES encoding:NSUTF8StringEncoding error:nil]);
    Check(chmod(url.fileSystemRepresentation, 0700) == 0);
}

static void mocks(void) {
    script(@"idevice_id", @"test \"$*\" = -l\necho 12345678-1234567890ABCDEF\n");
    script(@"ideviceinfo", @"test \"$1\" = -u\ntest \"$2\" = 12345678-1234567890ABCDEF\n"
        "shift 2\ncase \"$*\" in\n"
        "  '-k ProductType') echo iPhone16,1;;\n"
        "  '-k DeviceName') echo 'Mock Phone';;\n"
        "  *) exit 88;;\nesac\n");
    script(@"MWSelectiveBackup", @"test \"$#\" = 3 || test \"$#\" = 4\n"
        "test \"$1\" = 12345678-1234567890ABCDEF\ntest \"$3\" -gt 0\n"
        "test -z \"${BACKUP_PASSWORD:-}\"\ntest \"$PATH\" = /usr/bin:/bin:/usr/sbin:/sbin\n"
        "mkdir \"$2/$1\"\necho fixture > \"$2/$1/Manifest.db\"\n"
        "if test \"$#\" = 4; then test \"$(stat -f %Lp \"$4\")\" = 600; "
        "test \"$(plutil -extract 0 raw \"$4\")\" = 1234567890123456789012345678901234567890; fi\n"
        "echo 'Private data' >&2\necho '] 0%'\necho '] 49% Private path'\necho '] 49%'\necho '] 48%'\n");
}

static int sessionCount(void) {
    int count = 0;
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:work.path error:nil])
        if ([name hasPrefix:@"Import-"]) count++;
    return count;
}

static void success(void) {
    NSError *error = nil;
    FixtureUSB *usb = [FixtureUSB new];
    Check([FixtureUSB available]);
    Check(![usb createBackupWithProgress:nil error:&error]);
    Check(error && sessionCount() == 0);
    NSDictionary *details = [usb inspectPhone:&error];
    Check([details[@"name"] isEqual:@"Mock Phone"] && [details[@"limit"] unsignedLongLongValue] == 7500000000ULL && !details[@"used"]);
    Check([details[@"free"] unsignedLongLongValue] == space);
    Check(sessionCount() == 1);
    [FixtureUSB cleanupAbandonedBackups];
    Check(sessionCount() == 1);
    FixtureUSB *other = [FixtureUSB new];
    Check(![other inspectPhone:&error] && [error.localizedDescription containsString:@"already running"]);
    Check(sessionCount() == 1);
    __block BOOL percent = NO;
    NSURL *root = [usb createBackupWithProgress:^(NSString *status) {
        Check(![status containsString:@"Private"] && ![status containsString:device]);
        if ([status containsString:@"%"]) {
            Check(!percent && [status containsString:@"49%"]);
            percent=YES;
        }
    } error:&error];
    Check(root && percent && [root.lastPathComponent isEqual:device]);
    struct stat st;
    Check(!stat(root.URLByDeletingLastPathComponent.fileSystemRepresentation, &st) && (st.st_mode & 0777) == 0700);
    Check(![usb createBackupWithProgress:nil error:&error]);
    Check(sessionCount() == 1);
    NSArray *selection = @[@"1234567890123456789012345678901234567890"];
    Check([[usb collectMedia:selection progress:nil error:&error] isEqual:root]);
    Check(![usb collectMedia:selection progress:nil error:&error]);
    Check(![NSFileManager.defaultManager fileExistsAtPath:[root.URLByDeletingLastPathComponent URLByAppendingPathComponent:@".selection"].path]);
    [usb close];
    [usb close];
    Check(![NSFileManager.defaultManager fileExistsAtPath:root.path] && sessionCount() == 0);
}

static void telemetry(void) {
    mocks();
    NSError *error=nil;
    FixtureUSB *usb=[FixtureUSB new];
    Check([usb inspectPhone:&error]);
    script(@"MWSelectiveBackup", @"mkdir \"$2/$1\"\necho data > \"$2/$1/Manifest.db\"\n"
        "if test \"$#\" = 4; then echo '] 2%'; echo 'B 64 1 64'; exit 0; fi\n"
        "echo '] 0%'\necho '] 101%'\necho '] 6% Private'\necho 'Private ] 9%'\n"
        "echo 'B -1 2 3'\necho 'B 1 2 3 Private'\necho 'B 1 2 +3'\necho 'B 1 2 3x'\n"
        "echo 'B 18446744073709551616 2 3'\necho 'B 1 2 18446744073709551616'\n"
        "printf '%120s' x\nsleep 0.1\necho 'B 50 3 4'\n"
        "printf 'B 42949'\nsleep 0.1\necho '67296 1 4'\n"
        "echo 'MWUSB S 24 0'\necho 'B 4294967296 1 4'\necho 'B 4294967295 2 4'\n"
        "printf '] '\nsleep 0.1\necho '4%'\necho '] 1%'\necho '] 4%'\n"
        "echo 'B 4294967297 0 4'\necho 'B 4294967296 1 2'\n"
        "echo 'B 8589934592 4294967297 32'\necho '] 100%'\n");
    NSMutableArray *samples=[NSMutableArray array];
    usb.transferProgress=^(uint64_t bytes,uint64_t files,uint64_t kept,NSInteger percent){
        [samples addObject:@[@(bytes),@(files),@(kept),@(percent)]];
    };
    Check([usb createBackupWithProgress:^(NSString *status) {
        Check(![status containsString:@"%"] && ![status containsString:@"Private"]);
        Check(![status containsString:@"Reading iPhone files"]);
    } error:&error]);
    Check([samples isEqual:@[@[@4294967296,@1,@4,@0],@[@4294967296,@1,@4,@4],
                             @[@4294967296,@1,@2,@4],@[@8589934592,@4294967297,@32,@4],
                             @[@8589934592,@4294967297,@32,@100]]]);
    [samples removeAllObjects];
    Check([usb collectMedia:@[@"1234567890123456789012345678901234567890"] progress:nil error:&error]);
    Check([samples isEqual:@[@[@0,@0,@0,@2],@[@64,@1,@64,@2]]]);
    [usb close];
    Check(!sessionCount());
    // Cancellation from a callback suppresses the rest of the same pipe read.
    Check([usb inspectPhone:&error]);
    script(@"MWSelectiveBackup", @"printf 'B 20 1 20\\nB 40 2 40\\n'\n");
    __block NSUInteger count=0;
    __weak FixtureUSB *weak=usb;
    usb.transferProgress=^(uint64_t bytes,uint64_t files,uint64_t kept,NSInteger percent){
        ++count;
        [weak cancel];
    };
    Check(![usb createBackupWithProgress:nil error:&error]);
    Check(count==1 && error.code==NSUserCancelledError && !sessionCount());
    puts("PASS numeric USB telemetry, split reads, malformed records, two passes and cancellation");
}

static void rejected(void) {
    NSError *error = nil;
    for (NSString *bad in @[@"", @"echo ../../other", @"echo 12345678-1234567890ABCDEF\necho 12345678-1234567890ABCDEE"]) {
        script(@"idevice_id",bad);
        Check(![[FixtureUSB new] inspectPhone:&error]);
        Check([error.localizedDescription containsString:@"exactly one"] && sessionCount() == 0);
    }
    mocks();
    script(@"ideviceinfo", @"echo 'Private data' >&2\nexit 1");
    Check(![[FixtureUSB new] inspectPhone:&error]);
    Check([error.localizedDescription containsString:@"Trust"] && ![error.localizedDescription containsString:@"Private"]);
    mocks();
    space = 0;
    Check(![[FixtureUSB new] inspectPhone:&error]);
    space = 8ULL << 30;
    FixtureUSB *usb = [FixtureUSB new];
    Check([usb inspectPhone:&error]);
    script(@"idevice_id", @"echo 12345678-1234567890ABCDEE");
    Check(![usb createBackupWithProgress:nil error:&error] && [error.localizedDescription containsString:@"changed"]);
    mocks();
    Check([usb inspectPhone:&error]);
    space = 1000000000ULL;
    Check(![usb createBackupWithProgress:nil error:&error] && [error.localizedDescription containsString:@"space"]);
    space = 8ULL << 30;
    Check([usb inspectPhone:&error]);
    script(@"MWSelectiveBackup", @"mkdir \"$2/$1\"\nln -s /dev/null \"$2/$1/Manifest.db\"");
    Check(![usb createBackupWithProgress:nil error:&error] && [error.localizedDescription containsString:@"complete"]);
    Check(sessionCount() == 0);
    mocks();
    Check([usb inspectPhone:&error]);
    script(@"MWSelectiveBackup", @"exit 3");
    Check(![usb createBackupWithProgress:nil error:&error] && [error.localizedDescription containsString:@"storage limit"]);
    mocks();
    Check([usb inspectPhone:&error] && [usb createBackupWithProgress:nil error:&error]);
    script(@"idevice_id", @"echo 12345678-1234567890ABCDEE");
    Check(![usb collectMedia:@[@"abc"] progress:nil error:&error] && [error.localizedDescription containsString:@"changed"]);
    Check(sessionCount()==0);
}

static void diagnostics(void) {
    mocks();
    FixtureUSB *usb=[FixtureUSB new];
    NSError *error=nil;
    Check(![usb testUSBWithProgress:nil error:&error]);
    Check([usb inspectPhone:&error]);
    script(@"MWSelectiveBackup", @"test \"$4\" = --test-usb\ntest \"$3\" -le 268435456\n"
        "mkdir \"$2/$1\"\necho fixture > \"$2/$1/partial\"\n"
        "echo 'MWUSB S 18 0'\necho 'MWUSB S 39 0'\necho 'MWUSB S 24 0'\n");
    __block BOOL lock=NO, reading=NO;
    Check([usb testUSBWithProgress:^(NSString *message){
        if ([message containsString:@"sync lock"]) lock=YES;
        if ([message containsString:@"Reading iPhone files"]) reading=YES;
    } error:&error]);
    Check(lock && reading && !sessionCount());
    Check(![usb createBackupWithProgress:nil error:&error]);
    Check([usb inspectPhone:&error]);
    script(@"MWSelectiveBackup", @"echo 'Private name'\necho 'MWUSB S 14 0'\nprintf 'MWUSB E 14 -'\nsleep 0.1\necho 35\nexit 14\n");
    Check(![usb testUSBWithProgress:nil error:&error]);
    Check([error.localizedDescription containsString:@"backup service"] && [error.localizedDescription containsString:@"14 / -35"]);
    Check(![error.localizedDescription containsString:@"Private"] && !sessionCount());
    Check([usb inspectPhone:&error]);
    script(@"MWSelectiveBackup", @"echo 'MWUSB S 39 0'\necho 'MWUSB E 22 207'\nexit 22");
    Check(![usb createBackupWithProgress:nil error:&error]);
    Check([error.localizedDescription containsString:@"22 / 207"] && !sessionCount());
    Check([usb inspectPhone:&error]);
    script(@"MWSelectiveBackup", @"echo 'MWUSB S 18 0'\nexit 35");
    Check(![usb createBackupWithProgress:nil error:&error]);
    Check([error.localizedDescription containsString:@"sync lock"] && !sessionCount());
}

static NSString *backupFailure(NSString *records,int exitCode) {
    FixtureUSB *usb=[FixtureUSB new];
    NSError *error=nil;
    Check([usb inspectPhone:&error]);
    NSString *body=[NSString stringWithFormat:
        @"mkdir \"$2/$1\"\necho data > \"$2/$1/partial\"\necho '] 100%%'\n"
         "echo \"Private file $1\"\necho 'Private description' >&2\n%@\nexit %d\n",records,exitCode];
    script(@"MWSelectiveBackup",body);
    Check(![usb createBackupWithProgress:nil error:&error]);
    NSString *message=error.localizedDescription;
    Check(message.length && !sessionCount());
    Check(![message containsString:@"Private"] && ![message containsString:device]);
    Check(![message localizedCaseInsensitiveContainsString:@"unlock"] && ![message containsString:@"passcode"]);
    return message;
}

static void backupHints(void) {
    mocks();
    NSString *fallback=backupFailure(@"echo 'MWUSB E 22 205'",22);
    Check([fallback containsString:@"USB 22 / 205"] && [fallback containsString:@"Finder backup"]);
    NSArray *reasons=@[@"files missing",@"index or status",@"didn’t keep",@"snapshot",@"verify the backup"];
    for (NSUInteger i=0; i<reasons.count; i++) {
        NSString *records=[NSString stringWithFormat:
            @"printf 'MWUSB H 2'\necho '2 %lu'\necho 'B 1024 2 12'\necho 'MWUSB E 22 205'",(unsigned long)i+1];
        NSString *message=backupFailure(records,22);
        Check([message containsString:reasons[i]] && [message containsString:@"USB 22 / 205"]);
        Check([message containsString:@"Finder backup"]);
    }
    for (NSString *invalid in @[@"MWUSB H 22 9",@"MWUSB H 22 01",@"MWUSB H 22 -1",@"MWUSB H 14 1",
                                @"MWUSB H 22 1 Private",@"Private MWUSB H 22 1"]) {
        NSString *records=[NSString stringWithFormat:@"echo '%@'\necho 'MWUSB E 22 205'",invalid];
        Check([backupFailure(records,22) isEqual:fallback]);
    }
    NSString *other=backupFailure(@"echo 'MWUSB H 22 1'\necho 'MWUSB E 22 207'",22);
    Check([other containsString:@"USB 22 / 207"] && ![other containsString:@"files missing"]);
    Check([backupFailure(@"echo 'MWUSB H 22 1'\necho 'MWUSB E 22 205'",3) containsString:@"storage limit"]);
    Check([backupFailure(@"echo 'MWUSB E 22 205'\necho 'MWUSB H 22 1'",22) isEqual:fallback]);
    puts("PASS USB 205 backup explanations, hint validation, private device text filtering and cleanup");
}

static void cancel(void) {
    mocks();
    NSError *error = nil;
    FixtureUSB *usb = [FixtureUSB new];
    Check([usb inspectPhone:&error]);
    script(@"MWSelectiveBackup", @"echo '] 35%'\nexec /bin/sleep 30");
    __block BOOL running = NO;
    NSTimeInterval start = NSProcessInfo.processInfo.systemUptime;
    Check(![usb createBackupWithProgress:^(NSString *status) {
        if ([status containsString:@"35%"]) {
            running = YES;
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ [usb cancel]; });
        }
    } error:&error]);
    Check(running && NSProcessInfo.processInfo.systemUptime - start < 5);
    Check(error.code == NSUserCancelledError && sessionCount() == 0);
}

static void reclaim(void) {
    mocks();
    NSURL *old = [work URLByAppendingPathComponent:@"Import-12345678-1234-1234-1234-123456789abc"];
    NSURL *unrelated = [work URLByAppendingPathComponent:@"Other"];
    NSURL *link = [work URLByAppendingPathComponent:@"Import-12345678-1234-1234-1234-123456789abd"];
    Check(!mkdir(old.fileSystemRepresentation, 0700) && !mkdir(unrelated.fileSystemRepresentation, 0700));
    Check(!symlink(unrelated.fileSystemRepresentation, link.fileSystemRepresentation));
    [FixtureUSB cleanupAbandonedBackups];
    Check([NSFileManager.defaultManager fileExistsAtPath:old.path]);
    Check([[NSData data] writeToURL:[old URLByAppendingPathComponent:@".temporary-phone-backup"] atomically:NO]);
    [FixtureUSB cleanupAbandonedBackups];
    Check(![NSFileManager.defaultManager fileExistsAtPath:old.path]);
    Check([NSFileManager.defaultManager fileExistsAtPath:unrelated.path]);
    Check([NSFileManager.defaultManager fileExistsAtPath:link.path]);
}

int main(void) { @autoreleasepool {
    base = [NSFileManager.defaultManager.temporaryDirectory URLByAppendingPathComponent:NSUUID.UUID.UUIDString];
    work = [base URLByAppendingPathComponent:@"USB test"];
    Check(mkdir(base.fileSystemRepresentation, 0700) == 0);
    mocks();
    success();
    telemetry();
    rejected();
    diagnostics();
    backupHints();
    cancel();
    reclaim();
    Check([NSFileManager.defaultManager removeItemAtURL:base error:nil]);
    puts("PASS USB preflight, identity, disk space, private backup, cancellation, cleanup and crash recovery");
    return 0;
}}
