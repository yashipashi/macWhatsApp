#import "MWAppleReader.h"
#import "MWAppleAttachment.h"
#import "MWAppleDownloads.h"
#import "MWAppleLocation.h"
#import <sqlite3.h>

static void ReaderError(NSError **error, int code) {
    if (!error) return;
    NSString *text;
    switch (code & 255) {
        case SQLITE_CANTOPEN: case SQLITE_PERM: case SQLITE_AUTH:
            text=@"Can’t open Messages history. Check Full Disk Access for macWhatsApp and open Messages on this Mac."; break;
        case SQLITE_BUSY: case SQLITE_LOCKED:
            text=@"Messages history is busy. Try again shortly."; break;
        case SQLITE_SCHEMA: case SQLITE_NOTADB:
            text=@"This Messages database format isn’t supported."; break;
        default: text=@"Couldn’t read local Messages history.";
    }
    *error=[NSError errorWithDomain:@"org.macWhatsApp.native.Messages" code:code
                          userInfo:@{NSLocalizedDescriptionKey:text}];
}

static sqlite3_stmt *Prepare(sqlite3 *db, NSString *sql) {
    sqlite3_stmt *s=NULL;
    if (sqlite3_prepare_v3(db,sql.UTF8String,-1,SQLITE_PREPARE_NO_VTAB,&s,NULL)!=SQLITE_OK) return NULL;
    return s;
}

// Only fixed table/column names are interpolated. Never execute a view or
// pass a handle, chat identifier or message body through an SQL format string.
static NSSet *Columns(sqlite3 *db, NSString *table) {
    sqlite3_stmt *s=Prepare(db,@"SELECT 1 FROM sqlite_schema WHERE type='table' AND name=? COLLATE NOCASE");
    if (!s) return nil;
    sqlite3_bind_text(s,1,table.UTF8String,-1,SQLITE_TRANSIENT);
    BOOL exists=sqlite3_step(s)==SQLITE_ROW;
    sqlite3_finalize(s);
    if (!exists) return nil;
    s=Prepare(db,[NSString stringWithFormat:@"SELECT * FROM %@ LIMIT 0",table]);
    if (!s) return nil;
    NSMutableSet *columns=[NSMutableSet set];
    for (int i=0;i<sqlite3_column_count(s);i++) {
        const char *key=sqlite3_column_name(s,i);
        if (key) [columns addObject:[NSString stringWithUTF8String:key].lowercaseString];
    }
    sqlite3_finalize(s);
    return columns;
}

static NSString *Column(NSSet *columns, NSString *field) {
    return [columns containsObject:[field substringFromIndex:2].lowercaseString] ? field : @"NULL";
}

static NSString *Text(sqlite3_stmt *s, int i, int max) {
    if (sqlite3_column_type(s,i)!=SQLITE_TEXT) return @"";
    const unsigned char *bytes=sqlite3_column_text(s,i);
    int count=sqlite3_column_bytes(s,i);
    if (!bytes || count<=0 || count>max || memchr(bytes,0,count)) return @"";
    return [[NSString alloc] initWithBytes:bytes length:count encoding:NSUTF8StringEncoding] ?: @"";
}

// Modern Messages frequently stores a NULL text with a typedstream archived
// NSAttributedString. Decode just the initial NSString UTF-8 bytes. Do not
// instantiate archived classes, parse attributes as text, or search past a
// malformed payload for another string (it may contain a URL or metadata).
static NSString *AttributedText(sqlite3_stmt *s, int column) {
    if (sqlite3_column_type(s,column)!=SQLITE_BLOB) return nil;
    const uint8_t *bytes=sqlite3_column_blob(s,column);
    NSUInteger size=sqlite3_column_bytes(s,column);
    if (!bytes || size<16 || size>8*1024*1024 || memcmp(bytes,"\x04\x0bstreamtyped",13)) return nil;
    BOOL stringClass=NO;
    for (NSUInteger i=13;i+4<size && i<512;i++) {
        if (i+8<size && !memcmp(bytes+i,"NSString",8)) stringClass=YES;
        if (!stringClass || bytes[i]!=0x84 || bytes[i+1]!=1 || bytes[i+2]!='+') continue;
        NSUInteger start=i+4, length=bytes[start-1];
        if (length==0x81 || length==0x82) {
            NSUInteger count=length==0x81 ? 2 : 4;
            if (size-start<count) return nil;
            length=0;
            for (NSUInteger j=0;j<count;j++) length|=(NSUInteger)bytes[start++]<<(8*j);
        } else if (length>=0x80) return nil;
        if (!length || length>1024*1024 || length>size-start || memchr(bytes+start,0,length)) return nil;
        return [[NSString alloc] initWithBytes:bytes+start length:length encoding:NSUTF8StringEncoding];
    }
    return nil;
}

// Migrated stores may contain both legacy seconds and modern nanoseconds
// from 2001-01-01. Keyset pagination uses an integer, never a floating date.
static sqlite3_int64 AppleNanos(sqlite3_int64 raw) {
    return raw>0 && raw<1000000000LL*9 ? raw*1000000000LL : raw;
}

static NSNumber *UnixSeconds(sqlite3_int64 raw) {
    return @(978307200LL+AppleNanos(raw)/1000000000LL);
}

static NSString *Medium(NSString *service) {
    if ([service.lowercaseString isEqual:@"imessage"]) return @"iMessage";
    NSString *upper=service.uppercaseString;
    return [@[@"SMS",@"MMS",@"RCS"] containsObject:upper] ? upper : @"Messages";
}

static NSString *Placeholders(NSUInteger count) {
    NSMutableArray *fields=[NSMutableArray arrayWithCapacity:count];
    for (NSUInteger i=0;i<count;i++) [fields addObject:@"?"];
    return [fields componentsJoinedByString:@","];
}

static NSString *AttachmentLabel(NSString *mime,NSString *name) {
    if ([mime hasPrefix:@"image/"]) return @"[Photo]";
    if ([mime hasPrefix:@"video/"]) return @"[Video]";
    if ([mime hasPrefix:@"audio/"]) return @"[Audio]";
    name=name.lastPathComponent;
    if (!name.length || [name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location!=NSNotFound)
        return @"[Attachment]";
    return [NSString stringWithFormat:@"[Attachment · %@]",name];
}

static NSDictionary *Unavailable(NSString *label, NSString *reason) {
    return @{@"content":@{@"kind":@"text",@"text":[label stringByAppendingFormat:@" · %@",reason ?: @"Unavailable on this Mac"]},
             @"appleUnavailable":@YES,@"appleCopyText":label};
}

// Keep the database page in units of whole Messages records. Attachments
// expand into individual bubbles only after both stores have been paged.
static NSString *MessageBody(sqlite3_stmt *s) {
    NSString *text=Text(s,3,1024*1024);
    if (!text.length) text=AttributedText(s,4) ?: @"";
    NSString *subject=Text(s,5,8192);
    if (subject.length) text=text.length ? [NSString stringWithFormat:@"%@\n%@",subject,text] : subject;
    return text;
}

static NSArray<NSDictionary *> *BodyParts(sqlite3_stmt *s, sqlite3_stmt *attachments, NSURL *folder,
                                         MWAppleSyndication *previews, BOOL *failed, NSString *section) {
    NSMutableArray<NSDictionary *> *items=[NSMutableArray array];
    BOOL hiddenPreview=NO;
    if (attachments) {
        sqlite3_reset(attachments);
        sqlite3_bind_int64(attachments,1,sqlite3_column_int64(s,0));
        int rc;
        while ((rc=sqlite3_step(attachments))==SQLITE_ROW) @autoreleasepool {
            NSString *mime=Text(attachments,0,256).lowercaseString,*name=Text(attachments,1,1024);
            NSString *filename=Text(attachments,2,3*PATH_MAX), *uti=Text(attachments,3,256);
            // Link previews may have a separate internal payload. Do not
            // offer hidden files or app extension data as user documents.
            if (sqlite3_column_int(attachments,4) || [name.lowercaseString hasSuffix:@".pluginpayloadattachment"] ||
                [filename.lowercaseString hasSuffix:@".pluginpayloadattachment"]) {
                hiddenPreview=YES;
                continue;
            }
            // Keep original album offsets even when skipping media decoding
            // on a document scan. Never open hidden preview payloads.
            BOOL media=[mime hasPrefix:@"image/"] || [mime hasPrefix:@"video/"] || [mime hasPrefix:@"audio/"];
            if ((media && [section isEqual:@"docs"]) || ([section isEqual:@"media"] && [mime isEqual:@"application/pdf"])) {
                [items addObject:@{@"content":@{@"kind":@"skip"}}];
                continue;
            }
            NSString *reason=nil;
            NSDictionary *file=MWAppleResolveAttachment(folder,filename,name,mime,uti,&reason);
            if (!file && previews && !sqlite3_column_int(attachments,8)) {
                file=[previews previewForFile:filename transfer:Text(attachments,5,64)
                                    message:Text(s,7,192) mime:mime];
            }
            NSDictionary *content=file ? MWAppleLocation(nil,file) ?: file : nil;
            if ([content[@"kind"] isEqual:@"audio"] && sqlite3_column_int(s,13)) {
                NSMutableDictionary *voice=content.mutableCopy;
                voice[@"voice_note"]=@YES;
                content=voice.copy;
            }
            if (section && [content[@"kind"] isEqual:@"location"]) content=file;
            BOOL preview=[content[@"media"][@"applePreview"] boolValue];
            NSDictionary *fetch=nil;
            if ((!content || preview) && sqlite3_column_int(attachments,7)) {
                fetch=MWAppleDownloadDescriptor(folder,filename,Text(attachments,5,64),sqlite3_column_int64(attachments,6));
            }
            if (content) [items addObject:fetch ? @{@"content":content,@"appleFetch":fetch} : @{@"content":content}];
            else {
                if (fetch && [reason isEqual:@"File missing at the path recorded by Messages"])
                    reason=@"Not downloaded from Messages";
                NSMutableDictionary *missing=Unavailable(AttachmentLabel(mime,name),reason).mutableCopy;
                if (fetch) missing[@"appleFetch"]=fetch;
                if (section) {
                    NSString *suffix=(name.length ? name : filename).pathExtension.lowercaseString;
                    BOOL likelyMedia=media || [@[@"jpg",@"jpeg",@"png",@"gif",@"heic",@"heif",@"mov",@"mp4",
                        @"m4a",@"mp3",@"caf",@"wav",@"aac",@"webp",@"mkv"] containsObject:suffix];
                    missing[@"section"]=likelyMedia ? @"media" : @"docs";
                }
                [items addObject:missing.copy];
            }
        }
        if (rc!=SQLITE_DONE) { *failed=YES; return nil; }
    }
    if (section && !items.count) return @[];
    NSString *text=MessageBody(s);
    NSArray<NSString *> *runs=[text componentsSeparatedByString:@"\uFFFC"];

    // Older stores can lack an attachment table. A Maps URL in an otherwise
    // empty rich-link message can still be opened without its preview file.
    if (!items.count) {
        NSString *body=[runs componentsJoinedByString:@" "];
        NSDictionary *pin=MWAppleLocation(body,nil);
        if (pin) return @[@{@"content":pin}];
        if (hiddenPreview && [body stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length)
            return @[@{@"content":@{@"kind":@"text",@"text":body}}];
        if (runs.count==1 && !sqlite3_column_int(s,12))
            return @[@{@"content":@{@"kind":@"text",@"text":text.length ? text : @"[Message unavailable]"}}];
    }
    NSUInteger count=MIN(100,MAX(items.count,MAX(1,runs.count-1)));
    while (items.count<count) [items addObject:Unavailable(@"[Attachment]",nil)];

    // Pair each caption with its object replacement character. Some stores
    // omit the character, or put the caption before the first object.
    NSMutableArray *parts=[NSMutableArray arrayWithCapacity:count];
    for (NSUInteger i=0;i<count;i++) {
        NSMutableDictionary *part=items[i].mutableCopy;
        NSMutableArray *lines=[NSMutableArray array];
        if (!i && runs.firstObject.length) [lines addObject:runs.firstObject];
        if (i+1<runs.count && runs[i+1].length) [lines addObject:runs[i+1]];
        NSString *caption=[[lines componentsJoinedByString:@"\n"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (caption.length) {
            NSMutableDictionary *content=[part[@"content"] mutableCopy];
            if ([part[@"appleUnavailable"] boolValue]) {
                content[@"text"]=[content[@"text"] stringByAppendingFormat:@"\n%@",caption];
                part[@"appleCopyText"]=[part[@"appleCopyText"] stringByAppendingFormat:@" %@",caption];
            } else content[@"caption"]=caption;
            part[@"content"]=content.copy;
        }
        [parts addObject:part.copy];
    }
    return parts.copy;
}

static sqlite3_stmt *AttachmentQuery(sqlite3 *db) {
    sqlite3_stmt *attachments=NULL;
    NSSet *a=Columns(db,@"attachment");
    if (a && Columns(db,@"message_attachment_join")) {
        NSString *query=[NSString stringWithFormat:
            @"SELECT %@,%@,%@,%@,%@,%@,%@,(%@ IS NOT NULL AND %@ IN (0,5) AND COALESCE(%@,0)=0),%@ "
            "FROM message_attachment_join j JOIN attachment a ON a.ROWID=j.attachment_id "
            "WHERE j.message_id=? ORDER BY a.ROWID LIMIT 100",
            Column(a,@"a.mime_type"),Column(a,@"a.transfer_name"),Column(a,@"a.filename"),Column(a,@"a.uti"),Column(a,@"a.hide_attachment"),
            Column(a,@"a.guid"),Column(a,@"a.total_bytes"),Column(a,@"a.ck_record_id"),Column(a,@"a.transfer_state"),
            Column(a,@"a.is_commsafety_sensitive"),Column(a,@"a.is_commsafety_sensitive")];
        attachments=Prepare(db,query);
    }
    return attachments;
}

@implementation MWAppleReader {
    NSURL *_url;
}
- (instancetype)initWithURL:(NSURL *)url {
    if ((self=[super init])) _url=url.copy;
    return self;
}

- (BOOL)readsSameURL:(MWAppleReader *)other {
    return other && [_url isEqual:other->_url];
}

- (NSArray *)snapshot:(NSArray *(^)(sqlite3 *,NSString *,NSSet *))read error:(NSError **)error {
    sqlite3 *db=NULL;
    // /var and /tmp are standard symlinks on macOS. Resolve only the directory
    // so SQLITE_OPEN_NOFOLLOW still rejects a substituted database symlink.
    char directory[PATH_MAX], path[PATH_MAX];
    int code=SQLITE_CANTOPEN;
    if (_url.isFileURL && realpath(_url.URLByDeletingLastPathComponent.fileSystemRepresentation,directory) &&
        snprintf(path,sizeof(path),"%s/%s",directory,_url.lastPathComponent.fileSystemRepresentation)<PATH_MAX)
        code=sqlite3_open_v2(path,&db,SQLITE_OPEN_READONLY|SQLITE_OPEN_NOFOLLOW,NULL);
    NSArray *rows=nil;
    if (code==SQLITE_OK) {
        sqlite3_busy_timeout(db,600);
        sqlite3_db_config(db,SQLITE_DBCONFIG_DEFENSIVE,1,NULL);
        sqlite3_db_config(db,SQLITE_DBCONFIG_TRUSTED_SCHEMA,0,NULL);
        code=sqlite3_exec(db,"PRAGMA query_only=ON; PRAGMA temp_store=MEMORY; BEGIN",NULL,NULL,NULL);
    }
    if (code==SQLITE_OK) {
        // Preserve SQLITE_BUSY if Messages holds the database lock. A
        // second successful probe could overwrite the first error code.
        NSSet *chat=Columns(db,@"chat");
        NSSet *messages=chat ? Columns(db,@"message") : nil;
        if (chat && messages && Columns(db,@"handle") && Columns(db,@"chat_handle_join") &&
            Columns(db,@"chat_message_join") && ([chat containsObject:@"style"] || [chat containsObject:@"guid"])) {
            // A group may have just one remaining member. Require an explicit
            // one-to-one type AND exactly one participant, even for old chats.
            NSMutableString *direct=[@"SELECT c.ROWID AS cid,h.ROWID AS hid,h.id AS addr,"
                " COALESCE(" mutableCopy];
            [direct appendString:Column(chat,@"c.service_name")];
            [direct appendString:@",'') AS service FROM chat c JOIN chat_handle_join ch ON ch.chat_id=c.ROWID "
                "JOIN handle h ON h.ROWID=ch.handle_id WHERE h.id IS NOT NULL AND "
                "(SELECT count(*) FROM chat_handle_join x WHERE x.chat_id=c.ROWID)=1"];
            if ([chat containsObject:@"style"]) [direct appendString:@" AND c.style=45"];
            if ([chat containsObject:@"guid"]) [direct appendString:[chat containsObject:@"style"] ?
                @" AND instr(COALESCE(c.guid,''),';+;')=0" : @" AND instr(c.guid,';-;')>0"];
            if ([chat containsObject:@"is_deleted"]) [direct appendString:@" AND COALESCE(c.is_deleted,0)=0"];
            rows=read(db,direct,messages);
        }
        if (!rows) {
            code=sqlite3_errcode(db);
            if (code==SQLITE_OK || code==SQLITE_DONE) code=SQLITE_SCHEMA;
        }
    }
    if (db) sqlite3_close(db); // Closing ends the short read transaction.
    if (!rows) ReaderError(error,code);
    return rows;
}

- (NSArray<NSString *> *)directHandles:(NSError **)error {
    return [self snapshot:^NSArray *(sqlite3 *db,NSString *direct,NSSet *columns) {
        sqlite3_stmt *s=Prepare(db,[direct stringByAppendingString:@" ORDER BY h.id"]);
        if (!s) return nil;
        NSMutableOrderedSet *handles=[NSMutableOrderedSet orderedSet];
        int rc;
        while ((rc=sqlite3_step(s))==SQLITE_ROW) {
            NSString *value=Text(s,2,1024);
            if (value.length) [handles addObject:value];
        }
        sqlite3_finalize(s);
        return rc==SQLITE_DONE ? handles.array : nil;
    } error:error];
}

- (NSDictionary *)directRevisions:(NSError **)error {
    return [self snapshot:^NSArray *(sqlite3 *db,NSString *direct,NSSet *columns) {
        // More than one direct thread can carry the same handle, e.g. SMS
        // and iMessage. Include empty threads and preserve their identity.
        NSString *sql=[NSString stringWithFormat:@"WITH d AS (%@) "
            "SELECT d.addr,d.cid,count(j.message_id),max(j.message_id) FROM d "
            "LEFT JOIN chat_message_join j ON j.chat_id=d.cid GROUP BY d.cid,d.hid ORDER BY d.cid",direct];
        sqlite3_stmt *s=Prepare(db,sql);
        if (!s) return nil;
        NSMutableDictionary *marks=[NSMutableDictionary dictionary];
        int rc;
        while ((rc=sqlite3_step(s))==SQLITE_ROW) {
            NSString *handle=Text(s,0,1024);
            if (!handle.length) continue;
            if (!marks[handle]) marks[handle]=[NSMutableArray array];
            [marks[handle] addObject:@[@(sqlite3_column_int64(s,1)),@(sqlite3_column_int64(s,2)),@(sqlite3_column_int64(s,3))]];
        }
        sqlite3_finalize(s);
        return rc==SQLITE_DONE ? @[marks.copy] : nil;
    } error:error].firstObject;
}

static sqlite3_stmt *Select(sqlite3 *db,NSString *sql,NSArray<NSString *> *handles) {
    sqlite3_stmt *s=Prepare(db,sql);
    if (!s) return NULL;
    int index=1;
    for (NSString *handle in handles) {
        if (sqlite3_bind_text(s,index++,handle.UTF8String,-1,SQLITE_TRANSIENT)!=SQLITE_OK) {
            sqlite3_finalize(s); return NULL;
        }
    }
    return s;
}

static NSString *Chosen(NSString *direct, NSArray *handles) {
    return [NSString stringWithFormat:@"WITH chosen AS MATERIALIZED (%@ AND h.id IN (%@))",
            direct,Placeholders(handles.count)];
}

// Use exactly the same participants and privacy filters for the range, jumps
// and the normal live reader. A deleted or shared row must not extend the dial.
static NSString *MessageSource(NSSet *m) {
    NSMutableString *source=[@" FROM chosen c JOIN chat_message_join j ON j.chat_id=c.cid "
        "JOIN message m ON m.ROWID=j.message_id WHERE m.date>0 AND m.is_from_me IN (0,1) "
        "AND NOT EXISTS (SELECT 1 FROM chat_message_join other WHERE other.message_id=m.ROWID AND other.chat_id<>c.cid)" mutableCopy];
    if ([m containsObject:@"handle_id"]) [source appendString:@" AND (m.is_from_me OR m.handle_id=c.hid "
        "OR COALESCE(m.handle_id,0)=0 OR m.handle_id IN (SELECT ROWID FROM handle WHERE id=c.addr))"];
    for (NSString *key in @[@"is_deleted",@"date_deleted",@"date_retracted",@"item_type",@"is_spam"])
        if ([m containsObject:key]) [source appendFormat:@" AND COALESCE(m.%@,0)=0",key];
    return source;
}

static NSString *ExcludeTapbacks(NSSet *m) {
    return [m containsObject:@"associated_message_type"] ?
        @" AND COALESCE(m.associated_message_type,0) NOT BETWEEN 2000 AND 3999" : @"";
}
static NSString *const MessageTime=@"CASE WHEN m.date<9000000000 THEN m.date*1000000000 ELSE m.date END";

// Modern stores maintain a covering index on (chat_id,message_date). Seek
// from either side of the requested date, taking the closest overfetch edge
// across all matched threads. A zero/missing join date or an older store with
// mixed time scales uses the general query instead.
static BOOL PageEdge(sqlite3 *db, NSString *prefix, NSArray *handles, sqlite3_int64 at,
                     BOOL older, NSUInteger limit, sqlite3_int64 *edge) {
    if (limit>10000 || ![Columns(db,@"chat_message_join") containsObject:@"message_date"]) return NO;
    NSString *sql=[NSString stringWithFormat:
        @"%@ SELECT MIN(COALESCE((SELECT message_date FROM chat_message_join WHERE chat_id=c.cid "
         "ORDER BY message_date LIMIT 1),0)), %@((SELECT message_date FROM chat_message_join "
         "WHERE chat_id=c.cid AND message_date%@? ORDER BY message_date %@ LIMIT 1 OFFSET ?)) FROM chosen c",
         prefix,older ? @"MAX" : @"MIN",older ? @"<=" : @">=",older ? @"DESC" : @"ASC"];
    sqlite3_stmt *s=Select(db,sql,handles);
    if (!s) return NO;
    sqlite3_bind_int64(s,(int)handles.count+1,at);
    sqlite3_bind_int64(s,(int)handles.count+2,limit*2+32);
    BOOL indexed=sqlite3_step(s)==SQLITE_ROW && sqlite3_column_int64(s,0)>=9000000000LL;
    if (indexed) *edge=sqlite3_column_int64(s,1);
    sqlite3_finalize(s);
    return indexed;
}

// Do not decode any messages, media or tapbacks to obtain the endpoints.
- (NSArray *)historyTimes:(NSArray *)handles error:(NSError **)error {
    return [self snapshot:^NSArray *(sqlite3 *db,NSString *direct,NSSet *m) {
        NSString *prefix=Chosen(direct,handles), *source=MessageSource(m);
        NSMutableArray *times=[NSMutableArray array];
        for (int last=0;last<=1;last++) {
            sqlite3_int64 edge=0;
            PageEdge(db,prefix,handles,last ? INT64_MAX : 0,last,1,&edge);
            for (;;) {
                NSString *range=edge ? [NSString stringWithFormat:@" AND j.message_date%@%lld",last ? @">=" : @"<=",edge] : @"";
                NSString *sql=[NSString stringWithFormat:@"%@ SELECT %@(%@) %@ %@ %@",
                    prefix,last ? @"MAX" : @"MIN",MessageTime,source,ExcludeTapbacks(m),range];
                sqlite3_stmt *s=Select(db,sql,handles);
                if (!s) return nil;
                int rc=sqlite3_step(s);
                sqlite3_int64 ns=rc==SQLITE_ROW ? sqlite3_column_int64(s,0) : 0;
                sqlite3_finalize(s);
                if (rc!=SQLITE_ROW) return nil;
                if (!ns && edge) { edge=0; continue; } // Every candidate was filtered out.
                if (!ns) return @[];
                [times addObject:@(978307200LL+ns/1000000000LL)];
                break;
            }
        }
        return times.copy;
    } error:error];
}

// Tapbacks live in their own rows. Replay adds/removals on the target's
// page, even when the reaction happened long after the page's last message.
static BOOL ApplyTapbacks(sqlite3 *db,NSString *prefix,NSString *source,NSSet *columns,
                          NSArray *handles,NSDictionary *byGUID,NSString *jid) {
    if (!byGUID.count || ![columns containsObject:@"associated_message_type"] ||
        ![columns containsObject:@"associated_message_guid"]) return YES;
    NSString *sql=[NSString stringWithFormat:@"%@ SELECT m.associated_message_guid, "
        "m.associated_message_type, m.is_from_me, %@ %@ AND m.associated_message_type BETWEEN 2000 AND 3999 "
        "ORDER BY m.date, m.ROWID",prefix,Column(columns,@"m.associated_message_emoji"),source];
    sqlite3_stmt *s=Select(db,sql,handles);
    if (!s) return NO;
    NSArray *icons=@[@"❤️",@"👍",@"👎",@"😂",@"‼️",@"❓"];
    NSMutableDictionary *reactions=[NSMutableDictionary dictionary];
    int rc;
    while ((rc=sqlite3_step(s))==SQLITE_ROW) @autoreleasepool {
        NSString *guid=Text(s,0,256);
        if ([guid hasPrefix:@"bp:"]) guid=[guid substringFromIndex:3];
        if ([guid hasPrefix:@"p:"] && [guid containsString:@"/"]) guid=[guid componentsSeparatedByString:@"/"].lastObject;
        if (!byGUID[guid]) continue;
        BOOL own=sqlite3_column_int(s,2)!=0;
        int kind=sqlite3_column_int(s,1);
        NSString *emoji=kind>=3000 ? nil : kind<2006 ? icons[kind-2000] :
                        kind==2006 ? Text(s,3,128) : kind==2007 ? @"🏷️" : nil;
        if (!reactions[guid]) reactions[guid]=[NSMutableDictionary dictionary];
        reactions[guid][@(own)]=emoji.length ? @{@"emoji":emoji,@"from_me":@(own),@"sender":own ? @"apple:self" : jid} : nil;
    }
    sqlite3_finalize(s);
    for (NSString *guid in reactions) {
        NSMutableArray *items=[NSMutableArray array];
        for (NSNumber *own in @[@NO,@YES]) if (reactions[guid][own]) [items addObject:reactions[guid][own]];
        byGUID[guid][@"reactions"]=items.copy;
    }
    return rc==SQLITE_DONE;
}

- (NSArray<NSDictionary *> *)messagesForHandles:(NSArray<NSString *> *)handles
                                           chat:(NSString *)jid before:(NSDictionary *)before
                                          limit:(NSUInteger)limit error:(NSError **)error {
    return [self messagesForHandles:handles chat:jid at:INT64_MAX older:YES cursor:before limit:limit error:error];
}

- (NSArray *)messagesForHandles:(NSArray *)handles chat:(NSString *)jid at:(int64_t)at older:(BOOL)older
                         cursor:(NSDictionary *)cursor limit:(NSUInteger)limit error:(NSError **)error {
    if (!handles.count || !jid.length || !limit || [jid hasSuffix:@"@g.us"]) return @[];
    if (cursor && (![cursor[@"chat"] isEqual:jid] || ![cursor[@"appleDate"] isKindOfClass:NSNumber.class] ||
                   ![cursor[@"appleRow"] isKindOfClass:NSNumber.class])) {
        ReaderError(error,SQLITE_MISUSE); return nil;
    }
    int64_t seconds=MAX(at,978307200LL)-978307200LL;
    sqlite3_int64 anchor=cursor ? AppleNanos([cursor[@"appleDate"] longLongValue]) :
        seconds>INT64_MAX/1000000000LL ? INT64_MAX : seconds*1000000000LL;
    sqlite3_int64 rid=cursor ? [cursor[@"appleRow"] longLongValue] : INT64_MIN;
    NSURL *folder=_url.URLByDeletingLastPathComponent;
    return [self snapshot:^NSArray *(sqlite3 *db,NSString *direct,NSSet *m) {
        NSString *prefix=Chosen(direct,handles), *source=MessageSource(m);
        // Only sort lightweight identifiers. Read large text/attributed bodies
        // and attachment descriptors for the requested page, never the archive.
        NSString *order=older ? @"DESC" : @"ASC";
        sqlite3_int64 edge=0;
        BOOL indexed=PageEdge(db,prefix,handles,anchor,older,limit,&edge);
        for (;;) {
            sqlite3_int64 lower=older ? edge : indexed ? anchor : 0;
            sqlite3_int64 upper=older ? (indexed ? anchor : 0) : edge;
            NSString *range=lower ? [source stringByAppendingFormat:@" AND j.message_date>=%lld",lower] : source;
            NSString *pageSource=upper ? [range stringByAppendingFormat:@" AND j.message_date<=%lld",upper] : range;
            NSString *sql=[NSString stringWithFormat:
                @"%@, page AS MATERIALIZED (SELECT m.ROWID AS mid,c.service AS svc, "
                "%@ AS ns %@ %@ AND (ns,m.ROWID)%@(?,?) ORDER BY ns %@,mid %@ LIMIT ?) "
                "SELECT m.ROWID,m.date,m.is_from_me,%@,%@,%@,COALESCE(NULLIF(%@,''),p.svc),%@,%@,%@,%@,%@,%@,%@ "
                "FROM page p JOIN message m ON m.ROWID=p.mid ORDER BY p.ns,p.mid",
                prefix,MessageTime,pageSource,ExcludeTapbacks(m),older ? @"<" : @">",order,order,
                Column(m,@"m.text"),Column(m,@"m.attributedBody"),Column(m,@"m.subject"),
                Column(m,@"m.service"),Column(m,@"m.guid"),Column(m,@"m.date_read"),Column(m,@"m.date_delivered"),
                Column(m,@"m.is_sent"),Column(m,@"m.date_edited"),Column(m,@"m.cache_has_attachments"),Column(m,@"m.is_audio_message")];
            sqlite3_stmt *s=Select(db,sql,handles);
            if (!s) return nil;
            int next=(int)handles.count+1;
            sqlite3_bind_int64(s,next++,anchor);
            sqlite3_bind_int64(s,next++,rid);
            sqlite3_bind_int64(s,next,MIN(limit,(NSUInteger)INT64_MAX));

            sqlite3_stmt *attachments=AttachmentQuery(db);
            MWAppleSyndication *previews=[[MWAppleSyndication alloc] initWithMessagesDatabase:self->_url];
            NSMutableArray *results=[NSMutableArray array];
            NSMutableDictionary *byGUID=[NSMutableDictionary dictionary];
            int rc;
            BOOL failed=NO;
            while ((rc=sqlite3_step(s))==SQLITE_ROW) @autoreleasepool {
                sqlite3_int64 rid=sqlite3_column_int64(s,0), raw=sqlite3_column_int64(s,1);
                BOOL own=sqlite3_column_int(s,2)!=0;
                NSArray *parts=BodyParts(s,attachments,folder,previews,&failed,nil);
                if (failed) break;
                sqlite3_int64 read=sqlite3_column_int64(s,8), delivered=sqlite3_column_int64(s,9);
                NSString *status=!own ? @"none" : read>0 ? @"read" : delivered>0 ? @"delivered" :
                    sqlite3_column_int(s,10) ? @"sent" : @"none";
                NSMutableDictionary *row=[@{
                    @"id":[NSString stringWithFormat:@"apple:%lld",rid],@"chat":jid,@"from_me":@(own),
                    @"sender":own ? @"apple:self" : jid,@"timestamp":UnixSeconds(raw),@"status":status,
                    @"reactions":@[],
                    @"apple":@YES,@"appleDate":@(raw),@"appleRow":@(rid),@"medium":Medium(Text(s,6,64)),
                    @"edited":@(sqlite3_column_int64(s,11)>0)
                } mutableCopy];
                [row addEntriesFromDictionary:parts.firstObject];
                if (parts.count>1) row[@"appleParts"]=parts;
                if (own && read>0) row[@"read_at"]=UnixSeconds(read);
                NSString *guid=Text(s,7,192);
                if (guid.length) byGUID[guid]=row;
                if (guid.length==36 && (parts.count>1 || row[@"appleUnavailable"] || row[@"content"][@"media"]))
                    row[@"appleGUID"]=guid;
                [results addObject:row];
            }
            sqlite3_finalize(s);
            sqlite3_finalize(attachments);
            if (failed || rc!=SQLITE_DONE) return nil;
            // A burst of reactions or deletions can exhaust the overfetch window.
            if (edge && results.count<limit) { edge=0; continue; }
            if (!ApplyTapbacks(db,prefix,range,m,handles,byGUID,jid)) return nil;
            return [[NSArray alloc] initWithArray:results copyItems:YES];
        }
    } error:error];
}
#include "MWAppleShared.inc"
@end

@implementation MWAppleHistory {
    MWAppleReader *_reader;
    NSArray *_handles;
    NSString *_jid, *_sharedID;
}
- (instancetype)initWithReader:(MWAppleReader *)reader handles:(NSArray *)handles chat:(NSString *)jid {
    if ((self=[super init])) {
        _reader=reader;
        _handles=[handles copy];
        _jid=[jid copy];
        _sharedID=NSUUID.UUID.UUIDString;
    }
    return self;
}
- (BOOL)hasSameSelection:(MWAppleHistory *)other {
    return other && [_jid isEqual:other->_jid] && [_handles isEqual:other->_handles] &&
           [_reader readsSameURL:other->_reader];
}
- (NSDictionary *)sharedPage:(NSDictionary *)request {
    if (![_jid isEqual:request[@"chat"]] || !_jid.length || [_jid hasSuffix:@"@g.us"]) return nil;
    if (!_handles.count) return @{@"items":@[],@"more":@NO};
    return [_reader sharedForHandles:_handles chat:_jid scope:_sharedID request:request];
}
- (NSDictionary *)bounds:(NSError **)error {
    NSArray *times=(_handles.count && _jid.length && ![_jid hasSuffix:@"@g.us"]) ?
        [_reader historyTimes:_handles error:error] : @[];
    return times ? @{@"first":times.firstObject ?: @0,@"last":times.lastObject ?: @0} : nil;
}
- (NSDictionary *)pageAt:(int64_t)at older:(BOOL)older cursor:(NSDictionary *)cursor
                    limit:(NSUInteger)limit error:(NSError **)error {
    if (!limit || limit>10000) { ReaderError(error,SQLITE_MISUSE); return nil; }
    NSArray *rows=[_reader messagesForHandles:_handles chat:_jid at:at older:older cursor:cursor limit:limit+1 error:error];
    if (!rows) return nil;
    BOOL more=rows.count>limit;
    if (more) rows=[rows subarrayWithRange:NSMakeRange(older ? 1 : 0,limit)];
    return @{@"messages":rows,@"more":@(more)};
}
@end
