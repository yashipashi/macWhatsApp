#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Local Messages history. Each call takes a fresh read-only snapshot, including
/// committed WAL changes. Call on a background queue. No account or file writes.
@interface MWAppleReader : NSObject
- (instancetype)initWithURL:(NSURL *)url NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// Original handle strings for eligible one-to-one conversations only.
- (nullable NSArray<NSString *> *)directHandles:(NSError **)error;

/// Returns up to limit rows, oldest first. Pass the previous page's first row
/// to continue before its exact Messages date and ROWID, including ties.
/// Supply the original handle strings returned by directHandles:.
- (nullable NSArray<NSDictionary *> *)messagesForHandles:(NSArray<NSString *> *)handles
                                                   chat:(NSString *)jid
                                                 before:(nullable NSDictionary *)before
                                                  limit:(NSUInteger)limit
                                                  error:(NSError **)error;
@end

NS_ASSUME_NONNULL_END
