// Script both sides of exchange() with real libplist conversion and short
// reads/writes. Never construct a device, pair, launch a service or use USB.
#include <time.h>
#include <stdint.h>
static uint64_t simulatedTime;
#define clock_gettime_nsec_np(clock) simulatedTime
#define main UnusedUSBMain
#define mobilebackup2_receive_message FixtureMessage
#define mobilebackup2_receive_raw FixtureRead
#define mobilebackup2_send_raw FixtureWrite
#define mobilebackup2_send_status_response FixtureStatus
#include "../Helpers/MWBackupTransport.m"
#undef main
#undef clock_gettime_nsec_np
#include <arpa/inet.h>
#include <assert.h>

static NSArray *messages;
static NSMutableData *stream, *returned;
static NSUInteger indexOfMessage, offset, responses;
static int expectError;
static BOOL timedOut;
static NSString *expectedID;
static BOOL foundFile;

mobilebackup2_error_t FixtureMessage(mobilebackup2_client_t unused, plist_t *out, char **command) {
    assert(indexOfMessage<messages.count);
    NSArray *a=messages[indexOfMessage++];
    if ([a[0] isEqual:@"CheckManifest"]) {
        // Model a phone that checks its directory listing at 100%.
        a=@[@"DLMessageProcessMessage",foundFile ? @{@"ErrorCode":@0} :
            @{@"ErrorCode":@205,@"ErrorDescription":@"Manifest references files not in backup (MBErrorDomain/205) /private/hidden"}];
    }
    NSData *data=[NSPropertyListSerialization dataWithPropertyList:a format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    *command=strdup([a[0] UTF8String]);
    assert(plist_from_bin(data.bytes,(uint32_t)data.length,out)==PLIST_ERR_SUCCESS);
    return MOBILEBACKUP2_E_SUCCESS;
}
mobilebackup2_error_t FixtureRead(mobilebackup2_client_t unused, char *data, uint32_t length, uint32_t *bytes) {
    if (!timedOut) { timedOut=YES; *bytes=0; return MOBILEBACKUP2_E_RECEIVE_TIMEOUT; }
    if (offset>=stream.length) return MOBILEBACKUP2_E_MUX_ERROR;
    // Two large chunks take one simulated second each. The remaining
    // payloads arrive in a burst, faster than the telemetry cadence.
    if (length==128*1024) simulatedTime+=NSEC_PER_SEC;
    *bytes=(uint32_t)MIN(length==128*1024 ? length : MIN(length,3),stream.length-offset);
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
    } else if ([op isEqual:@"DLContentsOfDirectory"]) {
        assert(!code && response && plist_get_node_type(response)==PLIST_DICT);
        plist_t entry=plist_dict_get_item(response,expectedID.UTF8String);
        uint64_t size=0;
        if (entry) plist_get_uint_val(plist_dict_get_item(entry,"DLFileSize"),&size);
        foundFile=entry && size==9;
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

static NSString *capture(void (^exercise)(void)) {
    fflush(stdout);
    FILE *output=tmpfile();
    int saved=dup(STDOUT_FILENO);
    assert(output && saved>=0 && dup2(fileno(output),STDOUT_FILENO)>=0);
    exercise();
    fflush(stdout);
    assert(dup2(saved,STDOUT_FILENO)>=0);
    close(saved);
    rewind(output);
    char bytes[1024];
    size_t n=fread(bytes,1,sizeof(bytes),output);
    assert(feof(output));
    fclose(output);
    return [[NSString alloc] initWithBytes:bytes length:n encoding:NSASCIIStringEncoding];
}

static void checkManifest(NSURL *base,NSString *device,BOOL missing) {
    NSURL *dir=[base URLByAppendingPathComponent:NSUUID.UUID.UUIDString];
    assert(!mkdir(dir.fileSystemRepresentation,0700));
    MWBackupSink *sink=[[MWBackupSink alloc] initWithRoot:dir device:device limit:1000000 extra:@[]];
    NSString *filtered=@"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
    NSString *source=[@"Snapshot/" stringByAppendingString:filtered];
    NSString *final=[@"bb/" stringByAppendingString:filtered];
    expectedID=missing ? @"bb99999999999999999999999999999999999999" : filtered;
    foundFile=NO;
    stream=[NSMutableData data];
    put(source,@"unrelated");
    put(@"7c7fba66680ef796b916b067077cc246adacf01d",@"chat");
    for (NSString *m in @[@"Manifest.db",@"Manifest.plist",@"Status.plist"]) put(m,@"mock");
    word(0);
    NSString *output=capture(^{
        BOOL ok=run(sink,@[@[@"DLMessageUploadFiles",@[],@100,@100],
                             @[@"DLMessageMoveItems",@{source:final}],
                             @[@"DLContentsOfDirectory",[device stringByAppendingPathComponent:@"bb"]],
                             @[@"CheckManifest"]]);
        if (!ok) finishError(lastStage);
        assert(ok==!missing);
    });
    assert([output containsString:@"] 100%"] && ![output containsString:filtered]);
    assert(sink.retainedBytes==16 && sink.payloadBytes==25 && !sink.filteredReadback);
    if (missing) {
        assert(lastStage==MWUSBRejected && errorNumber==205);
        assert([output containsString:@"MWUSB H 22 1\n"] && [output hasSuffix:@"MWUSB E 22 205\n"]);
        assert(![output containsString:@"hidden"] && ![output containsString:@"Manifest"]);
    } else {
        assert(![output containsString:@"MWUSB H"] && sink.finished);
        NSURL *root=[dir URLByAppendingPathComponent:device];
        assert(![NSFileManager.defaultManager fileExistsAtPath:[root URLByAppendingPathComponent:final].path]);
    }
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
    put(other,[@"x" stringByPaddingToLength:256*1024 withString:@"x" startingAtIndex:0]);
    put(other,@"unrelated");
    put(tmp,@"sampleChatData");
    for (NSString *m in @[@"Manifest.db",@"Manifest.plist",@"Status.plist"]) put(path(m),@"mock");
    word(0);
    NSArray *ok=@[@"DLMessageProcessMessage",@{@"ErrorCode":@0}];
    expectError=-13;
    NSString *log=capture(^{
        assert(run(sink,(@[@[@"DLMessageGetFreeDiskSpace"],@[@"DLMessageCreateDirectory",path(@"Snapshot")],
            @[@"DLMessageUploadFiles",@[],@0,@100],@[@"DLMessageMoveItems",@{tmp:shard}],
            @[@"DLMessageDownloadFiles",@[shard,other]],ok])));
    });
    // The first two reports must arrive before the end of one discarded
    // file. Final flush covers the last burst. No names or payloads appear.
    NSString *expected=[NSString stringWithFormat:@"MWUSB S %d 0\nMWUSB S %d 0\n"
        "B 131072 0 0\nB 262144 0 0\nB 262179 6 26\n",MWUSBPreparing,MWUSBUpload];
    assert([log isEqual:expected]);
    assert(sink.payloadBytes==262179 && sink.completedFiles==6 && sink.retainedBytes==26);
    NSString *percent=capture(^{
        int last=-1;
        for (id n in @[@0,@0.2,@NO,@YES,@101,@(-1),@"ignore",@45.1,@45.9,@43,@61])
            progress(@[@"DLMessageUploadFiles",@[],n],@"DLMessageUploadFiles",&last);
    });
    assert([percent isEqual:@"] 45%\n] 61%\n"]);
    puts("PASS live USB progress during discarded file, throttled counts, final flush and numeric pipe privacy");
    assert(offset==stream.length && responses==5 && timedOut);
    assert([returned rangeOfData:[@"sampleChatData" dataUsingEncoding:NSUTF8StringEncoding] options:0 range:NSMakeRange(0,returned.length)].length);
    assert(![returned rangeOfData:[@"unrelated" dataUsingEncoding:NSUTF8StringEncoding] options:0 range:NSMakeRange(0,returned.length)].length);
    assert(sink.filteredReadback && backupHint(nil,sink.filteredReadback)==MWUSBHintReadback);
    assert(backupHint(@"Error reading backup properties",NO)==MWUSBHintMetadata);
    assert(backupHint(@"Error moving items from snapshot",NO)==MWUSBHintSnapshot);
    assert(backupHint(@"Digest didn't match",NO)==MWUSBHintIntegrity);
    assert(backupHint(@123,NO)==MWUSBHintNone && backupHint(@"unrecognized",NO)==MWUSBHintNone);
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
    checkManifest(session,device,NO);
    checkManifest(session,device,YES);
    puts("PASS late directory verification, missing ID rejection at 100% and private USB 205 diagnostics");
    assert([NSFileManager.defaultManager removeItemAtURL:session error:nil]);
    puts("PASS scripted MobileBackup2 exchange, plist status, short I/O, disconnect and failure");
    return 0;
}}
