#import "MWApp.h"
#import "MWAppleReader.h"

NS_ASSUME_NONNULL_BEGIN

/// One eligible account roster. Keep the snapshot alive while using its
/// Messages readers. No message bodies or Contacts cards persist here.
@interface MWSpotlightSources : NSObject
- (instancetype)init NS_UNAVAILABLE;
/// Sidebar projection only. No Spotlight writes or Messages database access.
- (nullable NSArray<NSDictionary *> *)sidebarDescriptors:(BOOL (^)(void))cancelled;
/// Resolve once on a utility queue. An unavailable Messages database does
/// not disable WhatsApp. Discard this snapshot if resolution is cancelled.
- (BOOL)resolve:(BOOL (^)(void))cancelled;
/// Newest source first. Each descriptor contains chat, name, stamp, primary.
@property (nonatomic, readonly) NSArray<NSDictionary *> *chats;
/// Call on the worker for a primary chat only. Returns nil without approved
/// one-to-one handles or if the source permissions have changed.
- (nullable MWAppleHistory *)appleForChat:(NSString *)chat;
/// Grouped one-to-one counts and high-water marks keyed by chat. Returns
/// nil to rebuild if approved handles change, access is lost or the read fails.
/// Call serially from the monitor queue.
- (nullable NSDictionary<NSString *, id> *)appleRevisions;
/// Compare stored decisions, authorization and resolved database identity.
/// The controller cancels on account, lock, roster and Contacts changes.
- (BOOL)isCurrent;
@end

@interface MWApp (SpotlightSources)
/// Main thread, after opt-in. Nil when the account itself is unavailable.
- (nullable MWSpotlightSources *)spotlightSources;
/// An independent, transient snapshot for an explicit in-app search. No
/// Spotlight consent required and no data is ever handed to the index.
- (nullable MWSpotlightSources *)allChatSearchSources;
@end

NS_ASSUME_NONNULL_END
