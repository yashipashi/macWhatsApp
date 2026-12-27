#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

/// A transient year picker. A drag previews its destination and navigates once on release.
@interface MWYearDial : NSView
@property(nonatomic,copy,nullable) void (^onSelect)(long long timestamp);
@property(nonatomic,weak,nullable) NSScrollView *scrollView;
- (void)setFirstTimestamp:(long long)first lastTimestamp:(long long)last;
- (void)highlightTimestamp:(long long)timestamp;
/// The available rectangle is in the dial's superview coordinates.
- (void)layoutInBounds:(NSRect)bounds;
/// Forward vertical wheel events here, independently of clip view bounds changes.
- (void)noteScrollEvent:(NSEvent *)event;
- (void)reveal;
- (void)focusDial;
- (void)dismiss;
@end

NS_ASSUME_NONNULL_END
