#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface MWAddressPicker : NSWindow
/// When present, invalidate the sheet if a displayed chat becomes private.
@property (nonatomic, copy, nullable) BOOL (^canRemainOpen)(void);

/// One sheet, with independent selections for each service. Both dictionaries
/// contain matched, suggested and included arrays. Messages adds handles,
/// noHistory (display only) and optional related handles (review only).
/// WhatsApp adds labels keyed by chat ID. Either source can supply a
/// contactsHint alongside messagesHint. A missing service contributes no
/// rows. Only Save returns a result, including when all are unchecked.
+ (void)presentIn:(NSWindow *)window
          contact:(NSString *)name
         messages:(nullable NSDictionary *)messages
         whatsApp:(nullable NSDictionary *)whatsApp
       completion:(void (^)(NSArray<NSString *> *messages, NSArray<NSString *> *whatsApp))completion;
@end

NS_ASSUME_NONNULL_END
