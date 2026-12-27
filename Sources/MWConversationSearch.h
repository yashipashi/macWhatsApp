#import <Foundation/Foundation.h>

@class MWAppleHistory;

NS_ASSUME_NONNULL_BEGIN

/// New hits and cumulative counters, delivered on the main queue. Metadata
/// matches arrive newest first, followed by matches inside documents. Each
/// bubble produces at most one hit. Discard prior results when failed is YES.
/// Progress keys: checked, documents, scannedDocuments, unavailable, done, failed.
typedef void (^MWConversationSearchUpdate)(NSArray<NSDictionary *> *hits, NSDictionary *progress);
typedef NSDictionary * _Nullable (^MWConversationArchive)(NSDictionary *request);

/// Search one immutable set of sources locally. Use on the main thread and
/// cancel on a change of account, visibility, selected chat or linked sources.
/// The archive block is called on a background queue.
@interface MWConversationSearch : NSObject
- (instancetype)initWithChat:(NSString *)chat account:(NSString *)account
                 linkedChats:(NSArray<NSString *> *)linkedChats
                       apple:(nullable MWAppleHistory *)apple
                     archive:(nullable MWConversationArchive)archive NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@property (nonatomic, copy, readonly) NSString *chat, *account;
@property (nonatomic, copy, readonly) NSArray<NSString *> *linkedChats;
@property (nonatomic, readonly, nullable) MWAppleHistory *apple;
- (void)startQuery:(NSString *)query update:(MWConversationSearchUpdate)update;
/// Offline demo or generated, chronological fixtures only.
- (void)startQuery:(NSString *)query messages:(nullable NSArray<NSDictionary *> *)messages
            update:(MWConversationSearchUpdate)update;
- (void)cancel;
@end

NS_ASSUME_NONNULL_END
