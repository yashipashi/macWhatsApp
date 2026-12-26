#pragma once
#import <Foundation/Foundation.h>

// Keep in sync with Bridge/mac_archive.rs. Only an absent item can return 1.
typedef NS_ENUM(int32_t, MWArchiveReadResult) {
    MWArchiveOK = 0,
    MWArchiveAbsent = 1,
    MWArchiveUnverified = 2,
    MWArchiveWrongSession = 3,
    MWArchiveDeclined = 4,
    MWArchiveUnavailable = 5,
    MWArchiveInvalidLength = 6,
    MWArchiveKeychainFailure = 7
};
// account must be the NUL-terminated archive identity, never a filesystem path.
int32_t MWReadArchiveKey(const char *account, uint8_t *out32);
BOOL MWVerifyArchiveReader(void); // Signed build self-test. Does not request a key.

#ifdef MW_ARCHIVE_READER_IMPLEMENTATION
#import <Security/Security.h>
#import <Security/AuthSession.h>
#import <CommonCrypto/CommonDigest.h>

#define MWArchiveAppID @"org.macWhatsApp.native"
#define MWArchiveReaderID @"org.macWhatsApp.native.ArchiveReader"
enum { MWArchiveIdentityLength = 72, MWArchiveKeyLength = 32, MWArchiveProtocolVersion = 2 };

@protocol MWArchiveReading
- (void)checkSessionWithReply:(void (^)(uint32_t version, uint32_t session))reply;
- (void)readArchive:(NSString *)account reply:(void (^)(int32_t status, NSData *key))reply;
@end

static inline uint32_t MWCurrentSecuritySession(void) {
    SecuritySessionId session = noSecuritySession;
    return SessionGetInfo(callerSecuritySession, &session, NULL) == errSecSuccess
        ? session : noSecuritySession;
}

static inline MWArchiveReadResult MWCheckReaderSession(uint32_t version, uint32_t local, uint32_t remote) {
    if (version != MWArchiveProtocolVersion) return MWArchiveUnverified;
    if (!local || local == callerSecuritySession || remote != local) return MWArchiveWrongSession;
    return MWArchiveOK;
}

static inline BOOL MWValidArchiveAccount(NSString *account) {
    if (![account isKindOfClass:NSString.class] || account.length != MWArchiveIdentityLength ||
        ![account hasPrefix:@"archive-"]) return NO;
    for (NSUInteger i = 8; i < MWArchiveIdentityLength; ++i) {
        unichar c = [account characterAtIndex:i];
        if (!(('0' <= c && c <= '9') || ('a' <= c && c <= 'f'))) return NO;
    }
    return YES;
}

static inline NSString *MWReaderRequirement(BOOL forApp, NSData *certificate) {
    if (!certificate.length || certificate.length > UINT32_MAX) return nil;
    // SecRequirement's certificate leaf = H"..." syntax uses the SHA-1
    // fingerprint of the signing certificate, just like codesign -R.
    unsigned char hash[CC_SHA1_DIGEST_LENGTH];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    CC_SHA1(certificate.bytes, (CC_LONG)certificate.length, hash);
#pragma clang diagnostic pop
    NSMutableString *hex = [NSMutableString stringWithCapacity:sizeof(hash) * 2];
    for (NSUInteger i = 0; i < sizeof(hash); ++i) [hex appendFormat:@"%02x", hash[i]];
    // Exclude older clients that share this identifier but lack the hardened
    // archive client. Both sides must have the same exact signing certificate.
    return [NSString stringWithFormat:
        @"identifier \"%@\" and certificate leaf = H\"%@\"%@"
         " and !(entitlement[\"com.apple.security.get-task-allow\"] exists)"
         " and !(entitlement[\"com.apple.security.cs.disable-library-validation\"] exists)"
         " and !(entitlement[\"com.apple.security.cs.allow-dyld-environment-variables\"] exists)",
        forApp ? MWArchiveAppID : MWArchiveReaderID, hex,
        forApp ? @" and info[MWArchiveClient] = \"v2\"" : @""];
}

// Validate our running code before consulting its certificate. No trust in a
// mutable configuration file, caller-provided path, process name or PID.
static inline NSString *MWArchivePeerRequirement(BOOL isReader) {
    SecCodeRef selfCode = NULL;
    if (SecCodeCopySelf(kSecCSDefaultFlags, &selfCode) != errSecSuccess) return nil;
    CFDictionaryRef raw = NULL;
    OSStatus status = SecCodeCheckValidity(selfCode, kSecCSDefaultFlags, NULL);
    if (status == errSecSuccess)
        status = SecCodeCopySigningInformation((SecStaticCodeRef)selfCode, kSecCSSigningInformation, &raw);
    CFRelease(selfCode);
    NSDictionary *info = CFBridgingRelease(raw);
    if (status != errSecSuccess) return nil;
    NSNumber *flags = info[(__bridge NSString *)kSecCodeInfoFlags];
    NSString *identifier = info[(__bridge NSString *)kSecCodeInfoIdentifier];
    NSDictionary *plist = info[(__bridge NSString *)kSecCodeInfoPList];
    if (!(flags.unsignedIntValue & kSecCodeSignatureRuntime) ||
        (flags.unsignedIntValue & kSecCodeSignatureAdhoc) ||
        ![identifier isEqualToString:isReader ? MWArchiveReaderID : MWArchiveAppID] ||
        (!isReader && ![plist[@"MWArchiveClient"] isEqual:@"v2"])) return nil;
    NSArray *chain = info[(__bridge NSString *)kSecCodeInfoCertificates];
    SecCertificateRef leaf = (__bridge SecCertificateRef)chain.firstObject;
    if (!leaf) return nil;
    return MWReaderRequirement(isReader, CFBridgingRelease(SecCertificateCopyData(leaf)));
}
#endif
