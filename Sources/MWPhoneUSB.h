#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// One private USB session per instance. Work and progress run on the caller's
/// background queue. The returned folder stays valid until close.
@interface MWPhoneUSB : NSObject
/// Install before starting a pass. The worker reports cumulative bytes read
/// and completed files, current staged bytes, and the phone's estimate
/// (0 until available). Each pass starts over, including the attachment pass.
@property (nonatomic, copy, nullable) void (^transferProgress)(uint64_t bytes, uint64_t files, uint64_t keptBytes, NSInteger percent);
+ (BOOL)available;
/// Optional live app startup task. Run off the main thread.
+ (void)cleanupAbandonedBackups;
/// Read only USB identity and disk estimates. Confirm the result with the
/// user before calling createBackupWithProgress:error: on this same instance.
- (nullable NSDictionary *)inspectPhone:(NSError **)error;
- (nullable NSURL *)createBackupWithProgress:(nullable void (^)(NSString *status))progress
                                      error:(NSError **)error;
/// Tests a limited stream on the checked device. Removes the test session
/// before returning, including on failure. Never returns a readable snapshot.
- (BOOL)testUSBWithProgress:(nullable void (^)(NSString *status))progress error:(NSError **)error;
/// Requires a successful first pass and separate confirmation. The caller
/// must close the first reader first. Starts a fresh snapshot on the same phone.
- (nullable NSURL *)collectMedia:(NSArray<NSString *> *)fileIDs
                       progress:(nullable void (^)(NSString *status))progress
                          error:(NSError **)error;
/// Safe to call from the main thread during backup.
- (void)cancel;
/// Call on the worker after all users of the backup have closed their files.
- (void)close;
@end

NS_ASSUME_NONNULL_END
