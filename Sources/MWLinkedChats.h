#import "MWApp.h"

// Shared by the foreground history picker and background source matching.
// Choices refer to opaque per-account identities, never plaintext addresses.
NSString *MWLinkKey(NSString *uid);
NSString *MWLinkID(NSString *owner, NSString *chat);
NSDictionary *MWLinkDecisions(id value);
NSString *MWHistoryKey(NSString *uid);
NSString *MWAddressKey(NSString *jid);
NSString *MWDecision(NSString *jid, NSString *handle);
BOOL MWAutoPair(NSDictionary *config);
NSDictionary *MWMatchedAddresses(NSDictionary *raw, BOOL enabled, NSString *name, NSArray *otherNames);
NSArray *MWIncluded(NSString *jid, NSArray *handles, NSArray *matched, NSDictionary *decisions);

@interface MWApp (LinkedChats)
- (NSDictionary *)whatsAppCandidatesForChat:(NSString *)primary;
- (NSDictionary *)whatsAppPickerForChat:(NSString *)primary matches:(NSDictionary *)matches;
- (void)recordLinkedChatChoices:(NSArray *)chosen previous:(NSArray *)previous forChat:(NSString *)primary;
- (BOOL)canLinkChat:(NSString *)chat;
@end

@interface MWApp (HistoryMatches)
- (NSArray<NSString *> *)matchedWhatsAppChats:(NSString *)primary;
@end
