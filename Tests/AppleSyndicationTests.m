// Exercise both Messages views against a synthetic home, including the
// separate Shared with You library. No real Messages or Photos data is used.
#import <AppKit/AppKit.h>
#import <sqlite3.h>
#import <assert.h>
#import "MWAppleReader.h"

static NSString *fixtureHome;
static NSString *TestHomeDirectory(void) { return fixtureHome; }
#define NSHomeDirectory TestHomeDirectory
#import "MWAppleAttachment.m"
#undef NSHomeDirectory

static void runSQL(sqlite3 *db, NSString *sql) {
    if (sqlite3_exec(db,sql.UTF8String,NULL,NULL,NULL)!=SQLITE_OK) {
        fprintf(stderr,"Fixture SQL failed: %s\n",sqlite3_errmsg(db));
        abort();
    }
}

static void makeParent(NSURL *file) {
    assert([NSFileManager.defaultManager createDirectoryAtURL:file.URLByDeletingLastPathComponent
        withIntermediateDirectories:YES attributes:nil error:NULL]);
}

static NSData *testJPEG(NSInteger width) {
    NSBitmapImageRep *rep=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:width pixelsHigh:32
        bitsPerSample:8 samplesPerPixel:3 hasAlpha:NO isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace
        bytesPerRow:0 bitsPerPixel:0];
    memset(rep.bitmapData,0x80,rep.bytesPerRow*32);
    return [rep representationUsingType:NSBitmapImageFileTypeJPEG properties:@{}];
}

static NSString *const chatID=@"12025550100@s.whatsapp.net";
static NSArray *albumParts(MWAppleReader *reader) {
    NSArray *rows=[reader messagesForHandles:@[@"+12025550100"] chat:chatID before:nil limit:2 error:NULL];
    assert(rows.count==1 && [rows[0][@"appleParts"] count]==8);
    return rows[0][@"appleParts"];
}

int main(void) { @autoreleasepool {
    char temp[PATH_MAX];
    assert(realpath(NSTemporaryDirectory().fileSystemRepresentation,temp));
    fixtureHome=[[NSString stringWithUTF8String:temp] stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSURL *home=[NSURL fileURLWithPath:fixtureHome isDirectory:YES];
    NSURL *messages=[home URLByAppendingPathComponent:@"Library/Messages"];
    NSURL *chat=[messages URLByAppendingPathComponent:@"chat.db"];
    NSURL *library=[home URLByAppendingPathComponent:@"Library/Photos/Libraries/Syndication.photoslibrary"];
    NSURL *photos=[library URLByAppendingPathComponent:@"database/Photos.sqlite"];
    makeParent(chat);
    makeParent(photos);
    sqlite3 *db=NULL, *assets=NULL;
    assert(sqlite3_open(chat.fileSystemRepresentation,&db)==SQLITE_OK);
    assert(sqlite3_open(photos.fileSystemRepresentation,&assets)==SQLITE_OK);
    NSString *guid=NSUUID.UUID.UUIDString;
    runSQL(db,[NSString stringWithFormat:
        @"CREATE TABLE handle(id TEXT); INSERT INTO handle VALUES('+12025550100');"
        "CREATE TABLE chat(style INTEGER,service_name TEXT); INSERT INTO chat VALUES(45,'iMessage');"
        "CREATE TABLE chat_handle_join(chat_id INTEGER,handle_id INTEGER); INSERT INTO chat_handle_join VALUES(1,1);"
        "CREATE TABLE chat_message_join(chat_id INTEGER,message_id INTEGER); INSERT INTO chat_message_join VALUES(1,1);"
        "CREATE TABLE message(guid TEXT,date INTEGER,is_from_me INTEGER,handle_id INTEGER,service TEXT,text TEXT);"
        "INSERT INTO message VALUES('%@',650000001,0,1,'iMessage',NULL);"
        "CREATE TABLE message_attachment_join(message_id INTEGER,attachment_id INTEGER);"
        "CREATE TABLE attachment(guid TEXT,mime_type TEXT,transfer_name TEXT,filename TEXT,uti TEXT,"
        "hide_attachment INTEGER,ck_record_id TEXT,transfer_state INTEGER,total_bytes INTEGER,is_commsafety_sensitive INTEGER);",guid]);
    runSQL(assets,@"CREATE TABLE ZADDITIONALASSETATTRIBUTES(ZASSET INTEGER,ZSYNDICATIONIDENTIFIER TEXT);"
        "CREATE TABLE ZASSET(Z_PK INTEGER PRIMARY KEY,ZUUID TEXT,ZHIDDEN INTEGER,ZTRASHEDSTATE INTEGER,"
        "ZCLOUDDELETESTATE INTEGER,ZBUNDLESCOPE INTEGER,ZKIND INTEGER);");

    // All photos share a leaf name. Only a unique match to the exact album
    // part with the right media type may supply a visible derivative.
    NSURL *original=nil, *firstPreview=nil;
    NSFileManager *fm=NSFileManager.defaultManager;
    for (int i=0;i<8;i++) {
        BOOL video=i==1;
        NSString *transfer=[NSString stringWithFormat:@"at_%d_%@",i,guid];
        NSString *name=video ? @"clip.mov" : @"photo.jpg";
        NSString *path=[NSString stringWithFormat:@"Attachments/af/00/%@/%@",transfer,name];
        NSURL *file=[messages URLByAppendingPathComponent:path];
        makeParent(file);
        if (i==0) original=file;
        runSQL(db,[NSString stringWithFormat:
            @"INSERT INTO attachment VALUES('%@','%@','%@','~/Library/Messages/%@','%@',0,'record%d',0,4096,%d);"
            "INSERT INTO message_attachment_join VALUES(1,%d);",
            transfer,video ? @"video/quicktime" : @"image/jpeg",name,path,
            video ? @"com.apple.quicktime-movie" : @"public.jpeg",i,i==5,i+1]);
        if (i==7) continue; // no corresponding asset
        int candidates=i==3 ? 2 : 1;
        for (int j=0;j<candidates;j++) {
            int key=i+1+10*j;
            NSString *uuid=NSUUID.UUID.UUIDString;
            runSQL(assets,[NSString stringWithFormat:
                @"INSERT INTO ZASSET VALUES(%d,'%@',%d,0,0,3,%d);"
                "INSERT INTO ZADDITIONALASSETATTRIBUTES VALUES(%d,'%@');",key,uuid,i==4,video || i==2,key,transfer]);
            NSURL *preview=[library URLByAppendingPathComponent:[NSString stringWithFormat:
                @"scopes/syndication/resources/derivatives/masters/%@/%@_4_5005_c.jpeg",[uuid substringToIndex:1],uuid]];
            makeParent(preview);
            if (i==0) firstPreview=preview;
            if (i==6) assert([fm createSymbolicLinkAtURL:preview withDestinationURL:firstPreview error:NULL]);
            else assert([testJPEG(48+i) writeToURL:preview atomically:YES]);
        }
    }
    assert(sqlite3_close(db)==SQLITE_OK && sqlite3_close(assets)==SQLITE_OK);

    MWAppleReader *reader=[[MWAppleReader alloc] initWithURL:chat];
    MWAppleHistory *history=[[MWAppleHistory alloc] initWithReader:reader handles:@[@"+12025550100"] chat:chatID];
    NSArray *parts=albumParts(reader);
    NSArray *grid=[history sharedPage:@{@"chat":chatID,@"section":@"media",@"older":@NO,@"limit":@10}][@"items"];
    assert(grid.count==8);
    for (NSUInteger i=0;i<2;i++) {
        NSDictionary *content=parts[i][@"content"], *media=content[@"media"];
        assert([content[@"kind"] isEqual:@"image"] && [media[@"applePreview"] boolValue]);
        assert([media[@"appleVideoPoster"] boolValue]==(i==1));
        assert([grid[i][@"content"] isEqual:content] && grid[i][@"appleRefresh"]);
        assert(MWAppleAttachmentIsCurrent(content) && !MWAppleAttachmentPrefix(content,8192));
        CGImageRef image=MWApplePreviewCreateImage(content,128);
        assert(image && CGImageGetWidth(image)==48+i && CGImageGetHeight(image)==32);
        CGImageRelease(image);
    }
    for (NSUInteger i=2;i<8;i++) {
        assert([parts[i][@"appleUnavailable"] boolValue]);
        assert(!grid[i][@"content"][@"media"]);
    }
    NSURL *copy=[home URLByAppendingPathComponent:@"Copy/chat.db"];
    makeParent(copy);
    assert([fm copyItemAtURL:chat toURL:copy error:NULL]);
    for (NSDictionary *part in albumParts([[MWAppleReader alloc] initWithURL:copy]))
        assert(!part[@"content"][@"media"]);
    assert([testJPEG(64) writeToURL:firstPreview atomically:YES]);
    assert(!MWAppleAttachmentIsCurrent(parts[0][@"content"]));
    assert(!MWApplePreviewCreateImage(parts[0][@"content"],128));
    assert([albumParts(reader)[0][@"content"][@"media"][@"width"] intValue]==64);
    grid=[history sharedPage:@{@"chat":chatID,@"section":@"media",@"older":@NO,@"limit":@10}][@"items"];
    assert(!MWAppleAttachmentNeedsRefresh(grid[0]));
    puts("PASS exact photo and video still, wrong type, duplicate, hidden, sensitive, symlink and copied Messages archive");

    assert([testJPEG(120) writeToURL:original atomically:YES]);
    assert(MWAppleAttachmentNeedsRefresh(grid[0]));
    NSDictionary *page=[history sharedPage:@{@"chat":chatID,@"section":@"media",@"older":@NO,
        @"cursor":grid[0][@"appleRefresh"],@"limit":@1}];
    NSDictionary *updated=[page[@"items"] firstObject];
    assert([updated[@"id"] isEqual:grid[0][@"id"]] && !updated[@"appleRefresh"]);
    assert([updated[@"content"][@"media"][@"width"] intValue]==120);
    assert(!updated[@"content"][@"media"][@"applePreview"]);
    assert([albumParts(reader)[0][@"content"] isEqual:updated[@"content"]]);
    assert([fm removeItemAtURL:home error:NULL]);
    puts("PASS exact refresh promotes a newly available Messages original in both views");
} return 0; }
