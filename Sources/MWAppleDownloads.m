#import "MWAppleDownloads.h"
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <sys/stat.h>
#import <sys/mount.h>
#import <fcntl.h>
#import <unistd.h>

static NSString *LiveMessages(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Messages"];
}

static BOOL ValidPath(NSString *relative, NSString *transfer) {
    if (![relative isKindOfClass:NSString.class] || ![transfer isKindOfClass:NSString.class] ||
        relative.length>512 || transfer.length>52 || !relative.length ||
        [relative rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location!=NSNotFound ||
        [relative containsString:@"\\"] || [relative containsString:@":"]) return NO;
    NSArray *parts=[relative componentsSeparatedByString:@"/"];
    if (parts.count!=4 || ![parts[2] isEqual:transfer] || ![parts[3] length] || [parts[3] hasPrefix:@"."] ||
        [parts[3] length]>255 || [[parts[3] lowercaseString] hasSuffix:@".pluginpayloadattachment"]) return NO;
    static NSRegularExpression *pattern;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        pattern=[NSRegularExpression regularExpressionWithPattern:
            @"^[0-9a-fA-F]{2}/[0-9a-fA-F]{2}/(at_[0-9]{1,8}_)?[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$"
            options:0 error:NULL];
    });
    NSString *parent=relative.stringByDeletingLastPathComponent;
    return [pattern numberOfMatchesInString:parent options:0 range:NSMakeRange(0,parent.length)]==1;
}

NSDictionary *MWAppleDownloadDescriptor(NSURL *folder,NSString *filename,NSString *transferID,long long bytes) {
    if (!folder.isFileURL || ![folder.path isEqual:LiveMessages()] || bytes<=0 || bytes>64LL*1024*1024) return nil;
    NSString *prefix=@"~/Library/Messages/Attachments/";
    if (![filename hasPrefix:prefix]) prefix=[LiveMessages() stringByAppendingString:@"/Attachments/"];
    if (![filename hasPrefix:prefix]) return nil;
    NSString *relative=[filename substringFromIndex:prefix.length];
    if (!ValidPath(relative,transferID)) return nil;
    return @{@"relative":relative,@"transfer":transferID,@"bytes":@(bytes)};
}

// Require a verified, existing attachment directory and an absent leaf. Never
// ask Messages to follow a replacement link or overwrite a newly arrived file.
static NSURL *MissingURL(NSString *base, NSDictionary *request, MWAppleFetchStatus *status) {
    *status=MWFetchPathUnavailable;
    NSString *relative=request[@"relative"];
    if (!ValidPath(relative,request[@"transfer"]) || ![request[@"bytes"] isKindOfClass:NSNumber.class] ||
        [request[@"bytes"] longLongValue]<=0 || [request[@"bytes"] longLongValue]>64LL*1024*1024) return nil;
    int flags=O_RDONLY|O_DIRECTORY|O_NOFOLLOW_ANY|O_CLOEXEC;
    int fd=open(base.fileSystemRepresentation,flags);
    if (fd<0) return nil;
    struct statfs volume;
    struct stat sb;
    if (fstatfs(fd,&volume) || !(volume.f_flags&MNT_LOCAL) || fstat(fd,&sb) || sb.st_uid!=getuid()) {
        close(fd); return nil;
    }
    if ((long double)volume.f_bavail*volume.f_bsize<1024LL*1024*1024+[request[@"bytes"] longLongValue]) {
        *status=MWFetchNoSpace;
        close(fd); return nil;
    }
    dev_t dev=sb.st_dev;
    for (NSString *part in relative.stringByDeletingLastPathComponent.pathComponents) {
        int next=openat(fd,part.fileSystemRepresentation,flags);
        close(fd);
        if (next<0) return nil;
        fd=next;
        if (fstat(fd,&sb) || sb.st_dev!=dev || sb.st_uid!=getuid() || (sb.st_flags&SF_DATALESS)) {
            close(fd); return nil;
        }
    }
    int rc=fstatat(fd,relative.lastPathComponent.fileSystemRepresentation,&sb,AT_SYMLINK_NOFOLLOW);
    BOOL absent=rc<0 && errno==ENOENT;
    if (!rc && S_ISREG(sb.st_mode) && sb.st_dev==dev && sb.st_uid==getuid() && sb.st_nlink==1 &&
        sb.st_size>0 && !(sb.st_flags&SF_DATALESS)) *status=MWFetchArrived;
    close(fd);
    if (!absent) return nil;
    return [NSURL fileURLWithPath:[base stringByAppendingPathComponent:relative] isDirectory:NO];
}

// The method encoding tells us whether the last argument is a block, but
// not the types of the block's arguments. Never consume an unverified value
// from a callback. Only a local file can confirm a successful transfer.
static BOOL Supports(Class cls, SEL selector, const char *signature) {
    Method method=class_getInstanceMethod(cls,selector);
    return method && !strcmp(method_getTypeEncoding(method),signature);
}

static MWAppleFetchStatus RequestOne(Class cls, NSString *transfer, NSURL *url,
                                     id __strong *provider, void (^finished)(void)) {
    SEL shared=NSSelectorFromString(@"sharedInstance");
    SEL retrieve=NSSelectorFromString(@"retrieveLocalFileURLForFileTransferWithGUID:options:completion:");
    SEL download=NSSelectorFromString(@"downloadFileTransferWithLocalURL:completion:");
    Method getter=class_getClassMethod(cls,shared);
    if (!getter || strcmp(method_getTypeEncoding(getter),"@16@0:8")) return MWFetchUnsupported;
    BOOL byID=Supports(cls,retrieve,"v40@0:8@16q24@?32");
    if (!byID && !Supports(cls,download,"v32@0:8@16@?24")) return MWFetchUnsupported;
    id center=((id (*)(id,SEL))objc_msgSend)(cls,shared);
    if (!center || ![center isKindOfClass:cls]) return MWFetchFailed;
    *provider=center;
    // This worker has no interactive Messages session. Let the existing
    // transfer center prepare its connection when that operation is available.
    SEL prepare=NSSelectorFromString(@"preWarmConnection");
    if (Supports(cls,prepare,"v16@0:8")) ((void (*)(id,SEL))objc_msgSend)(center,prepare);
    // A cloud-only transfer may have no entry for the absent local URL.
    // Preserve the entire transfer ID, including the numbered album part.
    // Request once with default options. Never retry via another API on denial.
    if (byID) {
        ((void (*)(id,SEL,NSString *,NSInteger,void (^)(void)))objc_msgSend)(center,retrieve,transfer,0,finished);
    } else {
        ((void (*)(id,SEL,NSURL *,void (^)(void)))objc_msgSend)(center,download,url,finished);
    }
    return MWFetchRequesting;
}

static MWAppleFetchStatus FetchOne(NSString *base, NSDictionary *request, Class cls, NSTimeInterval timeout) {
    MWAppleFetchStatus status;
    NSURL *url=MissingURL(base,request,&status);
    if (!url) return status;
    __attribute__((objc_precise_lifetime)) id provider=nil;
    dispatch_semaphore_t reply=dispatch_semaphore_create(0);
    @try {
        status=RequestOne(cls,request[@"transfer"],url,&provider,^{
            // Callbacks may run on a private queue. Do not require another
            // dispatch to the main queue for the worker to observe a reply.
            dispatch_semaphore_signal(reply);
        });
        if (status!=MWFetchRequesting) return status;
        // Keep a source installed even when the service never connects. A
        // bare command-line run loop can otherwise return immediately and spin.
        NSTimer *timer=[NSTimer scheduledTimerWithTimeInterval:timeout repeats:NO block:^(NSTimer *unused) {}];
        @try {
            NSProcessInfo *clock=NSProcessInfo.processInfo;
            NSTimeInterval deadline=clock.systemUptime+timeout;
            BOOL replied=NO;
            for (;;) {
                if (!MissingURL(base,request,&status)) return status;
                NSTimeInterval now=clock.systemUptime;
                if (!replied && !dispatch_semaphore_wait(reply,DISPATCH_TIME_NOW)) {
                    replied=YES;
                    deadline=MIN(deadline,now+1.5); // allow a final file move
                }
                if (now>=deadline) return replied ? MWFetchNoFile : MWFetchTimedOut;
                CFRunLoopRunInMode(kCFRunLoopDefaultMode,MIN(.15,deadline-now),false);
            }
        } @finally {
            [timer invalidate];
        }
    } @catch (NSException *exception) { return MWFetchFailed; }
}

int MWAppleDownloadWorker(void) {
    @autoreleasepool {
        // Only a direct child of this same live Mac application can enter.
        NSBundle *app=NSBundle.mainBundle;
        NSRunningApplication *parent=[NSRunningApplication runningApplicationWithProcessIdentifier:getppid()];
        if (![app.bundleIdentifier isEqual:@"org.macWhatsApp.native"] ||
            ![parent.executableURL.path isEqual:app.executableURL.path]) return MWFetchWorkerError;
        NSData *data=[NSFileHandle.fileHandleWithStandardInput readDataOfLength:4096];
        id request=[NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
        if (![request isKindOfClass:NSDictionary.class]) return MWFetchFailed;
        if (!dlopen("/System/Library/PrivateFrameworks/IMCore.framework/IMCore",RTLD_LOCAL|RTLD_LAZY))
            return MWFetchUnsupported;
        return FetchOne([LiveMessages() stringByAppendingPathComponent:@"Attachments"],request,
                        NSClassFromString(@"IMFileTransferCenter"),12);
    }
}

typedef void (^MWRequestOne)(NSDictionary *,void (^)(int));
static void StartWorker(NSDictionary *request,void (^finish)(int)) {
    // One process at a time. Paths stay out of command lines, logs and prefs.
    NSData *payload=[NSJSONSerialization dataWithJSONObject:request options:0 error:NULL];
    if (!payload.length || payload.length>=4096) { finish(MWFetchFailed); return; }
    NSTask *task=[NSTask new];
    task.executableURL=NSBundle.mainBundle.executableURL;
    task.arguments=@[@"--messages-attachment"];
    task.standardOutput=task.standardError=NSFileHandle.fileHandleWithNullDevice;
    NSPipe *input=NSPipe.pipe;
    task.standardInput=input;
    [input.fileHandleForWriting writeData:payload error:NULL];
    [input.fileHandleForWriting closeFile];
    task.terminationHandler=^(NSTask *ended) {
        int code=ended.terminationReason==NSTaskTerminationReasonExit ? ended.terminationStatus : MWFetchWorkerError;
        if (code<MWFetchArrived || code>MWFetchFailed) code=MWFetchWorkerError;
        dispatch_async(dispatch_get_main_queue(),^{ finish(code); });
    };
    if (![task launchAndReturnError:NULL]) { task.terminationHandler=nil; finish(MWFetchWorkerError); return; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,15*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        if (task.running) [task terminate];
    });
}

@interface MWAppleDownloadQueue : NSObject
@property (weak) NSWindow *window;
@property (copy) NSArray *pending;
@property (copy) BOOL (^authorized)(void);
@property (copy) MWRequestOne submit;
@property NSMutableDictionary<NSString *, NSNumber *> *outcomes;
@property BOOL busy;
@property MWAppleFetchStatus stopped;
@property NSUInteger timeouts;
@property NSTimeInterval pauseUntil;
- (MWAppleFetchStatus)state:(NSDictionary *)descriptor;
@property NSTimer *delay;
- (void)show:(NSArray *)rows inWindow:(NSWindow *)window authorized:(BOOL (^)(void))authorized;
@end

@implementation MWAppleDownloadQueue
- (instancetype)init {
    if ((self=[super init])) {
        _outcomes=[NSMutableDictionary dictionary];
        _stopped=MWFetchIdle;
        _submit=^(NSDictionary *request,void (^done)(int)){ StartWorker(request,done); };
    }
    return self;
}
- (MWAppleFetchStatus)state:(NSDictionary *)descriptor {
    NSString *key=descriptor[@"transfer"];
    if (!key.length) return MWFetchIdle;
    NSNumber *result=_outcomes[key];
    if (result) return result.intValue;
    if (_stopped!=MWFetchIdle) return _stopped;
    for (NSDictionary *item in _pending) if ([item[@"transfer"] isEqual:key])
        return _pauseUntil>NSProcessInfo.processInfo.systemUptime ? MWFetchPaused : MWFetchQueued;
    return MWFetchIdle;
}
- (void)changed {
    [NSNotificationCenter.defaultCenter postNotificationName:MWAppleFetchChanged object:nil];
}
- (void)defer {
    if (_busy || _delay || _stopped!=MWFetchIdle || !_pending.count) return;
    __weak typeof(self) weak=self;
    NSTimeInterval delay=MAX(.65,_pauseUntil-NSProcessInfo.processInfo.systemUptime);
    _delay=[NSTimer scheduledTimerWithTimeInterval:delay repeats:NO block:^(NSTimer *timer){
        [weak advance];
    }];
}
- (void)advance {
    [_delay invalidate]; _delay=nil;
    if (_busy || _stopped!=MWFetchIdle || !_pending.count) return;
    if (!_window || !_authorized || !_authorized()) { _pending=nil; _authorized=nil; [self changed]; return; }
    if (_pauseUntil>NSProcessInfo.processInfo.systemUptime) { [self defer]; return; }
    NSDictionary *request=_pending.firstObject;
    _pending=[_pending subarrayWithRange:NSMakeRange(1,_pending.count-1)];
    NSString *key=request[@"transfer"];
    _outcomes[key]=@(MWFetchRequesting);
    _busy=YES;
    [self changed];
    _submit(request,^(int status){
        self.busy=NO;
        self.outcomes[key]=@(status);
        // A silent service shouldn't cost a worker and a full timeout for
        // every tile in the grid. Continue passive reads during the pause.
        if (status==MWFetchTimedOut) {
            if (++self.timeouts>=2) self.pauseUntil=NSProcessInfo.processInfo.systemUptime+300;
        } else if (status==MWFetchArrived || status==MWFetchNoFile) {
            self.timeouts=0;
            self.pauseUntil=0;
        }
        // Only missing system support or an unavailable worker stops the queue.
        // A failed transfer, late callback or bad file affects just this item.
        if (status==MWFetchUnsupported || status==MWFetchWorkerError) {
            self.stopped=status;
            self.pending=nil;
            self.authorized=nil;
        }
        if (status==MWFetchArrived)
            [NSNotificationCenter.defaultCenter postNotificationName:MWAppleFetchChanged object:nil
                userInfo:@{@"arrivedTransfer":key}];
        else [self changed];
        [self defer];
    });
}
- (void)show:(NSArray *)rows inWindow:(NSWindow *)window authorized:(BOOL (^)(void))authorized {
    if (_stopped!=MWFetchIdle || (!rows.count && window!=_window)) return;
    NSMutableArray *requests=[NSMutableArray array];
    NSMutableSet *seen=[NSMutableSet set];
    for (NSDictionary *row in rows) {
        NSDictionary *item=row[@"appleFetch"];
        if (![row[@"apple"] boolValue] || ![item isKindOfClass:NSDictionary.class] ||
            !ValidPath(item[@"relative"],item[@"transfer"]) || [item[@"bytes"] longLongValue]<=0 ||
            [item[@"bytes"] longLongValue]>64LL*1024*1024 || _outcomes[item[@"transfer"]] ||
            [seen containsObject:item[@"transfer"]]) continue;
        [seen addObject:item[@"transfer"]];
        [requests addObject:item];
    }
    _authorized=requests.count ? [authorized copy] : nil;
    if (_window==window && [_pending isEqual:requests]) { [self defer]; return; }
    _window=window;
    _pending=requests.copy;
    [_delay invalidate]; _delay=nil;
    [self changed];
    [self defer];
}
@end

NSNotificationName const MWAppleFetchChanged=@"MWAppleFetchChanged";

static MWAppleDownloadQueue *DownloadQueue(void) {
    static MWAppleDownloadQueue *queue;
    static dispatch_once_t once;
    dispatch_once(&once,^{ queue=[MWAppleDownloadQueue new]; });
    return queue;
}

MWAppleFetchStatus MWAppleFetchState(NSDictionary *descriptor) {
    return [DownloadQueue() state:descriptor];
}

void MWAppleVisibleDownloads(NSWindow *window,NSArray *rows,BOOL (^stillAuthorized)(void)) {
    if (rows.count && (!NSApp.active || !window.keyWindow || !window.visible || window.miniaturized)) rows=@[];
    MWAppleDownloadQueue *queue=DownloadQueue();
    __weak NSWindow *weak=window;
    [queue show:rows inWindow:window authorized:^BOOL{
        NSWindow *w=weak;
        return NSApp.active && w.keyWindow && w.visible && !w.miniaturized &&
            (w.occlusionState & NSWindowOcclusionStateVisible) && stillAuthorized();
    }];
}
