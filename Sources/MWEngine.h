#import <AppKit/AppKit.h>

// Logical expressions in Objective-C have type int. Boxing them directly
// produces JSON 0/1, which is not a Boolean to Rust (including privacy flags).
static inline NSNumber *MWBool(BOOL value) { return value ? @YES : @NO; }
NSString *MWCommandJSON(NSDictionary *command);

@interface MWEngine : NSObject
@property (copy) void (^events)(NSArray<NSDictionary *> *);
@property (nonatomic) BOOL inCall;
- (instancetype)initWithAccountID:(NSString *)identifier;
- (void)start;
// Synchronous local archive work. Call only from a background queue.
- (NSDictionary *)phoneArchive:(NSDictionary *)request;
- (void)send:(NSDictionary *)command;
- (NSImage *)frame:(BOOL)local;
- (NSImage *)frameForPeer:(NSString *)peer;
- (void)stop;
- (BOOL)removeAfterAcknowledgement;
- (void)removeVoiceFileWhenSent:(NSURL *)url;
@end

// Strip JSON nulls at the boundary so an absent Option<T> is nil throughout AppKit.
id MWClean(id object);
