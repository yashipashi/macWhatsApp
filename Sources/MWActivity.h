#import <AppKit/AppKit.h>

// Main-thread, account-scoped call and status windows. The owner must hide them
// before an account switch or a lock, and resume only the selected account.
@interface MWActivity : NSObject
@property(copy) void (^send)(NSDictionary *command);
@property(copy) NSString *(^nameForChat)(NSString *chat);
@property(copy) void (^openChat)(NSString *chat);
@property(copy) NSImage *(^peerFrame)(NSString *peer);
@property(copy) NSImage *(^nextFrame)(BOOL local);
@property(copy) NSArray<NSString *> *(^chatIDs)(void);
@property(copy) BOOL (^isPrivate)(NSString *chat);
// Main-thread gate. Return NO while another account owns the call controls.
@property(copy) BOOL (^canStartCall)(void);
@property BOOL receipts;
@property BOOL usesProxy;
- (void)handleEvent:(NSDictionary *)event;
- (void)showCalls;
- (void)showStatuses;
- (void)startCall:(NSString *)chat video:(BOOL)video;
- (BOOL)offerCallLink:(NSURL *)url;
- (void)hide;
- (void)resume;
- (void)refreshPrivacy;
- (BOOL)inCall;
@end
