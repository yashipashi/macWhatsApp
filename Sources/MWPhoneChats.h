#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Read-only snapshot of WhatsApp's iOS ChatStorage.sqlite. Use on one worker queue.
/// Close before the temporary copy of the backup is removed.
@interface MWPhoneChats : NSObject
+ (nullable instancetype)openURL:(NSURL *)url error:(NSError **)error;
/// Number of source records before filtering unsupported or invalid messages.
@property (nonatomic, readonly) NSUInteger messageCount;
/// A phone number from consistent owner JIDs, or an empty string when unavailable.
@property (nonatomic, readonly, copy) NSString *accountPhone;
/// Streams dictionaries in source primary key order. Returning NO cancels the scan.
/// chat/title/id/fromMe/sender/senderName/ts/text/kind/media/name/sourceRow.
/// Timestamps are Unix seconds. Missing strings are empty. sourceRow is a local
/// primary key, never a WhatsApp stanza ID. An attachment path is backup-relative.
- (BOOL)enumerateMessages:(BOOL (^)(NSDictionary *row))block error:(NSError **)error;
- (void)close;
@end

NS_ASSUME_NONNULL_END
