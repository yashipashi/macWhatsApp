#import <AppKit/AppKit.h>
#import "MWCopy.h"

NS_ASSUME_NONNULL_BEGIN

/// Only for an explicit user request. Never route a message identifier to
/// the system's default SMS handler or put a recipient or body in the URL.
FOUNDATION_EXPORT NSURL * _Nullable MWMessagesURL(NSDictionary *message);
FOUNDATION_EXPORT void MWOpenMessages(NSDictionary *message);

/// A virtualized chronological transcript. Pass immutable snapshots in archive
/// order. Identities are scoped to the selected chat, including the account.
@interface MWTranscript : NSView
@property (nonatomic, copy, nullable) void (^action)(NSString *action, NSDictionary *message, id _Nullable value);
@property (nonatomic, copy, nullable) MWCopyResolver resolveName;
@property (nonatomic, copy, nullable) NSString *(^displayAuthor)(NSDictionary *message);
@property (nonatomic) NSUInteger nameRevision;
@property (nonatomic, strong) NSColor *accent;
@property (nonatomic, strong) NSColor *canvasColor;
- (void)showMessages:(NSArray<NSDictionary *> *)messages chat:(NSString *)chatID;
/// Like showMessages:, but pure history prepends may prepare over several
/// main-loop passes. Explicit jumps and account changes stay synchronous.
- (void)showTimeline:(NSArray<NSDictionary *> *)messages chat:(NSString *)chatID;
@property (nonatomic, copy, nullable) void (^visibleMessagesChanged)(void);
@property (nonatomic, copy, nullable) void (^importHistory)(void);
- (NSArray<NSDictionary *> *)visibleMessages;
- (NSArray<NSDictionary *> *)messagesAround:(NSDictionary *)message radius:(NSUInteger)radius;
/// At most eight offscreen rows, nearest first in the current direction.
- (NSArray<NSDictionary *> *)nearbyMessages;
- (void)jumpToMessage:(NSString *)messageID;
- (BOOL)atBottom;
- (void)scrollToBottom;
- (void)reloadChatFonts;
- (void)focusMessages;
- (BOOL)canYieldToComposer:(NSEvent *)event;
- (void)historyKey:(NSInteger)key;
@property (nonatomic, copy, nullable) void (^yearSelection)(long long timestamp);
@property (nonatomic, copy, nullable) void (^pageHistory)(BOOL older);
@property (nonatomic) BOOL browsingHistory;
@property (nonatomic) BOOL linkedHistory;
@property (nonatomic, readonly) BOOL hasHistoryRange;
- (void)setHistoryFirst:(long long)first last:(long long)last;
- (void)positionHistoryAt:(NSString *)messageID;
- (void)showYearDial;
- (void)copy:(nullable id)sender;
@property (nonatomic) float voiceSpeed;
- (void)playCompanion:(NSString *)path messageID:(NSString *)messageID;
- (void)stopPlayback;
/// Pending/progress, local failure text or nil when the file is ready.
- (void)transfer:(NSString *)messageID state:(nullable id)state;
@property (nonatomic, strong, nullable) NSImage *wallpaper;
@property (nonatomic) BOOL tiledWallpaper;
@end

NS_ASSUME_NONNULL_END
