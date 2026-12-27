// Standalone, backup-only MobileBackup2 transport. The sink owns all file
// selection and framing. Device metadata and errors never go to the UI pipe.
#import "MWBackupSink.h"
#import "MWBackupStatus.h"
#include <libimobiledevice/afc.h>
#include <libimobiledevice/lockdown.h>
#include <libimobiledevice/mobilebackup2.h>
#include <libimobiledevice/notification_proxy.h>
#include <plist/plist.h>
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <signal.h>
#include <stdatomic.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

static volatile sig_atomic_t stopping;
static atomic_bool deviceCancelled;
static pid_t parent;
static volatile sig_atomic_t expired;
static MWUSBStage lastStage;
static int errorNumber;
// A diagnostic uses the same handshake, lock, control loop and receiver.
// End after a small sample. Never publish the resulting partial snapshot.
static BOOL diagnostic, sampleDone;
static uint64_t received;
static const uint64_t SampleLimit = 64ULL * 1024 * 1024;

// Report setup transitions once. The backup protocol itself may issue
// millions of operations, so only its failures get a diagnostic record.
static void stage(MWUSBStage step) {
    if (lastStage == step) return;
    lastStage = step;
    printf("MWUSB S %d 0\n", step);
    fflush(stdout);
}
static BOOL failure(MWUSBStage step, int number) {
    lastStage = step;
    errorNumber = number;
    return NO;
}
static int finishError(MWUSBStage step) {
    printf("MWUSB E %d %d\n", step, errorNumber);
    fflush(stdout);
    return step;
}

static void interrupt(int signalNumber) {
    // Give the main loop a chance to release the sync lock. Bound a hanging
    // library call even on a lost USB connection or a dead parent.
    if (signalNumber == SIGALRM) {
        if (stopping) _exit(MWUSBTimeout);
        expired = 1;
    }
    stopping = 1;
    alarm(5);
}

static void notification(const char *name, void *context) {
    (void)context;
    if (name && !strcmp(name, NP_SYNC_CANCEL_REQUEST)) atomic_store(&deviceCancelled, true);
}

static BOOL running(void) {
    return !stopping && !atomic_load(&deviceCancelled) && getppid() == parent;
}

// libimobiledevice can return success with a short read or a zero-byte
// timeout. Do not reset the inactivity watchdog until data actually moves.
static BOOL readExact(mobilebackup2_client_t client, void *buffer, uint32_t length) {
    char *dst = buffer;
    while (length) {
        if (!running()) return NO;
        uint32_t count = 0;
        mobilebackup2_error_t status = mobilebackup2_receive_raw(client, dst, length, &count);
        if (status != MOBILEBACKUP2_E_SUCCESS && status != MOBILEBACKUP2_E_RECEIVE_TIMEOUT) return failure(MWUSBRead, status);
        if (count > length) return failure(MWUSBRead, -1);
        if (!count) { usleep(50000); continue; }
        received += count;
        if (diagnostic && received>=SampleLimit) {
            sampleDone=YES;
            return NO;
        }
        dst += count;
        length -= count;
        if (!stopping) alarm(300);
    }
    return YES;
}

static BOOL writeExact(mobilebackup2_client_t client, const void *buffer, uint32_t length) {
    const char *src = buffer;
    while (length) {
        if (!running()) return NO;
        uint32_t count = 0;
        mobilebackup2_error_t rc = mobilebackup2_send_raw(client, src, length, &count);
        if (rc != MOBILEBACKUP2_E_SUCCESS || !count || count > length) return failure(MWUSBWrite,rc);
        src += count;
        length -= count;
        if (!stopping) alarm(300);
    }
    return YES;
}

static NSArray *decode(plist_t message) {
    char *bytes = NULL;
    uint32_t length = 0;
    id array = nil;
    if (message && plist_get_node_type(message) == PLIST_ARRAY &&
        plist_to_bin(message, &bytes, &length) == PLIST_ERR_SUCCESS && bytes && length) {
        NSData *data = [[NSData alloc] initWithBytesNoCopy:bytes length:length deallocator:^(void *ptr, NSUInteger size) {
            (void)size;
            plist_mem_free(ptr);
        }];
        bytes = NULL;
        array = [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable
                                                          format:NULL error:NULL];
    }
    if (bytes) plist_mem_free(bytes);
    return [array isKindOfClass:NSArray.class] ? array : nil;
}

// The protocol distinguishes a null status payload from an empty dictionary.
static BOOL respond(mobilebackup2_client_t client, int code, const char *description, id value) {
    plist_t payload = NULL;
    if ([value isKindOfClass:NSDictionary.class]) {
        NSData *bytes = [NSPropertyListSerialization dataWithPropertyList:value
             format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
        if (!bytes || bytes.length > UINT32_MAX ||
            plist_from_bin(bytes.bytes, (uint32_t)bytes.length, &payload) != PLIST_ERR_SUCCESS) {
            plist_free(payload);
            return NO;
        }
    } else if ([value isKindOfClass:NSNumber.class]) {
        payload = plist_new_uint([value unsignedLongLongValue]);
    } else if (value) return NO;
    mobilebackup2_error_t status = mobilebackup2_send_status_response(client, code, description, payload);
    plist_free(payload);
    return status == MOBILEBACKUP2_E_SUCCESS || failure(MWUSBResponse,status);
}

static void progress(NSArray *array, NSString *op, int *last) {
    NSUInteger index;
    if ([op isEqual:@"DLMessageUploadFiles"]) index = 2;
    else if ([op isEqual:@"DLMessageDownloadFiles"] || [op isEqual:@"DLMessageMoveFiles"] ||
             [op isEqual:@"DLMessageMoveItems"] || [op isEqual:@"DLMessageRemoveFiles"] ||
             [op isEqual:@"DLMessageRemoveItems"]) index = 3;
    else return;
    if (index >= array.count || ![array[index] isKindOfClass:NSNumber.class]) return;
    if (CFGetTypeID((__bridge CFTypeRef)array[index]) == CFBooleanGetTypeID()) return;
    double value = [array[index] doubleValue];
    // The phone can send just one placeholder zero for an entire upload.
    if (value >= 1 && value <= 100 && (int)value > *last) {
        *last = (int)value;
        printf("] %d%%\n", *last);
        fflush(stdout);
    }
}

typedef struct {
    uint64_t next, bytes, files, kept;
} TransferReport;

// The sink knows which bytes are file data rather than packet headers,
// names or remote errors. No device strings cross the progress pipe.
static void reportTransfer(MWBackupSink *sink, TransferReport *report, uint64_t now) {
    if (now < report->next) return;
    uint64_t bytes=sink.payloadBytes, files=sink.completedFiles, kept=sink.retainedBytes;
    if (bytes==report->bytes && files==report->files && kept==report->kept) return;
    *report=(TransferReport){ now+NSEC_PER_SEC, bytes, files, kept };
    printf("B %" PRIu64 " %" PRIu64 " %" PRIu64 "\n",bytes,files,kept);
    fflush(stdout);
}

// 205 has several meanings. Map only recognized descriptions to local
// categories. The original text can contain private paths and identifiers.
static MWUSBFailureHint backupHint(id text, BOOL filteredReadback) {
    if ([text isKindOfClass:NSString.class] && [text length]<=4096) {
        NSString *reason=[text lowercaseString];
        if ([reason containsString:@"manifest references files not in backup"]) return MWUSBHintInventory;
        if ([reason containsString:@"moving items from snapshot"]) return MWUSBHintSnapshot;
        if ([reason containsString:@"digest"] || [reason containsString:@"checksum"]) return MWUSBHintIntegrity;
        if ([reason containsString:@"backup properties"] || [reason containsString:@"backup database"] ||
            [reason containsString:@"snapshotstate"] || [reason containsString:@"status.plist"] ||
            [reason containsString:@"manifest.db"] || [reason containsString:@"manifest.plist"])
            return MWUSBHintMetadata;
    }
    return filteredReadback ? MWUSBHintReadback : MWUSBHintNone;
}

static BOOL transfer(mobilebackup2_client_t client, MWBackupSink *sink, TransferReport *report) {
    int last = -1;
    stage(MWUSBPreparing);
    while (running()) @autoreleasepool {
        plist_t message = NULL;
        // Some library versions allocate the command even if NULL is passed.
        char *command = NULL;
        mobilebackup2_error_t status = mobilebackup2_receive_message(client, &message, &command);
        free(command);
        if (status == MOBILEBACKUP2_E_RECEIVE_TIMEOUT) {
            plist_free(message);
            continue;
        }
        NSArray *array = status == MOBILEBACKUP2_E_SUCCESS ? decode(message) : nil;
        plist_free(message);
        NSString *op = array.firstObject;
        if (!running()) return NO;
        if (status != MOBILEBACKUP2_E_SUCCESS) return failure(MWUSBReceive,status);
        if (![op isKindOfClass:NSString.class]) return failure(MWUSBDecode,0);
        alarm(300);
        progress(array, op, &last);
        if ([op isEqual:@"DLMessageProcessMessage"]) {
            if (array.count < 2 || ![array[1] isKindOfClass:NSDictionary.class]) return failure(MWUSBDecode,1);
            id code = array[1][@"ErrorCode"];
            if (![code isKindOfClass:NSNumber.class]) return failure(MWUSBDecode,2);
            if ([code isEqualToNumber:@205]) {
                MWUSBFailureHint hint=backupHint(array[1][@"ErrorDescription"],sink.filteredReadback);
                if (hint!=MWUSBHintNone) {
                    printf("MWUSB H %d %d\n",MWUSBRejected,hint);
                    fflush(stdout);
                }
            }
            return [code isEqualToNumber:@0] || failure(MWUSBRejected,[code intValue]);
        }
        if ([op isEqual:@"DLMessageDisconnect"]) return failure(MWUSBDisconnected,0);
        if ([op isEqual:@"DLMessageUploadFiles"]) {
            stage(MWUSBUpload);
            BOOL ok = [sink receiveFiles:^BOOL(void *bytes, uint32_t length) {
                // A single upload can run for hours, including very large
                // files. Sample between bounded reads even when discarding.
                reportTransfer(sink,report,clock_gettime_nsec_np(CLOCK_MONOTONIC));
                return readExact(client, bytes, length);
            }];
            reportTransfer(sink,report,clock_gettime_nsec_np(CLOCK_MONOTONIC));
            if (!ok || !running() || !respond(client, 0, NULL, @{})) return NO;
        } else if ([op isEqual:@"DLMessageDownloadFiles"]) {
            lastStage = MWUSBDownload;
            NSDictionary *errors = [sink sendFiles:array write:^BOOL(const void *bytes, uint32_t length) {
                return writeExact(client, bytes, length);
            }];
            if (!errors || !running() || !respond(client, errors.count ? -13 : 0,
                                                  errors.count ? "Multi status" : NULL, errors)) return NO;
        } else {
            id response = [sink handleMessage:array];
            if (!response) {
                if ([op containsString:@"Directory"]) return failure(MWUSBDirectory,0);
                if ([op containsString:@"Move"]) return failure(MWUSBMove,0);
                if ([op containsString:@"Remove"]) return failure(MWUSBRemove,0);
                if ([op containsString:@"Copy"]) return failure(MWUSBCopy,0);
                return failure(MWUSBCommand,0);
            }
            if (!running()) return NO;
            if (response == NSNull.null) {
                if (!respond(client, -1, "Unsupported request", nil)) return NO;
            } else if (!respond(client, 0, NULL, response == (__bridge id)kCFBooleanTrue ? nil : response)) return NO;
        }
    }
    return NO;
}

static BOOL exchange(mobilebackup2_client_t client, MWBackupSink *sink) {
    TransferReport report={0};
    BOOL ok=transfer(client,sink,&report);
    report.next=0;
    reportTransfer(sink,&report,clock_gettime_nsec_np(CLOCK_MONOTONIC));
    return ok;
}

typedef struct {
    idevice_t device;
    lockdownd_client_t lockdown;
    np_client_t observer;
    afc_client_t afc;
    mobilebackup2_client_t client;
    uint64_t handle;
    BOOL announced, locked;
} Services;

static BOOL openService(Services *s, const char *name, MWUSBStage step) {
    stage(step);
    lockdownd_service_descriptor_t service = NULL;
    BOOL backup = step == MWUSBService;
    int status = backup ?
        lockdownd_start_service_with_escrow_bag(s->lockdown, name, &service) :
        lockdownd_start_service(s->lockdown, name, &service);
    if (backup) {
        // Finish the lockdown session before making the DeviceLink connection.
        lockdownd_client_free(s->lockdown);
        s->lockdown = NULL;
    }
    BOOL started = status == LOCKDOWN_E_SUCCESS && service && service->port;
    if (started) {
        if (backup) {
            step = MWUSBConnect;
            stage(step);
            status = mobilebackup2_client_new(s->device, service, &s->client);
        } else if (step == MWUSBFiles) status = afc_client_new(s->device, service, &s->afc);
        else status = np_client_new(s->device, service, &s->observer);
    }
    if (service) lockdownd_service_descriptor_free(service);
    if (!started || status) return failure(step,status);
    return running();
}

// Sync notifications are advisory. Each send uses a short-lived connection,
// independent of both the observer and the backup service's lockdown session.
// A real exclusive AFC lock is still mandatory before requesting a backup.
static void post(Services *s, const char *name) {
    np_client_t np = NULL;
    if (np_client_start_service(s->device, &np, "macWhatsApp") == NP_E_SUCCESS && np)
        np_post_notification(np,name);
    if (np) np_client_free(np);
}

static BOOL begin(Services *s, const char *udid) {
    stage(MWUSBDevice);
    int rc = idevice_new_with_options(&s->device,udid,IDEVICE_LOOKUP_USBMUX);
    if (rc) return failure(MWUSBDevice,rc);
    stage(MWUSBTrust);
    rc = lockdownd_client_new_with_handshake(s->device,&s->lockdown,"macWhatsApp");
    if (rc) return failure(MWUSBTrust,rc);
    if (!openService(s,NP_SERVICE_NAME,MWUSBNotifications)) return NO;
    rc = np_observe_notification(s->observer,NP_SYNC_CANCEL_REQUEST);
    if (!rc) rc = np_set_notify_callback(s->observer,notification,NULL);
    if (rc) return failure(MWUSBNotifications,rc);
    if (!openService(s,AFC_SERVICE_NAME,MWUSBFiles) ||
        !openService(s,MOBILEBACKUP2_SERVICE_NAME,MWUSBService)) return NO;
    stage(MWUSBVersion);
    double versions[] = {2.0, 2.1}, selected = 0;
    rc = mobilebackup2_version_exchange(s->client,versions,2,&selected);
    if (rc || !running()) return failure(MWUSBVersion,rc);
    stage(MWUSBLockOpen);
    post(s,NP_SYNC_WILL_START);
    s->announced = YES;
    rc = afc_file_open(s->afc,"/com.apple.itunes.lock_sync",AFC_FOPEN_RW,&s->handle);
    if (rc || !s->handle) return failure(MWUSBLockOpen,rc);
    stage(MWUSBLock);
    post(s,NP_SYNC_LOCK_REQUEST);
    for (unsigned retry = 0; retry < 50 && running(); ++retry) {
        rc = afc_file_lock(s->afc,s->handle,AFC_LOCK_EX);
        if (rc == AFC_E_SUCCESS) { s->locked = YES; break; }
        if (rc != AFC_E_OP_WOULD_BLOCK) break;
        usleep(200000);
    }
    if (!s->locked || !running()) return failure(MWUSBLock,rc);
    post(s,NP_SYNC_DID_START);
    if (!running()) return NO;
    stage(MWUSBRequest);
    plist_t options = plist_new_dict();
    plist_dict_set_item(options,"ForceFullBackup",plist_new_bool(1));
    rc = mobilebackup2_send_request(s->client,"Backup",udid,udid,options);
    plist_free(options);
    return !rc || failure(MWUSBRequest,rc);
}

static void releaseServices(Services *s) {
    if (s->locked) afc_file_lock(s->afc, s->handle, AFC_LOCK_UN);
    if (s->handle) afc_file_close(s->afc, s->handle);
    if (s->announced) post(s, NP_SYNC_DID_FINISH);
    if (s->client) mobilebackup2_client_free(s->client);
    if (s->afc) afc_client_free(s->afc);
    if (s->observer) np_client_free(s->observer);
    if (s->lockdown) lockdownd_client_free(s->lockdown);
    if (s->device) idevice_free(s->device);
}

static NSArray *readAllowlist(const char *path) {
    int fd = open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return nil;
    struct stat st;
    NSMutableData *data = nil;
    if (!fstat(fd, &st) && S_ISREG(st.st_mode) && st.st_uid == geteuid() && !(st.st_mode & 0077) &&
        st.st_nlink == 1 && st.st_size > 0 && st.st_size <= 128 * 1024 * 1024) {
        data = [NSMutableData dataWithLength:(NSUInteger)st.st_size];
        NSUInteger offset = 0;
        while (offset < data.length) {
            ssize_t count = read(fd, (char *)data.mutableBytes + offset, data.length - offset);
            if (count < 0 && errno == EINTR) continue;
            if (count <= 0) { data = nil; break; }
            offset += count;
        }
    }
    close(fd);
    if (!data) return nil;
    id entries = [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable
                                                            format:NULL error:NULL];
    if (![entries isKindOfClass:NSArray.class]) return nil;
    NSCharacterSet *invalid = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"] invertedSet];
    for (id item in entries) {
        if (![item isKindOfClass:NSString.class] || [item length] != 40 ||
            [item rangeOfCharacterFromSet:invalid].location != NSNotFound) return nil;
    }
    return entries;
}

int main(int argc, char *argv[]) {
    @autoreleasepool {
        if (argc != 4 && argc != 5) return 1;
        umask(0077);
        parent = getppid();
        signal(SIGINT, interrupt);
        signal(SIGTERM, interrupt);
        signal(SIGPIPE, SIG_IGN);
        signal(SIGALRM, interrupt);
        NSString *udid = [NSString stringWithUTF8String:argv[1]];
        if (!udid || [udid rangeOfString:@"\\A(?:[0-9a-fA-F]{40}|[0-9a-fA-F]{8}-[0-9a-fA-F]{16})\\z"
                                  options:NSRegularExpressionSearch].location == NSNotFound) return 1;
        NSString *folder = [NSString stringWithUTF8String:argv[2]];
        struct stat st;
        if (!folder.isAbsolutePath || lstat(argv[2], &st) || !S_ISDIR(st.st_mode) ||
            st.st_uid != geteuid() || (st.st_mode & 0077)) return 1;
        char *end = NULL;
        errno = 0;
        uint64_t budget = strtoull(argv[3], &end, 10);
        if (errno || !budget || *end || argv[3][0] < '0' || argv[3][0] > '9') return 1;
        diagnostic = argc == 5 && !strcmp(argv[4],"--test-usb");
        if (diagnostic) budget = MIN(budget, 256ULL*1024*1024);
        NSArray *extra = argc == 5 && !diagnostic ? readAllowlist(argv[4]) : @[];
        if (!extra) return finishError(MWUSBSelection);
        NSURL *session = [NSURL fileURLWithPath:folder isDirectory:YES];
        MWBackupSink *sink = [[MWBackupSink alloc] initWithRoot:session device:udid limit:budget extra:extra];
        if (!sink || !running()) return finishError(MWUSBFolder);
        Services services = {0};
        BOOL complete = NO;
        alarm(300);
        @try {
            if (begin(&services, argv[1]) && running()) {
                alarm(300);
                complete = exchange(services.client, sink) && running();
            }
        } @finally {
            alarm(10);
            releaseServices(&services);
            alarm(0);
        }
        if (sink.outOfSpace) return finishError(MWUSBStorage);
        if (expired) return finishError(MWUSBTimeout);
        if (atomic_load(&deviceCancelled)) return finishError(MWUSBPhoneCancelled);
        if (diagnostic && running() && (sampleDone || (complete && received))) return 0;
        if (!complete || diagnostic) return finishError(lastStage ?: MWUSBInvalid);
        return sink.finished ? 0 : finishError(MWUSBIncomplete);
    }
}
