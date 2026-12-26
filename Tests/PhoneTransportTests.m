// Script both sides of exchange() with real libplist conversion and short
// reads/writes. Never construct a device, pair, launch a service or use USB.
#define main UnusedUSBMain
#define mobilebackup2_receive_message FixtureMessage
#define mobilebackup2_receive_raw FixtureRead
#define mobilebackup2_send_raw FixtureWrite
#define mobilebackup2_send_status_response FixtureStatus
#include "../Helpers/MWBackupTransport.m"
#undef main
#include <arpa/inet.h>
#include <assert.h>

static NSArray *messages;
static NSMutableData *stream, *returned;
static NSUInteger indexOfMessage, offset, responses;
static int expectError;
static BOOL timedOut;

mobilebackup2_error_t FixtureMessage(mobilebackup2_client_t unused, plist_t *out, char **command) {
    assert(indexOfMessage<messages.count);
    NSArray *a=messages[indexOfMessage++];
    NSData *data=[NSPropertyListSerialization dataWithPropertyList:a format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    *command=strdup([a[0] UTF8String]);
    assert(plist_from_bin(data.bytes,(uint32_t)data.length,out)==PLIST_ERR_SUCCESS);
    return MOBILEBACKUP2_E_SUCCESS;
}
mobilebackup2_error_t FixtureRead(mobilebackup2_client_t unused, char *data, uint32_t length, uint32_t *bytes) {
    if (!timedOut) { timedOut=YES; *bytes=0; return MOBILEBACKUP2_E_RECEIVE_TIMEOUT; }
    if (offset>=stream.length) return MOBILEBACKUP2_E_MUX_ERROR;
    *bytes=(uint32_t)MIN(MIN(length,3),stream.length-offset);
    [stream getBytes:data range:NSMakeRange(offset,*bytes)];
    offset+=*bytes;
    return MOBILEBACKUP2_E_SUCCESS;
}
mobilebackup2_error_t FixtureWrite(mobilebackup2_client_t unused, const char *data, uint32_t length, uint32_t *bytes) {
    *bytes=MIN(length,2);
    [returned appendBytes:data length:*bytes];
    return MOBILEBACKUP2_E_SUCCESS;
}
mobilebackup2_error_t FixtureStatus(mobilebackup2_client_t unused, int code, const char *status, plist_t response) {
    NSString *op=messages[indexOfMessage-1][0];
    ++responses;
    if ([op isEqual:@"DLMessageGetFreeDiskSpace"]) {
        uint64_t size=0;
        plist_get_uint_val(response,&size);
        assert(size>240000000000ULL);
    } else if ([op isEqual:@"DLMessageDownloadFiles"]) {
        assert(code==expectError && response && plist_get_node_type(response)==PLIST_DICT);
        if (expectError) assert(plist_dict_get_size(response)==1 && code==-13);
    } else if ([op isEqual:@"DLMessageCreateDirectory"]) assert(!response);
    else assert(!code);
    return MOBILEBACKUP2_E_SUCCESS;
}
static void word(uint32_t v) {
    v=htonl(v);
    [stream appendBytes:&v length:4];
}
static void put(NSString *path, NSString *body) {
    word(1);
    [stream appendBytes:"x" length:1];
    word((uint32_t)path.length);
    [stream appendBytes:path.UTF8String length:path.length];
    word((uint32_t)body.length+1);
    [stream appendBytes:"\x0c" length:1];
    [stream appendBytes:body.UTF8String length:body.length];
    word(1);
    [stream appendBytes:"\0" length:1];
}
static BOOL run(MWBackupSink *sink,NSArray *events) {
    messages=events;
    indexOfMessage=offset=responses=0;
    returned=[NSMutableData data];
    BOOL ok=exchange(NULL,sink);
    alarm(0);
    return ok;
}

int main(void) { @autoreleasepool {
    parent=getppid();
    NSString *device=@"00000000-0123456789ABCDEF";
    NSURL *session=[NSFileManager.defaultManager.temporaryDirectory URLByAppendingPathComponent:NSUUID.UUID.UUIDString];
    assert(!mkdir(session.fileSystemRepresentation,0700));
    MWBackupSink *sink=[[MWBackupSink alloc] initWithRoot:session device:device limit:1000000 extra:@[]];
    assert(sink);
    NSString *(^path)(NSString *)=^NSString *(NSString *f){ return [device stringByAppendingPathComponent:f]; };
    NSString *key=@"7c7fba66680ef796b916b067077cc246adacf01d";
    NSString *tmp=path([@"Snapshot" stringByAppendingPathComponent:key]);
    NSString *shard=path([@"7c" stringByAppendingPathComponent:key]);
    NSString *other=path(@"bb/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb");
    stream=[NSMutableData data];
    put(other,@"unrelated");
    put(tmp,@"sampleChatData");
    for (NSString *m in @[@"Manifest.db",@"Manifest.plist",@"Status.plist"]) put(path(m),@"mock");
    word(0);
    NSArray *ok=@[@"DLMessageProcessMessage",@{@"ErrorCode":@0}];
    expectError=-13;
    assert(run(sink,(@[@[@"DLMessageGetFreeDiskSpace"],@[@"DLMessageCreateDirectory",path(@"Snapshot")],
        @[@"DLMessageUploadFiles",@[],@45.1,@100],@[@"DLMessageMoveItems",@{tmp:shard}],
        @[@"DLMessageDownloadFiles",@[shard,other]],ok])));
    assert(offset==stream.length && responses==5 && timedOut);
    assert([returned rangeOfData:[@"sampleChatData" dataUsingEncoding:NSUTF8StringEncoding] options:0 range:NSMakeRange(0,returned.length)].length);
    assert(![returned rangeOfData:[@"unrelated" dataUsingEncoding:NSUTF8StringEncoding] options:0 range:NSMakeRange(0,returned.length)].length);
    assert(!run(sink,(@[@[@"DLMessageProcessMessage",@{@"ErrorCode":@2}]])));
    assert(lastStage==MWUSBRejected && errorNumber==2);
    assert(!run(sink,(@[@[@"DLMessageDisconnect"]])));
    assert(lastStage==MWUSBDisconnected);
    diagnostic=YES;
    received=SampleLimit-2;
    offset=0;
    unsigned char buf[4];
    assert(!readExact(NULL,buf,4) && sampleDone);
    diagnostic=NO;
    assert(sink.finished);
    assert([NSFileManager.defaultManager removeItemAtURL:session error:nil]);
    puts("PASS scripted MobileBackup2 exchange, plist status, short I/O, disconnect and failure");
    return 0;
}}
