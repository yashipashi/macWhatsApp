// Included in MWAppleReader to keep the same read-only transaction, attachment
// validation and direct-thread predicates as the transcript. No Apple row,
// file path, continuation or address is passed to the WhatsApp worker.
static NSArray *SharedLinks(sqlite3_stmt *s) {
    NSString *text=MessageBody(s);
    if ([text rangeOfString:@"http" options:NSCaseInsensitiveSearch].location==NSNotFound &&
        [text rangeOfString:@"www." options:NSCaseInsensitiveSearch].location==NSNotFound) return @[];
    static NSDataDetector *detector;
    static dispatch_once_t once;
    dispatch_once(&once,^{ detector=[NSDataDetector dataDetectorWithTypes:NSTextCheckingTypeLink error:NULL]; });
    NSMutableArray *links=[NSMutableArray array];
    [detector enumerateMatchesInString:text options:0 range:NSMakeRange(0,text.length)
        usingBlock:^(NSTextCheckingResult *match,NSMatchingFlags flags,BOOL *stop) {
            NSURL *url=match.URL;
            if (url.host.length && [@[@"http",@"https"] containsObject:url.scheme.lowercaseString])
                [links addObject:@{@"url":url.absoluteString}];
        }];
    return links;
}

// Keep the next unconsumed tuple, including the position within a multi-
// attachment message or a message with multiple links. Scans may produce
// empty pages. A cursor always advances, even if the current row disappears.
- (NSDictionary *)sharedForHandles:(NSArray *)handles chat:(NSString *)jid scope:(NSString *)scope
                            request:(NSDictionary *)request {
    NSString *section=request[@"section"];
    if (![@[@"media",@"docs",@"links"] containsObject:section]) return nil;
    BOOL links=[section isEqual:@"links"];
    BOOL older=!request[@"older"] || [request[@"older"] boolValue];
    NSInteger limit=[request[@"limit"] integerValue];
    if (limit<=0 || limit>500) return nil;
    NSString *prefixID=[NSString stringWithFormat:@"%@:%@:%d:",scope,section,older];
    NSString *cursor=request[@"cursor"];
    long long at=request[@"at"] ? [request[@"at"] longLongValue] : (older ? INT64_MAX : 0);
    if (at<0) return nil;
    long long seconds=MAX(978307200LL,at)-978307200LL;
    long long anchor=seconds>INT64_MAX/1000000000LL ? INT64_MAX : seconds*1000000000LL;
    long long rid=INT64_MIN, skip=0;
    if (cursor) {
        if (![cursor isKindOfClass:NSString.class] || ![cursor hasPrefix:prefixID] || cursor.length>180) return nil;
        NSScanner *scanner=[NSScanner scannerWithString:[cursor substringFromIndex:prefixID.length]];
        scanner.charactersToBeSkipped=nil;
        if (![scanner scanLongLong:&anchor] || ![scanner scanString:@":" intoString:NULL] ||
            ![scanner scanLongLong:&rid] || ![scanner scanString:@":" intoString:NULL] ||
            ![scanner scanLongLong:&skip] || !scanner.atEnd || anchor<=0 || skip<0 || skip>1024*1024) return nil;
    }
    NSURL *folder=_url.URLByDeletingLastPathComponent;
    NSArray *snapshot=[self snapshot:^NSArray *(sqlite3 *db,NSString *direct,NSSet *m) {
        NSString *prefix=Chosen(direct,handles), *source=MessageSource(m), *order=older ? @"DESC" : @"ASC";
        // Seek to a small date window first. Advance through sparse windows
        // without falling back to an archive-wide scan on a category miss.
        const int scan=1024;
        sqlite3_int64 edge=0;
        BOOL indexed=PageEdge(db,prefix,handles,anchor,older,scan,&edge);
        // A large same-timestamp run can straddle many consecutive pages.
        if (edge==anchor) edge=0;
        if (indexed) source=[source stringByAppendingFormat:@" AND j.message_date%@%lld",older ? @"<=" : @">=",anchor];
        if (edge) source=[source stringByAppendingFormat:@" AND j.message_date%@%lld",older ? @">=" : @"<=",edge];
        NSString *relation=older ? (cursor ? @"<=" : @"<") : @">=";
        NSString *sql=[NSString stringWithFormat:
            @"%@, page AS MATERIALIZED (SELECT m.ROWID AS mid, c.service AS svc, %@ AS ns %@ %@ "
             "AND (ns,m.ROWID)%@(?,?) ORDER BY ns %@,mid %@ LIMIT %d) "
             "SELECT m.ROWID,m.date,m.is_from_me,%@,%@,%@,COALESCE(NULLIF(%@,''),p.svc),"
             "%@,NULL,NULL,NULL,NULL,%@,%@ FROM page p JOIN message m ON m.ROWID=p.mid ORDER BY p.ns %@,p.mid %@",
             prefix,MessageTime,source,ExcludeTapbacks(m),relation,order,order,scan+1,
             Column(m,@"m.text"),Column(m,@"m.attributedBody"),Column(m,@"m.subject"),Column(m,@"m.service"),
             Column(m,@"m.guid"),Column(m,@"m.cache_has_attachments"),Column(m,@"m.is_audio_message"),order,order];
        sqlite3_stmt *s=Select(db,sql,handles);
        if (!s) return nil;
        sqlite3_bind_int64(s,(int)handles.count+1,anchor);
        sqlite3_bind_int64(s,(int)handles.count+2,rid);
        sqlite3_stmt *files=links ? NULL : AttachmentQuery(db);
        MWAppleSyndication *previews=[section isEqual:@"media"] ?
            [[MWAppleSyndication alloc] initWithMessagesDatabase:self->_url] : nil;
        if (!links && !files) { sqlite3_finalize(s); return @[@{@"items":@[],@"more":@NO}]; }
        NSMutableArray *items=[NSMutableArray array];
        NSString *next=nil;
        int rc, scanned=0;
        BOOL failed=NO;
        while ((rc=sqlite3_step(s))==SQLITE_ROW) @autoreleasepool {
            long long row=sqlite3_column_int64(s,0), raw=sqlite3_column_int64(s,1), ns=AppleNanos(raw);
            NSUInteger offset=(ns==anchor && row==rid) ? (NSUInteger)skip : 0;
            if (scanned++==scan) {
                next=[prefixID stringByAppendingFormat:@"%lld:%lld:0",ns,row];
                break;
            }
            NSArray *parts=links ? SharedLinks(s) : BodyParts(s,files,folder,previews,&failed,section);
            if (failed) break;
            for (NSUInteger n=offset;n<parts.count;n++) {
                NSUInteger i=older ? parts.count-1-n : n;
                NSDictionary *part=parts[i], *content=part[@"content"];
                NSString *kind=content[@"kind"];
                if (!links) {
                    BOOL media=[@[@"image",@"video",@"audio"] containsObject:kind];
                    if (![part[@"section"] isEqual:section] && !(media && [section isEqual:@"media"]) &&
                        !([kind isEqual:@"document"] && [section isEqual:@"docs"])) continue;
                }
                if (items.count>=limit) {
                    next=[prefixID stringByAppendingFormat:@"%lld:%lld:%lu",ns,row,(unsigned long)n];
                    break;
                }
                NSString *mid=[NSString stringWithFormat:@"apple:%lld",row];
                if (!links && i) mid=[mid stringByAppendingFormat:@":part:%lu",(unsigned long)i];
                BOOL own=sqlite3_column_int(s,2)!=0;
                NSMutableDictionary *item=[@{@"id":mid,@"chat":jid,@"timestamp":UnixSeconds(raw),
                    @"apple":@YES,@"medium":Medium(Text(s,6,64)),@"from_me":@(own),@"sender":own ? @"apple:self" : jid} mutableCopy];
                if (links) { item[@"message"]=mid; item[@"url"]=part[@"url"]; }
                else {
                    item[@"content"]=content;
                    if (part[@"appleFetch"]) item[@"appleFetch"]=part[@"appleFetch"];
                    NSString *guid=Text(s,7,192);
                    if (guid.length==36) item[@"appleGUID"]=guid;
                    if (part[@"appleUnavailable"] || [content[@"media"][@"applePreview"] boolValue]) {
                        // An exact forward cursor for just this album part, even across tied dates.
                        item[@"appleRefresh"]=[NSString stringWithFormat:@"%@:%@:0:%lld:%lld:%lu",
                            scope,section,ns,row,(unsigned long)i];
                    }
                }
                [items addObject:item.copy];
            }
            if (next) break;
        }
        sqlite3_finalize(files);
        sqlite3_finalize(s);
        if (failed || (!next && rc!=SQLITE_DONE)) return nil;
        // The range can end in a run of deleted or otherwise excluded rows.
        if (!next && edge) next=[prefixID stringByAppendingFormat:@"%lld:%lld:0",edge,older ? LLONG_MIN : LLONG_MAX];
        if ([next isEqual:cursor]) return nil;
        return @[next ? @{@"items":items.copy,@"more":@YES,@"cursor":next} : @{@"items":items.copy,@"more":@NO}];
    } error:NULL];
    return snapshot.firstObject;
}
