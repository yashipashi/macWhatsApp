#import <AppKit/AppKit.h>
#import <assert.h>

// Run the path checks against an isolated hierarchy. Inject a fake transfer
// center and a synchronous queue driver. No worker or real service is started.
static NSString *fixtureHome;
static NSString *TestHomeDirectory(void) { return fixtureHome; }
#define NSHomeDirectory TestHomeDirectory
#import "MWAppleDownloads.m"
#undef NSHomeDirectory

static NSString *const uuid=@"01234567-89AB-CDEF-0123-456789ABCDEF";
static NSString *transfer(NSUInteger part) {
    return [NSString stringWithFormat:@"at_%lu_%@",(unsigned long)part,uuid];
}
static NSString *relative(NSString *identifier) {
    return [NSString stringWithFormat:@"ab/00/%@/Test Photo.heic",identifier];
}
static NSURL *messagesFolder(void) {
    return [NSURL fileURLWithPath:[fixtureHome stringByAppendingPathComponent:@"Library/Messages"] isDirectory:YES];
}
static NSDictionary *descriptor(NSString *identifier,long long size) {
    NSString *path=[@"~/Library/Messages/Attachments" stringByAppendingPathComponent:relative(identifier)];
    return MWAppleDownloadDescriptor(messagesFolder(),path,identifier,size);
}

static void testDescriptors(void) {
    NSURL *folder=messagesFolder();
    NSString *identifier=transfer(12), *path=relative(identifier);
    NSString *base=[folder.path stringByAppendingPathComponent:@"Attachments"];
    NSString *absolute=[base stringByAppendingPathComponent:path];
    const long long limit=64LL*1024*1024;
    assert(descriptor(uuid,1) && descriptor(identifier,limit));
    assert(!descriptor(uuid,0) && !descriptor(uuid,-1) && !descriptor(identifier,limit+1));
    assert(!descriptor(@"at_9_bogus",1));
    assert(!descriptor([@"at__" stringByAppendingString:uuid],1));
    assert(!descriptor([@"at_-1_" stringByAppendingString:uuid],1));
    NSDictionary *request=MWAppleDownloadDescriptor(folder,absolute,identifier,321);
    assert([request isEqual:descriptor(identifier,321)] && request.count==3);
    assert([request[@"transfer"] isEqual:identifier] && [request[@"relative"] isEqual:path]);
    assert(!MWAppleDownloadDescriptor(folder,absolute,transfer(11),321));
    assert(!MWAppleDownloadDescriptor([folder URLByAppendingPathComponent:@"copy"],absolute,identifier,321));
    assert(!MWAppleDownloadDescriptor(folder,[@"/outside/" stringByAppendingString:path],identifier,321));
    for (NSString *bad in @[@"a/00/",@"zz/00/",@"../00/",@"ab//",@"ab/00/../",@"ab/00/extra/"]) {
        NSString *renamed=[path stringByReplacingOccurrencesOfString:@"ab/00/" withString:bad];
        assert(!ValidPath(renamed,identifier));
    }
    for (NSString *leaf in @[@"",@"..",@".hidden",@"nested/photo.jpg",@"bad:path",@"bad\\name",@"bad\nname",
              @"card.pluginPayloadAttachment",@"card.pluginpayloadattachment",
              [@"x" stringByPaddingToLength:256 withString:@"x" startingAtIndex:0]]) {
        NSString *renamed=[path stringByReplacingOccurrencesOfString:@"Test Photo.heic" withString:leaf];
        assert(!ValidPath(renamed,identifier));
    }

    NSFileManager *fm=NSFileManager.defaultManager;
    MWAppleFetchStatus status;
    NSString *parent=absolute.stringByDeletingLastPathComponent;
    assert(!MissingURL(base,request,&status) && status==MWFetchPathUnavailable);
    assert([fm createDirectoryAtPath:parent withIntermediateDirectories:YES attributes:nil error:NULL]);
    assert([MissingURL(base,request,&status).path isEqual:absolute]);
    NSMutableDictionary *malformed=request.mutableCopy;
    for (id invalidSize in @[@0,@(-1),@(limit+1),@"321",NSNull.null]) {
        malformed[@"bytes"]=invalidSize;
        assert(!MissingURL(base,malformed,&status));
    }
    malformed[@"bytes"]=request[@"bytes"];
    malformed[@"transfer"]=transfer(0);
    assert(!MissingURL(base,malformed,&status));
    // A file appearing between display and a request must never be replaced.
    assert([@"arrived" writeToFile:absolute atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert(!MissingURL(base,request,&status) && status==MWFetchArrived);
    assert([fm removeItemAtPath:absolute error:NULL]);
    NSString *absent=[fixtureHome stringByAppendingPathComponent:@"nonexistent"];
    assert([fm createSymbolicLinkAtPath:absolute withDestinationPath:absent error:NULL]);
    assert(!MissingURL(base,request,&status) && status==MWFetchPathUnavailable);
    assert([fm removeItemAtPath:absolute error:NULL]);
    NSString *moved=[fixtureHome stringByAppendingPathComponent:@"moved"];
    assert([fm moveItemAtPath:parent toPath:moved error:NULL]);
    assert([fm createSymbolicLinkAtPath:parent withDestinationPath:moved error:NULL]);
    assert(!MissingURL(base,request,&status) && status==MWFetchPathUnavailable);
    puts("PASS synthetic attachment identity, size, absent file, arrived file and replaced directory guards");
}

static NSURL *received;
@interface TestTransferCenter : NSObject
@end
@implementation TestTransferCenter
+ (id)sharedInstance { return [self new]; }
- (void)downloadFileTransferWithLocalURL:(NSURL *)url completion:(void (^)(void))done {
    received=url;
    done();
}
@end
@interface TestWrongCenter : TestTransferCenter
@end
@implementation TestWrongCenter
+ (id)sharedInstance { return [NSObject new]; }
@end
@interface TestWrongMethod : NSObject
@end
@implementation TestWrongMethod
+ (id)sharedInstance { abort(); }
- (void)downloadFileTransferWithLocalURL:(NSURL *)url completion:(id)notABlock { abort(); }
@end

static NSString *receivedID;
static NSString *arrivalPath;
static BOOL simulateError, ignoreRequest;

@interface IDTransferCenter : TestTransferCenter
@end
@implementation IDTransferCenter
- (void)retrieveLocalFileURLForFileTransferWithGUID:(NSString *)transferID options:(NSInteger)options completion:(void (^)(void))done {
    assert(!options);
    receivedID=transferID;
    if (simulateError) @throw [NSException exceptionWithName:@"Fixture" reason:@"Unavailable" userInfo:nil];
    if (ignoreRequest) return;
    done();
    if (arrivalPath) dispatch_after(dispatch_time(DISPATCH_TIME_NOW,50*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        assert([@"file" writeToFile:arrivalPath atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    });
}
@end

static BOOL backgroundReply;
@interface AsyncTransferCenter : TestTransferCenter
@property BOOL prepared;
@end
@implementation AsyncTransferCenter
- (void)preWarmConnection { self.prepared=YES; }
- (void)retrieveLocalFileURLForFileTransferWithGUID:(NSString *)transferID options:(NSInteger)options completion:(void (^)(void))done {
    assert(self.prepared && !options);
    __weak typeof(self) weak=self;
    dispatch_queue_t queue=backgroundReply ? dispatch_get_global_queue(QOS_CLASS_UTILITY,0) : dispatch_get_main_queue();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,35*NSEC_PER_MSEC),queue,^{
        if (weak) done();
    });
}
@end

static void testProvider(void) {
    NSString *identifier=transfer(3);
    NSURL *url=[messagesFolder() URLByAppendingPathComponent:@"synthetic.jpg"];
    __block NSUInteger calls=0;
    void (^done)(void)=^{ calls++; };
    id provider=nil;
    assert(RequestOne(Nil,identifier,url,&provider,done)==MWFetchUnsupported);
    assert(RequestOne(TestWrongMethod.class,identifier,url,&provider,done)==MWFetchUnsupported);
    assert(RequestOne(TestWrongCenter.class,identifier,url,&provider,done)==MWFetchFailed);
    assert(!calls && !received);
    assert(RequestOne(TestTransferCenter.class,identifier,url,&provider,done)==MWFetchRequesting);
    assert(calls==1 && [received isEqual:url]);
    received=nil;
    assert(RequestOne(IDTransferCenter.class,identifier,url,&provider,done)==MWFetchRequesting);
    assert(calls==2 && !received && [receivedID isEqual:identifier]);
    NSString *base=[messagesFolder().path stringByAppendingPathComponent:@"Attachments"];
    NSDictionary *request=descriptor(identifier,4);
    NSString *path=[base stringByAppendingPathComponent:request[@"relative"]];
    assert([NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent
        withIntermediateDirectories:YES attributes:nil error:NULL]);
    simulateError=YES;
    assert(FetchOne(base,request,IDTransferCenter.class,.25)==MWFetchFailed);
    simulateError=NO;
    ignoreRequest=YES;
    assert(FetchOne(base,request,IDTransferCenter.class,.25)==MWFetchTimedOut);
    ignoreRequest=NO;
    assert(FetchOne(base,request,IDTransferCenter.class,.25)==MWFetchNoFile);
    backgroundReply=NO;
    assert(FetchOne(base,request,AsyncTransferCenter.class,.35)==MWFetchNoFile);
    backgroundReply=YES;
    assert(FetchOne(base,request,AsyncTransferCenter.class,.35)==MWFetchNoFile);
    puts("PASS provider lifetime, connection preparation and asynchronous main/background replies");
    arrivalPath=path;
    assert(FetchOne(base,request,IDTransferCenter.class,2)==MWFetchArrived);
    receivedID=nil;
    assert(FetchOne(base,request,IDTransferCenter.class,.25)==MWFetchArrived);
    assert(!receivedID && !received);
    puts("PASS exact numbered GUID, URL-only provider, error, timeout, no file, delayed file and no re-download");
}

static NSDictionary *row(NSUInteger part) {
    return @{@"apple":@YES,@"appleFetch":descriptor(transfer(part),100)};
}
static void testPause(void) {
    __attribute__((objc_precise_lifetime)) NSWindow *window=(id)[NSObject new];
    MWAppleDownloadQueue *queue=[MWAppleDownloadQueue new];
    __block BOOL locked=NO;
    BOOL (^allowed)(void)=^BOOL { return !locked; };
    __block NSUInteger starts=0;
    __block NSString *arrived=nil;
    id observer=[NSNotificationCenter.defaultCenter addObserverForName:MWAppleFetchChanged object:nil
        queue:nil usingBlock:^(NSNotification *notification){
            if (notification.userInfo) arrived=notification.userInfo[@"arrivedTransfer"];
        }];
    queue.submit=^(NSDictionary *request,void (^done)(int)){
        starts++;
        done(starts<=2 ? MWFetchTimedOut : MWFetchArrived);
    };
    NSDictionary *a=row(10), *b=row(11), *c=row(12), *d=row(13);
    [queue show:@[a,b,c] inWindow:window authorized:allowed];
    [queue advance];
    assert(starts==1 && [queue state:b[@"appleFetch"]]==MWFetchQueued);
    [queue advance];
    assert(starts==2 && [queue state:c[@"appleFetch"]]==MWFetchPaused && !arrived);
    assert(queue.delay.fireDate.timeIntervalSinceNow>290);
    [queue show:@[a,b,d] inWindow:window authorized:allowed];
    [queue advance];
    assert(starts==2 && [queue state:d[@"appleFetch"]]==MWFetchPaused);
    locked=YES;
    queue.pauseUntil=0;
    [queue advance];
    assert(starts==2 && !queue.pending.count);
    locked=NO;
    [queue show:@[a,b,d] inWindow:window authorized:allowed];
    [queue advance];
    assert(starts==3 && [arrived isEqual:transfer(13)] && !queue.timeouts && !queue.pending.count);
    [NSNotificationCenter.defaultCenter removeObserver:observer];
    puts("PASS timeout pause, viewport replacements, access recheck and exact arrival notification");
}
static void testVisibility(void) {
    // Plain objects supply weak owner identity without opening a window.
    __attribute__((objc_precise_lifetime)) NSWindow *one=(id)[NSObject new], *two=(id)[NSObject new];
    MWAppleDownloadQueue *queue=[MWAppleDownloadQueue new];
    NSMutableArray *starts=[NSMutableArray array];
    __block void (^finish)(int);
    queue.submit=^(NSDictionary *request,void (^done)(int)){
        [starts addObject:request[@"transfer"]];
        finish=[done copy];
    };
    __block BOOL locked=NO;
    BOOL (^allowed)(void)=^BOOL { return !locked; };
    NSDictionary *a=row(1), *b=row(2), *c=row(3), *d=row(4);
    NSDictionary *duplicate=@{@"apple":@YES,@"appleFetch":descriptor(transfer(1),123)};
    NSMutableDictionary *oversized=[a[@"appleFetch"] mutableCopy];
    oversized[@"bytes"]=@(64LL*1024*1024+1);
    [queue show:@[@{},@{@"apple":@YES},@{@"appleFetch":a[@"appleFetch"]},
                  @{@"apple":@YES,@"appleFetch":oversized},
                  @{@"apple":@YES,@"appleFetch":@{@"transfer":uuid,@"relative":@"../bad",@"bytes":@5}}]
         inWindow:one authorized:allowed];
    assert(!queue.delay && !queue.pending.count);
    [queue show:@[a,a,duplicate,b] inWindow:one authorized:allowed];
    assert(!starts.count && queue.delay && queue.pending.count==2);
    assert([queue state:a[@"appleFetch"]]==MWFetchQueued);
    NSTimer *stale=queue.delay;
    [queue show:@[c] inWindow:two authorized:allowed];
    assert(!stale.valid && queue.pending.count==1);
    [queue show:@[] inWindow:one authorized:allowed];
    assert(queue.pending.count==1); // late old-window notification
    [queue show:@[] inWindow:two authorized:allowed];
    [queue advance];
    assert(!starts.count && !queue.pending.count);
    [queue show:@[a,b] inWindow:one authorized:allowed];
    locked=YES;
    [queue advance];
    assert(!starts.count && !queue.pending.count);
    locked=NO;
    [queue show:@[a,b] inWindow:one authorized:allowed];
    [queue advance];
    assert([starts isEqual:@[transfer(1)]] && queue.busy);
    [queue show:@[a,c,d] inWindow:one authorized:allowed];
    [queue advance];
    assert(starts.count==1 && queue.pending.count==2);
    assert([queue state:a[@"appleFetch"]]==MWFetchRequesting);
    finish(MWFetchFailed);
    assert([queue state:a[@"appleFetch"]]==MWFetchFailed && queue.stopped==MWFetchIdle);
    assert(!queue.busy && queue.delay);
    [queue advance];
    assert(starts.count==2 && [starts.lastObject isEqual:transfer(3)]);
    locked=YES;
    finish(MWFetchArrived);
    [queue advance];
    assert(starts.count==2 && !queue.pending.count);
    locked=NO;
    [queue show:@[a,duplicate,c] inWindow:one authorized:allowed];
    assert(!queue.pending.count && !queue.delay);
    @autoreleasepool {
        __attribute__((objc_precise_lifetime)) NSWindow *gone=(id)[NSObject new];
        [queue show:@[d] inWindow:gone authorized:allowed];
    }
    [queue advance];
    assert(starts.count==2 && !queue.pending.count);
    [queue show:@[b,d] inWindow:one authorized:allowed];
    [queue advance];
    assert(starts.count==3 && [starts.lastObject isEqual:transfer(2)]);
    finish(MWFetchUnsupported);
    finish=nil;
    [queue show:@[d] inWindow:two authorized:allowed];
    [queue advance];
    assert(queue.stopped==MWFetchUnsupported && !queue.delay && starts.count==3);
    puts("PASS visible transfers, duplicate suppression, lock, stale window, scrolling, serial and unsupported states");
}

int main(void) { @autoreleasepool {
    char temp[PATH_MAX];
    assert(realpath(NSTemporaryDirectory().fileSystemRepresentation,temp));
    fixtureHome=[[NSString stringWithUTF8String:temp] stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    testDescriptors();
    testProvider();
    testVisibility();
    testPause();
    assert([NSFileManager.defaultManager removeItemAtPath:fixtureHome error:NULL]);
} }
