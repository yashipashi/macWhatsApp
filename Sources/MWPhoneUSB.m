#import "MWPhoneUSB.h"
#import "../Helpers/MWBackupStatus.h"
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <stdlib.h>
#include <sys/file.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

static BOOL Fail(NSError **error, NSString *description) {
    if (error) *error = [NSError errorWithDomain:@"org.macWhatsApp.native.USB" code:1
        userInfo:@{NSLocalizedDescriptionKey:description}];
    return NO;
}

static BOOL PrivateDirectory(NSURL *url) {
    struct stat st;
    return lstat(url.fileSystemRepresentation, &st) == 0 && S_ISDIR(st.st_mode) &&
           st.st_uid == geteuid() && !(st.st_mode & 0077);
}

static BOOL ValidTool(NSString *path, NSString *prefix) {
    struct stat st;
    return [path hasPrefix:prefix] && !stat(path.fileSystemRepresentation, &st) &&
           S_ISREG(st.st_mode) && !(st.st_mode & S_IWOTH) &&
           (st.st_uid == 0 || st.st_uid == geteuid()) && !access(path.fileSystemRepresentation, X_OK);
}

@interface MWPhoneUSB ()
@property (atomic) BOOL cancelled;
@end

@implementation MWPhoneUSB {
    int _lock;
    NSURL *_session;
    NSString *_device;
    uint64_t _limit;
    BOOL _canCollect;
}

// Fixed locations only. Do not consult PATH or search the backup folder.
+ (NSString *)tools {
    for (NSString *prefix in @[@"/opt/homebrew/", @"/usr/local/"]) {
        NSString *bin = [prefix stringByAppendingPathComponent:@"bin"];
        if (ValidTool([[bin stringByAppendingPathComponent:@"idevice_id"] stringByResolvingSymlinksInPath], prefix) &&
            ValidTool([[bin stringByAppendingPathComponent:@"ideviceinfo"] stringByResolvingSymlinksInPath], prefix) &&
            [NSFileManager.defaultManager fileExistsAtPath:[prefix stringByAppendingPathComponent:@"lib/libimobiledevice-1.0.dylib"]])
            return bin;
    }
    return nil;
}

+ (NSString *)receiver {
    NSString *base = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Contents/Helpers/"];
    NSString *binary = [base stringByAppendingPathComponent:@"MWSelectiveBackup"];
    return ValidTool(binary.stringByResolvingSymlinksInPath,base.stringByResolvingSymlinksInPath) ? binary : nil;
}
+ (BOOL)available { return [self tools] && [self receiver]; }

- (instancetype)init {
    if ((self = [super init])) _lock = -1;
    return self;
}

- (NSURL *)workspace {
    return [NSFileManager.defaultManager.temporaryDirectory
        URLByAppendingPathComponent:@"org.macWhatsApp.native.USBBackups" isDirectory:YES];
}

- (BOOL)claimAndReclaim:(NSError **)error {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *base = [self workspace];
    NSString *storage = @"Cannot prepare a private temporary folder for the iPhone backup.";
    if (!PrivateDirectory(base)) return Fail(error, storage);
    _lock = open([base URLByAppendingPathComponent:@".lock"].fileSystemRepresentation,
                 O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0600);
    struct stat st;
    if (_lock < 0 || fstat(_lock, &st) || !S_ISREG(st.st_mode) || st.st_uid != geteuid() ||
        st.st_nlink != 1 || (st.st_mode & 0077)) return Fail(error, storage);
    if (flock(_lock, LOCK_EX | LOCK_NB)) return Fail(error, @"An iPhone backup is already running.");

    // The lock is inherited by the USB helper. On an unexpected app exit we
    // may reclaim our abandoned sessions only after that helper also exits.
    NSArray<NSURL *> *items = [fm contentsOfDirectoryAtURL:base includingPropertiesForKeys:nil options:0 error:nil];
    if (!items) return Fail(error, storage);
    for (NSURL *item in items) {
        if (![item.lastPathComponent hasPrefix:@"Import-"] ||
            ![[NSUUID alloc] initWithUUIDString:[item.lastPathComponent substringFromIndex:7]] ||
            !PrivateDirectory(item)) continue;
        NSURL *marker = [item URLByAppendingPathComponent:@".temporary-phone-backup"];
        if (lstat(marker.fileSystemRepresentation, &st) || !S_ISREG(st.st_mode) ||
            st.st_nlink != 1 || st.st_uid != geteuid()) continue;
        if (![fm removeItemAtURL:item error:nil])
            return Fail(error, @"Cannot remove a previous temporary iPhone backup. Check permissions and try again.");
    }
    return YES;
}

+ (void)cleanupAbandonedBackups {
    MWPhoneUSB *usb = [self new];
    [usb claimAndReclaim:nil];
    [usb close];
}

- (BOOL)prepare:(NSError **)error {
    NSURL *base = [self workspace];
    NSString *storage = @"Cannot prepare a private temporary folder for the iPhone backup.";
    if (mkdir(base.fileSystemRepresentation, 0700) != 0 && errno != EEXIST) return Fail(error, storage);
    if (![self claimAndReclaim:error]) return NO;
    NSURL *session = [base URLByAppendingPathComponent:[@"Import-" stringByAppendingString:NSUUID.UUID.UUIDString]
                                           isDirectory:YES];
    if (mkdir(session.fileSystemRepresentation, 0700)) return Fail(error, storage);
    _session = session;
    NSURL *marker = [session URLByAppendingPathComponent:@".temporary-phone-backup"];
    int fd = open(marker.fileSystemRepresentation, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0600);
    if (fd < 0) return Fail(error, storage);
    close(fd);
    [_session setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
    return YES;
}

- (uint64_t)freeBytes {
    struct statfs volume;
    return fstatfs(_lock, &volume) ? 0 : (uint64_t)volume.f_bavail * volume.f_bsize;
}

static const uint64_t Reserve = 1ULL << 30;

- (void)cancel { self.cancelled = YES; }

- (BOOL)cancelError:(NSError **)error {
    if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError
        userInfo:@{NSLocalizedDescriptionKey:@"iPhone backup cancelled."}];
    return NO;
}

// Use a closed vocabulary. In particular, the device's own error description
// can include file paths, device identifiers and other backup information.
static NSString *USBStageName(int step) {
    switch (step) {
        case MWUSBDevice: return @"USB connection";
        case MWUSBTrust: return @"device trust";
        case MWUSBNotifications: return @"sync notifications";
        case MWUSBFiles: return @"file service";
        case MWUSBService: return @"backup service";
        case MWUSBConnect: return @"backup connection";
        case MWUSBVersion: return @"backup protocol negotiation";
        case MWUSBLockOpen: return @"opening the sync lock";
        case MWUSBLock: return @"waiting for the sync lock";
        case MWUSBRequest: return @"requesting the backup";
        case MWUSBReceive: return @"receiving a backup command";
        case MWUSBDecode: return @"decoding a backup command";
        case MWUSBRejected: return @"iPhone backup response";
        case MWUSBDisconnected: return @"device disconnect";
        case MWUSBUpload: return @"reading a file from the iPhone";
        case MWUSBDownload: return @"returning backup metadata";
        case MWUSBResponse: return @"acknowledging a backup command";
        case MWUSBDirectory: return @"checking a backup folder";
        case MWUSBMove: return @"moving a backup file";
        case MWUSBRemove: return @"removing a temporary file";
        case MWUSBCopy: return @"copying a backup file";
        case MWUSBCommand: return @"processing a backup command";
        case MWUSBRead: return @"reading USB data";
        case MWUSBWrite: return @"writing USB data";
        case MWUSBFolder: return @"creating the temporary folder";
        case MWUSBSelection: return @"reading the attachment list";
        case MWUSBPreparing: return @"preparing the backup";
        default: return @"starting the USB helper";
    }
}

static NSString *USBBackupProblem(MWUSBFailureHint hint) {
    switch (hint) {
        case MWUSBHintInventory: return @"The iPhone found files missing from the backup directory.";
        case MWUSBHintMetadata: return @"The iPhone couldn’t read the backup index or status.";
        case MWUSBHintReadback: return @"The iPhone requested files the selective scan didn’t keep.";
        case MWUSBHintSnapshot: return @"The iPhone couldn’t move files from the backup snapshot.";
        case MWUSBHintIntegrity: return @"The iPhone couldn’t verify the backup contents.";
        default: return @"The iPhone reported a problem with the backup.";
    }
}

static NSString *USBFailure(int status, int stage, int detail, MWUSBFailureHint hint) {
    if (WIFSIGNALED(status))
        return [NSString stringWithFormat:@"The USB helper stopped during %@ (signal %d). Check the Homebrew libimobiledevice installation and try again.",USBStageName(stage),WTERMSIG(status)];
    int code=WIFEXITED(status) ? WEXITSTATUS(status) : MWUSBInvalid;
    NSString *reason=nil;
    switch (code) {
        case MWUSBStorage: return @"The selected files reached the storage limit. Free up space or use a Finder backup.";
        case MWUSBIncomplete: return @"The iPhone didn’t supply a complete WhatsApp database in a supported format. Check that WhatsApp Messenger is installed or choose a Finder backup.";
        case MWUSBPhoneCancelled: return @"The iPhone cancelled this backup. Keep it unlocked and approve the backup on the phone when prompted.";
        case MWUSBTimeout: return [NSString stringWithFormat:@"The iPhone stopped responding during %@. Check the cable and unlock the phone before retrying.",USBStageName(stage)];
        case MWUSBTrust: case MWUSBService: case MWUSBFiles: case MWUSBNotifications:
            reason=@"Unlock the iPhone and accept Trust if prompted. Check that Finder can see the phone.";
            break;
        case MWUSBLock: case MWUSBLockOpen:
            reason=@"Wait for other Finder syncs and backups to finish, then try again.";
            break;
        case MWUSBRejected:
            if (detail==205) {
                NSString *next=hint==MWUSBHintReadback ? @"Choose a completed Finder backup to continue." :
                    @"Start a new scan or choose a completed Finder backup.";
                return [NSString stringWithFormat:@"%@ %@\n\nUSB %d / %d",USBBackupProblem(hint),next,code,detail];
            }
            reason=detail==208 ? @"Unlock the iPhone and approve the backup if prompted, then try again." :
                @"The iPhone stopped the backup. Start a new scan or choose a completed Finder backup.";
            break;
        case MWUSBFolder: case MWUSBSelection:
            reason=@"Check temporary storage and file permissions on this Mac.";
            break;
        case MWUSBRead: case MWUSBWrite: case MWUSBReceive: case MWUSBDisconnected: case MWUSBDevice:
            reason=@"Reconnect the cable directly to the Mac and keep the iPhone unlocked.";
            break;
        default:
            reason=@"Try again or choose a completed Finder backup. If this repeats, report the code below.";
    }
    return [NSString stringWithFormat:@"Transfer stopped during %@. %@\n\nUSB %d / %d", USBStageName(code), reason, code, detail];
}

// Validate the entire record before converting. strtoull alone would also
// accept signs, leading whitespace and partial fields.
static BOOL USBReadCounters(NSString *line, uint64_t counters[3]) {
    if (![line rangeOfString:@"\\AB [0-9]{1,20} [0-9]{1,20} [0-9]{1,20}\\z"
                      options:NSRegularExpressionSearch].length) return NO;
    NSArray *fields=[line componentsSeparatedByString:@" "];
    for (NSUInteger i=0; i<3; ++i) {
        errno=0;
        counters[i]=strtoull([fields[i+1] UTF8String],NULL,10);
        if (errno==ERANGE) return NO;
    }
    return YES;
}

// Read only bounded numeric records from the helper. A record can span reads
// and multiple records may arrive together. Never display arbitrary output.
- (BOOL)run:(NSString *)path arguments:(NSArray<NSString *> *)arguments list:(NSMutableData *)list
   progress:(void (^)(NSString *))progress error:(NSError **)error {
    if (self.cancelled) return [self cancelError:error];
    NSString *launchError = @"Cannot start libimobiledevice. Check its installation or choose a Finder backup.";
    int stream[2];
    if (arguments.count > 6 || pipe(stream)) return Fail(error, launchError);
    posix_spawn_file_actions_t actions;
    posix_spawnattr_t attrs;
    pid_t pid = -1;
    char *argv[8] = {(char *)path.fileSystemRepresentation};
    for (NSUInteger i = 0; i < arguments.count; ++i) argv[i+1] = (char *)arguments[i].fileSystemRepresentation;
    char *env[] = {"PATH=/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL=C", NULL};
    int haveActions = !posix_spawn_file_actions_init(&actions);
    int haveAttrs = !posix_spawnattr_init(&attrs);
    BOOL launched = haveActions && haveAttrs &&
        !fcntl(stream[0], F_SETFL, O_NONBLOCK) &&
        !posix_spawnattr_setflags(&attrs, POSIX_SPAWN_CLOEXEC_DEFAULT) &&
        !posix_spawn_file_actions_adddup2(&actions, _lock, STDIN_FILENO) &&
        !posix_spawn_file_actions_adddup2(&actions, stream[1], STDOUT_FILENO) &&
        !posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) &&
        !posix_spawn(&pid, argv[0], &actions, &attrs, argv, env);
    if (haveActions) posix_spawn_file_actions_destroy(&actions);
    if (haveAttrs) posix_spawnattr_destroy(&attrs);
    close(stream[1]);
    if (!launched) { close(stream[0]); return Fail(error, launchError); }

    NSProcessInfo *clock = NSProcessInfo.processInfo;
    NSTimeInterval start = clock.systemUptime, stop = 0, checkSpace = start;
    NSString *failure = nil;
    int status = 0, lastPercent = 0, step = 0, detail = 0;
    MWUSBFailureHint pendingHint=MWUSBHintNone, hint=MWUSBHintNone;
    uint64_t readBytes=0, files=0, keptBytes=0;
    void (^report)(uint64_t,uint64_t,uint64_t,NSInteger)=self.transferProgress;
    BOOL done = NO;
    NSString *tail = @"";
    struct pollfd output = {stream[0], POLLIN, 0};
    while (YES) @autoreleasepool {
        // Reap only here so cancellation never signals a recycled PID.
        if (!done) {
            pid_t result = waitpid(pid, &status, WNOHANG);
            if (result == pid) done = YES;
            if (result == -1 && errno != EINTR) { failure = launchError; break; }
        }
        NSTimeInterval now = clock.systemUptime;
        if (!list && now >= checkSpace) {
            checkSpace = now + 1;
            if ([self freeBytes] < Reserve) failure = @"There is not enough free space on this Mac for a temporary iPhone backup.";
        }
        if (list && now - start > 45) failure = @"Unlock your iPhone, tap Trust and try again, or select a Finder backup.";
        if (!done && (failure || self.cancelled)) {
            if (!stop) { kill(pid, SIGTERM); stop = now; }
            else if (now - stop > 2) kill(pid, SIGKILL);
        }
        char bytes[8192];
        ssize_t n = read(stream[0], bytes, sizeof(bytes));
        if (n <= 0) {
            if (done) break;
            if (!n) usleep(50000);
            else poll(&output, 1, 150);
            continue;
        }
        if (list) {
            if (list.length + n <= 4096) [list appendBytes:bytes length:(NSUInteger)n];
            else failure = @"Cannot identify a single iPhone. Disconnect other devices and try again.";
        } else if (!failure && !self.cancelled) {
            NSString *part = [[NSString alloc] initWithBytes:bytes length:n encoding:NSISOLatin1StringEncoding];
            // A nil tail means the previous fragment exceeded the limit.
            // Drop its entire remainder, even if it looks like a new record.
            NSArray *lines = [[(tail ?: @"") stringByAppendingString:part] componentsSeparatedByString:@"\n"];
            if (!tail && lines.count==1) continue;
            NSUInteger first=tail ? 0 : 1;
            tail = [lines.lastObject length] <= 96 ? lines.lastObject : nil;
            for (NSUInteger i=first; i+1<lines.count && !self.cancelled; i++) {
                NSString *line=lines[i];
                if (line.length>96) continue;
                if ([line hasPrefix:@"B "]) {
                    uint64_t next[3];
                    if (!report || !USBReadCounters(line,next) || next[0]<readBytes || next[1]<files) continue;
                    // Files may be replaced or removed from the staged backup.
                    if (next[0]==readBytes && next[1]==files && next[2]==keptBytes) continue;
                    readBytes=next[0]; files=next[1]; keptBytes=next[2];
                    report(readBytes,files,keptBytes,lastPercent);
                    continue;
                }
                // A hint describes only the next matching rejection. Progress
                // counters can still arrive while the helper closes the stream.
                if ([line hasPrefix:@"MWUSB H "]) {
                    pendingHint=MWUSBHintNone;
                    if ([line rangeOfString:@"\\AMWUSB H 22 [1-9]\\z" options:NSRegularExpressionSearch].length) {
                        int value=[line characterAtIndex:line.length-1]-'0';
                        if (value<=MWUSBHintLast) pendingHint=(MWUSBFailureHint)value;
                    }
                    continue;
                }
                if ([line rangeOfString:@"\\AMWUSB [SE] [0-9]{1,3} -?[0-9]{1,10}\\z" options:NSRegularExpressionSearch].length) {
                    NSArray *fields=[line componentsSeparatedByString:@" "];
                    int value=[fields[2] intValue];
                    hint=[line isEqual:@"MWUSB E 22 205"] ? pendingHint : MWUSBHintNone;
                    pendingHint=MWUSBHintNone;
                    if ([fields[1] isEqual:@"E"]) {
                        detail=[fields[3] intValue];
                        continue;
                    }
                    step=value;
                    if (progress && !lastPercent && !readBytes && !files && !keptBytes) {
                        if (step==MWUSBLock) progress(@"Waiting for the iPhone sync lock…");
                        if (step==MWUSBPreparing) progress(@"Preparing backup… Approve it on your iPhone if asked.");
                        if (step==MWUSBUpload) progress(@"Reading iPhone files…");
                    }
                    continue;
                }
                if ([line rangeOfString:@"\\A\\] [0-9]{1,3}%\\z" options:NSRegularExpressionSearch].length) {
                    int percent=[[line substringFromIndex:2] intValue];
                    if (percent>lastPercent && percent<=100) {
                        lastPercent=percent;
                        if (report) report(readBytes,files,keptBytes,lastPercent);
                        else if (progress) progress([NSString stringWithFormat:@"Reading iPhone… %d%%",percent]);
                    }
                }
            }
        }
    }
    close(stream[0]);
    if (self.cancelled) return [self cancelError:error];
    if (failure) return Fail(error, failure);
    if (list && (!WIFEXITED(status) || WEXITSTATUS(status)))
        return Fail(error, @"Could not read iPhone details. Unlock it, tap Trust and try again, or choose a Finder backup.");
    if (!WIFEXITED(status) || WEXITSTATUS(status))
        return Fail(error, USBFailure(status,step,detail,hint));
    return YES;
}

- (NSString *)readTool:(NSString *)tool arguments:(NSArray<NSString *> *)arguments error:(NSError **)error {
    NSString *path = [[self.class tools] stringByAppendingPathComponent:tool];
    if (!path) {
        Fail(error, @"USB backup requires libimobiledevice. Install it with Homebrew or choose a Finder backup.");
        return nil;
    }
    NSMutableData *bytes = [NSMutableData data];
    if (![self run:path arguments:arguments list:bytes progress:nil error:error]) return nil;
    NSString *result = [[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding];
    if (!result) Fail(error, @"Cannot read the connected device. Try a Finder backup.");
    return [result stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

- (NSString *)connectedDevice:(NSError **)error {
    NSString *udid = [self readTool:@"idevice_id" arguments:@[@"-l"] error:error];
    if (!udid) return nil;
    if ([udid rangeOfString:@"\\A(?:[0-9a-fA-F]{40}|[0-9a-fA-F]{8}-[0-9a-fA-F]{16})\\z"
                    options:NSRegularExpressionSearch].location == NSNotFound) {
        Fail(error, @"Connect exactly one iPhone by USB, unlock it and tap Trust if asked.");
        return nil;
    }
    return udid;
}

- (NSDictionary *)inspectPhone:(NSError **)error {
    if (_lock >= 0) { Fail(error, @"Close the current iPhone backup before starting another."); return nil; }
    if (self.cancelled) { [self cancelError:error]; return nil; }
    if (![self prepare:error]) { [self close]; return nil; }
    NSString *udid = [self connectedDevice:error];
    if (!udid) { [self close]; return nil; }
    NSString *type = [self readTool:@"ideviceinfo" arguments:@[@"-u",udid,@"-k",@"ProductType"] error:error];
    if (![type hasPrefix:@"iPhone"]) {
        if (type) Fail(error, @"Connect an iPhone, unlock it and tap Trust, or choose a Finder backup.");
        [self close];
        return nil;
    }
    NSString *name = [self readTool:@"ideviceinfo" arguments:@[@"-u",udid,@"-k",@"DeviceName"] error:error];
    if (!name) { [self close]; return nil; }
    // Phone-wide occupied capacity tells us nothing about the retained
    // WhatsApp subset. Never gate a selective stream on that value.
    uint64_t free = [self freeBytes];
    if (!free || ![self.class receiver]) {
        Fail(error, @"Cannot prepare selective USB import. Check available storage and libimobiledevice or use a Finder backup.");
        [self close];
        return nil;
    }
    // Round down so the displayed maximum is not understated.
    _limit = free > Reserve ? ((free - Reserve) / 100000000) * 100000000 : 0;
    _device = udid;
    if (!name.length || name.length > 128 ||
        [name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound)
        name = @"iPhone";
    return @{@"name":name, @"limit":@(_limit), @"free":@(free)};
}

- (NSURL *)createBackupWithProgress:(void (^)(NSString *))progress error:(NSError **)error {
    if (!_device || _canCollect) { Fail(error, @"Check the connected iPhone and confirm the scan first."); return nil; }
    NSURL *root = [self stream:nil diagnostic:NO progress:progress error:error];
    _canCollect = root != nil;
    return root;
}

- (NSURL *)collectMedia:(NSArray<NSString *> *)fileIDs progress:(void (^)(NSString *))progress error:(NSError **)error {
    if (!_canCollect || !_device || !fileIDs.count) {
        Fail(error, @"Scan the iPhone and confirm which attachments to retrieve first.");
        return nil;
    }
    _canCollect = NO;
    NSURL *root = [self stream:fileIDs diagnostic:NO progress:progress error:error];
    _device = nil;
    return root;
}

- (BOOL)testUSBWithProgress:(void (^)(NSString *))progress error:(NSError **)error {
    if (!_device || _canCollect) return Fail(error,@"Check the connected iPhone first.");
    BOOL ok = [self stream:nil diagnostic:YES progress:progress error:error] != nil;
    NSURL *session = _session;
    [self close];
    if (session && [NSFileManager.defaultManager fileExistsAtPath:session.path])
        return Fail(error,@"Couldn’t remove the temporary USB test folder. Quit and reopen macWhatsApp to retry cleanup.");
    return ok;
}

- (NSURL *)stream:(NSArray<NSString *> *)fileIDs diagnostic:(BOOL)diagnostic progress:(void (^)(NSString *))progress error:(NSError **)error {
    if (progress) progress(@"Checking the USB connection…");
    NSString *udid = [self connectedDevice:error];
    if (![udid isEqualToString:_device]) {
        if (udid) Fail(error, @"The connected iPhone changed. Start again and confirm the device.");
        [self close];
        return nil;
    }
    NSString *receiver = [self.class receiver];
    NSURL *root = [_session URLByAppendingPathComponent:udid isDirectory:YES];
    NSURL *selection = [_session URLByAppendingPathComponent:@".selection"];
    if (fileIDs) {
        // Never combine the first pass's database or keys with fresh media.
        NSData *data = [NSPropertyListSerialization dataWithPropertyList:fileIDs
            format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
        if (!data || data.length>128*1024*1024 ||
            ![data writeToURL:selection options:NSDataWritingWithoutOverwriting error:nil] ||
            chmod(selection.fileSystemRepresentation,0600) ||
            ![NSFileManager.defaultManager removeItemAtURL:root error:nil]) {
            Fail(error, @"Could not prepare the selected WhatsApp attachments.");
            [self close];
            return nil;
        }
    }
    uint64_t free = [self freeBytes];
    uint64_t budget = free>Reserve ? MIN(_limit,free-Reserve) : 0;
    if (diagnostic) budget=MIN(budget, 256ULL*1024*1024);
    if (!budget || !receiver) {
        Fail(error, !budget ? @"There is not enough free space for the WhatsApp scan." :
             @"Selective USB import is unavailable. Choose a Finder backup.");
        [self close];
        return nil;
    }
    if (progress) progress(@"Reading iPhone… Enter the passcode on your phone if prompted.");
    NSMutableArray *args = [NSMutableArray arrayWithObjects:udid,_session.path,@(budget).stringValue,nil];
    if (diagnostic) [args addObject:@"--test-usb"];
    else if (fileIDs) [args addObject:selection.path];
    if (![self run:receiver arguments:args list:nil progress:progress error:error]) {
        [self close];
        return nil;
    }
    if (diagnostic) return root;
    if (fileIDs) unlink(selection.fileSystemRepresentation);
    struct stat st;
    if (lstat(root.fileSystemRepresentation, &st) || !S_ISDIR(st.st_mode) ||
        lstat([root URLByAppendingPathComponent:@"Manifest.db"].fileSystemRepresentation, &st) ||
        !S_ISREG(st.st_mode) || st.st_nlink != 1 || !st.st_size) {
        Fail(error, @"The iPhone did not provide a complete local backup. Retry or choose a Finder backup.");
        [self close];
        return nil;
    }
    return root;
}

- (void)close {
    if (_session) [NSFileManager.defaultManager removeItemAtURL:_session error:nil];
    _session = nil;
    _canCollect = NO;
    _limit = 0;
    _device = nil;
    if (_lock >= 0) { close(_lock); _lock = -1; }
}

- (void)dealloc { [self close]; }
@end
