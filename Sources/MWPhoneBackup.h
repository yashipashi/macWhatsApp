#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const MWPhoneBackupErrorDomain;
FOUNDATION_EXPORT NSInteger const MWPhonePasswordRequired;

// Open, read, and close on a single background queue. Finder backups are always
// read-only. databaseURL refers to a private working copy valid until close.
@interface MWPhoneBackup : NSObject
- (instancetype)init NS_UNAVAILABLE;
// Remove abandoned private working copies after an unexpected app exit.
+ (void)cleanupAbandonedBackups;
+ (nullable instancetype)openURL:(NSURL *)url
                        password:(nullable NSString *)password
                           error:(NSError **)error;
@property (nonatomic, readonly) NSURL *databaseURL;
@property (nonatomic, readonly) NSString *deviceName;
// WhatsApp's own international number, digits only, or empty when unknown.
@property (nonatomic, readonly) NSString *accountPhone;
// Estimated bytes on disk, including any AES padding. Zero for a missing file.
- (unsigned long long)mediaSize:(NSString *)relativePath;
// Return only domain/path-validated IDs. A known but omitted USB attachment
// has zero local bytes and may have a size estimate in the manifest.
- (nullable NSString *)mediaID:(NSString *)relativePath
                    localBytes:(unsigned long long *)local
                 manifestBytes:(unsigned long long *)estimate
              reclaimableBytes:(unsigned long long *)reclaimable;
// Copies to a new file in an existing directory. The caller owns that copy.
- (nullable NSURL *)copyMedia:(NSString *)relativePath
                  toDirectory:(NSURL *)directory
                        error:(NSError **)error;
// On the last reference only, release the copied file from a marked, private
// USB generation. No file is removed from a Finder backup.
- (nullable NSURL *)copyMedia:(NSString *)relativePath
                  toDirectory:(NSURL *)directory
          consumeStagedFileID:(nullable NSString *)fileID
                        error:(NSError **)error;
- (void)close;
@end

NS_ASSUME_NONNULL_END
