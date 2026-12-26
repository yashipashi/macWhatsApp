#import "MWPhoneChats.h"
#import <sqlite3.h>
#import <math.h>
#import <sys/stat.h>

static BOOL Fail(NSError **error, NSString *message) {
    if (error) *error = [NSError errorWithDomain:@"org.macWhatsApp.native.PhoneChats" code:1
                                       userInfo:@{NSLocalizedDescriptionKey:message}];
    return NO;
}

static sqlite3_stmt *Prepare(sqlite3 *db, NSString *query) {
    sqlite3_stmt *statement = NULL;
    if (sqlite3_prepare_v3(db, query.UTF8String, -1, SQLITE_PREPARE_NO_VTAB, &statement, NULL) != SQLITE_OK)
        return NULL;
    return statement;
}

// Table names and selected column names always come from our allowlist.
// Some versions store just the foreign key on the message, others on the media.
static NSSet<NSString *> *Columns(sqlite3 *db, NSString *table) {
    sqlite3_stmt *s = Prepare(db, @"SELECT 1 FROM sqlite_schema WHERE name=? COLLATE NOCASE AND type='table'");
    if (!s) return nil;
    sqlite3_bind_text(s, 1, table.UTF8String, -1, SQLITE_TRANSIENT);
    BOOL found = sqlite3_step(s) == SQLITE_ROW;
    sqlite3_finalize(s);
    if (!found) return nil;
    s = Prepare(db, [NSString stringWithFormat:@"SELECT * FROM %@ LIMIT 0", table]);
    if (!s) return nil;
    NSMutableSet *columns = [NSMutableSet set];
    for (int i = 0; i < sqlite3_column_count(s); i++) {
        const char *key = sqlite3_column_name(s, i);
        NSString *name = key ? [NSString stringWithUTF8String:key] : nil;
        if (name) [columns addObject:name.uppercaseString];
    }
    sqlite3_finalize(s);
    return columns;
}

static NSString *Field(NSSet *columns, NSString *field) {
    return [columns containsObject:[field substringFromIndex:2]] ? field : @"NULL";
}

static NSString *String(sqlite3_stmt *s, int i, int byteLimit) {
    if (sqlite3_column_type(s, i) != SQLITE_TEXT) return @"";
    const unsigned char *bytes = sqlite3_column_text(s, i);
    int n = sqlite3_column_bytes(s, i);
    if (!bytes || n < 1 || n > byteLimit || memchr(bytes, 0, n)) return @"";
    return [[NSString alloc] initWithBytes:bytes length:n encoding:NSUTF8StringEncoding] ?: @"";
}

static BOOL Digits(NSString *value) {
    if (!value.length || value.length > 32) return NO;
    for (NSUInteger i = 0; i < value.length; i++) {
        unichar c = [value characterAtIndex:i];
        if (c < '0' || c > '9') return NO;
    }
    return YES;
}

// Normalize device-specific addresses. Keep private LIDs separate from phone
// numbers, and omit status, broadcast, newsletter and invalid chat addresses.
static NSString *JID(NSString *raw) {
    if (!raw.length) return @"";
    NSArray<NSString *> *parts = [raw componentsSeparatedByString:@"@"];
    if (parts.count != 2) return @"";
    NSString *user = parts.firstObject, *domain = parts.lastObject.lowercaseString;
    if ([domain isEqual:@"g.us"]) {
        NSArray *segments = [user componentsSeparatedByString:@"-"];
        if (segments.count > 2 || !Digits(segments.firstObject) || !Digits(segments.lastObject)) return @"";
    } else {
        if ([domain isEqual:@"c.us"]) domain = @"s.whatsapp.net";
        if (![domain isEqual:@"s.whatsapp.net"] && ![domain isEqual:@"lid"]) return @"";
        for (NSString *separator in @[@":", @"."]) {
            NSRange r = [user rangeOfString:separator];
            if (r.location == NSNotFound) continue;
            if (!Digits([user substringFromIndex:NSMaxRange(r)])) return @"";
            user = [user substringToIndex:r.location];
        }
        if (!Digits(user)) return @"";
    }
    return [NSString stringWithFormat:@"%@@%@", user, domain];
}

static NSString *SafeMediaPath(NSString *path) {
    // Modern stores include Media/ in the path, older stores can be relative
    // to it. The backup reader only looks up files inside WhatsApp's media root.
    if (!path.length || [path containsString:@"\\"] || [path containsString:@":"] ||
        [path rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound)
        return @"";
    for (NSString *part in [path componentsSeparatedByString:@"/"])
        if (!part.length || [part isEqual:@"."] || [part isEqual:@".."]) return @"";
    return path;
}

static NSString *SafeName(NSString *value) {
    NSString *name = [value.lastPathComponent stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (name.length == 0 || [name lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 255 ||
        [name hasPrefix:@"."] || [name containsString:@"/"] || [name containsString:@"\\"] ||
        [name containsString:@":"] || [name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound)
        return @"";
    return name;
}

static NSString *Kind(sqlite3_int64 code) {
    switch (code) {
        case 0: case 7: return @"text"; // includes links
        case 1: return @"image";
        case 2: case 11: return @"video"; // GIFs are stored as videos
        case 3: return @"audio";
        case 8: return @"document";
        case 15: return @"sticker";
        default: return nil;
    }
}

// In many modern backups the owner's side of the envelope is entirely NULL.
// Do not infer the user's number from their contacts, a LID, or the device SIM.
static NSString *OwnerPhone(sqlite3 *db, NSSet *messages) {
    NSString *from = Field(messages, @"m.ZFROMJID"), *to = Field(messages, @"m.ZTOJID");
    if ([from isEqual:@"NULL"] && [to isEqual:@"NULL"]) return @"";
    // Keep the working set bounded even with millions of messages. A device
    // suffix may vary across messages from the same account.
    NSString *query = [NSString stringWithFormat:
        @"SELECT candidate FROM (SELECT CASE m.ZISFROMME WHEN 1 THEN %@ WHEN 0 THEN %@ END AS candidate "
         "FROM ZWAMESSAGE m) WHERE candidate LIKE '%%@s.whatsapp.net' OR candidate LIKE '%%@c.us'", from, to];
    sqlite3_stmt *s = Prepare(db, query);
    if (!s) return @"";
    NSString *phone = nil, *previousJID = nil;
    sqlite3_int64 count = 0;
    int status;
    while ((status = sqlite3_step(s)) == SQLITE_ROW) {
        @autoreleasepool {
            NSString *raw = String(s, 0, 128);
            if (![previousJID isEqual:raw]) {
                NSString *number = [JID(raw) componentsSeparatedByString:@"@"].firstObject;
                if (number.length < 6 || number.length > 15) continue;
                if (phone && ![phone isEqual:number]) break;
                phone = number;
                previousJID = raw;
            }
            count++;
        }
    }
    sqlite3_finalize(s);
    return status == SQLITE_DONE && count >= 2 ? phone : @"";
}

@implementation MWPhoneChats {
    sqlite3 *_db;
    NSString *_query;
}

+ (instancetype)openURL:(NSURL *)url error:(NSError **)error {
    MWPhoneChats *reader = [self new];
    if (![reader open:url error:error]) {
        [reader close];
        return nil;
    }
    return reader;
}

- (BOOL)open:(NSURL *)url error:(NSError **)error {
    struct stat info;
    char directory[PATH_MAX], resolved[PATH_MAX];
    if (!url.isFileURL || !realpath(url.URLByDeletingLastPathComponent.fileSystemRepresentation, directory) ||
        snprintf(resolved, sizeof(resolved), "%s/%s", directory, url.lastPathComponent.fileSystemRepresentation) >= PATH_MAX ||
        lstat(resolved, &info) || !S_ISREG(info.st_mode) ||
        sqlite3_open_v2(resolved, &_db,
                        SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW, NULL) != SQLITE_OK)
        return Fail(error, @"The WhatsApp message database could not be opened.");
    sqlite3_db_config(_db, SQLITE_DBCONFIG_DEFENSIVE, 1, NULL);
    sqlite3_db_config(_db, SQLITE_DBCONFIG_TRUSTED_SCHEMA, 0, NULL);
    sqlite3_limit(_db, SQLITE_LIMIT_LENGTH, 64 * 1024 * 1024);
    if (sqlite3_exec(_db, "PRAGMA query_only=ON; PRAGMA temp_store=MEMORY; BEGIN", NULL, NULL, NULL) != SQLITE_OK)
        return Fail(error, @"The WhatsApp message database is unreadable.");

    NSSet *m = Columns(_db, @"ZWAMESSAGE"), *c = Columns(_db, @"ZWACHATSESSION");
    NSSet *g = Columns(_db, @"ZWAGROUPMEMBER"), *a = Columns(_db, @"ZWAMEDIAITEM");
    if (!m || !c || ![[NSSet setWithArray:@[@"Z_PK", @"ZCHATSESSION", @"ZISFROMME", @"ZMESSAGEDATE", @"ZTEXT"]] isSubsetOfSet:m]
            || ![c containsObject:@"Z_PK"] || ![c containsObject:@"ZCONTACTJID"])
        return Fail(error, @"This backup uses an unsupported WhatsApp chat database format.");

    NSMutableString *joins = [@" FROM ZWAMESSAGE m JOIN ZWACHATSESSION c ON c.Z_PK=m.ZCHATSESSION" mutableCopy];
    if ([m containsObject:@"ZGROUPMEMBER"] && [g containsObject:@"Z_PK"])
        [joins appendString:@" LEFT JOIN ZWAGROUPMEMBER g ON g.Z_PK=m.ZGROUPMEMBER"];
    else g = nil;
    if ([m containsObject:@"ZMEDIAITEM"] && [a containsObject:@"Z_PK"])
        [joins appendString:@" LEFT JOIN ZWAMEDIAITEM a ON a.Z_PK=m.ZMEDIAITEM"];
    else if ([a containsObject:@"ZMESSAGE"])
        [joins appendString:@" LEFT JOIN ZWAMEDIAITEM a ON a.ZMESSAGE=m.Z_PK"];
    else a = nil;

    NSArray *fields = @[@"m.Z_PK", @"c.ZCONTACTJID", Field(c, @"c.ZCONTACTIDENTIFIER"), Field(c, @"c.ZPARTNERNAME"),
        @"m.ZISFROMME", @"m.ZMESSAGEDATE", Field(m, @"m.ZSTANZAID"), Field(m, @"m.ZFROMJID"),
        Field(g, @"g.ZMEMBERJID"), Field(g, @"g.ZCONTACTNAME"), @"m.ZTEXT",
        [m containsObject:@"ZMESSAGETYPE"] ? @"m.ZMESSAGETYPE" : @"0", Field(a, @"a.ZMEDIALOCALPATH"),
        Field(a, @"a.ZTITLE"), Field(a, @"a.ZAUTHORNAME"), Field(a, @"a.ZFILENAME")];

    NSMutableArray *filters = [NSMutableArray arrayWithObject:@"m.ZISFROMME IN (0,1)"];
    // ZFLAGS bit 17 is shared by observed iOS Chat Lock combinations (e.g. 131344
    // versus 272). Also check explicit flags whenever a store supplies them.
    if ([c containsObject:@"ZFLAGS"]) [filters addObject:@"(coalesce(c.ZFLAGS,0) & 131072)=0"];
    for (NSString *key in @[@"c.ZREMOVED", @"c.ZHIDDEN", @"c.ZISHIDDEN", @"c.ZLOCKED", @"c.ZISLOCKED",
                             @"c.ZCHATLOCK", @"c.ZCHATLOCKED", @"c.ZISCHATLOCKED", @"m.ZISDELETED", @"m.ZDELETED",
                             @"m.ZISREVOKED", @"m.ZREVOKED", @"m.ZISVIEWONCE", @"m.ZVIEWONCE", @"m.ZISEPHEMERAL",
                             @"m.ZEPHEMERALDURATION", @"m.ZEXPIRATIONDATE", @"a.ZISVIEWONCE", @"a.ZVIEWONCE"]) {
        NSSet *columns = [key hasPrefix:@"m."] ? m : [key hasPrefix:@"c."] ? c : a;
        if (![Field(columns, key) isEqual:@"NULL"]) [filters addObject:[NSString stringWithFormat:@"coalesce(%@,0)=0", key]];
    }
    _query = [NSString stringWithFormat:@"SELECT %@%@ WHERE %@ ORDER BY m.Z_PK",
              [fields componentsJoinedByString:@","], joins, [filters componentsJoinedByString:@" AND "]];
    sqlite3_stmt *count = Prepare(_db, @"SELECT count(*) FROM ZWAMESSAGE");
    if (!count || sqlite3_step(count) != SQLITE_ROW) {
        sqlite3_finalize(count);
        return Fail(error, @"The backup's WhatsApp messages could not be counted.");
    }
    _messageCount = (NSUInteger)sqlite3_column_int64(count, 0);
    sqlite3_finalize(count);
    _accountPhone = OwnerPhone(_db, m);
    return YES;
}

- (NSDictionary *)row:(sqlite3_stmt *)s {
    if (sqlite3_column_type(s, 4) != SQLITE_INTEGER || sqlite3_column_type(s, 11) != SQLITE_INTEGER) return nil;
    NSString *kind = Kind(sqlite3_column_int64(s, 11));
    if (!kind) return nil;
    NSString *chat = JID(String(s, 1, 128));
    if (!chat.length) return nil;
    if ([chat hasSuffix:@"@lid"]) {
        NSString *phone = JID(String(s, 2, 128));
        if ([phone hasSuffix:@"@s.whatsapp.net"]) chat = phone;
    }
    int type = sqlite3_column_type(s, 5);
    if (type != SQLITE_FLOAT && type != SQLITE_INTEGER) return nil;
    double seconds = sqlite3_column_double(s, 5);
    if (!isfinite(seconds) || seconds <= 0 || seconds > 3155760000.) return nil;
    long long timestamp = (long long)floor(seconds + NSTimeIntervalSince1970);
    BOOL mine = sqlite3_column_int(s, 4) != 0;
    NSString *sender = @"", *senderName = @"";
    if (mine) {
        if (_accountPhone.length) sender = [_accountPhone stringByAppendingString:@"@s.whatsapp.net"];
    } else if ([chat hasSuffix:@"@g.us"]) {
        sender = JID(String(s, 8, 128));
        senderName = String(s, 9, 1024);
        if (!sender.length) sender = JID(String(s, 7, 128));
        if ([sender hasSuffix:@"@g.us"]) sender = @"";
    } else sender = chat;

    NSString *text = String(s, 10, 1024 * 1024), *media = @"", *name = @"";
    if ([kind isEqual:@"text"]) {
        if (!text.length) return nil;
    } else {
        media = SafeMediaPath(String(s, 12, 4096));
        NSString *title = String(s, 13, 1024 * 1024);
        if ([kind isEqual:@"document"]) {
            name = String(s, 15, 1024);
            if (!name.length) name = String(s, 14, 1024);
            if (!name.length && title.length <= 1024 && title.pathExtension.length) name = title;
            name = SafeName(name);
            if ([title isEqual:name]) title = @"";
        }
        if (!name.length) name = SafeName(media);
        if (!text.length) text = title;
    }
    return @{@"chat":chat, @"title":String(s, 3, 4096), @"id":String(s, 6, 512), @"fromMe":@(mine),
             @"sender":sender, @"senderName":senderName, @"ts":@(timestamp), @"text":text,
             @"kind":kind, @"media":media, @"name":name, @"sourceRow":@(sqlite3_column_int64(s, 0))};
}

- (BOOL)enumerateMessages:(BOOL (^)(NSDictionary *))block error:(NSError **)error {
    sqlite3_stmt *s = _db ? Prepare(_db, _query) : NULL;
    if (!s) return Fail(error, @"Could not read WhatsApp conversations from this backup.");
    int status;
    while ((status = sqlite3_step(s)) == SQLITE_ROW) {
        @autoreleasepool {
            NSDictionary *row = [self row:s];
            if (row && !block(row)) break;
        }
    }
    sqlite3_finalize(s);
    if (status == SQLITE_ROW) {
        if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil];
        return NO;
    }
    return status == SQLITE_DONE || Fail(error, @"The WhatsApp database could not be read completely.");
}

- (void)close {
    if (_db) sqlite3_close_v2(_db);
    _db = NULL;
}

- (void)dealloc { [self close]; }
@end
