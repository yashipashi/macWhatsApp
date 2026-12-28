#import <Foundation/Foundation.h>

// One in-memory session per linked WhatsApp identity. Nothing here is handed
// back to the message store, exports, Spotlight, or the WhatsApp transport.
BOOL MWVoiceChatAllowed(NSDictionary *chat, NSArray *blocked);
BOOL MWVoiceNoteAllowed(NSDictionary *row, NSDictionary *chats, NSArray *blocked, NSString *selection);
NSArray *MWVoiceContextSamples(NSDictionary *note, NSArray *neighbors, NSDictionary *chats,
                               NSArray *blocked, NSString *selection);

@interface MWVoiceSession : NSObject
@property (readonly, copy) NSString *owner;
@property (copy) NSArray *(^visible)(void);
@property (copy) NSArray *(^languageContext)(NSDictionary *note);
@property (copy) void (^changed)(void);
- (instancetype)initWithUID:(NSString *)uid owner:(NSString *)owner directory:(NSString *)directory;
- (void)schedule;
- (void)cancel;
- (void)localPreferencesChanged;
- (void)retry:(NSDictionary *)message;
- (void)retryOnDevice:(NSDictionary *)message locale:(NSString *)locale;
- (void)retryOnDevice:(NSDictionary *)message useWhisper:(BOOL)whisper;
- (NSArray *)decorate:(NSArray *)rows chats:(NSDictionary *)chats blocked:(NSArray *)blocked selection:(NSString *)selection;
@end
