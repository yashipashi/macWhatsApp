#import "MWAppleReader.h"
#import "MWTimeline.h"
#import "ApplePreviewFixture.h"
#import <AppKit/AppKit.h>
#import <sqlite3.h>

#define Check(test) do { if (!(test)) { fprintf(stderr,"Apple reader check failed at line %d\n",__LINE__); abort(); } } while(0)

static void Run(sqlite3 *db,const char *query) {
    char *message=NULL;
    if (sqlite3_exec(db,query,NULL,NULL,&message)!=SQLITE_OK) {
        fprintf(stderr,"%s\n",message);
        sqlite3_free(message);
        abort();
    }
}

static void SetBlob(sqlite3 *db,int row,NSData *blob) {
    sqlite3_stmt *s=NULL;
    Check(sqlite3_prepare_v2(db,"UPDATE message SET attributedBody=? WHERE ROWID=?",-1,&s,NULL)==SQLITE_OK);
    sqlite3_bind_blob(s,1,blob.bytes,(int)blob.length,SQLITE_TRANSIENT);
    sqlite3_bind_int(s,2,row);
    Check(sqlite3_step(s)==SQLITE_DONE);
    sqlite3_finalize(s);
}

static NSData *TypedBody(NSString *text) {
    // Use Foundation itself to generate a typedstream from trusted test data.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    return [NSArchiver archivedDataWithRootObject:[[NSAttributedString alloc] initWithString:text]];
#pragma clang diagnostic pop
}

static NSString *Body(NSDictionary *row) {
    return row[@"content"][@"text"];
}

static void Fixture(NSURL *path) {
    MWAppleReader *reader=[[MWAppleReader alloc] initWithURL:path];
    NSError *error=nil;
    Check(![reader directHandles:&error] && error && ![NSFileManager.defaultManager fileExistsAtPath:path.path]);
    sqlite3 *db=NULL;
    Check(sqlite3_open(path.fileSystemRepresentation,&db)==SQLITE_OK);
    // This database stays open with all recent changes still in the WAL.
    Run(db,"PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;"
        "CREATE TABLE handle(id TEXT);"
        "CREATE TABLE chat(style INTEGER,guid TEXT,service_name TEXT,is_deleted INTEGER DEFAULT 0);"
        "CREATE TABLE chat_handle_join(chat_id INTEGER,handle_id INTEGER);"
        "CREATE TABLE chat_message_join(chat_id INTEGER,message_id INTEGER);"
        "CREATE TABLE attachment(mime_type TEXT,transfer_name TEXT);"
        "CREATE TABLE message_attachment_join(message_id INTEGER,attachment_id INTEGER);"
        "CREATE TABLE message(guid TEXT, date INTEGER, is_from_me INTEGER, handle_id INTEGER, service TEXT, text TEXT,"
        " attributedBody BLOB, associated_message_type INTEGER, associated_message_guid TEXT, associated_message_emoji TEXT,"
        " date_read INTEGER, date_delivered INTEGER, date_edited INTEGER, date_retracted INTEGER, is_deleted INTEGER);"
        "INSERT INTO handle VALUES ('+12025550100'),('mail@example.invalid'),('stranger@example.invalid'),('group-only'),('deleted');"
        "INSERT INTO chat(style,guid,service_name) VALUES (45,'iMessage;-;+12025550100','iMessage'),"
        " (45,'iMessage;-;mail@example.invalid','iMessage'),(43,'iMessage;+;chat123','iMessage'),"
        " (45,'iMessage;+;group','iMessage'),(45,'bad','iMessage'),(45,'iMessage;-;deleted','iMessage');"
        "UPDATE chat SET is_deleted=1 WHERE ROWID=6;"
        "INSERT INTO chat_handle_join VALUES (1,1),(2,2),(3,4),(4,4),(5,1),(5,3),(6,5);"
        "INSERT INTO message(guid,date,is_from_me,handle_id,service,text) VALUES "
        " ('A',550000000,0,1,'SMS','Before 👋'),"
        " ('B',550000100000000000,1,0,NULL,NULL),"
        " ('C',550000100000000000,0,1,'RCS','Photo follows ￼'),"
        " ('D',550000100000000001,0,2,'MMS',NULL),"
        " ('E',550000200000000000,0,2,'iMessage',NULL),"
        " ('F',550000201000000000,0,2,'iMessage',NULL),"
        " ('G',550000202000000000,0,2,'iMessage','Retracted'),"
        " ('H',550000203000000000,0,2,'iMessage','Trashed'),"
        " ('I',550000204000000000,0,3,'iMessage','Mismatched sender'),"
        " ('J',550000205000000000,0,1,'iMessage','Shared with group'),"
        " ('K',550000206000000000,0,1,'iMessage','Group'),"
        " ('L',550000207000000000,0,1,'iMessage','Multiple participants');"
        "UPDATE message SET date_read=550000150000000000,date_edited=550000110000000000 WHERE ROWID=2;"
        "UPDATE message SET date_retracted=550000210 WHERE ROWID=7;"
        "UPDATE message SET is_deleted=1 WHERE ROWID=8;"
        "INSERT INTO message(guid,date,is_from_me,handle_id,associated_message_type,associated_message_guid,associated_message_emoji) VALUES"
        " ('M',550000211000000000,1,0,2001,'p:0/A',NULL),"
        " ('N',550000212000000000,1,0,3001,'p:0/A',NULL),"
        " ('O',550000213000000000,0,2,2006,'bp:B','🐶'),"
        " ('P',550000214000000000,1,0,2000,'p:0/C',NULL);"
        "INSERT INTO chat_message_join VALUES (1,1),(2,2),(1,3),(2,4),(2,5),(2,6),(2,7),(2,8),(1,9),(1,10),(3,10),(3,11),(5,12),"
        " (1,13),(1,14),(2,15),(1,16);"
        "INSERT INTO attachment VALUES ('image/jpeg','x.jpg'),('application/pdf','count.pdf');"
        "INSERT INTO message_attachment_join VALUES (3,1),(4,2);");
    NSString *shortBody=@"שלום 📸\nTest", *longBody=[@"ABC" stringByPaddingToLength:300 withString:@"abcdefgh" startingAtIndex:0];
    SetBlob(db,2,TypedBody(shortBody));
    SetBlob(db,5,TypedBody(longBody));
    NSData *damaged=TypedBody(shortBody);
    SetBlob(db,6,[damaged subdataWithRange:NSMakeRange(0,damaged.length/2)]);
    error=nil;
    NSArray *handles=[reader directHandles:&error];
    Check(!error && [handles isEqual:(@[@"+12025550100",@"mail@example.invalid"])]);
    NSString *jid=@"12025550100@s.whatsapp.net";
    NSArray *rows=[reader messagesForHandles:handles chat:jid before:nil limit:20 error:&error];
    Check(!error && rows.count==6);
    Check([Body(rows[0]) isEqual:@"Before 👋"] && [rows[0][@"timestamp"] longLongValue]==1528307200);
    Check([rows[0][@"medium"] isEqual:@"SMS"] && [rows[0][@"sender"] isEqual:jid] && ![rows[0][@"from_me"] boolValue]);
    Check([rows[1][@"medium"] isEqual:@"iMessage"] && [rows[1][@"from_me"] boolValue] && [rows[1][@"apple"] boolValue]);
    Check([rows[1][@"status"] isEqual:@"read"] && [rows[1][@"read_at"] longLongValue]==1528307350 && [rows[1][@"edited"] boolValue]);
    Check([Body(rows[1]) isEqual:shortBody]);
    Check([rows[2][@"medium"] isEqual:@"RCS"] && [Body(rows[2]) containsString:@"[Photo]"]);
    Check([rows[3][@"medium"] isEqual:@"MMS"] && [Body(rows[3]) containsString:@"count.pdf"]);
    Check([Body(rows[4]) isEqual:longBody]);
    Check([Body(rows[5]) isEqual:@"[Message unavailable]"]);
    Check([rows[0][@"reactions"] count]==0 && [rows[1][@"reactions"][0][@"emoji"] isEqual:@"🐶"]);
    Check([rows[2][@"reactions"][0][@"emoji"] isEqual:@"❤️"]);
    // Time jumps use both approved addresses, skip ineligible rows at the
    // edges, and keep the second itself on the forward side of the split.
    MWAppleHistory *history=[[MWAppleHistory alloc] initWithReader:reader handles:handles chat:jid];
    Check([[history bounds:&error] isEqual:(@{@"first":@1528307200,@"last":@1528307401})]);
    MWAppleHistory *empty=[[MWAppleHistory alloc] initWithReader:reader handles:@[@"group-only"] chat:jid];
    MWAppleReader *again=[[MWAppleReader alloc] initWithURL:path];
    Check([history hasSameSelection:[[MWAppleHistory alloc] initWithReader:again handles:handles chat:jid]]);
    Check(![history hasSameSelection:empty]);
    Check(![history hasSameSelection:[[MWAppleHistory alloc] initWithReader:again handles:handles chat:@"elsewhere"]]);
    MWAppleReader *elsewhere=[[MWAppleReader alloc] initWithURL:[path URLByAppendingPathExtension:@"other"]];
    Check(![history hasSameSelection:[[MWAppleHistory alloc] initWithReader:elsewhere handles:handles chat:jid]]);
    Check([[empty bounds:&error] isEqual:(@{@"first":@0,@"last":@0})]);
    Check(![[empty pageAt:0 older:NO cursor:nil limit:1 error:&error][@"messages"] count]);
    NSDictionary *early=[history pageAt:1528307300 older:YES cursor:nil limit:1 error:&error];
    Check([early[@"messages"] isEqual:@[rows[0]]] && ![early[@"more"] boolValue]);
    NSDictionary *anchor=nil;
    for (NSUInteger i=1;i<rows.count;i++) {
        NSDictionary *later=[history pageAt:1528307300 older:NO cursor:anchor limit:1 error:&error];
        Check([later[@"messages"] isEqual:@[rows[i]]] && [later[@"more"] boolValue]==(i+1<rows.count));
        anchor=[later[@"messages"] lastObject];
    }
    Check(![[history pageAt:1528307300 older:NO cursor:anchor limit:1 error:&error][@"messages"] count]);
    for (NSInteger i=rows.count-2;i>=0;i--) {
        NSDictionary *prior=[history pageAt:1528307300 older:YES cursor:anchor limit:1 error:&error];
        Check([prior[@"messages"] isEqual:@[rows[i]]] && [prior[@"more"] boolValue]==(i>0));
        anchor=[prior[@"messages"] firstObject];
    }
    Check(!error && ![history pageAt:0 older:NO cursor:@{@"chat":@"other"} limit:1 error:&error] && error);
    error=nil;
    NSDictionary *oldest=nil;
    for (NSDictionary *expected in rows.reverseObjectEnumerator) {
        NSArray *page=[reader messagesForHandles:handles chat:jid before:oldest limit:1 error:&error];
        Check(page.count==1 && [page.firstObject isEqual:expected]);
        oldest=page.firstObject;
    }
    Check([reader messagesForHandles:handles chat:jid before:oldest limit:1 error:&error].count==0 && !error);
    Check([reader messagesForHandles:@[@"+12025550100"] chat:jid before:nil limit:99 error:&error].count==2);
    Check([reader messagesForHandles:@[@"' OR 1 --"] chat:jid before:nil limit:99 error:&error].count==0);
    Check([reader messagesForHandles:handles chat:@"g@g.us" before:nil limit:99 error:&error].count==0);
    Check(![reader messagesForHandles:handles chat:@"other" before:oldest limit:1 error:&error] && error);
    error=nil;
    Run(db,"INSERT INTO message(date,is_from_me,text) VALUES(650000000,1,'Legacy seconds');"
           "INSERT INTO chat_message_join VALUES(1,17)");
    NSArray *fresh=[reader messagesForHandles:handles chat:jid before:nil limit:1 error:&error];
    Check([Body(fresh.firstObject) isEqual:@"Legacy seconds"] && !error);
    Check([[history bounds:&error][@"last"] isEqual:@1628307200]);
    // Simulate a Messages album, a missing download and a pin. A one-row
    // page must never split an album or advance by its display bubble count.
    NSURL *base=[path.URLByDeletingLastPathComponent URLByAppendingPathComponent:@"Attachments/ab/12"];
    Check([NSFileManager.defaultManager createDirectoryAtURL:base withIntermediateDirectories:YES attributes:nil error:NULL]);
    NSBitmapImageRep *image=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:48 pixelsHigh:64
        bitsPerSample:8 samplesPerPixel:3 hasAlpha:NO isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    memset(image.bitmapData,0x43,image.bytesPerRow*64);
    NSData *jpeg=[image representationUsingType:NSBitmapImageFileTypeJPEG properties:@{}];
    Check([jpeg writeToURL:[base URLByAppendingPathComponent:@"photo.jpg"] atomically:YES]);
    NSString *card=@"BEGIN:VCARD\r\nVERSION:3.0\r\nFN:Park\r\nGEO:1.2;3.4\r\nEND:VCARD\r\n";
    Check([card writeToURL:[base URLByAppendingPathComponent:@"point.loc.vcf"] atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    Run(db,"ALTER TABLE attachment ADD COLUMN filename TEXT;"
           "ALTER TABLE attachment ADD COLUMN uti TEXT;"
           "INSERT INTO attachment VALUES ('image/jpeg','waiting.jpg','Attachments/ab/12/waiting.jpg',NULL),"
           "(NULL,'photo.jpg','~/Library/Messages/Attachments/ab/12/photo.jpg','public.jpeg'),"
           "('text/vcard','point.loc.vcf','Attachments/ab/12/point.loc.vcf',NULL);"
           "INSERT INTO message(date,is_from_me,text,service) VALUES(650000001,0,'￼First￼שלום￼','iMessage'),"
           "(650000002,1,'Meet here https://maps.apple.com/?q=Park&ll=1.2,3.4','iMessage');"
           "INSERT INTO chat_message_join VALUES(1,18),(1,19);"
           "INSERT INTO message_attachment_join VALUES(18,3),(18,4),(18,5);");
    NSArray *last=[reader messagesForHandles:handles chat:jid before:nil limit:1 error:&error];
    Check(last.count==1 && [last[0][@"content"][@"kind"] isEqual:@"location"] && [last[0][@"content"][@"caption"] isEqual:@"Meet here"]);
    NSArray *album=[reader messagesForHandles:handles chat:jid before:last.firstObject limit:1 error:&error];
    Check(album.count==1 && [album.firstObject[@"appleParts"] count]==3);
    Check([[history pageAt:1628307201 older:NO cursor:nil limit:1 error:&error][@"messages"] isEqual:album]);
    MWTimeline *timeline=[MWTimeline new];
    [timeline setPage:last older:NO more:YES];
    [timeline setPage:album older:YES more:YES];
    NSArray *shown=[timeline interleave:@[] complete:YES];
    Check(shown.count==4 && [shown[0][@"appleUnavailable"] boolValue] && [Body(shown[0]) containsString:@"First"]);
    Check([Body(shown[0]) containsString:@"File missing"] && [shown[0][@"appleCopyText"] isEqual:@"[Photo] First"]);
    Check(!shown[1][@"appleUnavailable"] && !shown[1][@"appleCopyText"] && [shown[1][@"content"][@"kind"] isEqual:@"image"]);
    Check([shown[1][@"content"][@"caption"] isEqual:@"שלום"] && [shown[1][@"content"][@"media"][@"height"] intValue]==64);
    Check([shown[2][@"content"][@"kind"] isEqual:@"location"] && [shown[2][@"content"][@"name"] isEqual:@"Park"]);
    Check([shown[0][@"mediumStart"] isEqual:@"iMessage"] && !shown[1][@"mediumStart"] && !shown[2][@"mediumStart"] && !shown[3][@"mediumStart"]);
    Check([NSSet setWithArray:[shown valueForKey:@"id"]].count==4 && timeline.apple.count==2);
    // A row inherits the first part's fields. Its transfer identifier must
    // never leak onto a different bubble when expanding the album.
    NSMutableDictionary *transferAlbum=[album.firstObject mutableCopy];
    NSMutableArray *pieces=[transferAlbum[@"appleParts"] mutableCopy];
    NSMutableDictionary *firstPart=[pieces[0] mutableCopy];
    firstPart[@"appleFetch"]=transferAlbum[@"appleFetch"]=@{@"transfer":@"first"};
    pieces[0]=firstPart;
    transferAlbum[@"appleParts"]=pieces;
    MWTimeline *isolated=[MWTimeline new];
    [isolated setPage:@[transferAlbum] older:NO more:NO];
    NSArray *bubbles=[isolated interleave:@[] complete:YES];
    Check(bubbles.count==3 && bubbles[0][@"appleFetch"] && !bubbles[1][@"appleFetch"] && !bubbles[2][@"appleFetch"]);
    Check([[reader messagesForHandles:handles chat:jid before:timeline.apple.firstObject limit:1 error:&error] isEqual:fresh]);
    Check([jpeg writeToURL:[base URLByAppendingPathComponent:@"waiting.jpg"] atomically:YES]);
    NSArray *updated=[reader messagesForHandles:handles chat:jid before:last.firstObject limit:1 error:&error];
    Check(!updated[0][@"appleUnavailable"] && [updated[0][@"content"][@"kind"] isEqual:@"image"]);
    Check([updated[0][@"content"][@"caption"] isEqual:@"First"] && [updated[0][@"id"] isEqual:album[0][@"id"]]);
    puts("PASS Messages album, local photo and caption, location card, Maps URL, late download and whole-record cursor");
    // Preserve individual album positions and include a second linked chat.
    NSMutableDictionary *query=[@{@"chat":jid,@"section":@"media",@"limit":@1} mutableCopy];
    NSDictionary *batch=[history sharedPage:query];
    Check([batch[@"more"] boolValue] && [batch[@"items"][0][@"id"] isEqual:@"apple:18:part:1"]);
    Check([batch[@"items"][0][@"medium"] isEqual:@"iMessage"]);
    Check([batch[@"items"][0][@"content"][@"media"][@"path"] hasSuffix:@"photo.jpg"]);
    query[@"cursor"]=batch[@"cursor"];
    MWAppleHistory *one=[[MWAppleHistory alloc] initWithReader:reader handles:@[handles.firstObject] chat:jid];
    Check(![one sharedPage:query]);
    query[@"older"]=@NO;
    Check(![history sharedPage:query]);
    query[@"older"]=@YES;
    batch=[history sharedPage:query];
    Check([batch[@"items"][0][@"id"] isEqual:@"apple:18"]);
    query[@"cursor"]=batch[@"cursor"];
    batch=[history sharedPage:query];
    Check([batch[@"items"][0][@"id"] isEqual:@"apple:3"] && ![batch[@"more"] boolValue]);
    Check([batch[@"items"][0][@"content"][@"text"] containsString:@"Unavailable"]);
    [query removeObjectForKey:@"cursor"];
    query[@"older"]=@NO; query[@"limit"]=@8; query[@"at"]=@1628307201;
    batch=[history sharedPage:query];
    Check(([[batch[@"items"] valueForKey:@"id"] isEqual:@[@"apple:18",@"apple:18:part:1"]]));
    // Only the cached texture is present. Both views should still agree on
    // the caption and the exact album position, then upgrade in place.
    NSURL *root=path.URLByDeletingLastPathComponent;
    NSDictionary *texture=MWTestPreviewContent(root);
    NSString *relative=texture[@"media"][@"appleOriginal"];
    Run(db,[NSString stringWithFormat:@"UPDATE message SET guid='11111111-2222-4333-8444-555555555555' WHERE ROWID=18;"
        "UPDATE attachment SET filename='~/Library/Messages/Attachments/%@',"
        "mime_type='image/heic',transfer_name='Sample.heic',uti='public.heic' WHERE ROWID=3",relative].UTF8String);
    NSDictionary *cached=[reader messagesForHandles:handles chat:jid before:last.firstObject limit:1 error:&error].firstObject;
    NSDictionary *shared=[history sharedPage:query][@"items"][0];
    Check([cached[@"id"] isEqual:shared[@"id"]] && [cached[@"id"] isEqual:@"apple:18"]);
    Check([cached[@"content"][@"media"][@"applePreview"] boolValue] && [cached[@"content"][@"caption"] isEqual:@"First"]);
    Check([cached[@"content"] isEqual:shared[@"content"]] && !cached[@"appleUnavailable"]);
    Check([cached[@"appleGUID"] isEqual:shared[@"appleGUID"]] && shared[@"appleRefresh"]);
    Check(!cached[@"appleFetch"] && !shared[@"appleFetch"]); // copied archive
    NSURL *original=[[root URLByAppendingPathComponent:@"Attachments"] URLByAppendingPathComponent:relative];
    Check([NSFileManager.defaultManager createDirectoryAtURL:original.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:NULL]);
    Check([jpeg writeToURL:original atomically:YES]);
    Check(MWAppleAttachmentNeedsRefresh(cached));
    NSDictionary *seek=@{@"chat":jid,@"section":@"media",@"older":@NO,@"limit":@1,@"cursor":shared[@"appleRefresh"]};
    NSDictionary *restored=[history sharedPage:seek][@"items"][0];
    Check(!restored[@"appleRefresh"]);
    Check([restored[@"id"] isEqual:shared[@"id"]] && !restored[@"content"][@"media"][@"applePreview"]);
    Check([restored[@"content"][@"media"][@"height"] integerValue]==64);
    puts("PASS preview-only album photo, identity and caption shared by the transcript and media browser, late original");
    query[@"older"]=@YES;
    Check(([[[history sharedPage:query][@"items"] valueForKey:@"id"] isEqual:@[@"apple:3"]]));
    query[@"section"]=@"docs";
    Check(([[[history sharedPage:query][@"items"] valueForKey:@"id"] isEqual:@[@"apple:4"]]));
    Check(![[one sharedPage:query][@"items"] count]);
    Run(db,"UPDATE message SET text='https://hidden.example.org' WHERE ROWID IN (7,8,9,10,11,12,13,14,15,16)");
    SetBlob(db,5,TypedBody(@"https://example.org/one and https://example.org/two"));
    query[@"section"]=@"links"; query[@"limit"]=@1;
    batch=[history sharedPage:query];
    Check([batch[@"items"][0][@"message"] isEqual:@"apple:5"] && [batch[@"items"][0][@"url"] hasSuffix:@"/two"]);
    query[@"cursor"]=batch[@"cursor"];
    batch=[history sharedPage:query];
    Check([batch[@"items"][0][@"url"] hasSuffix:@"/one"] && ![batch[@"more"] boolValue]);
    [query removeObjectForKey:@"cursor"];
    query[@"older"]=@NO; query[@"at"]=@0; query[@"limit"]=@12;
    batch=[history sharedPage:query];
    Check([batch[@"items"] count]==3 && [batch[@"items"][0][@"url"] hasSuffix:@"/one"]);
    Check([batch[@"items"][2][@"url"] hasPrefix:@"https://maps.apple.com"]);
    Check([[one sharedPage:query][@"items"] count]==1);
    puts("PASS shared Messages albums and files across handles, web links, tapback and group filtering, scoped date seeks and link cursors");
    Run(db,"DROP TABLE attachment; DROP TABLE message_attachment_join; DROP TABLE message;"
        "CREATE TABLE message(date INTEGER, is_from_me INTEGER, text TEXT);"
        "INSERT INTO message VALUES (400000000,0,'Minimal schema');");
    Check([Body([reader messagesForHandles:handles chat:jid before:nil limit:1 error:&error].firstObject) isEqual:@"Minimal schema"]);
    // Current stores index joins by date. Exercise the bounded seek path
    // and its fallback when deleted messages fill a whole candidate window.
    Run(db,"DELETE FROM chat_message_join; DELETE FROM message;"
        "ALTER TABLE message ADD COLUMN is_deleted INTEGER DEFAULT 0;"
        "ALTER TABLE chat_message_join ADD COLUMN message_date INTEGER;"
        "CREATE INDEX by_date ON chat_message_join(chat_id,message_date);"
        "WITH RECURSIVE counter(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM counter WHERE n<101) "
        "INSERT INTO message(date,is_from_me,text) SELECT 650000000000000000+n,1,'Msg '||n FROM counter;"
        "INSERT INTO chat_message_join SELECT 1,ROWID,date FROM message;");
    NSArray *newest=[reader messagesForHandles:handles chat:jid before:nil limit:4 error:&error];
    Check(newest.count==4 && [Body(newest.firstObject) isEqual:@"Msg 98"]);
    NSArray *earlier=[reader messagesForHandles:handles chat:jid before:newest.firstObject limit:4 error:&error];
    Check(earlier.count==4 && [Body(earlier.lastObject) isEqual:@"Msg 97"]);
    NSDictionary *head=[history pageAt:1628307200 older:NO cursor:nil limit:4 error:&error];
    Check([Body([head[@"messages"] firstObject]) isEqual:@"Msg 1"] && [head[@"more"] boolValue]);
    NSDictionary *next=[history pageAt:1628307200 older:NO cursor:[head[@"messages"] lastObject] limit:4 error:&error];
    Check([Body([next[@"messages"] firstObject]) isEqual:@"Msg 5"] && [next[@"more"] boolValue]);
    Run(db,"UPDATE message SET is_deleted=1 WHERE ROWID>10");
    newest=[reader messagesForHandles:handles chat:jid before:nil limit:4 error:&error];
    Check(newest.count==4 && [Body(newest.lastObject) isEqual:@"Msg 10"]);
    Check([[history bounds:&error] isEqual:(@{@"first":@1628307200,@"last":@1628307200})]);
    Run(db,"UPDATE message SET is_deleted=(ROWID<=98), date=date+ROWID*1000000000;"
           "UPDATE chat_message_join SET message_date=(SELECT date FROM message WHERE message.ROWID=message_id);");
    head=[history pageAt:1628307200 older:NO cursor:nil limit:4 error:&error];
    Check([Body([head[@"messages"] firstObject]) isEqual:@"Msg 99"] && ![head[@"more"] boolValue]);
    Check([[history bounds:&error] isEqual:(@{@"first":@1628307299,@"last":@1628307301})] && !error);
    puts("PASS direct Messages bounds, two-way indexed jumps, fractional ties, filtered edges, album and WAL updates");
    Run(db,"WITH RECURSIVE series(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM series WHERE n<4000) "
        "INSERT INTO message(date,is_from_me,text) SELECT 660000000000000000+n,1,'Message' FROM series;"
        "UPDATE message SET text='https://example.org/end' WHERE ROWID=4101;"
        "INSERT INTO chat_message_join SELECT 1,ROWID,date FROM message WHERE ROWID>101;");
    NSUInteger attempts=0;
    do {
        batch=[history sharedPage:query];
        Check(batch && ++attempts<8);
        query[@"cursor"]=batch[@"cursor"];
    } while ([batch[@"more"] boolValue]);
    Check(attempts>1 && [batch[@"items"][0][@"url"] hasSuffix:@"/end"]);
    puts("PASS sparse indexed Apple attachment pages across 4,000 subsecond ties");
    Run(db,"DROP TABLE chat_handle_join");
    Check(![reader directHandles:&error] && error);
    Check(![history bounds:&error] && ![history pageAt:0 older:NO cursor:nil limit:1 error:&error]);
    Check(sqlite3_close(db)==SQLITE_OK);
}

int main(void) {
    @autoreleasepool {
        NSURL *dir=[[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:NSUUID.UUID.UUIDString];
        Check([NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:NO attributes:nil error:NULL]);
        Fixture([dir URLByAppendingPathComponent:@"sample.db"]);
        Check([NSFileManager.defaultManager removeItemAtURL:dir error:NULL]);
        puts("PASS Messages read-only WAL snapshot, direct threads, typedstream, attachments, tapbacks, chronology and cursor ties");
    }
    return 0;
}
