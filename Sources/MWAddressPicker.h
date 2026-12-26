#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface MWAddressPicker : NSWindow
/// The callback runs only on an explicit Save, including an empty selection.
+ (void)presentIn:(NSWindow *)window
          contact:(NSString *)name
          handles:(NSArray<NSString *> *)handles
          matched:(NSArray<NSString *> *)matched
        suggested:(NSArray<NSString *> *)suggested
         included:(NSArray<NSString *> *)included
       completion:(void (^)(NSArray<NSString *> *chosen))completion;
@end

NS_ASSUME_NONNULL_END
