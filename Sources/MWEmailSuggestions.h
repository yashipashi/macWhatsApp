#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Original direct Messages handles in source order for manual review only.
/// A resemblance between email addresses never authorizes linking a history.
FOUNDATION_EXPORT NSArray<NSString *> *MWRelatedEmailHandles(NSArray<NSString *> *handles,
                                                             NSArray<NSString *> *seeds);

NS_ASSUME_NONNULL_END
