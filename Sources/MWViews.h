#import <AppKit/AppKit.h>
#import "MWStore.h"

NSColor *MWColor(unsigned rgb);
NSColor *MWAdaptive(unsigned light, unsigned dark);
NSColor *MWAccent(void);
CGFloat MWChatRowHeight(void);
NSImage *MWSymbol(NSString *symbol, NSString *description, CGFloat size);
NSTextField *MWLabel(NSString *text, CGFloat size, NSFontWeight weight);
NSButton *MWButton(NSString *symbol, NSString *title, id target, SEL action);
NSMenuItem *MWItem(NSString *title, void (^handler)(void));
NSMenuItem *MWCheck(NSString *title, BOOL checked, void (^handler)(void));
NSMenuItem *MWSubmenu(NSString *title, NSMenu *menu);
void MWPop(NSMenu *menu, NSView *button);
BOOL MWConfirm(NSString *prompt, NSString *detail, NSString *verb);
NSString *MWAsk(NSString *title, NSString *prompt, NSString *initial, NSString *verb);
NSInteger MWChoose(NSString *title, NSArray<NSString *> *options, NSString *verb);


@interface MWPane : NSView
@property (copy) void (^place)(CGFloat w, CGFloat h);
@property (copy) void (^appearanceChanged)(void); // Optional. Set on the window's root pane.
@property (strong) NSColor *fill;
@property (strong) NSColor *stroke;
@property CGFloat radius;
@end
@interface MWAvatar : NSView
// The worker can replace an avatar at its original path. Invalidate before
// refreshing that chat, or purge all views and pending work at session changes.
+ (void)invalidatePath:(NSString *)path;
+ (void)purgeCache;
- (void)update:(MWRow *)chat path:(NSString *)path;
@end
@interface MWChatCell : NSTableCellView
@property (copy) NSString *previewAuthor;
- (void)updateAvatarForChatID:(NSString *)chatID path:(NSString *)path;
- (void)configure:(MWRow *)chat path:(NSString *)path draft:(NSString *)draft activity:(NSString *)activity active:(BOOL)active hit:(MWRow *)hit;
@end
@interface MWList : NSTableView
@property NSUInteger searchCursor; // one-based for a pending keyboard choice
@property (copy) NSMenu *(^context)(NSInteger index);
@end
@interface MWInput : NSTextView
@property (copy) BOOL (^editPrevious)(void);
@property (copy) void (^scrollHistory)(NSInteger key);
@property (copy) void (^submit)(void);
@property (copy) void (^escape)(void);
@property (copy) void (^attach)(NSArray<NSURL *> *files);
@end
@interface MWDropPane : MWPane
@property (copy) void (^dropFiles)(NSArray<NSURL *> *files);
@end
