#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// One in-memory snapshot of Contacts and direct Messages handles. Rebuild on
/// a Contacts change and discard when access is disabled or the account closes.
@interface MWAppleContacts : NSObject
/// Call off the main thread after the user authorizes Contacts access. This
/// method never requests permission. A failed enumeration returns no cards.
+ (nullable NSArray<NSDictionary *> *)loadCards:(NSError **)error;

/// Same normalized key as the card index, for detecting duplicate chat names.
+ (nullable NSString *)normalizedName:(nullable NSString *)name;

/// The caller supplies a verified WhatsApp phone number including country code,
/// or nil for an unmapped privacy ID. All arrays contain original Messages
/// handles. "matched" is the baseline. "automatic" is a subset of "suggested"
/// to include when automatic linking is enabled, subject to the user's choices.
+ (NSDictionary *)matchPhone:(nullable NSString *)phone name:(nullable NSString *)whatsappName
                     handles:(NSArray<NSString *> *)handles cards:(NSArray<NSDictionary *> *)cards;

- (instancetype)initWithCards:(NSArray<NSDictionary *> *)cards handles:(NSArray<NSString *> *)handles;
- (NSDictionary *)matchPhone:(nullable NSString *)phone name:(nullable NSString *)whatsappName;
@end

NS_ASSUME_NONNULL_END
