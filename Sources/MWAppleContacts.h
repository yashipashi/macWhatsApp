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
/// or nil for an unmapped privacy ID. "primary" contains only the original
/// Messages handles matching that verified number independently of Contacts.
/// "matched" also includes addresses confirmed by a unique card. "automatic"
/// is a subset of "suggested" to include when automatic linking is enabled,
/// subject to the user's choices.
///
/// For a single identified card, "phones" holds all normalized phone numbers
/// and "noHistory" holds its phone numbers and emails with no local thread.
/// These two fields are for presentation and manual review only. Pass empty
/// handles to obtain the card's numbers independently of Messages.
+ (NSDictionary *)matchPhone:(nullable NSString *)phone name:(nullable NSString *)whatsappName
                     handles:(NSArray<NSString *> *)handles cards:(NSArray<NSDictionary *> *)cards;

/// For suggestions only. Compare a verified international WhatsApp number
/// (never a JID or privacy ID) with the normalized "phones" from matchPhone:.
+ (BOOL)directPhone:(nullable NSString *)phone matchesAny:(NSArray<NSString *> *)phones;

- (instancetype)initWithCards:(NSArray<NSDictionary *> *)cards handles:(NSArray<NSString *> *)handles;
- (NSDictionary *)matchPhone:(nullable NSString *)phone name:(nullable NSString *)whatsappName;

/// Only explicit inclusions for this chat may identify a card when its
/// WhatsApp number occurs in several contacts. Never follow inferred links.
- (NSDictionary *)matchPhone:(nullable NSString *)phone name:(nullable NSString *)whatsappName
            confirmedHandles:(NSArray<NSString *> *)confirmed;

/// Candidate direct chats are keyed by JID and carry "phone" (verified
/// international digits, empty if unavailable), "name" and optional "savedName".
/// A unique saved full name can identify the card if the opposite number
/// is confirmed on it. Profile names alone can only suggest a pairing.
/// "matched" and "suggested" contain disjoint, sorted arrays of original JIDs.
- (NSDictionary *)whatsAppMatchesForPhone:(nullable NSString *)phone name:(nullable NSString *)name
                                savedName:(nullable NSString *)savedName
                                    chats:(NSDictionary<NSString *, NSDictionary *> *)chats;

/// All automatic matches in a roster including the primary chats. Same rules
/// as the picker, without a full rescan for each possible primary.
- (NSDictionary<NSString *, NSArray<NSString *> *> *)automaticWhatsAppLinks:(NSDictionary<NSString *, NSDictionary *> *)chats;
@end

NS_ASSUME_NONNULL_END
