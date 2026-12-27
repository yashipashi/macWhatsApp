#import "MWConversationSearch.h"

NS_ASSUME_NONNULL_BEGIN

/// The provider runs on a utility queue against an immutable selection.
typedef MWAppleHistory * _Nullable (^MWSpotlightApple)(NSString *chat);
/// Main-queue counters: indexed, chats, total, failed, done. A refresh starts
/// a new set of counters after the previous work finishes.
typedef void (^MWSpotlightUpdate)(NSDictionary *progress);

/// One active account. Call on the main thread only, after explicit opt-in.
/// Each chat descriptor has chat, name, primary, stamp. Supply eligible chats
/// only. Use remove:YES on a refresh to forget a source without rereading it.
@interface MWSpotlight : NSObject
+ (BOOL)isAvailable;
/// Optional immutable-selection check, evaluated between pages off main.
- (void)setAuthorization:(nullable BOOL (^)(void))check;
- (void)replaceAccount:(NSString *)account chats:(NSArray<NSDictionary *> *)chats
               archive:(MWConversationArchive)archive
                 apple:(nullable MWSpotlightApple)apple
                update:(nullable MWSpotlightUpdate)update;
/// Only for *new* WhatsApp messages, include since (earliest added Unix
/// second) to upsert at the known tail. Omit for edits, deletions and Apple.
- (void)refreshChats:(NSArray<NSDictionary *> *)chats;
- (void)refreshChats:(NSArray<NSDictionary *> *)chats archive:(MWConversationArchive)archive
               apple:(nullable MWSpotlightApple)apple;
/// Stop work. Use purge for opt-out, loss of access, a lock or account change.
- (void)cancel;
/// Completion runs on main. Only nil confirms the history domain was cleared.
/// A successful purge covers the next replacement on this same writer.
- (void)purge:(void (^)(NSError * _Nullable error))completion;
/// Returns chat, primary, timestamp, id and apple. Recheck current eligibility
/// and links before opening. The identifier is a routing hint, never authority.
+ (nullable NSDictionary *)decodeIdentifier:(NSString *)identifier account:(NSString *)account;
@end

NS_ASSUME_NONNULL_END
