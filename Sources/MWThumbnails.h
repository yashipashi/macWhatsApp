#import <AppKit/AppKit.h>

// One main-thread coordinator per transcript. ImageIO and AVFoundation
// operate on immutable keys, never on the table or its views.
@interface MWThumbnails : NSObject
- (void)load:(NSDictionary *)message into:(NSImageView *)view;
- (void)detach:(NSImageView *)view;
- (void)warm:(NSArray<NSDictionary *> *)nearby;
- (void)invalidatePath:(NSString *)path;
- (void)reset;
@end
