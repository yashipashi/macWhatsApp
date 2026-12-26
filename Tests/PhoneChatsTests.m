#import "MWPhoneChats.h"
#import <sqlite3.h>
#import <assert.h>

static void Execute(sqlite3 *db, const char *sql) {
    int rc = sqlite3_exec(db, sql, NULL, NULL, NULL);
    if (rc != SQLITE_OK) fprintf(stderr, "Synthetic fixture SQL error: %s\n", sqlite3_errmsg(db));
    assert(rc == SQLITE_OK);
}

static sqlite3 *Create(NSURL *url) {
    sqlite3 *db = NULL;
    assert(sqlite3_open(url.fileSystemRepresentation, &db) == SQLITE_OK);
    return db;
}

static NSArray *ReadRows(MWPhoneChats *reader) {
    NSMutableArray *rows = [NSMutableArray array];
    NSError *error = nil;
    BOOL ok = [reader enumerateMessages:^BOOL(NSDictionary *row) {
        assert([NSJSONSerialization isValidJSONObject:row]);
        [rows addObject:row];
        return YES;
    } error:&error];
    assert(ok && !error);
    return rows;
}

static void TestModern(NSURL *url) {
    sqlite3 *db = Create(url);
    Execute(db,
        "PRAGMA journal_mode=WAL;"
        "CREATE TABLE ZWACHATSESSION (Z_PK INTEGER PRIMARY KEY,ZCONTACTJID TEXT,ZCONTACTIDENTIFIER TEXT,ZPARTNERNAME TEXT,"
        " ZREMOVED INTEGER,ZHIDDEN INTEGER,ZLOCKED INTEGER,ZFLAGS INTEGER);"
        "CREATE TABLE ZWAMESSAGE (Z_PK INTEGER PRIMARY KEY,ZCHATSESSION INTEGER,ZISFROMME INTEGER,"
        " ZMESSAGEDATE REAL,ZTEXT TEXT,ZMESSAGETYPE INTEGER,ZSTANZAID TEXT,ZFROMJID TEXT,ZTOJID TEXT,"
        " ZGROUPMEMBER INTEGER,ZMEDIAITEM INTEGER,ZISVIEWONCE INTEGER,ZEPHEMERALDURATION INTEGER);"
        "CREATE TABLE ZWAGROUPMEMBER (Z_PK INTEGER PRIMARY KEY,ZMEMBERJID TEXT,ZCONTACTNAME TEXT);"
        "CREATE TABLE ZWAMEDIAITEM (Z_PK INTEGER PRIMARY KEY,ZMEDIALOCALPATH TEXT,ZTITLE TEXT,ZAUTHORNAME TEXT);"
        "INSERT INTO ZWACHATSESSION VALUES"
        " (1,'10000000000000@lid','12125550102@s.whatsapp.net','ליה',0,0,0,272),"
        " (2,'12125550101-1234567890@g.us',NULL,'Family',0,0,0,256),"
        " (3,'12125550104@c.us',NULL,'Deleted',1,0,0,0),"
        " (4,'status@broadcast',NULL,'Status',0,0,0,0),"
        " (5,'12125550105@s.whatsapp.net',NULL,'Hidden',0,1,0,0),"
        " (6,'12125550106@s.whatsapp.net',NULL,'Locked',0,0,1,0),"
        " (7,'12125550107@s.whatsapp.net',NULL,'Chat Lock',0,0,0,131344),"
        " (8,'12125550108@s.whatsapp.net',NULL,'Locked Group',0,0,0,268566800);"
        "INSERT INTO ZWAGROUPMEMBER VALUES (1,'55555555555:4@lid','טל');"
        "INSERT INTO ZWAMEDIAITEM VALUES"
        " (11,'Media/555@lid/0/1/video.mp4','סרטון',NULL),"
        " (12,'Message/Media/555@lid/paper.pdf','Caption','../../Paper.pdf'),"
        " (13,'Media/../ChatStorage.sqlite','',NULL),"
        " (14,'/tmp/private.jpg','',NULL),"
        " (15,'Media/hello.webp',NULL,NULL),"
        " (16,'Media/voice.opus',NULL,NULL);"
        "INSERT INTO ZWAMESSAGE VALUES"
        " (1,1,0,760000001.9,'היי 👋'||char(10)||'Test',0,'a','10000000000000@lid','12125550101@s.whatsapp.net',NULL,11,0,0),"
        " (2,1,1,760000002.123,'https://example.org',7,'b','12125550101:11@s.whatsapp.net',NULL,NULL,NULL,0,0),"
        " (3,2,0,760000003,NULL,2,'c','12125550101-1234567890@g.us',NULL,1,11,0,0),"
        " (4,2,0,760000004,NULL,8,'d','12125550103:1@c.us',NULL,NULL,12,0,0),"
        " (5,1,0,760000005,'Caption from message',1,'e',NULL,NULL,NULL,13,0,0),"
        " (6,1,0,760000006,NULL,1,'f',NULL,NULL,NULL,14,0,0),"
        " (7,1,0,760000007,NULL,15,'g',NULL,NULL,NULL,15,0,0),"
        " (8,1,0,760000008,NULL,3,'h',NULL,NULL,NULL,16,0,0),"
        " (9,1,0,760000009,NULL,11,'i',NULL,NULL,NULL,11,0,0),"
        " (10,1,0,760000010,'Do not import',6,'j',NULL,NULL,NULL,NULL,0,0),"
        " (11,1,0,760000011,'Do not import',1,'k',NULL,NULL,NULL,13,1,0),"
        " (12,1,0,760000012,'Do not import',0,'l',NULL,NULL,NULL,NULL,0,3600),"
        " (13,1,2,760000013,'Do not import',0,'m',NULL,NULL,NULL,NULL,0,0),"
        " (14,1,0,NULL,'Do not import',0,'n',NULL,NULL,NULL,NULL,0,0),"
        " (15,1,0,760000015,'',0,'o',NULL,NULL,NULL,NULL,0,0);"
        "INSERT INTO ZWAMESSAGE(ZCHATSESSION,ZISFROMME,ZMESSAGEDATE,ZTEXT,ZMESSAGETYPE)"
        " SELECT Z_PK,0,760000100,'Hidden chat',0 FROM ZWACHATSESSION WHERE Z_PK > 2;");
    // Leave uncheckpointed rows in the WAL and make a second write after opening.
    NSError *error = nil;
    MWPhoneChats *reader = [MWPhoneChats openURL:url error:&error];
    assert(reader && !error && reader.messageCount == 21);
    assert([reader.accountPhone isEqual:@"12125550101"]);
    Execute(db, "INSERT INTO ZWAMESSAGE(ZCHATSESSION,ZISFROMME,ZMESSAGEDATE,ZTEXT,ZMESSAGETYPE,ZTOJID)"
                " VALUES(1,0,760000200,'Later',0,'12125550999@s.whatsapp.net');");
    NSArray *rows = ReadRows(reader);
    assert(rows.count == 9);
    assert([rows[0][@"chat"] isEqual:@"12125550102@s.whatsapp.net"] && [rows[0][@"title"] isEqual:@"ליה"]);
    assert([rows[0][@"sender"] isEqual:rows[0][@"chat"]] && [rows[0][@"id"] isEqual:@"a"]);
    assert([rows[0][@"text"] isEqual:@"היי 👋\nTest"] && [rows[0][@"media"] isEqual:@""]);
    assert([rows[0][@"ts"] longLongValue] == 1738307201 && ![rows[0][@"fromMe"] boolValue]);
    assert([rows[1][@"fromMe"] boolValue] && [rows[1][@"sender"] isEqual:@"12125550101@s.whatsapp.net"]);
    assert([rows[1][@"kind"] isEqual:@"text"] && [rows[1][@"text"] isEqual:@"https://example.org"]);
    assert([rows[2][@"chat"] isEqual:@"12125550101-1234567890@g.us"] && [rows[2][@"senderName"] isEqual:@"טל"]);
    assert([rows[2][@"sender"] isEqual:@"55555555555@lid"] && [rows[2][@"kind"] isEqual:@"video"]);
    assert([rows[2][@"text"] isEqual:@"סרטון"] && [rows[2][@"media"] isEqual:@"Media/555@lid/0/1/video.mp4"]);
    assert([rows[3][@"sender"] isEqual:@"12125550103@s.whatsapp.net"] && [rows[3][@"kind"] isEqual:@"document"]);
    assert([rows[3][@"name"] isEqual:@"Paper.pdf"] && [rows[3][@"text"] isEqual:@"Caption"]);
    assert([rows[3][@"media"] isEqual:@"Message/Media/555@lid/paper.pdf"]);
    assert([rows[4][@"kind"] isEqual:@"image"] && [rows[4][@"text"] isEqual:@"Caption from message"]);
    assert([rows[4][@"media"] isEqual:@""] && [rows[5][@"media"] isEqual:@""]);
    assert([rows[6][@"kind"] isEqual:@"sticker"] && [rows[7][@"kind"] isEqual:@"audio"]);
    assert([rows[8][@"kind"] isEqual:@"video"]);
    __block NSUInteger called = 0;
    BOOL ok = [reader enumerateMessages:^BOOL(NSDictionary *row) { return ++called < 2; } error:&error];
    assert(!ok && called == 2 && error.code == NSUserCancelledError);
    assert([ReadRows(reader) isEqual:rows]);
    [reader close];
    [reader close];
    assert(![reader enumerateMessages:^BOOL(NSDictionary *row) { return YES; } error:NULL]);
    reader = [MWPhoneChats openURL:url error:NULL];
    assert(reader && reader.messageCount == 22 && !reader.accountPhone.length);
    [reader close];
    sqlite3_close(db);
}

static void TestLegacy(NSURL *url) {
    sqlite3 *db = Create(url);
    Execute(db,
        "CREATE TABLE ZWACHATSESSION (Z_PK INTEGER PRIMARY KEY,ZCONTACTJID TEXT);"
        "CREATE TABLE ZWAMESSAGE (Z_PK INTEGER PRIMARY KEY,ZCHATSESSION INTEGER,ZISFROMME INTEGER,ZMESSAGEDATE REAL,"
        " ZTEXT TEXT,ZMESSAGETYPE INTEGER);"
        "CREATE TABLE ZWAMEDIAITEM (ZMESSAGE INTEGER,ZMEDIALOCALPATH TEXT,ZTITLE TEXT);"
        "INSERT INTO ZWACHATSESSION VALUES(1,'12125550102@c.us'),(2,'987654@lid');"
        "INSERT INTO ZWAMESSAGE VALUES(1,1,0,690000000,'Hi',0),(2,2,1,690000001,NULL,1);"
        "INSERT INTO ZWAMEDIAITEM VALUES(2,'pic.jpg','Hello');");
    sqlite3_close(db);
    NSData *before = [NSData dataWithContentsOfURL:url];
    MWPhoneChats *reader = [MWPhoneChats openURL:url error:NULL];
    NSArray *rows = ReadRows(reader);
    assert(rows.count == 2 && [rows[0][@"id"] isEqual:@""] && !reader.accountPhone.length);
    assert([rows[0][@"chat"] isEqual:@"12125550102@s.whatsapp.net"] && [rows[1][@"chat"] isEqual:@"987654@lid"]);
    assert([rows[1][@"name"] isEqual:@"pic.jpg"] && [rows[1][@"text"] isEqual:@"Hello"]);
    [reader close];
    assert([[NSData dataWithContentsOfURL:url] isEqual:before]);
    NSURL *link = [url.URLByDeletingLastPathComponent URLByAppendingPathComponent:@"link.sqlite"];
    assert([NSFileManager.defaultManager createSymbolicLinkAtURL:link withDestinationURL:url error:NULL]);
    assert(![MWPhoneChats openURL:link error:NULL]);
}

static void TestStreaming(NSURL *url) {
    sqlite3 *db = Create(url);
    Execute(db,
        "CREATE TABLE ZWACHATSESSION (Z_PK INTEGER PRIMARY KEY,ZCONTACTJID TEXT);"
        "CREATE TABLE ZWAMESSAGE (Z_PK INTEGER PRIMARY KEY,ZCHATSESSION INTEGER,ZISFROMME INTEGER,"
        " ZMESSAGEDATE REAL,ZTEXT TEXT,ZSTANZAID TEXT);"
        "INSERT INTO ZWACHATSESSION VALUES(1,'12125550102@s.whatsapp.net');"
        "WITH RECURSIVE entries(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM entries WHERE i<20000) "
        "INSERT INTO ZWAMESSAGE SELECT i,1,i%2,760000000+i,'Hello','entry-'||i FROM entries;");
    sqlite3_close(db);
    MWPhoneChats *reader = [MWPhoneChats openURL:url error:NULL];
    assert(reader.messageCount == 20000);
    __block NSInteger count = 0;
    BOOL ok = [reader enumerateMessages:^BOOL(NSDictionary *row) {
        count++;
        assert([row[@"sourceRow"] integerValue] == count);
        assert(([row[@"id"] isEqual:[NSString stringWithFormat:@"entry-%ld",(long)count]]));
        return YES;
    } error:NULL];
    assert(ok && count == 20000);
    [reader close];
}

static void TestInvalid(NSURL *url) {
    NSError *error = nil;
    assert(![MWPhoneChats openURL:url error:&error] && error);
    assert(![NSFileManager.defaultManager fileExistsAtPath:url.path]);
    sqlite3 *db = Create(url);
    Execute(db, "CREATE VIEW ZWACHATSESSION AS SELECT 1 AS Z_PK,'12125550101@c.us' AS ZCONTACTJID;"
                "CREATE TABLE ZWAMESSAGE (Z_PK INTEGER PRIMARY KEY,ZCHATSESSION INTEGER,ZISFROMME INTEGER,"
                " ZMESSAGEDATE REAL,ZTEXT TEXT);");
    sqlite3_close(db);
    assert(![MWPhoneChats openURL:url error:NULL]);
    assert([@"not a database" writeToURL:url atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert(![MWPhoneChats openURL:url error:NULL]);
}

int main(void) {
    @autoreleasepool {
        NSURL *directory = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES]
                             URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
        NSFileManager *fm = NSFileManager.defaultManager;
        assert([fm createDirectoryAtURL:directory withIntermediateDirectories:NO attributes:nil error:NULL]);
        TestModern([directory URLByAppendingPathComponent:@"modern.sqlite"]);
        TestLegacy([directory URLByAppendingPathComponent:@"legacy.sqlite"]);
        TestStreaming([directory URLByAppendingPathComponent:@"many.sqlite"]);
        TestInvalid([directory URLByAppendingPathComponent:@"invalid.sqlite"]);
        assert([fm removeItemAtURL:directory error:NULL]);
        puts("PASS iPhone ChatStorage schema variants, WAL snapshot, UTF-8, JIDs, media, filtering, cancellation and read-only checks");
    }
    return 0;
}
