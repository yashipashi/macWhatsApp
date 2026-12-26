#if !MW_ARCHIVE_TEST
#error "This test requires the synthetic reader. Do not link the real Keychain lookup."
#endif
#define MW_ARCHIVE_READER_IMPLEMENTATION 1
#import "MWArchiveReader.h"
#include <assert.h>
#include <stdatomic.h>

extern id<NSXPCListenerDelegate> MWArchiveTestDelegate(NSString *rule);
extern int32_t MWArchiveTestCall(NSXPCListenerEndpoint *, NSString *, NSString *, uint8_t *);
extern int32_t MWArchiveTestSession(NSXPCConnection *, NSString *, uint8_t *);
static atomic_int lookups;

// Exercise the client's early rejection before any account ID is sent, even
// on machines that refuse ad hoc anonymous XPC connections altogether.
@interface WrongSessionFixture : NSObject
@property (nonatomic, strong) NSXPCInterface *remoteObjectInterface;
@property (nonatomic) BOOL invalidated;
@property (nonatomic) BOOL requestedRead;
@end
@implementation WrongSessionFixture
- (void)setCodeSigningRequirement:(NSString *)rule { assert([rule isEqual:@"fixture"]); }
- (void)resume {}
- (void)invalidate { self.invalidated = YES; }
- (id)remoteObjectProxyWithErrorHandler:(void (^)(NSError *))handler { return self; }
- (void)checkSessionWithReply:(void (^)(uint32_t, uint32_t))reply {
    reply(MWArchiveProtocolVersion, MWCurrentSecuritySession() ^ 1u);
}
- (id)synchronousRemoteObjectProxyWithErrorHandler:(void (^)(NSError *))handler {
    self.requestedRead = YES;
    return nil;
}
@end

OSStatus MWLookupArchiveFixture(NSString *account, NSData **value) {
    atomic_fetch_add(&lookups, 1);
    if ([account hasSuffix:@"1"]) return errSecItemNotFound;
    if ([account hasSuffix:@"2"]) return errSecAuthFailed;
    if ([account hasSuffix:@"3"]) return errSecUserCanceled;
    if ([account hasSuffix:@"4"]) return errSecInteractionNotAllowed;
    if ([account hasSuffix:@"5"]) return errSecNotAvailable;
    if ([account hasSuffix:@"8"]) return errSecParam;
    uint8_t bytes[33];
    for (NSUInteger i = 0; i < sizeof(bytes); ++i) bytes[i] = (uint8_t)(i + 1);
    *value = [NSData dataWithBytes:bytes length:[account hasSuffix:@"6"] ? 31 :
                                               [account hasSuffix:@"7"] ? 33 : 32];
    return errSecSuccess;
}

static NSString *Account(unsigned digit) {
    return [NSString stringWithFormat:@"archive-%064x", digit];
}

static void CheckRequirement(BOOL client) {
    NSString *rule = MWReaderRequirement(client, [@"abc" dataUsingEncoding:NSUTF8StringEncoding]);
    assert([rule containsString:@"certificate leaf = H\"a9993e364706816aba3e25717850c26c9cd0d89d\""]);
    assert([rule containsString:@"info[MWArchiveClient] = \"v2\""] == client);
    assert([rule containsString:client ? @"identifier \"org.macWhatsApp.native\"" :
                                        @"identifier \"org.macWhatsApp.native.ArchiveReader\""]);
    SecRequirementRef requirement = NULL;
    assert(SecRequirementCreateWithString((__bridge CFStringRef)rule, kSecCSDefaultFlags, &requirement)
           == errSecSuccess);
    CFRelease(requirement);
}

static NSXPCListener *Listen(id<NSXPCListenerDelegate> delegate) {
    NSXPCListener *listener = NSXPCListener.anonymousListener;
    listener.delegate = delegate;
    [listener resume];
    return listener;
}

int main(void) {
    @autoreleasepool {
        CheckRequirement(YES);
        CheckRequirement(NO);
        assert(!MWReaderRequirement(YES, nil));
        assert(!MWArchivePeerRequirement(YES) && !MWArchivePeerRequirement(NO));
        assert(!MWVerifyArchiveReader()); // Unsigned or ad hoc test process.
        uint8_t bytes[32], zeros[32] = {0};
        WrongSessionFixture *other = [WrongSessionFixture new];
        memset(bytes, 0xff, sizeof(bytes));
        assert(MWArchiveTestSession((NSXPCConnection *)other, Account(0), bytes)==MWArchiveWrongSession);
        assert(other.invalidated && !other.requestedRead && !memcmp(bytes, zeros, sizeof(bytes)));
        puts("PASS client refused a different session before sending an account identifier");
        memset(bytes, 0xff, sizeof(bytes));
        assert(MWReadArchiveKey(Account(0).UTF8String, bytes) == 2);
        assert(!memcmp(bytes, zeros, sizeof(bytes)));
        assert(MWReadArchiveKey(NULL, bytes) == 2 && MWReadArchiveKey("test", NULL) == 2);
        assert(MWValidArchiveAccount(Account(15)));
        NSArray *bad = @[@"", @"archive-", @"other-service", [Account(0) substringToIndex:71],
                         [Account(0) stringByAppendingString:@"f"], [Account(15) uppercaseString],
                         [[Account(0) substringToIndex:71] stringByAppendingString:@"A"],
                         [[Account(0) substringToIndex:71] stringByAppendingString:@"\0"]];
        for (NSString *name in bad) {
            assert(!MWValidArchiveAccount(name));
            assert(MWReadArchiveKey(name.UTF8String, bytes) == 2);
        }
        // Use only anonymous in-process XPC connections with a synthetic store.
        // The test delegate and the client both apply real XPC peer checks.
        __attribute__((objc_precise_lifetime)) id<NSXPCListenerDelegate> reader = MWArchiveTestDelegate(@"always");
        // Check the exported method separately from macOS's XPC transport.
        // This runs even on hosts that reject every ad hoc XPC peer.
        id<MWArchiveReading> service=(id)reader;
        __block uint32_t version=0, session=0;
        [service checkSessionWithReply:^(uint32_t v, uint32_t s) { version=v; session=s; }];
        assert(version==MWArchiveProtocolVersion);
        assert(MWCheckReaderSession(version, 5, 5)==MWArchiveOK);
        assert(MWCheckReaderSession(version, 0, 0)==MWArchiveWrongSession);
        assert(MWCheckReaderSession(version, 5, 6)==MWArchiveWrongSession);
        assert(MWCheckReaderSession(1, 5, 5)==MWArchiveUnverified);
        assert(session==MWCurrentSecuritySession());
        if (session) assert(MWCheckReaderSession(version, session, session)==MWArchiveOK);
        else assert(MWCheckReaderSession(version, session, session)==MWArchiveWrongSession);
        puts("PASS reader requires matching nonzero login sessions and current protocol");
        const int32_t expected[] = {
            MWArchiveOK, MWArchiveAbsent, MWArchiveDeclined, MWArchiveDeclined,
            MWArchiveUnavailable, MWArchiveUnavailable, MWArchiveInvalidLength,
            MWArchiveInvalidLength, MWArchiveKeychainFailure
        };
        for (NSString *name in bad) {
            __block int32_t result=-1;
            [service readArchive:name reply:^(int32_t status, NSData *data) {
                assert(!data); result=status;
            }];
            assert(result==2);
        }
        assert(atomic_load(&lookups)==0);
        for (unsigned code=0; code<9; code++) {
            __block int32_t result=-1;
            [service readArchive:Account(code) reply:^(int32_t status, NSData *data) {
                result=status;
                if (code) { assert(data==nil); return; }
                assert(data.length==32);
                for (unsigned n=0;n<32;n++) assert(((const uint8_t *)data.bytes)[n]==n+1);
            }];
            assert(result==expected[code]);
        }
        assert(atomic_exchange(&lookups,0)==9);
        puts("PASS archive reader method, fixed scope, malformed requests and read-only errors");
        NSXPCListener *listener = Listen(reader);
        if (MWArchiveTestCall(listener.endpoint, @"always", nil, NULL)!=0) {
            // Restricted build hosts may reject even an always-allow test rule.
            // Require a real signed ping separately in SignPreview.command.
            assert(MWArchiveTestCall(listener.endpoint, @"never", Account(0), bytes)==2);
            assert(atomic_load(&lookups)==0);
            [listener invalidate];
            puts("SKIP positive anonymous XPC round trip (ad hoc peer rejected). Signed ping still required.");
            return NSProcessInfo.processInfo.environment[@"MW_REQUIRE_XPC_TEST"] ? 1 : 0;
        }
        assert(MWArchiveTestCall(listener.endpoint, @"always", nil, NULL) == 0);
        for (NSString *name in bad)
            assert(MWArchiveTestCall(listener.endpoint, @"always", name, bytes) == 2);
        assert(atomic_load(&lookups) == 0);
        assert(MWArchiveTestCall(listener.endpoint, @"always", Account(0), bytes) == 0);
        for (NSUInteger i = 0; i < sizeof(bytes); ++i) assert(bytes[i] == i + 1);
        for (unsigned code = 1; code <= 8; ++code) {
            memset(bytes, 0xff, sizeof(bytes));
            int32_t result = MWArchiveTestCall(listener.endpoint, @"always", Account(code), bytes);
            assert(result == expected[code]);
            assert(!memcmp(bytes, zeros, sizeof(bytes)));
        }
        assert(MWArchiveTestCall(listener.endpoint, @"never", Account(0), bytes) == 2);
        [listener invalidate];
        __attribute__((objc_precise_lifetime)) id<NSXPCListenerDelegate> reject = MWArchiveTestDelegate(@"never");
        listener = Listen(reject);
        assert(MWArchiveTestCall(listener.endpoint, @"always", Account(0), bytes) == 2);
        [listener invalidate];
        assert(atomic_load(&lookups) == 9);
        puts("PASS archive reader peer checks, ad hoc refusal, ping, scoped identities and read-only errors");
    }
    return 0;
}
