#import "MWApp.h"

@interface MWApp (LinkedChats)
- (NSDictionary *)whatsAppCandidatesForChat:(NSString *)primary;
- (NSDictionary *)whatsAppPickerForChat:(NSString *)primary matches:(NSDictionary *)matches;
- (void)recordLinkedChatChoices:(NSArray *)chosen previous:(NSArray *)previous forChat:(NSString *)primary;
- (BOOL)canLinkChat:(NSString *)chat;
@end

@interface MWApp (HistoryMatches)
- (NSArray<NSString *> *)matchedWhatsAppChats:(NSString *)primary;
@end
