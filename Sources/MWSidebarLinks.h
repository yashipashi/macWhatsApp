#pragma once
#import "MWStore.h"

NS_ASSUME_NONNULL_BEGIN

/// Display-only projection of a resolved roster. Replace when its account or
/// authorized links change. No chat IDs, draft keys or send targets are mapped.
@interface MWSidebarLinks : NSObject
- (instancetype)initWithDescriptors:(NSArray<MWRow *> *)descriptors NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
/// Pass the immutable results of MWStore.list: before partitioning pins/groups.
/// Search and filter eligibility are authoritative, including an old number
/// matched on its own. The drafts dictionary may change in place.
- (NSArray<MWRow *> *)collapseRows:(NSArray<MWRow *> *)rows
                         selection:(nullable NSString *)selection
                            drafts:(nullable NSDictionary<NSString *,NSString *> *)drafts;
@end

NS_ASSUME_NONNULL_END
