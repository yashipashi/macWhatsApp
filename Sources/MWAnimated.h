#import <Cocoa/Cocoa.h>

// Each view owns its own playback state. A true result means the pinned
// decoder handles this extension. A false result lets ImageIO handle it.
BOOL MWAnimatedAttach(NSView *view, NSString *path, BOOL viewer);
void MWAnimatedRestart(NSString *path);

// Apply the same hover and focus policy to silent, looping video GIFs.
void MWAnimatedFollowHover(NSView *view, void (^change)(BOOL playing));
