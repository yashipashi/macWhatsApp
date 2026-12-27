#import "MWStore.h"

@class MWAccount;

/// Ephemeral example data. The demo never opens a protocol account or database.
@interface MWDemo : NSObject
+ (void)start:(MWAccount *)account;
+ (NSArray<MWRow *> *)searchRows:(MWAccount *)account;
+ (void)handle:(MWRow *)command account:(MWAccount *)account;
@end
