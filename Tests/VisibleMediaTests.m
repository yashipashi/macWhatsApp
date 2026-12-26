// Standalone policy tests. No application, user defaults, bridge or account.
#define MW_MEDIA_POLICY_TEST 1
#import "../Sources/MWVisibleMedia.m"
#import <assert.h>
#import "MWNotificationPolicy.h"

static NSDictionary *row(NSString *jid, NSString *mid, NSString *kind, NSNumber *size) {
    return @{@"chat":jid,@"id":mid,@"sender":@"peer",@"content":@{@"kind":kind,@"media":@{@"size":size}}};
}

static NSArray *plan(MWMediaQueue *queue, NSArray *visible, NSArray *nearby,
                     BOOL enabled, NSArray *blocked, NSTimeInterval now) {
    NSMutableDictionary *source=[NSMutableDictionary dictionary];
    for (MWRow *item in [visible arrayByAddingObjectsFromArray:nearby])
        if ([item[@"chat"] isEqual:@"A"]) source[item[@"id"]]=item;
    return [queue planForChat:@"A" visible:visible nearby:^NSArray *{ return nearby; }
         enabled:enabled blocked:blocked now:now lookup:^MWRow *(NSString *mid){ return source[mid]; }
         paths:[NSMutableArray array]];
}

static void testViewport(void) {
    MWRow *text=row(@"A",@"text",@"text",@10);
    MWRow *photo=row(@"A",@"photo",@"image",@100);
    NSMutableDictionary *apple=photo.mutableCopy;
    apple[@"apple"]=@YES;
    assert(!MWMediaRow(apple));
    assert(!plan([MWMediaQueue new],@[apple],@[apple],YES,@[],0).count);
    MWRow *clip=row(@"A",@"video",@"video",@(5*1024*1024));
    MWRow *sticker=row(@"A",@"sticker",@"sticker",@10);
    MWRow *file=row(@"A",@"file",@"document",@10);
    MWRow *large=row(@"A",@"large",@"video",@(5*1024*1024+1));
    MWRow *voice=row(@"A",@"voice",@"audio",@10);
    MWRow *unknown=row(@"A",@"unknown",@"image",@0);
    NSArray *immediate=@[photo,clip,sticker];
    NSArray *cold=@[file,large,voice,unknown];
    NSArray *ahead=@[clip,photo,sticker];
    MWMediaQueue *q=[MWMediaQueue new];
    NSArray *commands=plan(q,immediate,ahead,YES,@[],0);
    assert(commands.count==2 && [commands[0][@"message"] isEqual:@"photo"] &&
           [commands[1][@"message"] isEqual:@"video"]);
    assert(!plan(q,immediate,ahead,YES,@[],.06).count);
    assert(([q finish:@{@"chat":@"A",@"message":@"photo",@"error":@"gone"}]));
    commands=plan(q,immediate,ahead,YES,@[],.1);
    assert(commands.count==1 && [commands[0][@"message"] isEqual:@"sticker"]);
    q=[MWMediaQueue new];
    commands=plan(q,@[text],ahead,YES,@[],0);
    assert(commands.count==1 && [commands[0][@"message"] isEqual:@"video"] &&
           ![commands[0][@"manual"] boolValue]);
    // A speculative transfer leaves capacity for a newly visible item.
    commands=plan(q,@[photo],ahead,YES,@[],.06);
    assert(commands.count==1 && [commands[0][@"message"] isEqual:@"photo"]);
    q=[MWMediaQueue new];
    commands=plan(q,@[text],ahead,YES,@[],0);
    assert(commands.count==1);
    assert(([q finish:@{@"chat":@"A",@"message":@"video",@"path":@"/cached"}]));
    assert(!plan(q,@[text],@[photo,sticker],YES,@[],.06).count);
    // A first/last row change permits a new directional choice.
    assert(plan(q,@[row(@"A",@"other",@"text",@2)],@[sticker,photo],YES,@[],.12).count==1);
    for (MWRow *stop in cold) {
        q=[MWMediaQueue new];
        assert(!plan(q,@[text],@[stop],YES,@[],0).count);
        assert(!plan(q,@[stop],ahead,YES,@[],.1).count && q.deferred);
        assert(!plan(q,@[stop],ahead,YES,@[],.2).count && q.deferred);
        commands=plan(q,@[stop],ahead,YES,@[],.31);
        assert(!q.deferred && commands.count==1 && [commands[0][@"message"] isEqual:stop[@"id"]]);
    }
    q=[MWMediaQueue new];
    assert(!plan(q,@[text],ahead,NO,@[],0).count);
    assert(!plan(q,@[text],ahead,YES,nil,.1).count);
    assert(!plan(q,@[text],ahead,YES,@[@"peer"],.2).count);
    assert(!plan(q,@[photo],ahead,YES,@[@"peer"],.3).count);
    assert(!plan(q,@[],ahead,YES,@[],.4).count);
    assert(!plan(q,@[text],@[row(@"B",@"photo",@"image",@10)],YES,@[],.5).count);
    q.clearedChat=@"A";
    assert(!plan(q,@[text],ahead,YES,@[],.6).count);
    q.clearedChat=nil;
    NSMutableDictionary *once=photo.mutableCopy;
    once[@"view_once"]=@YES;
    assert(!plan(q,@[text],@[once],YES,@[],.7).count);
    // The row became view-once between rendering and the scheduled lookup.
    commands=[q planForChat:@"A" visible:@[text] nearby:^NSArray *{ return @[photo]; }
        enabled:YES blocked:@[] now:.8 lookup:^MWRow *(NSString *mid){
            return [mid isEqual:@"photo"] ? once : text;
        } paths:[NSMutableArray array]];
    assert(!commands.count);
    assert(!plan(q,@[text],[cold arrayByAddingObjectsFromArray:[cold arrayByAddingObject:photo]],YES,@[],.9).count);
    [q markAttempted:@[@"A",@"photo"]];
    assert(!plan(q,@[photo],@[],YES,@[],1).count);
    assert(plan(q,@[sticker],@[],NO,@[],1.1).count==1);
    puts("PASS visible priority, directional preload budget, privacy and large media settling");
}

static void testCoalescing(void) {
    MWMediaQueue *q=[MWMediaQueue new];
    __block NSUInteger count=0;
    [q scheduleForChat:@"A" perform:^{ count+=100; }];
    [q scheduleForChat:@"B" perform:^{ count+=100; }];
    for (NSUInteger i=0;i<200;i++) [q scheduleForChat:@"A" perform:^{ ++count; }];
    assert(q.generation==3 && !count);
    NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:2];
    while (!count && deadline.timeIntervalSinceNow>0)
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
    assert(count==1 && !q.scheduledChat);
    puts("PASS coalesced scroll requests and stale chat cancellation");
}

int main(void) {
    @autoreleasepool {
        testViewport();
        testCoalescing();
        NSDictionary *recent=@{@"timestamp":@100};
        assert(MWRecentNotification(@{},recent,160));
        assert(!MWRecentNotification(@{},recent,161));
        assert(!MWRecentNotification(@{},@{},160));
        assert(!MWRecentNotification(@{@"archived":@YES},recent,101));
        assert(!MWRecentNotification(@{@"locked":@YES},recent,101));
        assert(!MWRecentNotification(nil,recent,101));
        puts("PASS notification age limit and archived and locked chat suppression");
        assert(MWMediaChat(@{@"kind":@"direct"}));
        assert(MWMediaChat(@{@"kind":@"group"}));
        assert(!MWMediaChat(@{@"kind":@"broadcast"}));
        for (NSString *flag in @[@"locked",@"archived",@"left"])
            assert(!MWMediaChat(@{@"kind":@"direct",flag:@YES}));
        MWMediaQueue *queue=[MWMediaQueue new];
        MWRow *image=row(@"A",@"1",@"image",@(64*1024*1024));
        MWRow *clip=row(@"B",@"1",@"video",@500);
        MWRow *voice=row(@"B",@"2",@"audio",@500);
        NSUserDefaults *isolated=[[NSUserDefaults alloc] initWithSuiteName:NSUUID.UUID.UUIDString];
        assert(MWAutoMediaEnabled(isolated,@"A"));
        [isolated setBool:NO forKey:@"A.AutoMedia"];
        assert(!MWAutoMediaEnabled(isolated,@"A") && MWAutoMediaEnabled(isolated,@"B"));
        [isolated removeObjectForKey:@"A.AutoMedia"];
        assert(MWCanAutoLoad(clip,YES) && !MWCanAutoLoad(clip,NO));
        assert(MWCanAutoLoad(row(@"A",@"4",@"sticker",@15),NO));
        assert(MWCanAutoLoad(row(@"A",@"5",@"document",@15),YES));
        assert(!MWCanAutoLoad(row(@"A",@"5",@"document",@15),NO));
        NSString *gone=@"No longer available on WhatsApp's servers";
        for (NSString *error in @[@"the CDN rejected the media reference: MediaFailure { preparation: None, iq_kind: None, iq_code: None, http_status: Some(403), io_kind: None }", @"status: 404", @"HTTP 410", @"403 Forbidden"])
            assert([MWDownloadNotice(error) isEqual:gone]);
        assert(![MWDownloadNotice(@"http_status: Some(4030)") isEqual:gone]);
        assert(![MWDownloadNotice(@"MediaFailure { secrets }") containsString:@"secrets"]);
        for (NSString *kind in @[@"phone_only",@"revoked",@"interactive"])
            assert(![queue request:row(@"A",@"1",kind,@10) chat:@"A"]);
        assert(![queue request:row(@"A",@"1",@"image",@(64*1024*1024+1)) chat:@"A"]);
        assert([[MWMediaQueue new] request:row(@"A",@"1",@"image",@0) chat:@"A"]);
        assert(![queue request:image chat:@"B"]);
        NSMutableDictionary *mut=image.mutableCopy;
        mut[@"status"]=@"pending"; assert(![queue request:mut chat:@"A"]);
        mut[@"status"]=@"failed"; assert(![queue request:mut chat:@"A"]);
        mut[@"status"]=@"sent"; mut[@"view_once"]=@YES; assert(![queue request:mut chat:@"A"]);
        mut[@"view_once"]=@NO;
        mut[@"content"]=@{@"kind":@"image",@"view_once":@YES,@"media":@{@"size":@50}};
        assert(![queue request:mut chat:@"A"]);
        mut[@"content"]=@{@"kind":@"image",@"media":@{@"size":@50,@"path":@"/cached"}};
        assert(![queue request:mut chat:@"A"]);
        queue.clearedChat=@"A"; assert(![queue request:image chat:@"A"]);
        queue.clearedChat=nil;
        MWRow *command=[queue request:image chat:@"A"];
        assert([command[@"type"] isEqual:@"Download"] && command[@"manual"]==(__bridge id)kCFBooleanFalse);
        assert(![queue request:image chat:@"A"]);
        assert([queue request:clip chat:@"B"]);
        assert(![queue request:voice chat:@"B"]);
        assert((![queue finish:@{@"chat":@"B",@"message":@"1",@"card":@0}]));
        assert((![queue finish:@{@"chat":@"C",@"message":@"1"}]));
        assert(([queue finish:@{@"chat":@"B",@"message":@"1",@"error":@"Expired"}]));
        assert(![queue request:clip chat:@"B"]);
        assert([queue request:voice chat:@"B"]);

        NSFileManager *fm=NSFileManager.defaultManager;
        char base[PATH_MAX];
        assert(realpath(NSTemporaryDirectory().fileSystemRepresentation,base));
        NSString *cache=[@(base) stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        NSString *dir=[cache stringByAppendingPathComponent:@"media"];
        NSString *path=[dir stringByAppendingPathComponent:@"example.jpg"];
        assert([fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL]);
        assert(MWCacheFileMissing(cache,path));
        assert(!MWCacheFileMissing(cache,[cache stringByAppendingPathComponent:@"downloads/file"]));
        assert(!MWCacheFileMissing(cache,[dir stringByAppendingPathComponent:@"../external/file"]));
        assert([fm createFileAtPath:path contents:[NSData data] attributes:nil]);
        assert(!MWCacheFileMissing(cache,path));
        NSString *link=[cache stringByAppendingPathComponent:@"stickers"];
        assert([fm createSymbolicLinkAtPath:link withDestinationPath:dir error:NULL]);
        assert(!MWCacheFileMissing(cache,[link stringByAppendingPathComponent:@"missing"]));
        NSURL *resources = [NSURL fileURLWithPath:cache isDirectory:YES];
        NSURL *languages = [resources URLByAppendingPathComponent:@"MWLanguages" isDirectory:YES];
        assert([fm createDirectoryAtURL:languages withIntermediateDirectories:YES attributes:nil error:NULL]);
        NSString *translated = @"פג הזמן להורדה";
        NSDictionary *fixture = @{@"Language":@"עברית", @"Download timed out":translated};
        assert([fixture writeToURL:[languages URLByAppendingPathComponent:@"he.plist"] error:NULL]);
        assert(MWConfigureLanguage(@"he", @[], resources));
        assert([MWDownloadNotice(@"Download timed out") isEqual:translated]);
        assert([MWDownloadNotice(translated) isEqual:translated]);
        assert(![MWDownloadNotice([translated stringByAppendingString:@" private path"]) containsString:@"private"]);
        assert(MWConfigureLanguage(@"en", @[], resources));
        assert([fm removeItemAtPath:cache error:NULL]);
        puts("Visible media policy tests passed");
    }
    return 0;
}
