#import <Foundation/Foundation.h>
typedef NSDictionary<NSString *, id> MWRow;
NSString *MWText(MWRow *message);
NSString *MWShortID(NSString *jid);
NSString *MWName(MWRow *chat);
BOOL MWMuted(MWRow *chat);
NSString *MWPhone(NSString *input);

@interface MWStore : NSObject
@property (nonatomic, copy) NSString *selection;
@property (readonly) NSMutableDictionary<NSString *, MWRow *> *chats;
@property (readonly) NSMutableDictionary<NSString *, NSString *> *drafts;
@property (readonly) NSMutableDictionary<NSString *, NSString *> *avatars;
@property (readonly) NSMutableDictionary<NSString *, NSString *> *activity;
@property (readonly) NSMutableDictionary<NSString *, MWRow *> *presence;
@property (readonly) NSArray<MWRow *> *contacts, *labels, *communities, *stars, *hits, *pins;
@property (readonly) MWRow *me, *link, *stickers;
@property (nonatomic, copy) NSString *search;
@property (nonatomic) BOOL unlocked;
@property (readonly) BOOL archiveExhausted;
@property (readonly) BOOL mayRead;
- (void)apply:(MWRow *)event;
- (BOOL)expireTyping:(MWRow *)event;
- (NSString *)selectedDetail;
@property (readonly) NSUInteger nameRevision;
- (NSString *)phoneForDirectChat:(NSString *)jid;
- (NSString *)savedNameForDirectChat:(NSString *)jid;
- (NSString *)authorForMessage:(MWRow *)message;
- (NSString *)copyNameForSender:(NSString *)sender hint:(NSString *)hint outgoing:(BOOL)outgoing;
- (BOOL)visible:(NSString *)chat;
- (NSArray<MWRow *> *)list:(NSString *)filter;
- (NSArray<MWRow *> *)messages;
- (MWRow *)message:(NSString *)identifier;
// Separate from the live pagination cursor. Only WhatsApp rows may serve
// attachment commands or receive updates while browsing a historical window.
- (void)installHistoryRows:(NSArray<MWRow *> *)rows;
- (NSArray<MWRow *> *)displayHistoryRows:(NSArray<MWRow *> *)rows;
@property (nonatomic, readonly) NSUInteger historyRevision;
// The next local page, or nil at the end of the archive.
- (MWRow *)older;
- (void)clear;
@end
