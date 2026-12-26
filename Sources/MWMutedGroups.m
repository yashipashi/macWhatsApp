#import "MWMutedGroups.h"
#import <CommonCrypto/CommonDigest.h>

// Keep local exceptions per account without saving group names or raw IDs.
static NSString *MWGroupKey(NSString *jid) {
    NSData *bytes=[jid dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(bytes.bytes,(CC_LONG)bytes.length,digest);
    return [[NSData dataWithBytes:digest length:sizeof(digest)] base64EncodedStringWithOptions:0];
}

@implementation MWMutedGroups {
    NSUserDefaults *_defaults;
    NSString *_key;
    NSMutableSet *_kept;
    NSArray *_source;
}
- (instancetype)initWithAccount:(NSString *)uid defaults:(NSUserDefaults *)defaults {
    if ((self=[super init])) {
        _defaults=defaults;
        _key=[uid stringByAppendingString:@".MutedGroups"];
        NSDictionary *settings=[defaults dictionaryForKey:_key];
        _enabled=![settings[@"disabled"] boolValue];
        NSArray *kept=settings[@"kept"];
        _kept=[kept isKindOfClass:NSArray.class] ? [NSMutableSet setWithArray:kept] : [NSMutableSet new];
    }
    return self;
}
- (void)save {
    _source=nil;
    [_defaults setObject:@{@"disabled":@(!_enabled),@"kept":_kept.allObjects} forKey:_key];
}
- (void)setEnabled:(BOOL)enabled {
    if (_enabled==enabled) return;
    _enabled=enabled;
    [self save];
}
- (BOOL)keptInChats:(NSString *)jid {
    return _kept.count && jid.length && [_kept containsObject:MWGroupKey(jid)];
}
- (void)setKeptInChats:(BOOL)keep forChat:(NSString *)jid {
    if (!jid.length) return;
    if (keep) [_kept addObject:MWGroupKey(jid)];
    else [_kept removeObject:MWGroupKey(jid)];
    [self save];
}
- (BOOL)includes:(MWRow *)chat {
    return _enabled && [chat[@"kind"] isEqual:@"group"] && ![chat[@"pinned"] boolValue] &&
        ![chat[@"archived"] boolValue] && ![chat[@"locked"] boolValue] &&
        MWMuted(chat) && ![self keptInChats:chat[@"id"]];
}
- (void)partition:(NSArray<MWRow *> *)visible {
    // The store replaces this immutable array only when a chat or filter
    // changes. Typing, scrolling and progress events can reuse the split.
    if (_source==visible && (!_nextExpiry || NSDate.date.timeIntervalSince1970<_nextExpiry)) return;
    _nextExpiry=0;
    _source=visible;
    NSMutableArray *groups=[NSMutableArray new], *chats=[NSMutableArray arrayWithCapacity:visible.count];
    _unread=0;
    _markedUnread=NO;
    for (MWRow *chat in visible) {
        if (![self includes:chat]) { [chats addObject:chat]; continue; }
        [groups addObject:chat];
        NSTimeInterval expiry=[chat[@"muted_until"] doubleValue];
        if (expiry>0 && (!_nextExpiry || expiry<_nextExpiry)) _nextExpiry=expiry;
        _unread+=MAX(0,[chat[@"unread"] integerValue]);
        _markedUnread|=[chat[@"marked_unread"] boolValue];
    }
    _groups=groups.copy;
    _chats=groups.count ? chats.copy : visible;
}
@end
