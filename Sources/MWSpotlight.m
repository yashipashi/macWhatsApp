#import "MWSpotlight.h"
#import "MWAppleReader.h"
#import "MWTimeline.h"
#import <CoreSpotlight/CoreSpotlight.h>
#import <CommonCrypto/CommonDigest.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

// A named index still shares an app-wide item namespace. Deleting the parent
// domain recursively clears just our chat copies, including previous accounts.
static NSString *const HistoryDomain=@"macWhatsAppHistory";
static NSString *const HistoryPrefix=@"mw1:";
static NSUInteger const PageSize=256;

// All writers and purges (including replacement jobs) share one serial queue.
// Only one Core Spotlight submission may be outstanding at a time.
static dispatch_queue_t Writer(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        queue=dispatch_queue_create("org.macWhatsApp.history-index",
            dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,QOS_CLASS_UTILITY,0));
    });
    return queue;
}

static NSError *Submit(CSSearchableIndex *index, NSArray *items, NSString *removeDomain) {
    if (!index) return [NSError errorWithDomain:CSIndexErrorDomain code:CSIndexErrorCodeIndexUnavailableError userInfo:nil];
    dispatch_semaphore_t done=dispatch_semaphore_create(0);
    __block NSError *failure;
    void (^completion)(NSError *)=^(NSError *error){ failure=error; dispatch_semaphore_signal(done); };
    if (removeDomain) [index deleteSearchableItemsWithDomainIdentifiers:@[removeDomain] completionHandler:completion];
    else [index indexSearchableItems:items completionHandler:completion];
    if (dispatch_semaphore_wait(done,dispatch_time(DISPATCH_TIME_NOW,30*NSEC_PER_SEC)))
        return [NSError errorWithDomain:NSPOSIXErrorDomain code:ETIMEDOUT userInfo:nil];
    return failure;
}

// Only retry an idempotent removal when the service explicitly rejected it
// as transient. A timeout is ambiguous. Do not journal any new data after it.
static NSError *Remove(CSSearchableIndex *index,NSString *domain) {
    for (NSUInteger attempt=0;;attempt++) {
        NSError *error=Submit(index,nil,domain);
        if (!error || attempt>=2 || ![error.domain isEqual:CSIndexErrorDomain] ||
            (error.code!=CSIndexErrorCodeRemoteConnectionError &&
             error.code!=CSIndexErrorCodeIndexUnavailableError)) return error;
        [NSThread sleepForTimeInterval:attempt ? 2.0 : .5];
    }
}

static NSString *Tag(NSString *value) {
    NSData *data=[value dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes,(CC_LONG)data.length,digest);
    return [[NSData dataWithBytes:digest length:16] base64EncodedStringWithOptions:0];
}

static NSString *String(id value) {
    return [value isKindOfClass:NSString.class] ? value : nil;
}

static BOOL ValidChat(NSString *s) {
    static NSCharacterSet *invalid;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        invalid=[NSCharacterSet characterSetWithCharactersInString:
            @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789+@._:-"].invertedSet;
    });
    return String(s).length && s.length<=256 && [s rangeOfCharacterFromSet:invalid].location==NSNotFound;
}

static BOOL ValidMessageID(NSString *mid,BOOL apple) {
    if (!String(mid).length || mid.length>512 || [mid hasPrefix:@"/"] ||
        [mid rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location!=NSNotFound) return NO;
    if (!apple) return ![mid hasPrefix:@"apple:"] && ![mid hasPrefix:@"linked:"];
    static NSRegularExpression *pattern;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        pattern=[NSRegularExpression regularExpressionWithPattern:@"^apple:[1-9][0-9]{0,18}(:part:[1-9][0-9]{0,8})?$"
                                                          options:0 error:NULL];
    });
    return [pattern numberOfMatchesInString:mid options:0 range:NSMakeRange(0,mid.length)]==1;
}

// A locator contains no message text, names, file URLs or attachment fields.
// The account tag separates concurrent accounts. Base64 is just an encoding.
static NSString *Identifier(NSString *owner,NSString *chat,NSString *primary,NSString *mid,int64_t time,BOOL apple) {
    NSString *parts=[NSString stringWithFormat:@"%@\t%@\t%@\t%@\t%lld\t%d",owner,chat,primary,mid,time,apple?1:0];
    return [HistoryPrefix stringByAppendingString:[[parts dataUsingEncoding:NSUTF8StringEncoding] base64EncodedStringWithOptions:0]];
}

static NSString *Clip(NSString *s,NSUInteger size) {
    if (s.length<=size) return s;
    return [s substringWithRange:[s rangeOfComposedCharacterSequencesForRange:NSMakeRange(0,size)]];
}

static BOOL Private(NSDictionary *row) {
    return [row[@"locked"] boolValue] || [row[@"view_once"] boolValue] ||
        [row[@"deleted"] boolValue] || [row[@"revoked"] boolValue] ||
        [row[@"ephemeral_expiration"] longLongValue]>0 || [row[@"expires_at"] longLongValue]>0 ||
        [row[@"disappearing"] boolValue];
}

static NSString *Body(NSDictionary *content) {
    NSString *kind=String(content[@"kind"]);
    if ([kind isEqual:@"text"]) return String(content[@"text"]);
    static NSDictionary *labels;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        labels=@{@"image":@"Photo",@"audio":@"Audio",@"video":@"Video",@"sticker":@"Sticker",
            @"document":@"Document",@"contact":@"Contact",@"location":@"Location",@"poll":@"Poll",
            @"sticker_pack":@"Sticker pack",@"interactive":@""};
    });
    NSString *label=kind ? labels[kind] : nil;
    if (!label) return nil; // e.g. timer, revocation, phone-only or live location
    if ([kind isEqual:@"audio"] && [content[@"voice_note"] boolValue]) label=@"Voice message";
    NSMutableArray *parts=[NSMutableArray array];
    if (label.length) [parts addObject:label];
    NSString *file=String(content[@"file_name"]).lastPathComponent;
    if (file.length) [parts addObject:file];
    for (NSString *key in @[@"text",@"caption",@"display_name",@"name",@"address",@"question"]) {
        NSString *value=String(content[key]);
        if (value.length && ![value isEqual:file] && ![value hasPrefix:@"/"]) [parts addObject:value];
    }
    if ([kind isEqual:@"poll"] && [content[@"options"] isKindOfClass:NSArray.class])
        for (NSString *option in content[@"options"]) if (String(option).length) [parts addObject:option];
    return [parts componentsJoinedByString:@" · "];
}

static CSSearchableItem *Item(NSDictionary *row, NSDictionary *source, NSString *owner, NSString *domain) {
    NSDictionary *content=row[@"content"];
    BOOL apple=[row[@"apple"] boolValue];
    NSString *mid=row[@"id"];
    int64_t time=[row[@"timestamp"] longLongValue];
    if (![content isKindOfClass:NSDictionary.class] || Private(row) || Private(content) ||
        !ValidMessageID(mid,apple) || time<=0 || time>253402300799LL) return nil;
    NSString *body=Body(content);
    if (!body.length) return nil;
    NSString *name=String(source[@"name"]);
    if (!name.length) name=source[@"chat"];
    NSString *medium=apple ? String(row[@"medium"]) ?: @"Messages" : @"WhatsApp";
    NSString *sender=[row[@"from_me"] boolValue] ? @"You" : String(row[@"sender_name"]);
    CSSearchableItemAttributeSet *a=[[CSSearchableItemAttributeSet alloc] initWithContentType:UTTypeMessage];
    a.title=Clip(name,256);
    a.displayName=a.title;
    a.textContent=Clip(body,65536);
    NSString *summary=Clip(body,240);
    a.contentDescription=sender.length ? [NSString stringWithFormat:@"%@ · %@ · %@",medium,Clip(sender,128),summary] :
        [NSString stringWithFormat:@"%@ · %@",medium,summary];
    a.keywords=@[a.title,medium];
    a.contentCreationDate=[NSDate dateWithTimeIntervalSince1970:time];
    NSString *identifier=Identifier(owner,source[@"chat"],source[@"primary"],mid,time,apple);
    return [[CSSearchableItem alloc] initWithUniqueIdentifier:identifier domainIdentifier:domain attributeSet:a];
}

@interface MWIndexJob : NSObject
@property (atomic) BOOL cancelled;
@property (atomic,copy) BOOL (^authorization)(void);
@property (atomic,copy) MWConversationArchive archive;
@property (atomic,copy) MWSpotlightApple apple;
@property (nonatomic,copy) MWSpotlightUpdate update;
@property CSSearchableIndex *index;
@property NSString *account;
@property BOOL startEmpty;
@property NSError *removalFailure;
- (void)enqueue:(NSArray *)chats replace:(BOOL)replace;
@end

@implementation MWIndexJob {
    // Controller enqueues snapshots under this object's monitor. Only the
    // utility worker touches counters, archive cursors and the batch.
    NSMutableDictionary *_pending;
    NSMutableOrderedSet *_order;
    BOOL _scheduled, _failed;
    NSString *_owner;
    NSNumber *_session;
    NSUInteger _indexed, _completed, _total;
    NSTimeInterval _reported;
    NSMutableArray *_batch;
    NSMutableDictionary *_edges;
    NSUInteger _textSize;
}

- (BOOL)allowed {
    BOOL (^check)(void)=self.authorization;
    return !self.cancelled && (!check || check());
}

- (void)report:(BOOL)done failed:(BOOL)failed {
    if (self.cancelled) return;
    NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
    if (!done && now-_reported<.35) return;
    _reported=now;
    NSMutableDictionary *progress=[@{@"indexed":@(_indexed),@"chats":@(_completed),@"total":@(_total),
                              @"failed":@(failed),@"done":@(done)} mutableCopy];
    if (_removalFailure) progress[@"removalFailure"]=_removalFailure;
    dispatch_async(dispatch_get_main_queue(),^{
        if (!self.cancelled && self.update) self.update(progress);
    });
}

- (BOOL)flush {
    if (!_batch.count) return YES;
    if (![self allowed] || Submit(_index,_batch.copy,nil)) return NO;
    _indexed+=_batch.count;
    [_batch removeAllObjects];
    _textSize=0;
    [self report:NO failed:NO];
    return YES;
}

- (BOOL)addMessage:(NSDictionary *)row source:(NSDictionary *)source domain:(NSString *)domain {
    CSSearchableItem *item=Item(row,source,_owner,domain);
    if (!item) return YES;
    [_batch addObject:item];
    _textSize+=item.attributeSet.textContent.length;
    return (_batch.count<PageSize && _textSize<256*1024) || [self flush];
}

// Traverse in chronological order so historical disappearing timers also
// apply across page boundaries after a conversation's current timer is off.
- (BOOL)scan:(NSDictionary *)source domain:(NSString *)domain apple:(MWAppleHistory *)apple edge:(NSDictionary *)edge {
    NSString *chat=source[@"chat"];
    NSDictionary *cursor=nil;
    int64_t last=[edge[@"time"] longLongValue];
    BOOL disappearing=[edge[@"timed"] boolValue], beforeSecond=disappearing;
    for (;;) @autoreleasepool {
        if (![self allowed]) return NO;
        int64_t at=cursor ? [cursor[@"timestamp"] longLongValue] : last;
        NSDictionary *page;
        if (apple) page=[apple pageAt:at older:NO cursor:cursor limit:PageSize error:NULL];
        else {
            NSMutableDictionary *request=[@{@"op":@"historyPage",@"account":_account,@"session":_session,
                @"chat":chat,@"limit":@(PageSize),@"at":@(at),@"older":@NO,@"search":@YES} mutableCopy];
            if (cursor) request[@"cursor"]=cursor[@"id"];
            page=self.archive(request);
        }
        NSArray *rows=page[@"messages"];
        if (page[@"error"] || ![rows isKindOfClass:NSArray.class] || rows.count>PageSize ||
            ![page[@"more"] isKindOfClass:NSNumber.class] || (!rows.count && [page[@"more"] boolValue])) return NO;
        int64_t prior=at;
        for (NSDictionary *row in rows) {
            if (self.cancelled || ![row isKindOfClass:NSDictionary.class] || ![row[@"chat"] isEqual:chat] ||
                [row[@"apple"] boolValue]!=(apple!=nil) ||
                [row[@"id"] isEqual:cursor[@"id"]] || ![row[@"timestamp"] isKindOfClass:NSNumber.class]) return NO;
            int64_t time=[row[@"timestamp"] longLongValue];
            if (time<prior) return NO;
            prior=time;
            if (time>last) { last=time; beforeSecond=disappearing; }
            NSDictionary *content=row[@"content"];
            if (![content isKindOfClass:NSDictionary.class]) continue;
            if (!apple && [content[@"kind"] isEqual:@"disappearing_timer"]) {
                disappearing=[content[@"seconds"] longLongValue]>0;
                continue;
            }
            if (disappearing || Private(row) || Private(content)) continue;
            if (apple && [row[@"appleParts"] count]) {
                for (NSDictionary *part in MWExpandTimeline(@[row]))
                    if (![self addMessage:part source:source domain:domain]) return NO;
            } else if (![self addMessage:row source:source domain:domain]) return NO;
        }
        if (![page[@"more"] boolValue]) {
            // Replay the final second (including timer changes) on append.
            if (!apple) _edges[chat]=@{@"time":@(last),@"timed":@(beforeSecond)};
            return YES;
        }
        cursor=rows.lastObject;
        if (!String(cursor[@"id"]).length) return NO;
        @synchronized (self) {
            // Let a busy chat finish. Restarting its initial scan on every
            // new message could prevent it reaching the newest page.
            NSDictionary *next=_pending[chat];
            if ([next[@"remove"] boolValue] || (next && Private(next))) return YES;
        }
    }
}

- (BOOL)process:(NSDictionary *)source refresh:(BOOL)refresh {
    NSString *chat=source[@"chat"], *primary=source[@"primary"];
    NSString *domain=[NSString stringWithFormat:@"%@.%@.%@",HistoryDomain,_owner,Tag(chat)];
    BOOL remove=[source[@"remove"] boolValue] || Private(source) || [chat isEqual:@"status@broadcast"];
    if (!remove && !ValidChat(primary)) return NO;
    NSDictionary *edge=_edges[chat];
    int64_t since=[source[@"since"] longLongValue];
    if (refresh && !remove && edge && since>0 && since>=[edge[@"time"] longLongValue])
        return [self flush] && [self scan:source domain:domain apple:nil edge:edge];
    [_edges removeObjectForKey:chat];
    if (refresh) {
        // Never replay a queued item from a stale page after deleting its domain.
        NSIndexSet *stale=[_batch indexesOfObjectsPassingTest:^BOOL(CSSearchableItem *item,NSUInteger idx,BOOL *stop){
            return [item.domainIdentifier isEqual:domain];
        }];
        [_batch removeObjectsAtIndexes:stale];
        if (Remove(_index,domain)) return NO;
    }
    if (remove) return YES;
    if (![self scan:source domain:domain apple:nil edge:nil]) return NO;
    @synchronized (self) {
        NSDictionary *next=_pending[chat];
        if ([next[@"remove"] boolValue] || (next && Private(next))) return YES;
    }
    MWSpotlightApple provider=self.apple;
    if (provider && [primary isEqual:chat]) {
        if (![self allowed]) return NO;
        MWAppleHistory *apple=provider(chat);
        if (apple && ![self scan:source domain:domain apple:apple edge:nil]) return NO;
    }
    return YES;
}

- (BOOL)drain:(BOOL)replace {
    if (self.cancelled) return NO;
    if (replace && !_startEmpty) {
        _removalFailure=Remove(_index,HistoryDomain);
        if (_removalFailure || self.cancelled) return NO;
    }
    if (!_account.length || !self.archive || ![self allowed]) return NO;
    _owner=Tag(_account);
    if (replace) _edges=[NSMutableDictionary dictionary];
    _indexed=_completed=_reported=_textSize=0;
    _batch=[NSMutableArray array];
    @synchronized (self) { _total=_order.count; }
    [self report:NO failed:NO];
    if (_total) {
        NSDictionary *begin=self.archive(@{@"op":@"begin",@"account":_account});
        if (begin[@"error"] || ![begin[@"session"] isKindOfClass:NSNumber.class] ||
            (_session && ![_session isEqual:begin[@"session"]])) return NO;
        _session=begin[@"session"];
    }
    for (;;) @autoreleasepool {
        if (![self allowed]) return NO;
        NSDictionary *next;
        @synchronized (self) {
            NSString *key=_order.firstObject;
            if (!key) break;
            _total=MAX(_total,_completed+_order.count);
            next=_pending[key];
            [_order removeObjectAtIndex:0];
            [_pending removeObjectForKey:key];
        }
        if (![self process:next refresh:[next[@"refresh"] boolValue]]) return NO;
        _completed++;
        [self report:NO failed:NO];
    }
    return [self flush] && [self allowed];
}

- (void)enqueue:(NSArray *)chats replace:(BOOL)replace {
    @synchronized (self) {
        if (self.cancelled || _failed) return;
        if (!_pending) {
            _pending=[NSMutableDictionary dictionary];
            _order=[NSMutableOrderedSet orderedSet];
        }
        for (NSDictionary *entry in chats) {
            NSString *chat=entry[@"chat"];
            if (!ValidChat(chat)) continue;
            NSMutableDictionary *snapshot=entry.mutableCopy;
            NSDictionary *previous=_pending[chat];
            snapshot[@"refresh"]=previous[@"refresh"] ?: @(!replace);
            if (previous) {
                // A partial update must never replace a pending full scan.
                int64_t earliest=MIN([previous[@"since"] longLongValue],[snapshot[@"since"] longLongValue]);
                snapshot[@"since"]=@(earliest);
            }
            if (!snapshot[@"primary"]) snapshot[@"primary"]=chat;
            _pending[chat]=snapshot.copy;
            [_order removeObject:chat];
            if (replace) [_order addObject:chat];
            else [_order insertObject:chat atIndex:0]; // coalesce and prioritize changed chats
        }
        if (_scheduled) return;
        _scheduled=YES;
    }
    dispatch_async(Writer(),^{
        BOOL full=replace;
        for (;;) @autoreleasepool {
            BOOL ok=[self drain:full];
            self->_batch=nil;
            if (self.cancelled) return;
            if (!ok) {
                // A stale session, failed permission check or interrupted
                // scan cannot leave a partially refreshed privacy snapshot.
                if (!self.removalFailure) self.removalFailure=Remove(self.index,HistoryDomain);
                self->_indexed=0;
            }
            [self report:YES failed:!ok];
            @synchronized (self) {
                self->_failed=!ok;
                if (!ok || !self->_pending.count) { self->_scheduled=NO; return; }
                full=NO; // a refresh arrived while the last batch was committing
            }
        }
    });
}
@end

@implementation MWSpotlight {
    CSSearchableIndex *_index;
    MWIndexJob *_job;
    BOOL _empty;
    NSMutableArray *_removalCallbacks;
    BOOL (^_authorization)(void);
}

+ (BOOL)isAvailable { return CSSearchableIndex.isIndexingAvailable; }
- (instancetype)initWithIndex:(CSSearchableIndex *)index {
    if ((self=[super init])) _index=index;
    return self;
}
- (instancetype)init {
    return [self initWithIndex:[[CSSearchableIndex alloc] initWithName:@"org.macWhatsApp.history"]];
}

- (void)setAuthorization:(BOOL (^)(void))check {
    _authorization=[check copy];
    _job.authorization=check;
}
- (void)replaceAccount:(NSString *)account chats:(NSArray *)chats archive:(MWConversationArchive)archive
                 apple:(MWSpotlightApple)apple update:(MWSpotlightUpdate)update {
    if (_removalCallbacks) return; // caller must wait for acknowledgement
    _job.cancelled=YES;
    MWIndexJob *job=_job=[MWIndexJob new];
    job.startEmpty=_empty;
    _empty=NO;
    job.account=account.copy;
    job.index=_index;
    job.archive=archive;
    job.apple=apple;
    job.authorization=_authorization;
    job.update=update;
    [job enqueue:chats replace:YES];
}
- (void)refreshChats:(NSArray *)chats {
    if (chats.count) [_job enqueue:chats replace:NO];
}
- (void)refreshChats:(NSArray *)chats archive:(MWConversationArchive)archive apple:(MWSpotlightApple)apple {
    _job.archive=archive;
    _job.apple=apple;
    [self refreshChats:chats];
}
- (void)dealloc { _job.cancelled=YES; }
- (void)cancel {
    _job.cancelled=YES;
    _job=nil;
    _authorization=nil;
}
- (void)purge:(void (^)(NSError *))completion {
    [self cancel];
    if (_removalCallbacks) {
        [_removalCallbacks addObject:[completion copy]];
        return;
    }
    _removalCallbacks=[NSMutableArray arrayWithObject:[completion copy]];
    dispatch_async(Writer(),^{
        NSError *error=Remove(self->_index,HistoryDomain);
        dispatch_async(dispatch_get_main_queue(),^{
            self->_empty=error==nil;
            NSArray *callbacks=self->_removalCallbacks;
            self->_removalCallbacks=nil;
            for (void (^callback)(NSError *) in callbacks) callback(error);
        });
    });
}

+ (NSDictionary *)decodeIdentifier:(NSString *)identifier account:(NSString *)account {
    if (!String(account).length || !String(identifier).length || identifier.length>4096 ||
        ![identifier hasPrefix:HistoryPrefix]) return nil;
    NSData *data=[[NSData alloc] initWithBase64EncodedString:[identifier substringFromIndex:HistoryPrefix.length] options:0];
    if (!data) return nil;
    NSString *value=[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    NSArray<NSString *> *fields=[value componentsSeparatedByString:@"\t"];
    if (fields.count!=6 || ![fields[0] isEqual:Tag(account)] ||
        !ValidChat(fields[1]) || !ValidChat(fields[2])) return nil;
    int64_t time=fields[4].longLongValue;
    BOOL apple=[fields[5] isEqual:@"1"];
    if (time<=0 || time>253402300799LL || !ValidMessageID(fields[3],apple) ||
        (apple && ![fields[1] isEqual:fields[2]]) ||
        ![identifier isEqual:Identifier(fields[0],fields[1],fields[2],fields[3],time,apple)]) return nil;
    return @{@"chat":fields[1],@"primary":fields[2],@"id":fields[3],@"timestamp":@(time),@"apple":@(apple)};
}
@end
