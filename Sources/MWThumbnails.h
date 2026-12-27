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

// Messages may keep only a texture preview. Display it from the same verified,
// in-memory loader in both windows, without handing a cache URL to Quick Look.
@interface MWPhotoPreviewPanel : NSPanel
@property (nonatomic, readonly, copy) NSDictionary *message;
@property (nonatomic, copy) void (^step)(NSInteger direction);
- (instancetype)initWithMessage:(NSDictionary *)message loader:(MWThumbnails *)loader screen:(NSScreen *)screen;
/// Refresh the same visible message without activating or moving the panel.
- (void)replaceMessage:(NSDictionary *)message;
@end
