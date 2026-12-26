#define __STDC_WANT_LIB_EXT1__ 1
#define MW_ARCHIVE_READER_IMPLEMENTATION 1
#import "MWArchiveReader.h"
#include <string.h>
#include <unistd.h>

#if MW_ARCHIVE_TEST
// Tests build without any Keychain operations.
extern OSStatus MWLookupArchiveFixture(NSString *account, NSData **value);
#else
// Match the existing apple-native-keyring-store user-domain lookup exactly.
// Searching all keychains could select another item with the same attributes.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
static void MWFreeArchiveBytes(void *bytes, NSUInteger length) {
    if (bytes) {
        memset_s(bytes, length, 0, length);
        SecKeychainItemFreeContent(NULL, bytes);
    }
}

static OSStatus MWLookupArchive(NSString *account, NSData **value) {
    static const char service[] = "org.macWhatsApp.native.archive";
    SecKeychainRef login = NULL;
    if (SecKeychainCopyDomainDefault(kSecPreferencesDomainUser, &login) != errSecSuccess || !login)
        return errSecNotAvailable; // No default keychain is not an absent item.
    UInt32 length = 0;
    void *bytes = NULL;
    OSStatus status = SecKeychainFindGenericPassword(login, sizeof(service) - 1, service,
        MWArchiveIdentityLength, account.UTF8String, &length, &bytes, NULL);
    CFRelease(login);
    if (status == errSecSuccess && bytes && length == MWArchiveKeyLength) {
        *value = [[NSData alloc] initWithBytesNoCopy:bytes length:length deallocator:^(void *data, NSUInteger n) {
            MWFreeArchiveBytes(data, n);
        }];
    } else {
        MWFreeArchiveBytes(bytes, length);
    }
    return status;
}
#pragma clang diagnostic pop
#endif

@interface MWArchiveReader : NSObject <NSXPCListenerDelegate, MWArchiveReading>
@property (nonatomic, copy) NSString *clientRequirement;
@end

@implementation MWArchiveReader
- (BOOL)listener:(NSXPCListener *)listener shouldAcceptNewConnection:(NSXPCConnection *)connection {
    if (!_clientRequirement.length || connection.effectiveUserIdentifier != geteuid()) return NO;
    // A serviceListener cannot set a listener-wide requirement. Apply the
    // requirement to each incoming connection before processing any message.
    [connection setCodeSigningRequirement:_clientRequirement];
    connection.exportedInterface = [NSXPCInterface interfaceWithProtocol:@protocol(MWArchiveReading)];
    connection.exportedObject = self;
    [connection resume];
    return YES;
}

- (void)checkSessionWithReply:(void (^)(uint32_t, uint32_t))reply {
    reply(MWArchiveProtocolVersion, MWCurrentSecuritySession());
}

- (void)readArchive:(NSString *)account reply:(void (^)(int32_t, NSData *))reply {
    @autoreleasepool {
        if (!MWValidArchiveAccount(account)) { reply(MWArchiveUnverified, nil); return; }
        NSData *key = nil;
#if MW_ARCHIVE_TEST
        OSStatus status = MWLookupArchiveFixture(account, &key);
#else
        OSStatus status = MWLookupArchive(account, &key);
#endif
        switch (status) {
            case errSecSuccess:
                if (key.length == MWArchiveKeyLength) reply(MWArchiveOK, key);
                else reply(MWArchiveInvalidLength, nil);
                break;
            case errSecItemNotFound: reply(MWArchiveAbsent, nil); break;
            case errSecAuthFailed:
            case errSecUserCanceled: reply(MWArchiveDeclined, nil); break;
            case errSecInteractionNotAllowed:
            case errSecNotAvailable: reply(MWArchiveUnavailable, nil); break;
            default: reply(MWArchiveKeychainFailure, nil); break;
        }
    }
}
@end

#if MW_ARCHIVE_TEST
id<NSXPCListenerDelegate> MWArchiveTestDelegate(NSString *rule) {
    MWArchiveReader *reader = [MWArchiveReader new];
    reader.clientRequirement = rule;
    return reader;
}
#else
int main(void) {
    @autoreleasepool {
        __attribute__((objc_precise_lifetime)) MWArchiveReader *reader = [MWArchiveReader new];
        reader.clientRequirement = MWArchivePeerRequirement(YES);
        if (!reader.clientRequirement) return 1;
        NSXPCListener *listener = NSXPCListener.serviceListener;
        listener.delegate = reader;
        [listener resume];
    }
    return 0;
}
#endif
