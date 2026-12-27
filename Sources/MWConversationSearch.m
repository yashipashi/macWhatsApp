#import "MWConversationSearch.h"
#import "MWAppleReader.h"
#import "MWDocumentSearch.h"
#import "MWTimeline.h"

static NSString *StringValue(id value) {
    return [value isKindOfClass:NSString.class] ? value : nil;
}

// Fold only for comparison. The snippet retains the original spelling and
// never cuts through an emoji or a combining character sequence.
static NSString *SingleLine(NSString *value) {
    if (!value.length) return @"";
    static NSRegularExpression *spaces;
    static dispatch_once_t once;
    dispatch_once(&once,^{ spaces=[NSRegularExpression regularExpressionWithPattern:@"\\s+" options:0 error:NULL]; });
    return [[spaces stringByReplacingMatchesInString:value options:0 range:NSMakeRange(0,value.length) withTemplate:@" "]
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

static NSString *Match(id value, NSString *query) {
    NSString *s=StringValue(value);
    if (!s.length) return nil;
    NSStringCompareOptions options=NSCaseInsensitiveSearch|NSDiacriticInsensitiveSearch|NSWidthInsensitiveSearch;
    NSRange match=[s rangeOfString:query options:options];
    if (match.location==NSNotFound && [query containsString:@" "]) {
        s=SingleLine(s);
        match=[s rangeOfString:query options:options];
    }
    if (!match.length || match.location==NSNotFound) return nil;
    NSUInteger start=match.location>56 ? match.location-56 : 0;
    NSRange span=[s rangeOfComposedCharacterSequencesForRange:NSMakeRange(start,MIN(s.length-start,176))];
    return [NSString stringWithFormat:@"%@%@%@",span.location?@"…":@"",SingleLine([s substringWithRange:span]),NSMaxRange(span)<s.length?@"…":@""];
}

static NSString *FileName(NSDictionary *content) {
    NSString *name=StringValue(content[@"file_name"]) ?: StringValue(content[@"fileName"]);
    if (!name.length && [content[@"media"] isKindOfClass:NSDictionary.class])
        name=StringValue(content[@"media"][@"file_name"]);
    return name.lastPathComponent;
}

// Search user-visible fields only. Never stringify an entire record: that
// would index local filesystem paths, download identifiers or quoted data.
static NSString *MetadataMatch(NSDictionary *message, NSString *query) {
    NSDictionary *c=message[@"content"];
    NSString *hit=Match(c[@"text"],query) ?: Match(c[@"caption"],query) ?: Match(FileName(c),query);
    if (hit) return hit;
    if ([c[@"kind"] isEqual:@"text"] && ![c[@"preview"] isKindOfClass:NSDictionary.class]) return nil;
    for (NSString *key in @[@"question",@"display_name",@"name",@"address",@"what",@"publisher",@"url"]) {
        hit=Match(c[key],query);
        if (hit) return hit;
    }
    if ([c[@"options"] isKindOfClass:NSArray.class]) for (id option in c[@"options"]) {
        hit=Match(option,query);
        if (hit) return hit;
    }
    if ([c[@"preview"] isKindOfClass:NSDictionary.class]) for (NSString *key in @[@"url",@"title",@"description"]) {
        hit=Match(c[@"preview"][key],query);
        if (hit) return hit;
    }
    NSString *kind=c[@"kind"];
    if ([kind isEqual:@"image"]) return Match(@"Photo",query) ?: Match(@"Image",query);
    if ([kind isEqual:@"audio"] && [c[@"voice_note"] boolValue]) return Match(@"Voice message",query) ?: Match(@"Audio",query);
    if ([@[@"audio",@"video",@"document",@"sticker",@"location",@"contact",@"poll"] containsObject:kind])
        return Match([kind capitalizedString],query);
    return nil;
}

static NSDictionary *SearchHit(NSDictionary *message, NSString *snippet, BOOL inside) {
    NSDictionary *content=message[@"content"];
    BOOL apple=[message[@"apple"] boolValue];
    NSMutableDictionary *hit=[@{@"id":message[@"id"],@"chat":message[@"chat"],@"timestamp":message[@"timestamp"],
        @"apple":@(apple),@"medium":apple ? StringValue(message[@"medium"]) ?: @"Messages" : @"WhatsApp",
        @"from_me":@([message[@"from_me"] boolValue]),@"sender":StringValue(message[@"sender"]) ?: @"",
        @"kind":StringValue(content[@"kind"]) ?: @"text",@"inside":@(inside),@"snippet":snippet} mutableCopy];
    NSString *fileName=FileName(content);
    if (fileName.length) hit[@"fileName"]=fileName;
    if (StringValue(message[@"sender_name"])) hit[@"sender_name"]=message[@"sender_name"];
    return hit.copy;
}

// Each source holds at most one page. Its oldest raw record is the exclusive
// cursor for the next seek, even when several records share one second.
@interface MWSearchSource : NSObject
@property NSString *chat;
@property MWAppleHistory *apple;
@property NSArray<NSDictionary *> *rows;
@property NSDictionary *cursor;
@property NSUInteger remaining;
@property BOOL exhausted;
@end
@implementation MWSearchSource
@end

@interface MWSearchRun : NSObject
@property (atomic) BOOL cancelled;
@property (nonatomic, copy) MWConversationSearchUpdate update;
@property NSString *account, *query;
@property NSArray<NSString *> *chats;
@property MWAppleHistory *apple;
@property (copy) MWConversationArchive archive;
@property (copy) MWConversationRoster roster;
@property (copy) MWConversationApple appleForChat;
- (void)search:(NSArray *)fixture;
@end

@implementation MWSearchRun {
    NSNumber *_session;
    NSMutableArray *_batch, *_documents;
    NSUInteger _checked, _scannedDocuments, _unavailable, _chatsDone;
    NSDictionary<NSString *,NSDictionary *> *_descriptors;
    BOOL _deliveredHits;
    NSTimeInterval _lastDelivery;
    dispatch_semaphore_t _deliverySlots;
}

// Backpressure bounds the queued UI work even when a very broad query
// matches every row. Cancelled generations cannot reach the view.
- (void)deliverDone:(BOOL)done failed:(BOOL)failed {
    if (self.cancelled) return;
    NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
    if (!done && _batch.count<96 && (_deliveredHits || !_batch.count) && now-_lastDelivery<.12) return;
    while (dispatch_semaphore_wait(_deliverySlots,dispatch_time(DISPATCH_TIME_NOW,50*NSEC_PER_MSEC))) {
        if (self.cancelled) return;
    }
    _lastDelivery=now;
    NSArray *hits=failed ? @[] : _batch.copy;
    if (hits.count) _deliveredHits=YES;
    [_batch removeAllObjects];
    NSDictionary *progress=@{@"checked":@(_checked),@"documents":@(_documents.count),@"chats":@(_chatsDone),@"totalChats":@(_descriptors.count),
        @"scannedDocuments":@(_scannedDocuments),@"unavailable":@(_unavailable),@"done":@(done),@"failed":@(failed)};
    dispatch_async(dispatch_get_main_queue(),^{
        if (!self.cancelled && self.update) self.update(hits,progress);
        if (done) self.update=nil;
        dispatch_semaphore_signal(self->_deliverySlots);
    });
}

- (BOOL)fill:(MWSearchSource *)source {
    if (source.remaining || source.exhausted) return YES;
    const NSUInteger limit=192;
    NSDictionary *cursor=source.cursor;
    int64_t at=cursor ? [cursor[@"timestamp"] longLongValue] : INT64_MAX;
    NSDictionary *result=nil;
    if (source.apple) {
        result=[source.apple pageAt:at older:YES cursor:cursor limit:limit error:NULL];
    } else {
        NSMutableDictionary *request=[@{@"op":@"historyPage",@"account":_account,@"session":_session,
            @"chat":source.chat,@"older":@YES,@"at":@(at),@"limit":@(limit),@"search":@YES} mutableCopy];
        if (cursor) request[@"cursor"]=cursor[@"id"];
        result=_archive(request);
    }
    NSArray *page=result[@"messages"];
    if (result[@"error"] || ![page isKindOfClass:NSArray.class] || page.count>limit ||
        ![result[@"more"] isKindOfClass:NSNumber.class] || (!page.count && [result[@"more"] boolValue])) return NO;
    int64_t prior=0;
    for (NSDictionary *m in page) {
        if (![m isKindOfClass:NSDictionary.class] || ![m[@"chat"] isEqual:source.chat] ||
            ![StringValue(m[@"id"]) length] || [m[@"apple"] boolValue]!=(source.apple!=nil) ||
            ![m[@"timestamp"] isKindOfClass:NSNumber.class] || [m[@"id"] isEqual:cursor[@"id"]]) return NO;
        int64_t time=[m[@"timestamp"] longLongValue];
        if (time<=0 || time<prior || time>at) return NO;
        prior=time;
    }
    source.rows=page;
    source.remaining=page.count;
    source.exhausted=![result[@"more"] boolValue];
    source.cursor=page.firstObject;
    return YES;
}

- (void)addMatch:(NSDictionary *)message snippet:(NSString *)snippet inside:(BOOL)inside {
    NSDictionary *hit=SearchHit(message,snippet,inside);
    if (_descriptors) {
        // Each Apple row belongs to the chat that approved its handle. A
        // WhatsApp hit instead opens the primary chat at its original number.
        NSString *jid=hit[@"chat"];
        NSString *primary=[hit[@"apple"] boolValue] ? jid : _descriptors[jid][@"primary"];
        NSMutableDictionary *named=hit.mutableCopy;
        named[@"primary"]=primary;
        named[@"name"]=_descriptors[primary][@"name"] ?: primary;
        hit=named.copy;
    }
    [_batch addObject:hit];
}

- (void)checkBubble:(NSDictionary *)message {
    NSDictionary *content=message[@"content"];
    if (![content isKindOfClass:NSDictionary.class] || [message[@"view_once"] boolValue] ||
        [content[@"view_once"] boolValue] || [content[@"kind"] isEqual:@"revoked"] || [message[@"deleted"] boolValue]) return;
    _checked++;
    NSString *snippet=MetadataMatch(message,_query);
    if (snippet) [self addMatch:message snippet:snippet inside:NO];
    if ([content[@"kind"] isEqual:@"document"] && !snippet) {
        // Retain only descriptors required to extract this document and jump
        // back to this exact bubble, never its poster, quote, or reactions.
        NSMutableDictionary *document=[@{@"id":message[@"id"],@"chat":message[@"chat"],
            @"timestamp":message[@"timestamp"],@"content":content} mutableCopy];
        for (NSString *key in @[@"apple",@"medium",@"sender",@"sender_name",@"from_me"])
            if (message[key]) document[key]=message[key];
        [_documents addObject:document.copy];
    } else if ([message[@"appleUnavailable"] boolValue] && [StringValue(message[@"appleCopyText"]) hasPrefix:@"[Attachment"]) {
        _unavailable++;
    }
    if (_batch.count>=96 || !(_checked%128) || (!_deliveredHits && _batch.count)) [self deliverDone:NO failed:NO];
}

- (void)checkMessage:(NSDictionary *)m {
    if ([m[@"apple"] boolValue] && [m[@"appleParts"] count]) {
        for (NSDictionary *part in MWExpandTimeline(@[m]).reverseObjectEnumerator) [self checkBubble:part];
    } else [self checkBubble:m];
}

- (BOOL)scanChats:(NSArray<NSString *> *)chats {
    NSMutableArray<MWSearchSource *> *sources=[NSMutableArray array];
    for (NSString *jid in chats) {
        MWSearchSource *source=[MWSearchSource new];
        source.chat=jid;
        [sources addObject:source];
    }
    for (NSString *jid in chats) {
        MWAppleHistory *apple=_appleForChat ? _appleForChat(jid) : ([jid isEqual:_chats.firstObject] ? _apple : nil);
        if (apple) {
            MWSearchSource *messages=[MWSearchSource new];
            messages.chat=jid;
            messages.apple=apple;
            [sources addObject:messages];
        }
    }
    while (!self.cancelled) @autoreleasepool {
        MWSearchSource *winner=nil;
        int64_t newest=0;
        // Reverse the transcript tie order when traversing newest first.
        for (MWSearchSource *source in sources) {
            if (self.cancelled || ![self fill:source]) return NO;
            if (!source.remaining) continue;
            int64_t time=[source.rows[source.remaining-1][@"timestamp"] longLongValue];
            if (time>=newest) { newest=time; winner=source; }
        }
        if (!winner) return YES;
        NSUInteger index=winner.remaining-1;
        [self checkMessage:winner.rows[index]];
        winner.remaining=index;
        if (!index) winner.rows=nil;
    }
    return NO;
}

- (BOOL)resolveRoster {
    NSArray *rows=_roster(^BOOL{ return self.cancelled; });
    if (!rows || self.cancelled) return NO;
    NSMutableDictionary *descriptors=[NSMutableDictionary dictionary];
    NSMutableArray *chats=[NSMutableArray array];
    for (NSDictionary *row in rows) {
        NSString *jid=StringValue(row[@"chat"]);
        if (!jid.length || ![StringValue(row[@"primary"]) length] || descriptors[jid]) return NO;
        descriptors[jid]=row;
        [chats addObject:jid];
    }
    for (NSDictionary *row in rows) if (!descriptors[row[@"primary"]]) return NO;
    _chats=chats.copy;
    _descriptors=descriptors.copy;
    return YES;
}

- (BOOL)scanHistory {
    if (!_archive || !_account.length) return NO;
    _session=_archive(@{@"op":@"begin",@"account":_account})[@"session"];
    if (![_session isKindOfClass:NSNumber.class]) return NO;
    if (!_roster) return _chats.firstObject.length && [self scanChats:_chats];
    // Merge the sources of one conversation at a time. Loading one page
    // from every account-wide source up front could hold the whole archive.
    NSMutableDictionary<NSString *, NSMutableArray *> *groups=[NSMutableDictionary dictionary];
    for (NSString *jid in _chats) {
        NSString *primary=_descriptors[jid][@"primary"];
        if (!groups[primary]) groups[primary]=[NSMutableArray array];
        [groups[primary] addObject:jid];
    }
    for (NSString *jid in _chats) @autoreleasepool {
        NSString *primary=_descriptors[jid][@"primary"];
        NSArray *group=groups[primary];
        if (!group) continue;
        if (self.cancelled || ![self scanChats:group]) return NO;
        _chatsDone+=group.count;
        [groups removeObjectForKey:primary];
        [self deliverDone:NO failed:NO];
    }
    return YES;
}

- (void)search:(NSArray *)fixture {
    if (self.cancelled) return;
    _batch=[NSMutableArray array];
    _documents=[NSMutableArray array];
    _deliverySlots=dispatch_semaphore_create(2);
    _lastDelivery=NSProcessInfo.processInfo.systemUptime;
    if (!_query.length) { [self deliverDone:YES failed:NO]; return; }
    if (_roster && ![self resolveRoster]) { [self deliverDone:YES failed:YES]; return; }
    if (fixture) {
        for (NSDictionary *m in fixture.reverseObjectEnumerator) @autoreleasepool {
            if (self.cancelled) return;
            if (![_chats containsObject:m[@"chat"]] || ![StringValue(m[@"id"]) length] || !m[@"timestamp"]) continue;
            [self checkMessage:m];
        }
    } else if (![self scanHistory]) {
        [self deliverDone:YES failed:YES];
        return;
    }
    // Show fast hits before touching any local document. Cancellation is
    // checked here and inside long-running extraction (e.g. between PDF pages).
    _lastDelivery=0;
    for (NSDictionary *m in _documents) @autoreleasepool {
        if (self.cancelled) return;
        [self deliverDone:NO failed:NO];
        BOOL unavailable=NO;
        NSString *snippet=MWDocumentMatch(m,_query,^BOOL{ return self.cancelled; },&unavailable);
        _scannedDocuments++;
        if (unavailable) _unavailable++;
        if (snippet.length) [self addMatch:m snippet:snippet inside:YES];
    }
    [self deliverDone:YES failed:NO];
}
@end

@implementation MWConversationSearch {
    MWConversationArchive _archive;
    MWConversationRoster _roster;
    MWConversationApple _appleForChat;
    __weak MWSearchRun *_run; // The worker and pending deliveries own the run.
}
- (instancetype)initWithChat:(NSString *)chat account:(NSString *)account linkedChats:(NSArray<NSString *> *)others
                       apple:(MWAppleHistory *)apple archive:(MWConversationArchive)archive {
    if ((self=[super init])) {
        _chat=chat.copy;
        _account=account.copy;
        NSMutableOrderedSet *linked=[NSMutableOrderedSet orderedSetWithArray:others ?: @[]];
        [linked removeObject:chat];
        _linkedChats=linked.array.copy;
        _apple=apple;
        _archive=[archive copy];
    }
    return self;
}
- (instancetype)initWithAccount:(NSString *)account roster:(MWConversationRoster)roster
                   appleForChat:(MWConversationApple)appleForChat archive:(MWConversationArchive)archive {
    if ((self=[self initWithChat:@"" account:account linkedChats:@[] apple:nil archive:archive])) {
        _roster=[roster copy];
        _appleForChat=[appleForChat copy];
    }
    return self;
}
- (BOOL)allChats { return _roster!=nil; }
- (void)cancel {
    _run.cancelled=YES;
    _run.update=nil;
    _run=nil;
}
- (void)dealloc { [self cancel]; }
- (void)startQuery:(NSString *)query update:(MWConversationSearchUpdate)update {
    [self startQuery:query messages:nil update:update];
}
- (void)startQuery:(NSString *)query messages:(NSArray *)messages update:(MWConversationSearchUpdate)update {
    [self cancel];
    MWSearchRun *run=[MWSearchRun new];
    _run=run;
    run.chats=[@[_chat] arrayByAddingObjectsFromArray:_linkedChats];
    run.account=_account;
    run.apple=_apple;
    run.roster=_roster;
    run.appleForChat=_appleForChat;
    run.archive=_archive;
    run.query=SingleLine(query);
    run.update=update;
    NSArray *fixture=messages.copy;
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        queue=dispatch_queue_create("org.macWhatsApp.conversation-search",
            dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,QOS_CLASS_USER_INITIATED,0));
    });
    dispatch_async(queue,^{ @autoreleasepool { [run search:fixture]; } });
}
@end
