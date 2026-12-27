#import "MWLinkedChats.h"
#import <CommonCrypto/CommonDigest.h>

// These edges change a local view only. Never rewrite a chat, redirect a send,
// or follow an edge transitively. A manually linked number can be reassigned.
NSString *MWLinkKey(NSString *uid) { return [uid stringByAppendingString:@".WhatsAppHistoryLinks"]; }
NSString *MWLinkID(NSString *owner, NSString *chat) {
    NSData *data=[[NSString stringWithFormat:@"wa-history/%@/%@",owner,chat] dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes,(CC_LONG)data.length,digest);
    return [[NSData dataWithBytes:digest length:sizeof(digest)] base64EncodedStringWithOptions:0];
}
static BOOL Eligible(MWStore *store, NSString *jid) {
    return ([jid hasSuffix:@"@s.whatsapp.net"] || [jid hasSuffix:@"@lid"]) &&
        [store visible:jid] && [store.chats[jid][@"kind"] isEqual:@"direct"] &&
        ![store.chats[jid][@"locked"] boolValue] && ![store.me[@"id"] isEqual:jid] &&
        ![store.me[@"lid"] isEqual:jid];
}
static NSString *Label(MWStore *store, NSString *jid) {
    NSString *name=MWName(store.chats[jid]), *number=[store phoneForDirectChat:jid];
    if (!number.length) return [name stringByAppendingString:@"  ·  Number unavailable"];
    NSString *phone=[@"+" stringByAppendingString:number];
    if ([name isEqual:phone] || [name isEqual:number]) return phone;
    return [NSString stringWithFormat:@"%@  ·  \u2066%@\u2069",name,phone];
}

// Build 23 stored explicit inclusions as an array. New choices can also
// veto an automatic match. Never persist Contacts suggestions as decisions.
NSDictionary *MWLinkDecisions(id value) {
    if ([value isKindOfClass:NSDictionary.class]) return value;
    NSMutableDictionary *choices=[NSMutableDictionary dictionary];
    if ([value isKindOfClass:NSArray.class])
        for (NSString *item in value) choices[item]=@YES;
    return choices.copy;
}

@implementation MWApp (LinkedChats)
- (BOOL)canLinkChat:(NSString *)chat {
    return !_demo && !_locked && _cover.hidden && _active.uid.length && [_store.me[@"id"] length] && Eligible(_store,chat);
}
- (NSDictionary *)whatsAppCandidatesForChat:(NSString *)primary {
    if (![self canLinkChat:primary]) return @{};
    NSMutableDictionary *chats=[NSMutableDictionary dictionary];
    for (NSString *jid in _store.chats) {
        if ([jid isEqual:primary] || !Eligible(_store,jid)) continue;
        chats[jid]=@{@"phone":[_store phoneForDirectChat:jid] ?: @"", @"name":MWName(_store.chats[jid]),
                     @"savedName":[_store savedNameForDirectChat:jid] ?: @""};
    }
    return chats.copy;
}
- (NSArray<NSString *> *)linkedWhatsAppChats:(NSString *)jid {
    if (![self canLinkChat:jid]) return @[];
    NSString *owner=_store.me[@"id"];
    NSArray *matched=[self matchedWhatsAppChats:jid] ?: @[];
    // Resolve opaque manual decisions once per roster or selection. Always
    // recheck visibility even after a lock that didn't change a chat's name.
    NSDictionary *cache=_linkedChatCache;
    if (![cache[@"chat"] isEqual:jid] || ![cache[@"uid"] isEqual:_active.uid] ||
        ![cache[@"owner"] isEqual:owner] || ![cache[@"matched"] isEqual:matched] ||
        [cache[@"revision"] unsignedIntegerValue]!=_store.nameRevision ||
        [cache[@"count"] unsignedIntegerValue]!=_store.chats.count) {
        NSDictionary *choices=MWLinkDecisions([Prefs dictionaryForKey:MWLinkKey(_active.uid)][MWLinkID(owner,jid)]);
        NSMutableSet *ids=[NSMutableSet setWithArray:matched];
        if (choices.count) for (NSString *other in _store.chats) {
            NSNumber *include=choices[MWLinkID(owner,other)];
            if (include.boolValue) [ids addObject:other];
            else if (include) [ids removeObject:other];
        }
        [ids removeObject:jid];
        _linkedChatCache=cache=@{@"uid":_active.uid,@"owner":owner,@"chat":jid,@"revision":@(_store.nameRevision),
            @"count":@(_store.chats.count),@"matched":matched,@"ids":[ids.allObjects sortedArrayUsingSelector:@selector(compare:)]};
    }
    NSMutableArray *visible=[NSMutableArray array];
    for (NSString *other in cache[@"ids"]) if (Eligible(_store,other)) [visible addObject:other];
    return visible.copy;
}
- (void)recordLinkedChatChoices:(NSArray *)chosen previous:(NSArray *)previous forChat:(NSString *)primary {
    if (![self canLinkChat:primary]) return;
    NSSet *selected=[NSSet setWithArray:chosen], *before=[NSSet setWithArray:previous];
    NSMutableSet *changed=selected.mutableCopy;
    [changed unionSet:before];
    NSString *owner=_store.me[@"id"];
    NSString *key=MWLinkKey(_active.uid), *identity=MWLinkID(owner,primary);
    NSMutableDictionary *links=[[Prefs dictionaryForKey:key] mutableCopy] ?: [NSMutableDictionary dictionary];
    NSMutableDictionary *choices=MWLinkDecisions(links[identity]).mutableCopy;
    for (NSString *jid in changed) {
        BOOL include=[selected containsObject:jid];
        if ([jid isEqual:primary] || !Eligible(_store,jid) || include==[before containsObject:jid]) continue;
        // An explicit unlink still applies when Contacts or automatic
        // matching comes back later, even for a formerly manual link.
        choices[MWLinkID(owner,jid)]=@(include);
    }
    if (choices.count) links[identity]=choices.copy;
    else [links removeObjectForKey:identity];
    if (links.count) [Prefs setObject:links forKey:key]; else [Prefs removeObjectForKey:key];
    _linkedChatCache=nil;
}
- (NSDictionary *)whatsAppPickerForChat:(NSString *)primary matches:(NSDictionary *)matches {
    if (![self canLinkChat:primary]) return nil;
    NSMutableDictionary *labels=[NSMutableDictionary dictionary];
    for (NSString *other in _store.chats)
        if (![other isEqual:primary] && Eligible(_store,other)) labels[other]=Label(_store,other);
    return @{@"labels":labels.copy,@"title":Label(_store,primary),
             @"included":[self linkedWhatsAppChats:primary],@"matched":matches[@"matched"] ?: @[],
             @"suggested":matches[@"suggested"] ?: @[]};
}
@end
