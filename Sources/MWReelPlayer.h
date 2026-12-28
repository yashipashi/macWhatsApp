#import <Cocoa/Cocoa.h>

// Canonical HTTPS permalink or nil. Recognition alone never touches the network.
NSURL *MWInstagramReelURL(NSURL *url);

@interface MWReelPlayer : NSView
@property (nonatomic, copy) void (^onClose)(void);
// Called only for an explicit request to load Instagram's player.
- (void)playURL:(NSURL *)url;
- (void)stop;
@end
