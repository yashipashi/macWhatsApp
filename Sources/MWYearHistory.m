#import "MWYearHistory.h"
#import "MWTimeline.h"
#import "MWAppleReader.h"
#import "MWAppleAttachment.h"

static const NSUInteger MWYearPage=80, MWYearCapacity=400;

@implementation MWYearHistory {
    NSOperationQueue *_queue;
    NSDictionary *(^_archive)(NSDictionary *);
    NSNumber *_session;
    NSArray *_sources, *_lastLive;
    NSString *_pendingID;
    long long _pendingTime;
    NSUInteger _generation;
    BOOL _readingRange;
    NSTimeInterval _retryAfter;
}
- (instancetype)initWithChat:(NSString *)chat account:(NSString *)account
                       apple:(MWAppleHistory *)apple archive:(NSDictionary *(^)(NSDictionary *))archive {
    return [self initWithChat:chat account:account linkedChats:@[] apple:apple archive:archive];
}
- (instancetype)initWithChat:(NSString *)chat account:(NSString *)account linkedChats:(NSArray *)linkedChats
                       apple:(MWAppleHistory *)apple archive:(NSDictionary *(^)(NSDictionary *))archive {
    if ((self=[super init])) {
        NSMutableOrderedSet *others=[NSMutableOrderedSet orderedSetWithArray:linkedChats];
        [others removeObject:chat];
        _linkedChats=others.array.copy;
        _sources=[@[chat] arrayByAddingObjectsFromArray:_linkedChats];
        _chat=chat.copy;
        _account=account.copy;
        _apple=apple;
        _archive=[archive copy];
        _queue=[NSOperationQueue new];
        _queue.name=@"org.macWhatsApp.local-history";
        _queue.maxConcurrentOperationCount=1;
        _queue.qualityOfService=NSQualityOfServiceUserInitiated;
    }
    return self;
}
- (void)readRange {
    // At launch the worker can still be confirming chat visibility. Retry
    // a missed read on a subsequent render without polling the linked phone.
    if (_first || _readingRange || NSProcessInfo.processInfo.systemUptime<_retryAfter) return;
    _readingRange=YES;
    __weak typeof(self) weak=self;
    [_queue addOperationWithBlock:^{
        typeof(self) history=weak;
        if (!history) return;
        NSDictionary *(^read)(NSDictionary *)=history->_archive;
        NSNumber *session=read(@{@"op":@"begin",@"account":history.account})[@"session"];
        long long start=0,end=0;
        BOOL ok=session!=nil;
        for (NSString *source in history->_sources) {
            if (!ok) break;
            NSDictionary *wa=read(@{@"op":@"historyBounds",@"chat":source,
                                     @"account":history.account,@"session":session});
            ok=wa[@"first"] && wa[@"last"] && !wa[@"error"];
            long long w=[wa[@"first"] longLongValue];
            if (w && (!start || w<start)) start=w;
            end=MAX(end,[wa[@"last"] longLongValue]);
        }
        NSDictionary *apple=ok ? [history.apple bounds:NULL] : nil;
        long long a=[apple[@"first"] longLongValue];
        if (a && (!start || a<start)) start=a;
        end=MAX(end,[apple[@"last"] longLongValue]);
        dispatch_async(dispatch_get_main_queue(),^{
            history->_readingRange=NO;
            if (!ok || (history.apple && !apple) || !start || end<start) {
                if (history->_pendingID) {
                    history->_pendingID=nil;
                    if (history.failed) history.failed();
                }
                history->_retryAfter=NSProcessInfo.processInfo.systemUptime+2;
                return;
            }
            history->_session=session;
            history->_first=start;
            history->_last=end;
            if (history->_pendingID) {
                NSString *target=history->_pendingID;
                history->_pendingID=nil;
                [history loadAt:history->_pendingTime older:NO edge:nil target:target];
            }
            if (history.rangeChanged) history.rangeChanged();
        });
    }];
}

// An ID is only unique within its source chat. Keep original IDs for SQL
// cursors, and never pass a display-only ID back to WhatsApp.
static NSString *LinkedID(NSString *jid, NSString *mid) {
    return [NSString stringWithFormat:@"linked:%@:%@",jid,mid];
}
// Each source is ordered independently. At a tied second all rows from a
// lower-ranked source precede the edge, all higher-ranked rows follow it.
// Cut only after merging and resume from the actual retained boundary.
- (NSDictionary *)readAt:(long long)time older:(BOOL)older edge:(NSDictionary *)edge
                   limit:(NSUInteger)limit session:(NSNumber *)session {
    BOOL appleEdge=[edge[@"apple"] boolValue];
    NSUInteger rank=appleEdge ? _sources.count : [_sources indexOfObject:edge[@"linkedChat"] ?: _chat];
    if (rank==NSNotFound) return nil;
    NSArray *rows=@[];
    BOOL more=NO;
    for (NSUInteger i=0;i<_sources.count;i++) @autoreleasepool {
        NSString *source=_sources[i];
        NSMutableDictionary *query=[@{@"op":@"historyPage",@"account":_account,@"session":session,
            @"chat":source,@"at":@(i<rank && time<INT64_MAX ? time+1 : time),
            @"older":older?@YES:@NO,@"limit":@(limit)} mutableCopy];
        if (edge && i==rank) query[@"cursor"]=edge[@"originalID"] ?: edge[@"id"];
        NSDictionary *wa=_archive(query);
        if (![wa[@"messages"] isKindOfClass:NSArray.class] || wa[@"error"]) return nil;
        more |= [wa[@"more"] boolValue];
        NSMutableArray *chunk=[NSMutableArray array];
        for (NSDictionary *m in wa[@"messages"]) {
            if (![m[@"chat"] isEqual:source] || ![m[@"id"] length] || !m[@"timestamp"]) return nil;
            if (!i) { [chunk addObject:m]; continue; }
            NSMutableDictionary *item=m.mutableCopy;
            item[@"linkedChat"]=source;
            item[@"originalID"]=m[@"id"];
            item[@"id"]=LinkedID(source,m[@"id"]);
            [chunk addObject:item.copy];
        }
        // Dropped rows can never re-enter the first/last limit after
        // another sorted input is added. Keep at most one page of posters.
        rows=MWMergeTimeline(rows,chunk,0);
        if (rows.count>limit) {
            more=YES;
            rows=[rows subarrayWithRange:NSMakeRange(older ? rows.count-limit : 0,limit)];
        }
    }
    NSDictionary *apple=[_apple pageAt:time older:older cursor:appleEdge?edge:nil limit:limit error:NULL];
    if (_apple && ![apple[@"messages"] isKindOfClass:NSArray.class]) return nil;
    for (NSDictionary *m in apple[@"messages"])
        if (![m[@"chat"] isEqual:_chat] || ![m[@"id"] length] || !m[@"timestamp"] || ![m[@"apple"] boolValue]) return nil;
    rows=MWMergeTimeline(rows,apple[@"messages"],0);
    more |= rows.count>limit || [apple[@"more"] boolValue];
    if (rows.count>limit) rows=[rows subarrayWithRange:NSMakeRange(older?rows.count-limit:0,limit)];
    return @{@"rows":rows,@"more":@(more && rows.count>0)};
}
- (void)checkBackupSource:(NSString *)source message:(NSString *)mid completion:(void (^)(NSDictionary *))completion {
    if (!source.length || !mid.length || ![_sources containsObject:source] || !_session) { completion(nil); return; }
    NSDictionary *request=@{@"op":@"backupMediaCheck",@"account":_account,@"session":_session,
                            @"chat":source,@"message":mid};
    NSUInteger generation=_generation;
    __weak typeof(self) weak=self;
    [_queue addOperationWithBlock:^{
        MWYearHistory *history=weak;
        if (!history) return;
        NSDictionary *result=history->_archive(request);
        dispatch_async(dispatch_get_main_queue(),^{
            if (history->_generation==generation) completion(result);
        });
    }];
}

- (void)replaceBackupPlaceholder:(NSDictionary *)message {
    NSString *source=message[@"chat"], *mid=message[@"id"];
    if (!source || !mid || ![_sources containsObject:source] || ![message[@"content"][@"media"][@"path"] isAbsolutePath]) return;
    for (NSUInteger i=0;i<_rows.count;i++) {
        NSDictionary *row=_rows[i];
        if (![row[@"backupMissing"] boolValue] || ![source isEqual:row[@"chat"]] ||
            ![mid isEqual:row[@"originalID"] ?: row[@"id"]] || ![row[@"timestamp"] isEqual:message[@"timestamp"]]) continue;
        NSMutableDictionary *updated=row.mutableCopy;
        [updated removeObjectForKey:@"backupMissing"];
        updated[@"content"]=message[@"content"];
        NSMutableArray *rows=_rows.mutableCopy;
        rows[i]=updated.copy;
        _rows=rows.copy;
        _display=nil;
        if (_changed) _changed(nil);
        return;
    }
}

// A historical window is independent of the live Messages page. Retry
// visible attachments in place, even if downloading one did not touch the WAL.
- (void)refreshVisibleAttachments:(NSArray *)visible {
    if (!_apple || !_rows.count || !visible.count || _busy || _queue.operationCount) return;
    NSArray *snapshot=_rows;
    NSUInteger generation=_generation;
    __weak typeof(self) weak=self;
    [_queue addOperationWithBlock:^{
        MWYearHistory *history=weak;
        if (!history) return;
        NSMutableDictionary *replacements=[NSMutableDictionary dictionary];
        for (NSDictionary *item in visible) @autoreleasepool {
            long long rid=[item[@"appleRow"] longLongValue];
            if (rid<=0 || !item[@"appleDate"] || replacements[@(rid)] ||
                ![item[@"chat"] isEqual:history.chat] || !MWAppleAttachmentNeedsRefresh(item)) continue;
            // Seek directly before (original nanosecond, row ID) so even
            // an album in a dense second costs only a single row lookup.
            NSDictionary *edge=@{@"chat":history.chat,@"appleDate":item[@"appleDate"],@"appleRow":@(rid-1)};
            NSDictionary *page=[history.apple pageAt:[item[@"timestamp"] longLongValue] older:NO cursor:edge limit:1 error:NULL];
            NSDictionary *fresh=[page[@"messages"] firstObject];
            if ([fresh[@"appleRow"] isEqual:@(rid)] && [fresh[@"appleDate"] isEqual:item[@"appleDate"]] &&
                [fresh[@"chat"] isEqual:history.chat] && [fresh[@"apple"] boolValue])
                replacements[@(rid)]=fresh;
        }
        if (!replacements.count) return;
        dispatch_async(dispatch_get_main_queue(),^{
            if (generation!=history->_generation || history.rows!=snapshot || history.busy) return;
            NSMutableArray *updated=nil;
            for (NSUInteger i=0;i<snapshot.count;i++) {
                NSDictionary *old=snapshot[i];
                if (!old[@"appleRow"]) continue;
                NSDictionary *fresh=replacements[old[@"appleRow"]];
                if (!fresh || ![old[@"id"] isEqual:fresh[@"id"]] || [fresh isEqual:old]) continue;
                if (!updated) updated=snapshot.mutableCopy;
                updated[i]=fresh;
            }
            if (!updated) return;
            history->_rows=updated.copy; history.display=nil;
            if (history.changed) history.changed(nil);
        });
    }];
}
- (void)invalidateLatest { _lastLive=nil; }
- (void)refreshLatest:(NSArray *)live {
    if (!_linkedChats.count || !_session || _busy || _browsing || _pendingID ||
        NSProcessInfo.processInfo.systemUptime<_retryAfter ||
        (_lastLive && (_lastLive==live || [_lastLive isEqual:live]))) return;
    _lastLive=live ?: @[];
    [self loadAt:INT64_MAX older:YES edge:nil target:nil];
}
- (void)jumpToMessage:(NSString *)message source:(NSString *)source time:(long long)time {
    if (!message.length || ![_sources containsObject:source] || time<=0) return;
    if ([message hasPrefix:@"apple:"] && (!_apple || ![_chat isEqual:source])) return;
    NSString *target=[_chat isEqual:source] ? message : LinkedID(source,message);
    if (!_session) {
        _pendingID=target;
        _pendingTime=time;
        _retryAfter=0;
        [self readRange];
    } else [self loadAt:time older:NO edge:nil target:target];
}
- (void)returnToLive {
    _generation++;
    [_queue cancelAllOperations];
    _rows=nil;
    _display=nil;
    _busy=_hasOlder=_hasNewer=_browsing=NO;
    _lastLive=nil;
    _retryAfter=0;
    _pendingID=_highlight=nil;
}
- (void)jump:(long long)time {
    if (!_session || !_first) return;
    [self loadAt:MAX(_first,time) older:NO edge:nil target:nil];
}
- (void)pageOlder:(BOOL)older {
    if (_busy || !(older?_hasOlder:_hasNewer)) return;
    NSDictionary *edge=older?_rows.firstObject:_rows.lastObject;
    if (edge) [self loadAt:[edge[@"timestamp"] longLongValue] older:older edge:edge target:nil];
}
- (void)loadAt:(long long)time older:(BOOL)older edge:(NSDictionary *)edge target:(NSString *)target {
    [_queue cancelAllOperations];
    NSUInteger ticket=++_generation;
    _busy=YES;
    long long first=_first;
    NSNumber *session=_session;
    __weak typeof(self) weak=self;
    NSBlockOperation *operation=[NSBlockOperation new];
    __weak NSOperation *work=operation;
    [operation addExecutionBlock:^{
        typeof(self) history=weak;
        if (!history) return;
        NSDictionary *page=[history readAt:time older:older edge:edge limit:MWYearPage session:session];
        // Include context above January 1 so the first upward wheel movement
        // can scroll immediately, even if the chosen year has a single row.
        BOOL latest=!edge && older;
        BOOL context=!edge && !latest && time>first;
        NSDictionary *prior=context && page ? [history readAt:time older:YES edge:nil limit:32 session:session] : nil;
        // Go to Message can land after a page of same-second items.
        // Walk only that tie, retaining a small amount of preceding context.
        if (target) {
            // A Messages album occupies one archive row. Find it using its
            // source ID, then validate the exact display bubble before jumping.
            BOOL apple=[target hasPrefix:@"apple:"];
            NSString *rowID=apple ? [target componentsSeparatedByString:@":part:"].firstObject : target;
            while (page) {
                NSUInteger index=[[page[@"rows"] valueForKey:@"id"] indexOfObject:rowID];
                if (index!=NSNotFound) {
                    NSDictionary *row=page[@"rows"][index];
                    if (apple && (![row[@"apple"] boolValue] ||
                        ![[MWExpandTimeline(@[row]) valueForKey:@"id"] containsObject:target])) page=nil;
                    break;
                }
                NSDictionary *last=[page[@"rows"] lastObject];
                if (![page[@"more"] boolValue] || [last[@"timestamp"] longLongValue]!=time ||
                    work.cancelled) { page=nil; break; }
                prior=page;
                context=YES;
                NSDictionary *next=[history readAt:time older:NO edge:last limit:MWYearPage session:session];
                if ([last[@"id"] isEqual:[[next[@"rows"] lastObject] objectForKey:@"id"]]) { page=nil; break; }
                page=next;
            }
        }
        dispatch_async(dispatch_get_main_queue(),^{
            if (ticket!=history->_generation) return;
            history->_busy=NO;
            NSArray *rows=page[@"rows"];
            if (!page || (context && !prior) || (!edge && !rows.count && ![prior[@"rows"] count])) {
                if (latest) {
                    history->_lastLive=nil;
                    history->_retryAfter=NSProcessInfo.processInfo.systemUptime+2;
                }
                if (history.failed) history.failed();
                return;
            }
            NSString *anchor=nil;
            history->_highlight=target;
            if (latest) {
                history->_rows=rows;
                history->_hasOlder=[page[@"more"] boolValue];
                history->_hasNewer=NO;
                history->_last=MAX(history->_last,[[rows.lastObject objectForKey:@"timestamp"] longLongValue]);
            } else if (!edge) {
                anchor=target ?: [rows.firstObject objectForKey:@"id"] ?: [[prior[@"rows"] lastObject] objectForKey:@"id"];
                history->_rows=context ? [prior[@"rows"] arrayByAddingObjectsFromArray:rows] : rows;
                history->_hasOlder=[prior[@"more"] boolValue];
                history->_hasNewer=[page[@"more"] boolValue];
            } else {
                if (older) history->_hasOlder=[page[@"more"] boolValue];
                else history->_hasNewer=[page[@"more"] boolValue];
                if (!rows.count) return;
                NSArray *all=older ? [rows arrayByAddingObjectsFromArray:history.rows] : [history.rows arrayByAddingObjectsFromArray:rows];
                if (all.count>MWYearCapacity) {
                    all=[all subarrayWithRange:NSMakeRange(older?0:all.count-MWYearCapacity,MWYearCapacity)];
                    if (older) history->_hasNewer=YES;
                    else history->_hasOlder=YES;
                }
                history->_rows=all;
            }
            history->_browsing=!latest;
            history->_display=nil;
            if (history.changed) history.changed(anchor);
        });
    }];
    [_queue addOperation:operation];
}
@end
