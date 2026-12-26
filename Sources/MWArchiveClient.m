#define MW_ARCHIVE_READER_IMPLEMENTATION 1
#import "MWArchiveReader.h"

// Verify the signed peer and login session before sending the opaque account ID.
// The service also verifies the signature on each incoming request.
static MWArchiveReadResult MWReaderPing(NSXPCConnection *connection) {
    dispatch_semaphore_t ready = dispatch_semaphore_create(0);
    __block uint32_t version = 0, session = 0;
    id<MWArchiveReading> proxy = [connection remoteObjectProxyWithErrorHandler:^(NSError *error) {
        dispatch_semaphore_signal(ready);
    }];
    [proxy checkSessionWithReply:^(uint32_t value, uint32_t peerSession) {
        version = value;
        session = peerSession;
        dispatch_semaphore_signal(ready);
    }];
    if (dispatch_semaphore_wait(ready, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)))
        return MWArchiveUnverified;
    return MWCheckReaderSession(version, MWCurrentSecuritySession(), session);
}

static int32_t MWCallArchiveReader(NSXPCConnection *connection, NSString *rule,
                                   NSString *account, uint8_t *out32) {
    __block int32_t result = MWArchiveUnverified;
    if (out32) memset(out32, 0, MWArchiveKeyLength);
    @try {
        [connection setCodeSigningRequirement:rule];
        connection.remoteObjectInterface = [NSXPCInterface interfaceWithProtocol:@protocol(MWArchiveReading)];
        [connection resume];
        MWArchiveReadResult check = MWReaderPing(connection);
        if (check != MWArchiveOK || !account) return check;
        // The Rust archive worker can wait for a user decision on macOS's
        // permission prompt. Never store the buffer address beyond this call.
        id<MWArchiveReading> proxy = [connection synchronousRemoteObjectProxyWithErrorHandler:^(NSError *error) {
            result = MWArchiveUnverified;
        }];
        [proxy readArchive:account reply:^(int32_t status, NSData *key) {
            if (status == MWArchiveOK && [key isKindOfClass:NSData.class] && key.length == MWArchiveKeyLength) {
                [key getBytes:out32 length:MWArchiveKeyLength];
                result = MWArchiveOK;
            } else if (!key && status >= MWArchiveAbsent && status <= MWArchiveKeychainFailure) {
                result = status;
            }
        }];
    } @catch (NSException *exception) {
        result = MWArchiveUnverified;
    } @finally {
        [connection invalidate];
    }
    if (result != 0 && out32) memset(out32, 0, MWArchiveKeyLength);
    return result;
}

static int32_t MWConnectReader(NSString *account, uint8_t *out32) {
    NSString *rule = MWArchivePeerRequirement(NO);
    if (!rule.length) return MWArchiveUnverified;
    NSXPCConnection *connection = [[NSXPCConnection alloc] initWithServiceName:MWArchiveReaderID];
    if (!connection) return MWArchiveUnverified;
    return MWCallArchiveReader(connection, rule, account, out32);
}

BOOL MWVerifyArchiveReader(void) {
    @autoreleasepool {
        int32_t status = MWConnectReader(nil, NULL);
        if (status == MWArchiveWrongSession)
            fprintf(stderr, "The signed archive reader did not join this login session.\n");
        return status == MWArchiveOK;
    }
}

int32_t MWReadArchiveKey(const char *account, uint8_t *out32) {
    if (!out32) return MWArchiveUnverified;
    memset(out32, 0, MWArchiveKeyLength);
    if (!account || strnlen(account, MWArchiveIdentityLength + 1) != MWArchiveIdentityLength) return MWArchiveUnverified;
    @autoreleasepool {
        NSString *name = [[NSString alloc] initWithBytes:account length:MWArchiveIdentityLength
                                               encoding:NSASCIIStringEncoding];
        if (!MWValidArchiveAccount(name)) return MWArchiveUnverified;
        return MWConnectReader(name, out32);
    }
}

#if MW_ARCHIVE_TEST
int32_t MWArchiveTestSession(NSXPCConnection *fixture, NSString *name, uint8_t *out) {
    return MWCallArchiveReader(fixture, @"fixture", name, out);
}

int32_t MWArchiveTestCall(NSXPCListenerEndpoint *endpoint, NSString *rule, NSString *name, uint8_t *out) {
    NSXPCConnection *connection = [[NSXPCConnection alloc] initWithListenerEndpoint:endpoint];
    return MWCallArchiveReader(connection, rule, name, out);
}
#endif
