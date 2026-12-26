// Synthetic avatar and sidebar fixtures. No account, network or live window.
#import "MWViews.h"
#import "MWFonts.h"
#import "MWLocalization.h"
#include <assert.h>
#include <time.h>

static MWRow *chat(NSUInteger i) {
    return @{@"id":[NSString stringWithFormat:@"contact-%lu",i],
             @"name":[NSString stringWithFormat:@"Contact %lu",i],
             @"last_activity":@(1750000000+i*60),
             @"unread":@(i%3==0 ? 3 : 0), @"pinned":@(i%5==0),
             @"last":@{@"summary":@"שלום, the weather is nice\nthis afternoon",
                       @"from_me":@(i%2==0), @"status":@"read"}};
}

static void writeFixture(NSString *path, NSInteger width, NSInteger height) {
    NSBitmapImageRep *rep=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
        pixelsWide:width pixelsHigh:height bitsPerSample:8 samplesPerPixel:3
        hasAlpha:NO isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    assert(rep.bitmapData);
    memset(rep.bitmapData,0x7f,height*rep.bytesPerRow);
    NSData *data=[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    assert([data writeToFile:path atomically:YES]);
}
static NSImage *waitForImage(MWAvatar *avatar) {
    NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:3];
    while (![avatar valueForKey:@"image"] && deadline.timeIntervalSinceNow>0)
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.005]];
    NSImage *image=[avatar valueForKey:@"image"];
    assert(image);
    return image;
}
static void testAvatars(NSString *path) {
    MWAvatar *header=[MWAvatar new];
    MWChatCell *cell=[[MWChatCell alloc] initWithFrame:NSMakeRect(0,0,338,MWChatRowHeight())];
    MWAvatar *icon=[cell valueForKey:@"avatar"];
    MWRow *first=chat(1), *second=chat(2);
    writeFixture(path,1024,512);
    [header update:first path:path];
    [cell configure:first path:path draft:nil activity:nil active:YES hit:nil];
    assert(![header valueForKey:@"image"] && ![icon valueForKey:@"image"]);
    NSImage *shared=waitForImage(icon);
    assert(shared==[header valueForKey:@"image"]);
    assert(shared.representations.firstObject.pixelsWide==96 && shared.representations.firstObject.pixelsHigh==48);

    [cell updateAvatarForChatID:second[@"id"] path:nil];
    assert(shared==[icon valueForKey:@"image"]);
    [cell prepareForReuse];
    assert(![icon valueForKey:@"image"] && ![icon valueForKey:@"chatID"]);
    [cell configure:first path:path draft:nil activity:nil active:YES hit:nil];
    assert(shared==[icon valueForKey:@"image"]);
    // A changed profile can overwrite its existing file.
    writeFixture(path,512,1024);
    [MWAvatar invalidatePath:path];
    assert(![header valueForKey:@"image"] && ![icon valueForKey:@"image"]);
    [header update:first path:path];
    [cell updateAvatarForChatID:first[@"id"] path:path];
    NSImage *replacement=waitForImage(header);
    assert(replacement!=shared && replacement==[icon valueForKey:@"image"]);
    assert(replacement.representations.firstObject.pixelsWide==48 && replacement.representations.firstObject.pixelsHigh==96);

    // Neither a late completion nor a late avatar event can repopulate a reused row.
    [MWAvatar purgeCache];
    assert(![header valueForKey:@"image"] && ![icon valueForKey:@"image"]);
    [cell configure:first path:path draft:nil activity:nil active:NO hit:nil];
    [header update:first path:path];
    [cell configure:second path:nil draft:nil activity:nil active:NO hit:nil];
    [cell updateAvatarForChatID:first[@"id"] path:path];
    waitForImage(header);
    assert(![icon valueForKey:@"image"] && ![icon valueForKey:@"path"]);
    [cell updateAvatarForChatID:second[@"id"] path:path];
    assert([icon valueForKey:@"image"]);
    [cell updateAvatarForChatID:second[@"id"] path:nil];
    assert(![icon valueForKey:@"image"]);

    // A new account/session must decode its own pixels even at an identical path.
    [MWAvatar purgeCache];
    [header update:first path:path];
    [MWAvatar purgeCache];
    writeFixture(path,512,512);
    [cell configure:second path:path draft:nil activity:nil active:NO hit:nil];
    NSImage *fresh=waitForImage(icon);
    assert(fresh.representations.firstObject.pixelsWide==96 && fresh.representations.firstObject.pixelsHigh==96);
    assert(![header valueForKey:@"image"]);
    [MWAvatar purgeCache];
}
static void testSidebar(void) {
    MWChatCell *cell=[[MWChatCell alloc] initWithFrame:NSMakeRect(0,0,338,MWChatRowHeight())];
    MWRow *first=chat(0), *other=chat(5);
    NSView *badge=[cell valueForKey:@"badge"];
    NSView *pin=[cell valueForKey:@"pin"], *background=[cell valueForKey:@"background"];
    NSTextField *preview=[cell valueForKey:@"preview"], *name=[cell valueForKey:@"name"], *count=[cell valueForKey:@"count"];
    [cell configure:first path:nil draft:nil activity:nil active:YES hit:nil];
    [cell layoutSubtreeIfNeeded];
    assert(!badge.hidden && pin.hidden && !background.hidden);
    assert(preview.maximumNumberOfLines==2 && preview.cell.truncatesLastVisibleLine);
    assert(preview.lineBreakMode==NSLineBreakByWordWrapping && NSMinX(preview.frame)==NSMinX(name.frame));
    assert(NSHeight(preview.frame)>=2*preview.font.pointSize);
    assert([count.stringValue isEqual:@"3"] && [name.stringValue isEqual:first[@"name"]]);
    assert(![preview.stringValue containsString:@"\n"]);
    badge.needsDisplay=background.needsDisplay=NO;
    [cell configure:first path:nil draft:nil activity:nil active:YES hit:nil];
    assert(!cell.needsLayout && !badge.needsDisplay && !background.needsDisplay);
    [cell configure:first path:nil draft:@"saved" activity:nil active:NO hit:nil];
    assert(background.hidden && [preview.stringValue hasSuffix:@"saved"]);
    [cell configure:first path:nil draft:@"saved" activity:@"RecordingAudio" active:NO hit:nil];
    assert([preview.stringValue isEqual:@"Recording…"]);
    [cell configure:first path:nil draft:@"saved" activity:@"RecordingAudio" active:YES
               hit:@{@"timestamp":@0, @"content":@{@"text":@"Found it"}}];
    assert([preview.stringValue isEqual:@"Found it"] && badge.hidden && !pin.hidden);
    [cell prepareForReuse];
    [cell configure:other path:nil draft:nil activity:nil active:NO hit:nil];
    assert([name.stringValue isEqual:other[@"name"]] && badge.hidden && !pin.hidden && background.hidden);
    [cell configure:first path:nil draft:nil activity:nil active:YES hit:nil];
    assert(!badge.hidden && pin.hidden && !background.hidden);

    MWAvatar *avatar=[cell valueForKey:@"avatar"];
    assert(NSEqualSizes(avatar.frame.size,NSMakeSize(40,40)));
    [avatar update:@{@"id":@"15555550101@s.whatsapp.net"} path:nil];
    assert([[avatar valueForKey:@"anonymous"] boolValue]);
    [avatar update:@{@"id":@"second",@"name":@"unknown@example.org"} path:nil];
    assert([[avatar valueForKey:@"anonymous"] boolValue]);
    [avatar update:@{@"id":@"second",@"name":@"Taylor"} path:nil];
    assert(![[avatar valueForKey:@"anonymous"] boolValue]);
    [avatar update:@{@"id":@"third",@"kind":@"group",@"name":@"unknown@example.org"} path:nil];
    assert(![[avatar valueForKey:@"anonymous"] boolValue]);

    NSButton *button=MWButton(@"plus",@"",nil,NULL);
    NSColor *normal=button.contentTintColor;
    button.tag=902;
    assert([button.contentTintColor isEqual:NSColor.labelColor]);
    button.tag=901;
    assert([button.contentTintColor isEqual:normal]);
}

static void testSidebarHitTesting(void) {
    // A real row view, but no window, live account or user mouse events.
    NSRect frame=NSMakeRect(0,0,275,MWChatRowHeight());
    NSView *host=[[NSView alloc] initWithFrame:frame];
    NSTableRowView *row=[[NSTableRowView alloc] initWithFrame:frame];
    MWChatCell *cell=[[MWChatCell alloc] initWithFrame:frame];
    [host addSubview:row]; [row addSubview:cell];
    NSString *url=@"https://example.org/0123456789abcdefghijklmnopqrstuvwxyz/0123456789abcdefghijklmnopqrstuvwxyz/0123456789abcdefghijklmnopqrstuvwxyz";
    MWRow *conversation=@{@"id":@"rtl",@"name":@"משפחה וחברים מהעיר ומהכפר בדרך לים",
                           @"unread":@3,@"last_activity":@1750000000,@"last":@{@"summary":url}};
    for (MWRow *item in @[conversation,chat(5)]) {
        [cell configure:item path:nil draft:nil activity:nil active:item==conversation hit:nil];
        [cell layoutSubtreeIfNeeded];
        for (NSString *key in @[@"name",@"time",@"preview",@"count",@"avatar",@"badge",@"pin",@"background"]) {
            NSView *child=[cell valueForKey:key];
            if ([child isKindOfClass:NSTextField.class]) {
                NSTextField *label=(NSTextField *)child;
                assert(!label.editable && !label.selectable);
            }
            if (child.isHiddenOrHasHiddenAncestor) continue;
            NSPoint middle=NSMakePoint(NSMidX(child.bounds),NSMidY(child.bounds));
            assert([host hitTest:[child convertPoint:middle toView:host]]==row);
        }
        NSTextField *preview=[cell valueForKey:@"preview"], *name=[cell valueForKey:@"name"], *time=[cell valueForKey:@"time"];
        assert(preview.clipsToBounds && preview.maximumNumberOfLines==2 && preview.cell.truncatesLastVisibleLine);
        assert(NSMaxY(preview.frame)<=NSHeight(frame) && NSMaxX(name.frame)<NSMinX(time.frame));
        assert([name.stringValue isEqual:item[@"name"]]);
        if (item==conversation) assert([preview.stringValue isEqual:url]);
        [cell prepareForReuse];
    }
}

static void testLongPreviews(void) {
    MWChatCell *cell=[[MWChatCell alloc] initWithFrame:NSMakeRect(0,0,348,MWChatRowHeight())];
    NSTextField *preview=[cell valueForKey:@"preview"];
    NSString *start=[@"שלום\n" stringByPaddingToLength:511 withString:@"x" startingAtIndex:0];
    NSString *prefix=[start stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    for (NSString *sequence in @[@"👩🏽‍💻",@"a\u0301"]) {
        NSString *body=[NSString stringWithFormat:@"%@%@ %@",start,sequence,
            [@"" stringByPaddingToLength:16384 withString:@"long line\n" startingAtIndex:0]];
        MWRow *entry=@{@"id":@"demo",@"name":@"Demo",@"last":@{@"summary":body}};
        MWRow *hit=@{@"content":@{@"text":body}};
        NSString *shortText=[prefix stringByAppendingString:@"…"];
        [cell configure:entry path:nil draft:nil activity:nil active:NO hit:nil];
        assert([preview.stringValue isEqual:shortText]);
        cell.previewAuthor=@"Alice";
        [cell configure:entry path:nil draft:nil activity:nil active:NO hit:nil];
        assert([preview.stringValue isEqual:[@"Alice: " stringByAppendingString:shortText]]);
        [cell configure:entry path:nil draft:body activity:nil active:YES hit:nil];
        assert([preview.stringValue isEqual:[MWL(@"Draft: ") stringByAppendingString:shortText]]);
        [cell configure:entry path:nil draft:body activity:nil active:YES hit:hit];
        assert([preview.stringValue isEqual:shortText]);
        assert([MWText(hit) isEqual:body] && [entry[@"last"][@"summary"] isEqual:body]);
        [cell prepareForReuse];
        cell.previewAuthor=nil;
        [cell configure:chat(1) path:nil draft:nil activity:nil active:NO hit:nil];
        assert([preview.stringValue isEqual:@"שלום, the weather is nice this afternoon"]);
    }
}

static void testListFonts(void) {
    // Change just this process's in-memory defaults and use the same cell for
    // every preference change, including a mirrored layout and a reset.
    NSUserDefaults *prefs=NSUserDefaults.standardUserDefaults;
    NSDictionary *previous=[prefs volatileDomainForName:NSArgumentDomain];
    NSMutableDictionary *args=previous.mutableCopy;
    args[MWFontKey(@"List")]=@{};
    args[@"Accent"]=@0;
    [prefs setVolatileDomain:args forName:NSArgumentDomain];
    assert([MWAccent() isEqual:NSColor.controlAccentColor] && MWChatRowHeight()==74);
    MWChatCell *cell=[[MWChatCell alloc] initWithFrame:NSMakeRect(0,0,310,MWChatRowHeight())];
    MWRow *row=chat(0);
    NSTextField *name=[cell valueForKey:@"name"], *preview=[cell valueForKey:@"preview"], *time=[cell valueForKey:@"time"];
    MWPane *background=[cell valueForKey:@"background"], *badge=[cell valueForKey:@"badge"];
    NSView *avatar=[cell valueForKey:@"avatar"];
    [cell configure:row path:nil draft:nil activity:nil active:YES hit:nil];
    [cell layoutSubtreeIfNeeded];
    NSFont *defaultName=name.font;
    assert([preview.font isEqual:MWListFont()] && [background.fill isEqual:NSColor.selectedContentBackgroundColor]);
    assert([name.textColor isEqual:NSColor.alternateSelectedControlTextColor]);

    NSDictionary *menlo=@{@"face":@"Menlo-Regular",@"size":@18};
    args[MWFontKey(@"List")]=menlo;
    args[MWFontKey(@"Message")]=menlo;
    args[@"Accent"]=@0x8152bd;
    [prefs setVolatileDomain:args forName:NSArgumentDomain];
    assert([MWAccent() isEqual:MWColor(0x8152bd)]);
    MWInput *input=[[MWInput alloc] initWithFrame:NSMakeRect(0,0,310,80)];
    assert([input.font isEqual:MWMessageFont()]);
    [cell setFrameSize:NSMakeSize(310,MWChatRowHeight())];
    [cell configure:row path:nil draft:nil activity:nil active:YES hit:nil];
    [cell layoutSubtreeIfNeeded];
    assert([name.font.fontName isEqual:@"Menlo-Regular"] && name.font.pointSize==18 && [preview.font isEqual:name.font]);
    assert([background.fill isEqual:MWAccent()] && [name.textColor isEqual:NSColor.whiteColor]);
    assert([preview.textColor isEqual:name.textColor]);
    assert(MWChatRowHeight()>74 && NSMaxY(name.frame)<=NSMinY(preview.frame));
    assert(NSHeight(name.frame)>=name.intrinsicContentSize.height && NSHeight(preview.frame)>=preview.intrinsicContentSize.height);
    assert(NSMaxX(name.frame)<NSMinX(time.frame) && NSWidth(time.frame)>=time.intrinsicContentSize.width);
    assert(NSMaxX(preview.frame)<NSMinX(badge.frame) && NSMaxX(avatar.frame)<NSMinX(name.frame));
    assert(fabs(NSMidY(avatar.frame)-NSMidY(cell.bounds))<=.5);
    CGFloat height=MWChatRowHeight();
    args[MWFontKey(@"List")]=@{@"face":@"Menlo-Regular",@"size":@32};
    [prefs setVolatileDomain:args forName:NSArgumentDomain];
    [cell setFrameSize:NSMakeSize(310,MWChatRowHeight())];
    [cell configure:row path:nil draft:nil activity:nil active:NO hit:nil];
    [cell layoutSubtreeIfNeeded];
    assert(name.font.pointSize==32 && preview.font.pointSize==32 && MWChatRowHeight()>height);
    assert(NSMaxY(name.frame)<=NSMinY(preview.frame) && NSMaxY(preview.frame)<NSHeight(cell.bounds));
    assert([name.textColor isEqual:NSColor.labelColor]);

    NSFileManager *fm=NSFileManager.defaultManager;
    NSURL *resources=[fm.temporaryDirectory URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
    NSURL *languages=[resources URLByAppendingPathComponent:@"MWLanguages" isDirectory:YES];
    assert([fm createDirectoryAtURL:languages withIntermediateDirectories:YES attributes:nil error:NULL]);
    assert([@{@"Language":@"עברית"} writeToURL:[languages URLByAppendingPathComponent:@"he.plist"] error:NULL]);
    assert(MWConfigureLanguage(@"he",@[],resources));
    [cell configure:row path:nil draft:nil activity:nil active:NO hit:nil];
    [cell layoutSubtreeIfNeeded];
    assert(name.alignment==NSTextAlignmentRight && NSMaxX(time.frame)<NSMinX(name.frame));
    assert(NSMaxX(name.frame)<NSMinX(avatar.frame) && NSMaxX(badge.frame)<NSMinX(preview.frame));
    assert(NSMaxX(preview.frame)==NSMaxX(name.frame));
    assert(MWConfigureLanguage(@"en",@[],resources));
    assert([fm removeItemAtURL:resources error:NULL]);

    args[MWFontKey(@"List")]=@{};
    args[@"Accent"]=@0;
    [prefs setVolatileDomain:args forName:NSArgumentDomain];
    [cell setFrameSize:NSMakeSize(310,MWChatRowHeight())];
    [cell configure:row path:nil draft:nil activity:nil active:YES hit:nil];
    [cell layoutSubtreeIfNeeded];
    assert([name.font isEqual:defaultName] && [preview.font isEqual:MWListFont()]);
    assert([background.fill isEqual:NSColor.selectedContentBackgroundColor] && MWChatRowHeight()==74);
    assert(NSMaxX(avatar.frame)<NSMinX(name.frame));
    [prefs setVolatileDomain:previous forName:NSArgumentDomain];
}
static int compare(const void *a, const void *b) {
    uint64_t x=*(uint64_t *)a, y=*(uint64_t *)b;
    return (x>y)-(x<y);
}
static void measure(void) {
    enum { Count=12, Samples=180, Warm=25 };
    NSMutableArray<MWChatCell *> *cells=[NSMutableArray array];
    NSMutableArray *rows=[NSMutableArray array];
    NSMutableArray *hits=[NSMutableArray array];
    NSString *line=@"wrapped message\nשלום 👩🏽‍💻 12345678\n";
    NSString *body=[@"" stringByPaddingToLength:216*line.length withString:line startingAtIndex:0];
    for (NSUInteger i=0; i<Count; i++)
        [cells addObject:[[MWChatCell alloc] initWithFrame:NSMakeRect(0,0,338,MWChatRowHeight())]];
    for (NSUInteger i=0; i<Count+Samples+Warm; i++) {
        MWRow *row=chat(i);
        [rows addObject:row];
        [hits addObject:@{@"timestamp":row[@"last_activity"],
            @"content":@{@"text":[NSString stringWithFormat:@"%lu %@",i,body]}}];
    }
    for (NSUInteger scenario=0;scenario<3;scenario++) {
        uint64_t elapsed[Samples];
        for (NSUInteger pass=0;pass<Warm+Samples;pass++) @autoreleasepool {
            uint64_t start=clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID);
            for (NSUInteger i=0; i<Count; i++) {
                NSUInteger row=scenario ? i+pass : i;
                [cells[i] configure:rows[row] path:nil draft:nil activity:nil active:i==2 hit:scenario==2 ? hits[row] : nil];
                [cells[i] layoutSubtreeIfNeeded];
            }
            uint64_t ns=clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)-start;
            if (pass>=Warm) elapsed[pass-Warm]=ns;
        }
        qsort(elapsed,Samples,sizeof(uint64_t),compare);
        printf("12 sidebar cells %s, main-thread CPU in microseconds, median %.1f p95 %.1f\n",
               scenario==2?"long search results":scenario?"rebound":"unchanged",
               elapsed[Samples/2]/1000.,elapsed[Samples*95/100-1]/1000.);
    }
}

int main(int argc, const char **argv) { @autoreleasepool {
    [NSApplication.sharedApplication setActivationPolicy:NSApplicationActivationPolicyProhibited];
    if (argc>1 && !strcmp(argv[1],"--measure")) measure();
    else {
        testSidebar();
        testSidebarHitTesting();
        testLongPreviews();
        testListFonts();
        NSString *path=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        testAvatars(path);
        assert([NSFileManager.defaultManager removeItemAtPath:path error:nil]);
        puts("Avatar and sidebar tests passed");
    }
    return 0;
}}
