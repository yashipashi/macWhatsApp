#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Local Messages history. Each call takes a fresh read-only snapshot, including
/// committed WAL changes. Call on a background queue. No account or file writes.
@interface MWAppleReader : NSObject
- (instancetype)initWithURL:(NSURL *)url NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// Original handle strings for eligible one-to-one conversations only.
- (nullable NSArray<NSString *> *)directHandles:(NSError **)error;

/// One lightweight read of direct thread activity, grouped by original handle.
/// Does not read message bodies. Values are opaque and comparable by equality.
- (nullable NSDictionary<NSString *, NSArray *> *)directRevisions:(NSError **)error;

/// Returns up to limit rows, oldest first. Pass the previous page's first row
/// to continue before its exact Messages date and ROWID, including ties.
/// Supply the original handle strings returned by directHandles:.
- (nullable NSArray<NSDictionary *> *)messagesForHandles:(NSArray<NSString *> *)handles
                                                   chat:(NSString *)jid
                                                 before:(nullable NSDictionary *)before
                                                  limit:(NSUInteger)limit
                                                  error:(NSError **)error;
@end

/// An immutable selection of one direct conversation and its approved handles.
/// Use it off the main thread. Each read sees a fresh read-only WAL snapshot.
@interface MWAppleHistory : NSObject
- (instancetype)initWithReader:(MWAppleReader *)reader handles:(NSArray<NSString *> *)handles
                          chat:(NSString *)jid NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
/// Compare the authorized database, chat and handles across a chat switch.
/// An existing browser keeps its original selection and paging cursors.
- (BOOL)hasSameSelection:(nullable MWAppleHistory *)other;
/// The local side of the attachment browser. Mirrors the sharedPage
/// directions and timestamp boundaries. Continuations are valid only on
/// this immutable selection, category and direction. No network access.
- (nullable NSDictionary *)sharedPage:(NSDictionary *)request;
/// First and last visible message times in Unix seconds, both zero if empty.
- (nullable NSDictionary *)bounds:(NSError **)error;
/// Ascending messages and a directional "more" flag. The initial pair of reads
/// splits at the requested second (older < at, newer >= at). For subsequent
/// reads, pass the oldest/newest raw row to preserve subsecond and ROWID ties.
- (nullable NSDictionary *)pageAt:(int64_t)at older:(BOOL)older
                          cursor:(nullable NSDictionary *)cursor
                           limit:(NSUInteger)limit error:(NSError **)error;
@end

NS_ASSUME_NONNULL_END
