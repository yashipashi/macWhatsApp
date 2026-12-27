#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
FOUNDATION_EXPORT NSString *MWSharedExportName(NSDictionary *item);

/// Copy a local attachment or create a web location after a Save panel
/// confirms the destination. Run off the main thread for large media.
FOUNDATION_EXPORT BOOL MWExportSharedItem(NSDictionary *item, NSURL *destination,
                                        NSError * _Nullable * _Nullable error);
NS_ASSUME_NONNULL_END
