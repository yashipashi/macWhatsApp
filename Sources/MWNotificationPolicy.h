#import <Foundation/Foundation.h>

// The worker timestamps incoming messages in whole Unix seconds. Match
// ZapFast's notification cutoff so reconnecting cannot replay old alerts.
static inline BOOL MWRecentNotification(NSDictionary *chat, NSDictionary *message, long long now) {
    if (!chat || [chat[@"archived"] boolValue] || [chat[@"locked"] boolValue]) return NO;
    long long when = [message[@"timestamp"] longLongValue];
    return when > 0 && now - when <= 60;
}
