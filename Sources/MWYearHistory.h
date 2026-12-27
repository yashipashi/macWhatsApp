#import <Foundation/Foundation.h>
@class MWAppleHistory;

// A bounded window of ordered source messages, independent of the live tail.
// Main-thread control, read-only database work on a serial background queue.
@interface MWYearHistory : NSObject
- (instancetype)initWithChat:(NSString *)chat account:(NSString *)account
                       apple:(MWAppleHistory *)apple
                     archive:(NSDictionary *(^)(NSDictionary *))archive;
- (instancetype)initWithChat:(NSString *)chat account:(NSString *)account
                 linkedChats:(NSArray<NSString *> *)linkedChats apple:(MWAppleHistory *)apple
                     archive:(NSDictionary *(^)(NSDictionary *))archive;
@property (nonatomic, readonly) NSString *chat, *account;
@property (nonatomic, readonly) NSArray<NSString *> *linkedChats;
@property (nonatomic, readonly) BOOL browsing;
@property (nonatomic, readonly) NSString *highlight;
- (void)refreshLatest:(NSArray *)live;
- (void)invalidateLatest;
- (void)refreshVisibleAttachments:(NSArray<NSDictionary *> *)visible;
- (void)checkBackupSource:(NSString *)source message:(NSString *)mid completion:(void (^)(NSDictionary *))completion;
- (void)replaceBackupPlaceholder:(NSDictionary *)message;
- (void)jumpToMessage:(NSString *)message source:(NSString *)source time:(long long)time;
@property (nonatomic, readonly) MWAppleHistory *apple;
@property (nonatomic, readonly) long long first, last;
@property (nonatomic, readonly) BOOL busy, hasOlder, hasNewer;
@property (nonatomic, readonly) NSArray<NSDictionary *> *rows;
@property (nonatomic, copy) void (^rangeChanged)(void);
// An anchor ID means an explicit jump. Incremental pages preserve the viewport.
@property (nonatomic, copy) void (^changed)(NSString *anchor);
@property (nonatomic, copy) void (^failed)(void);
@property (nonatomic) NSUInteger displayRevision;
@property (nonatomic) NSArray *display;
- (void)readRange;
- (void)jump:(long long)time;
- (void)pageOlder:(BOOL)older;
- (void)returnToLive;
@end
