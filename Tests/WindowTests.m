#import "MWApp.h"
#import "MWPinnedGrid.h"
#import "MWMutedGroups.h"
#define CheckUI(expr) do { if (!(expr)) { fprintf(stderr, "Window check failed on line %d: %s\n", __LINE__, #expr); exit(1); } } while(0)

// This translation unit only belongs to the isolated demo target.
// Check the synthetic fixture pixel-for-pixel, including the quiet zone.
// These tests do not load a live account or require Vision hardware.
static void verifyQR(NSView *view, NSArray<NSString *> *modules) {
    NSBitmapImageRep *rep=[view bitmapImageRepForCachingDisplayInRect:view.bounds];
    [view cacheDisplayInRect:view.bounds toBitmapImageRep:rep];
    NSInteger n=modules.count, w=rep.pixelsWide, side=w/(n+8), margin=(w-n*side)/2;
    CheckUI(w==rep.pixelsHigh && side>=1 && margin>=4*side && rep.bitsPerSample==8);
    for (NSInteger y=0;y<w;y++) for (NSInteger x=0;x<w;x++) {
        BOOL inside=x>=margin && y>=margin && x<margin+n*side && y<margin+n*side;
        BOOL dark=inside && [modules[(y-margin)/side] characterAtIndex:(x-margin)/side]=='1';
        NSUInteger rgba[5]={0};
        [rep getPixel:rgba atX:x y:y];
        CheckUI(rgba[0]==(dark ? 0 : 255) && rgba[0]==rgba[1] && rgba[1]==rgba[2]);
    }
    puts("PASS QR pixels match the Rust fixture with a clear four-module border");
}

static void snapshot(NSView *view, NSString *name) {
    [view layoutSubtreeIfNeeded];
    [view displayIfNeeded];
    if (!NSProcessInfo.processInfo.environment[@"MW_TEST_IMAGES"]) return;
    NSBitmapImageRep *rep=[view bitmapImageRepForCachingDisplayInRect:view.bounds];
    [view cacheDisplayInRect:view.bounds toBitmapImageRep:rep];
    NSData *png=[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    CheckUI([png writeToFile:[@"build/" stringByAppendingString:name] atomically:YES]);
}

#import <Quartz/Quartz.h>
@interface MWSharedSheet : NSWindow
- (instancetype)initForChat:(NSString *)chat owner:(MWAccount *)owner;
- (void)loadSnapshot:(MWRow *)event;
- (void)changed:(id)sender;
- (void)openMessage:(id)sender;
- (BOOL)canLook;
- (void)changeMode:(id)sender;
- (void)changeSize:(id)sender;
- (NSInteger)selectedItem;
- (NSMenu *)menuAtPoint:(NSPoint)point;
@property (readonly) NSString *messageID;
- (id<QLPreviewItem>)previewPanel:(QLPreviewPanel *)panel previewItemAtIndex:(NSInteger)index;
@end

@interface MWApp (SharedBrowserTests)
- (MWSharedSheet *)prepareSharedWindow:(NSString *)jid;
@end

// Keep the test window offscreen. SharedPagingTests exercises the native
// panel data source and controller callbacks with a simulated system panel.
@interface MWOffscreenSharedSheet : MWSharedSheet
@property NSInteger presentations;
@end
@implementation MWOffscreenSharedSheet
- (void)presentPreview { _presentations++; }
@end

static BOOL sharedKey(MWSharedSheet *sheet,NSString *key) {
    return [sheet performKeyEquivalent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
        modifierFlags:0 timestamp:0 windowNumber:sheet.windowNumber context:nil characters:key
        charactersIgnoringModifiers:key isARepeat:NO keyCode:0]];
}

static void verifySharedPreviews(MWAccount *account) {
    NSFileManager *fm=NSFileManager.defaultManager;
    NSURL *dir=[[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:NSUUID.UUID.UUIDString];
    CheckUI([fm createDirectoryAtURL:dir withIntermediateDirectories:NO attributes:nil error:NULL]);
    NSURL *photo=[dir URLByAppendingPathComponent:@"sky.png"];
    NSURL *second=[dir URLByAppendingPathComponent:@"stars.png"];
    NSURL *text=[dir URLByAppendingPathComponent:@"notes.txt"];
    NSBitmapImageRep *bitmap=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:64 pixelsHigh:40
        bitsPerSample:8 samplesPerPixel:3 hasAlpha:NO isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    memset(bitmap.bitmapData,0x6e,bitmap.bytesPerRow*40);
    NSData *image=[bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    CheckUI([image writeToURL:photo atomically:YES] && [image writeToURL:second atomically:YES]);
    CheckUI([@"Fixture" writeToURL:text atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    MWOffscreenSharedSheet *sheet=[[MWOffscreenSharedSheet alloc] initForChat:@"trail@g.us" owner:account];
    [sheet loadSnapshot:@{
        @"media":@[
            @{@"id":@"a",@"timestamp":@300,@"content":@{@"kind":@"image",@"caption":@"Sky",@"media":@{@"path":photo.path}}},
            @{@"id":@"b",@"timestamp":@200,@"content":@{@"kind":@"video",@"media":@{@"path":@"https://example.invalid/clip.mov"}}},
            @{@"id":@"c",@"timestamp":@100,@"content":@{@"kind":@"image",@"media":@{@"path":second.path}}},
            @{@"id":@"private",@"content":@{@"kind":@"image",@"view_once":@YES,@"media":@{@"path":photo.path}}}],
        @"docs":@[@{@"id":@"d",@"content":@{@"kind":@"document",@"file_name":@"notes.txt",@"media":@{@"path":text.path}}}],
        @"links":@[@{@"message":@"e",@"url":@"https://example.invalid/test"}]
    }];
    NSTableView *list=[sheet valueForKey:@"list"];
    CheckUI(list.numberOfRows==3 && [sheet canLook] && sheet.selectedItem==2);
    NSTableCellView *first=[list viewAtColumn:0 row:0 makeIfNecessary:YES];
    // This fixture runs inside a main-queue block. Queue our assertions
    // behind the thumbnail completions instead of spinning a nested runloop.
    NSOperationQueue *decoder=[sheet valueForKeyPath:@"thumbnails.queue"];
    [decoder waitUntilAllOperationsAreFinished];
    dispatch_async(dispatch_get_main_queue(),^{
        snapshot(sheet.contentView.superview,@"SharedList.png");
        CheckUI(first.imageView.image.size.width==64 && first.imageView.image.size.height==40);
        CheckUI(sheet.firstResponder==list && sharedKey(sheet,@" "));
        CheckUI(sheet.presentations==1 && !list.hiddenOrHasHiddenAncestor);
        CheckUI([[sheet previewPanel:nil previewItemAtIndex:1].previewItemURL.path isEqual:photo.path]);
        for (NSView *child in sheet.contentView.subviews) CheckUI(![child isKindOfClass:QLPreviewView.class]);
        CheckUI(sharedKey(sheet,@"\uf702") && list.selectedRow==0);
        CheckUI([[sheet previewPanel:nil previewItemAtIndex:0].previewItemURL.path isEqual:second.path]);
        CheckUI(sharedKey(sheet,@"\uf703") && list.selectedRow==2);
        CheckUI(sharedKey(sheet,@"\033") && ![sheet valueForKey:@"previewRows"] && sheet.firstResponder==list);
        NSSegmentedControl *mode=[sheet valueForKey:@"mode"];
        NSSlider *size=[sheet valueForKey:@"size"];
        size.doubleValue=66; [sheet changeSize:size];
        CheckUI(list.rowHeight==78);
        mode.selectedSegment=1; [sheet changeMode:mode];
        size.doubleValue=159; [sheet changeSize:size];
        CheckUI(list.numberOfColumns>=3 && list.numberOfRows==1 && list.rowHeight==191);
        CheckUI(sharedKey(sheet,@"\uf702") && sheet.selectedItem==1);
        NSMenu *menu=[sheet menuAtPoint:NSMakePoint(NSMidX([list rectOfColumn:2]),20)];
        snapshot(sheet.contentView.superview,@"SharedGrid.png");
        CheckUI(menu.numberOfItems==3 && sheet.selectedItem==2);
        CheckUI([menu itemAtIndex:0].action==@selector(quickLookItem:) && [menu itemAtIndex:0].enabled);
        CheckUI([menu itemAtIndex:1].action==@selector(saveItem:) && [menu itemAtIndex:1].enabled);
        [sheet openMessage:[menu itemAtIndex:2]];
        CheckUI([sheet.messageID isEqual:@"a"]);
        CheckUI(sharedKey(sheet,@" ") && [[sheet previewPanel:nil previewItemAtIndex:1].previewItemURL.path isEqual:photo.path]);
        CheckUI(sharedKey(sheet,@" "));
        menu=[sheet menuAtPoint:NSMakePoint(NSMidX([list rectOfColumn:1]),20)];
        CheckUI(![menu itemAtIndex:0].enabled && ![menu itemAtIndex:1].enabled && [menu itemAtIndex:2].enabled);
        mode.selectedSegment=0; [sheet changeMode:mode];
        CheckUI(size.doubleValue==66 && sheet.selectedItem==1 && list.numberOfColumns==1);
        mode.selectedSegment=1; [sheet changeMode:mode];
        CheckUI(size.doubleValue==159 && sheet.selectedItem==1);
        mode.selectedSegment=0; [sheet changeMode:mode];
        CheckUI(![sheet canLook]);
        puts("PASS thumbnail grid, per-view sizes, Space, right-click targeting and unavailable item actions");
        NSSegmentedControl *tabs=[sheet valueForKey:@"tabs"];
        tabs.selectedSegment=1;
        [sheet changed:nil];
        CheckUI([sheet canLook]);
        CheckUI(sharedKey(sheet,@" "));
        CheckUI(sheet.presentations==3 && [[sheet previewPanel:nil previewItemAtIndex:0].previewItemURL.path isEqual:text.path]);
        tabs.selectedSegment=2;
        [sheet changed:nil];
        CheckUI(![sheet valueForKey:@"previewRows"] && ![sheet canLook]);
        CheckUI([fm removeItemAtURL:dir error:NULL]);
        tabs.selectedSegment=0;
        [sheet changed:nil];
        CheckUI(![sheet canLook]);
        [sheet close];
        puts("PASS shared photo thumbnail and Quick Look, keyboard navigation, local document, unavailable and view-once exclusions");
    });
}

static void verifySharedWindow(MWAccount *account) {
    MWSharedSheet *sheet=[[MWSharedSheet alloc] initForChat:@"trail@g.us" owner:account];
    [sheet loadSnapshot:@{
        @"media":@[@{@"id":@"other-photo", @"chat":@"different", @"content":@{@"kind":@"image"}},
                   @{@"id":@"p", @"chat":@"trail@g.us", @"content":@{@"kind":@"image", @"caption":@"Sunrise"}}],
        @"docs":@[@{@"id":@"d", @"content":@{@"file_name":@"Route.pdf"}}],
        @"links":@[@{@"message":@"l", @"url":@"https://example.invalid/test", @"title":@"Trail guide"}]
    }];
    NSSegmentedControl *tabs=[sheet valueForKey:@"tabs"];
    NSSearchField *filter=nil;
    NSTableView *list=nil;
    for (NSView *child in sheet.contentView.subviews) {
        CheckUI(![child isKindOfClass:NSButton.class]);
        if ([child isKindOfClass:NSSearchField.class]) filter=(id)child;
        if ([child isKindOfClass:NSScrollView.class]) list=[(NSScrollView *)child documentView];
    }
    CheckUI(tabs.enabled && filter.enabled && list.numberOfRows==1);
    CheckUI([sheet standardWindowButton:NSWindowCloseButton] && (sheet.styleMask&NSWindowStyleMaskResizable));
    CheckUI(!sheet.isSheet && !sheet.sheetParent);
    [sheet.contentView layoutSubtreeIfNeeded];
    for (NSInteger i=0;i<3;i++) {
        tabs.selectedSegment=i;
        filter.stringValue=@"unmatched";
        [sheet changed:nil];
        CheckUI(!list.numberOfRows && list.selectedRow==-1);
        filter.stringValue=@[@"sunrise",@"route",@"example.invalid"][i];
        [sheet changed:nil];
        CheckUI(list.numberOfRows==1 && list.selectedRow==0);
        NSTableCellView *cell=[list viewAtColumn:0 row:0 makeIfNecessary:YES];
        CheckUI(([cell.textField.stringValue isEqual:@[@"Sunrise",@"Route.pdf",@"Trail guide"][i]]));
        [sheet openMessage:nil];
        CheckUI(([sheet.messageID isEqual:@[@"p",@"d",@"l"][i]]));
    }
    [sheet close];
    verifySharedPreviews(account);
    puts("PASS shared media, documents and links, search, chat isolation and message targets");
}
// Wrappers are compiled only for the offline demo. No user sound directory,
// live account, sound device or notification authorization is involved.
extern NSString *MWTestImportSound(NSURL *url,NSURL *folder);
extern NSString *MWTestManagedSound(id value);

static void silentFixture(NSURL *url, AVAudioFrameCount frames) {
    NSDictionary *settings=@{AVFormatIDKey:@(kAudioFormatLinearPCM),AVSampleRateKey:@8000,
        AVNumberOfChannelsKey:@1,AVLinearPCMBitDepthKey:@16,AVLinearPCMIsFloatKey:@NO};
    AVAudioFile *file=[[AVAudioFile alloc] initForWriting:url settings:settings error:NULL];
    CheckUI(file);
    AVAudioPCMBuffer *silence=[[AVAudioPCMBuffer alloc] initWithPCMFormat:file.processingFormat frameCapacity:frames];
    silence.frameLength=frames;
    memset(silence.floatChannelData[0],0,frames*sizeof(float));
    CheckUI([file writeFromBuffer:silence error:NULL]);
    file=nil;
}

static void verifySounds(MWApp *app,MWAccount *account) {
    NSFileManager *fm=NSFileManager.defaultManager;
    NSURL *tmp=[[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
    CheckUI([fm createDirectoryAtURL:tmp withIntermediateDirectories:NO attributes:nil error:NULL]);
    NSURL *ok=[tmp URLByAppendingPathComponent:@"ok.wav"], *longClip=[tmp URLByAppendingPathComponent:@"long.wav"];
    NSURL *bad=[tmp URLByAppendingPathComponent:@"invalid.wav"],*folder=[tmp URLByAppendingPathComponent:@"import"];
    silentFixture(ok,2000);
    silentFixture(longClip,240000);
    CheckUI([@"invalid" writeToURL:bad atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    CheckUI(!MWTestImportSound(tmp,folder) && !MWTestImportSound(bad,folder) && !MWTestImportSound(longClip,folder));
    NSString *name=MWTestImportSound(ok,folder);
    CheckUI([name hasPrefix:@"macWhatsApp-"] && [name.pathExtension isEqual:@"caf"]);
    AVAudioFile *audio=[[AVAudioFile alloc] initForReading:[folder URLByAppendingPathComponent:name] error:NULL];
    CheckUI(audio.length==2000 && audio.fileFormat.sampleRate==8000 && audio.fileFormat.channelCount==1);
    CheckUI([fm contentsOfDirectoryAtURL:folder includingPropertiesForKeys:nil options:0 error:NULL].count==1);
    NSDictionary *custom=@{@"custom":name};
    CheckUI([MWTestManagedSound(custom) isEqual:name]);
    CheckUI([MWTestManagedSound(@"receive") isEqual:@"receive.wav"] && [MWTestManagedSound(@"alert") isEqual:@"alert.wav"]);
    CheckUI(!MWTestManagedSound(@{@"custom":@"macWhatsApp-../other.caf"}) && !MWTestManagedSound(@{@"custom":@"wrong.caf"}));
    CheckUI(![app soundForEvent:@{} chat:@{@"notification_sound":@"none"} account:account]);
    CheckUI([[app soundForEvent:@{} chat:@{@"notification_sound":@"system"} account:account] isEqual:UNNotificationSound.defaultSound]);
    CheckUI([[app soundForEvent:@{} chat:@{@"notification_sound":custom} account:account] isEqual:[UNNotificationSound soundNamed:name]]);
    // Override only the volatile argument domain for this synthetic process.
    NSDictionary *previous=[Prefs volatileDomainForName:NSArgumentDomain];
    NSMutableDictionary *args=previous.mutableCopy;
    args[@"MessageSound"]=@"none"; args[@"MentionSound"]=@"alert";
    [Prefs setVolatileDomain:args forName:NSArgumentDomain];
    MWRow *mention=@{@"message":@{@"mentions":@[@{@"id":@"mention-all"}]}};
    CheckUI(![app soundForEvent:mention chat:@{@"kind":@"direct"} account:account]);
    CheckUI([[app soundForEvent:mention chat:@{@"kind":@"group"} account:account] isEqual:[UNNotificationSound soundNamed:@"alert.wav"]]);
    CheckUI((![app soundForEvent:mention chat:@{@"kind":@"group",@"notification_sound":@"none"} account:account]));
    [Prefs setVolatileDomain:previous forName:NSArgumentDomain];
    CheckUI([fm removeItemAtURL:tmp error:NULL]);
    puts("PASS custom sound import, invalid and 30-second rejection, managed filenames and notification selection");
}
@interface MWApp (PickerTesting)
- (NSMenu *)actionsForSticker:(NSString *)path;
- (void)pickRow:(NSMenuItem *)sender;
@end
@interface MWPickerAccount : MWAccount
@property MWRow *lastCommand;
@end
@implementation MWPickerAccount
- (void)send:(MWRow *)command { _lastCommand=command; }
@end

// Count requests, not time. The demo's normal updateBadge is a no-op.
@interface MWEventProbe : MWApp
- (void)verify;
@end
@implementation MWEventProbe {
    NSUInteger _renders, _badges;
}
- (void)render { _renders++; }
- (void)updateBadge { _badges++; }
- (void)verify {
    _demo=YES;
    _active=[MWAccount new]; _active.demo=YES;
    MWAccount *other=[MWAccount new]; other.demo=YES;
    _accounts=[@[_active,other] mutableCopy];
    _store=_active.store;
    MWRow *change=@{@"type":@"ChatUpdated",@"item":@{@"id":@"open",@"unread":@2}};
    [_store apply:change]; _store.selection=@"open";
    [self receive:@[@{@"type":@"DownloadProgress",@"chat":@"open",@"message":@"m",@"percent":@23},
                    @{@"type":@"CallVideo",@"local":@YES},
                    @{@"type":@"Presence",@"id":@"other",@"online":@YES},
                    @{@"type":@"Typing",@"chat":@"other",@"activity":@"Composing"},
                    @{@"type":@"MessageUpdated",@"item":@{@"chat":@"other",@"id":@"m"}}] account:_active];
    CheckUI(!_renders && !_badges && [_store.presence[@"other"][@"online"] boolValue]);
    CheckUI([_store.activity[@"other"] isEqual:@"Composing"]);
    [self receive:@[change,@{@"type":@"CallVideo"}] account:other];
    CheckUI(!_renders && _badges==1);
    [self receive:@[@{@"type":@"Presence",@"id":@"open",@"online":@YES}] account:_active];
    CheckUI(_renders==1);
    _locked=YES;
    [self receive:@[@{@"type":@"Typing",@"chat":@"open",@"activity":@"RecordingAudio"}] account:_active];
    CheckUI(_renders==1 && _badges==1 && [_store.activity[@"open"] isEqual:@"RecordingAudio"]);

    // Exercise the live Dock path with only the synthetic accounts above.
    NSDockTile *dock=NSApp.dockTile;
    NSString *previous=dock.badgeLabel;
    _demo=NO;
    _locked=NO;
    _store.chats[@"muted"]=@{@"unread":@10,@"muted_until":@0};
    _store.chats[@"archived"]=@{@"unread":@20,@"archived":@YES};
    _store.chats[@"private"]=@{@"unread":@30,@"locked":@YES};
    [super updateBadge];
    CheckUI([dock.badgeLabel isEqual:@"4"]);
    other.store.chats[@"open"]=@{@"unread":@999};
    [super updateBadge];
    CheckUI([dock.badgeLabel isEqual:@"999+"]);
    _locked=YES;
    [super updateBadge];
    CheckUI(!dock.badgeLabel.length);
    _demo=YES;
    dock.badgeLabel=previous;
    puts("PASS Dock unread count, exclusions, overflow and lock clearing");
}
@end
@implementation MWApp (WindowTests)
- (void)exerciseHistoryPaging {
    MWPickerAccount *fixture=[MWPickerAccount new];
    fixture.demo=YES;
    _active=fixture; _store=fixture.store;
    _cover=[MWPane new]; _cover.hidden=YES;
    _store.chats[@"page"]=@{@"id":@"page"};
    _store.selection=@"page";
    MWRow *row=@{@"chat":@"page",@"id":@"first",@"timestamp":@42,@"from_me":@YES,
                 @"content":@{@"kind":@"text",@"text":@"Sample"}};
    [_store apply:@{@"type":@"Messages",@"chat":@"page",@"messages":@[row],@"complete":@NO}];
    [self action:@"nearTop" message:row value:nil];
    CheckUI([fixture.lastCommand[@"type"] isEqual:@"LoadChat"] && fixture.lastCommand[@"before"]);
    fixture.lastCommand=nil; _olderPending=NO;
    [_store apply:@{@"type":@"Messages",@"chat":@"page",@"messages":@[],@"older":@YES,@"complete":@YES}];
    CheckUI(!_store.older);
    MWTranscript *view=[[MWTranscript alloc] initWithFrame:NSMakeRect(0,0,600,320)];
    view.action=^(NSString *action, MWRow *message, id value) { [self action:action message:message value:value]; };
    __block NSUInteger imports=0;
    view.importHistory=^{ imports++; };
    [view showMessages:@[row] chat:@"fixture/page"];
    [view historyKey:115]; // Home at the archive boundary.
    CheckUI(!fixture.lastCommand && !_olderPending);
    [view showMessages:@[] chat:@"fixture/page"];
    NSButton *button=[view valueForKey:@"older"];
    CheckUI(!button.hidden && [button sendAction:button.action to:button.target]);
    CheckUI(imports==1 && !fixture.lastCommand && !_olderPending);
    puts("PASS local paging, quiet Home at archive boundary and explicit iPhone import action");
}
- (void)exerciseMutedGroups {
    // Keep these mute settings and unread counts entirely in a second offline
    // account so the original demo's chats, selection and draft survive.
    MWAccount *primary=_active;
    MWRow *priorTile=_mutedGroupPin.copy;
    NSString *selection=_store.selection, *draft=_input.string.copy;
    MWPickerAccount *fixture=[MWPickerAccount new];
    fixture.uid=NSUUID.UUID.UUIDString; fixture.demo=YES;
    [fixture.store apply:@{@"type":@"Link",@"state":@"Connected"}];
    NSMutableArray *members=[NSMutableArray array];
    for (NSInteger i=0;i<151;i++) [members addObject:[NSString stringWithFormat:@"member%ld@example.invalid",i]];
    MWRow *(^group)(NSString *,NSInteger,NSDictionary *)=^MWRow *(NSString *name,NSInteger unread,NSDictionary *flags) {
        NSMutableDictionary *row=[@{@"id":[name stringByAppendingString:@"@g.us"],@"name":name,@"kind":@"group",
            @"unread":@(unread),@"last_activity":@100} mutableCopy];
        [row addEntriesFromDictionary:flags];
        return row.copy;
    };
    MWRow *forever=group(@"Indefinite",3,@{@"muted_until":@0});
    MWRow *timed=group(@"Temporary",4,@{@"muted_until":@(NSDate.date.timeIntervalSince1970+3600),@"last_activity":@200});
    MWRow *pin=group(@"Important",20,@{@"pinned":@YES,@"muted_until":@0});
    MWRow *unmuted=group(@"Large",21,@{@"participants":members.copy,@"last_activity":@150});
    MWRow *expired=group(@"Expired",25,@{@"muted_until":@1});
    MWRow *direct=@{@"id":@"solo@example.invalid",@"kind":@"direct",@"name":@"Solo",@"last_activity":@1,
                    @"unread":@22,@"muted_until":@0};
    NSArray *chats=@[forever,timed,pin,unmuted,expired,direct,group(@"Private",23,@{@"locked":@YES,@"muted_until":@0}),
                     group(@"Archived",24,@{@"archived":@YES,@"muted_until":@0})];
    [fixture.store apply:@{@"type":@"Chats",@"items":chats}];
    [_accounts addObject:fixture];
    [self activate:fixture];
    [_root layoutSubtreeIfNeeded];
    CheckUI([_filter isEqual:@"All"] && _pinnedCount==1 && _rows.count==4);
    CheckUI(([[_rows valueForKeyPath:@"chat.id"] isEqual:@[pin[@"id"],unmuted[@"id"],expired[@"id"],direct[@"id"]]]));
    CheckUI([_mutedGroupPin[@"id"] isEqual:@"mw:muted-groups"] && [_mutedGroupPin[@"kind"] isEqual:@"mutedGroups"]);
    CheckUI([_mutedGroupPin[@"count"] integerValue]==2 && [_mutedGroupPin[@"unread"] integerValue]==7);
    CheckUI(!_store.chats[_mutedGroupPin[@"id"]] && !_store.selection);
    CheckUI(_table.numberOfRows==4 && [_table viewAtColumn:0 row:0 makeIfNecessary:YES]==_pinnedGrid);
    CheckUI([self sidebarRowForChatIndex:0]==0 && [self sidebarRowForChatIndex:1]==1);
    CheckUI(_pinnedGrid.subviews.count==2);
    NSButton *tile=nil;
    for (NSView *view in _pinnedGrid.subviews)
        if ([view isKindOfClass:NSButton.class] && [[(NSButton *)view accessibilityLabel] isEqual:@"Muted Groups"]) tile=(NSButton *)view;
    CheckUI(tile && tile.enabled && tile.action);
    NSMenuItem *shortcut=[NSMenuItem new]; shortcut.tag=0;
    [self pickRow:shortcut];
    CheckUI([_store.selection isEqual:pin[@"id"]]);
    // An invisible row's update changes the aggregate even though the real
    // rows and the tile's Boolean unread state have not changed.
    [self receive:@[@{@"type":@"ChatUpdated",@"item":group(@"Indefinite",5,@{@"muted_until":@0})}] account:fixture];
    CheckUI([_mutedGroupPin[@"unread"] integerValue]==9 && [tile.accessibilityHelp containsString:@"9"]);
    CheckUI([NSApp sendAction:tile.action to:tile.target from:tile]);
    [_root layoutSubtreeIfNeeded];
    CheckUI([_filter isEqual:@"Muted Groups"] && !_mutedGroupPin && !_pinnedCount && !_backToChats.hidden);
    CheckUI(([[_rows valueForKeyPath:@"chat.id"] isEqual:@[timed[@"id"],forever[@"id"]]]));
    CheckUI([_store.selection isEqual:pin[@"id"]]); // Opening a collection never opens a chat.
    [self pickRow:shortcut];
    CheckUI([_store.selection isEqual:timed[@"id"]]);
    CheckUI([NSApp sendAction:_backToChats.action to:_backToChats.target from:_backToChats]);
    [_root layoutSubtreeIfNeeded];
    CheckUI([_filter isEqual:@"All"] && _mutedGroupPin && _backToChats.hidden && [_store.selection isEqual:timed[@"id"]]);

    // Change just the local override. The underlying roster and WhatsApp
    // mute state must stay intact, but the filtered rows must be rebuilt.
    [_mutedGroups setKeptInChats:YES forChat:forever[@"id"]];
    [self refreshList];
    CheckUI([[_rows valueForKeyPath:@"chat.id"] containsObject:forever[@"id"]] && MWMuted(_store.chats[forever[@"id"]]));
    CheckUI([_mutedGroupPin[@"count"] integerValue]==1 && [_mutedGroupPin[@"unread"] integerValue]==4);
    [_mutedGroups setKeptInChats:NO forChat:forever[@"id"]];
    [self refreshList];
    CheckUI(![[_rows valueForKeyPath:@"chat.id"] containsObject:forever[@"id"]]);
    CheckUI([_mutedGroupPin[@"count"] integerValue]==2 && [_mutedGroupPin[@"unread"] integerValue]==9);

    _search.stringValue=@"Indefinite";
    [self controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:_search]];
    CheckUI(!_mutedGroupPin && !_pinnedCount && _rows.count==1 && [_rows[0][@"chat"][@"id"] isEqual:forever[@"id"]]);
    [self filter:@"Groups"];
    CheckUI(!_mutedGroupPin && _rows.count==5);
    [self filter:@"All"];
    // With no real pin, the collection still occupies row zero. A mouse
    // selection of the following row must select the first real chat.
    [self receive:@[@{@"type":@"ChatRemoved",@"chat":pin[@"id"]}] account:fixture];
    CheckUI(!_pinnedCount && _mutedGroupPin && _rows.count==3 && _table.numberOfRows==4);
    CheckUI([self sidebarRowForChatIndex:0]==1 && [_table viewAtColumn:0 row:0 makeIfNecessary:YES]==_pinnedGrid);
    [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:1] byExtendingSelection:NO];
    CheckUI([_store.selection isEqual:unmuted[@"id"]]);
    [self receive:@[@{@"type":@"ChatRemoved",@"chat":direct[@"id"]},@{@"type":@"ChatRemoved",@"chat":expired[@"id"]},
                    @{@"type":@"ChatRemoved",@"chat":unmuted[@"id"]}] account:fixture];
    CheckUI(!_rows.count && _table.numberOfRows==1 && _mutedGroupPin && !_pinnedCount);
    [self activate:primary];
    [_accounts removeObject:fixture];
    [Prefs removeObjectForKey:[fixture.uid stringByAppendingString:@".MutedGroups"]];
    CheckUI((!priorTile && !_mutedGroupPin) || [priorTile isEqual:_mutedGroupPin]);
    CheckUI([_store.selection isEqual:selection] && [_input.string isEqual:draft]);
    puts("PASS permanent, timed and expired mutes, exclusions, unread updates, local overrides, search, navigation and account restoration");
}
- (void)exerciseBackgroundEvents {
    [[MWEventProbe new] verify];
    [[MWApp new] exerciseHistoryPaging];
    NSString *jid=@"maya@example.invalid";
    NSInteger index=[[_rows valueForKeyPath:@"chat.id"] indexOfObject:jid];
    CheckUI(index!=NSNotFound);
    MWChatCell *cell=[_table viewAtColumn:0 row:[self sidebarRowForChatIndex:index] makeIfNecessary:YES];
    NSTextField *preview=[cell valueForKey:@"preview"];
    NSString *original=preview.stringValue, *detail=_detail.stringValue;
    [self receive:@[@{@"type":@"Typing",@"chat":jid,@"activity":@"Composing"}] account:_active];
    CheckUI([preview.stringValue isEqual:@"Typing…"] && [_detail.stringValue isEqual:detail]);
    [self receive:@[@{@"type":@"Typing",@"chat":jid,@"activity":@"RecordingAudio"}] account:_active];
    CheckUI([preview.stringValue isEqual:@"Recording…"]);
    [self receive:@[@{@"type":@"Typing",@"chat":jid}] account:_active];
    CheckUI([preview.stringValue isEqual:original]);
    puts("PASS background activity, progress and video skip full refresh while previews and unread updates stay live");
}
- (void)verifyStickerActions:(MWPickerAccount *)sibling bytes:(NSData *)data {
    NSURL *root=[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES];
    NSURL *sticker=[root URLByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingString:@".webp"]];
    CheckUI([data writeToURL:sticker options:NSDataWritingWithoutOverwriting error:NULL]);
    MWRow *pack=@{@"dir":@"/synthetic/pack",@"local":@YES,@"name":@"Local",@"stickers":@[sticker.path]};
    [_store apply:@{@"type":@"Stickers",@"packs":@[pack],@"recent":@[sticker.path],@"favorites":@[sticker.path]}];
    NSMenu *menu=[self actionsForSticker:sticker.path];
    CheckUI(menu.numberOfItems==3 && ![self actionsForSticker:@"/synthetic/a.was"]);
    NSMenu *packs=[menu itemAtIndex:2].submenu;
    CheckUI([packs itemAtIndex:0].state==NSControlStateValueOn);
    [packs performActionForItemAtIndex:0];
    CheckUI([sibling.lastCommand[@"type"] isEqual:@"SetStickerPack"] && [sibling.lastCommand[@"member"] isEqual:@NO]);
    [menu performActionForItemAtIndex:0];
    CheckUI([sibling.lastCommand[@"type"] isEqual:@"ForgetSticker"]);
    [menu performActionForItemAtIndex:1];
    CheckUI([sibling.lastCommand[@"type"] isEqual:@"RemoveRecentSticker"]);
    [_store apply:@{@"type":@"Stickers",@"received":@[sticker.path]}];
    [[self actionsForSticker:sticker.path] performActionForItemAtIndex:0];
    CheckUI([sibling.lastCommand[@"type"] isEqual:@"SaveSticker"]);
    CheckUI([NSFileManager.defaultManager removeItemAtURL:sticker error:NULL]);
    puts("PASS sticker picker actions, local pack membership, favorites, recent and Lottie guard");
}
- (void)verifyAttachmentDrafts {
    CheckUI(_demo && !_active.engine && !_files.count && [_shownChat isEqual:@"trail@g.us"]);
    MWAccount *primary=_active;
    NSString *caption=_input.string.copy;
    MWRow *message=_store.messages.lastObject;
    NSURL *dir=[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES];
    NSURL *photo=[dir URLByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingString:@".png"]];
    NSBitmapImageRep *rep=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:2 pixelsHigh:2 bitsPerSample:8
        samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:8 bitsPerPixel:32];
    NSData *png=[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    CheckUI([png writeToURL:photo options:NSDataWritingWithoutOverwriting error:NULL]);
    [self action:@"reply" message:message value:nil];
    [self attach:@[photo] documents:NO];
    [_root layoutSubtreeIfNeeded];
    NSView *review=_transcript.subviews.lastObject;
    CheckUI([review.identifier isEqual:@"attachmentReview"] && NSEqualRects(review.frame,_transcript.bounds));
    NSButton *once=nil;
    for (NSView *v in review.subviews) if ([v.identifier isEqual:@"viewOnce"]) once=(NSButton *)v;
    CheckUI(once && !once.hidden && !_once);
    [NSApp sendAction:once.action to:once.target from:once];
    CheckUI(_once);
    [self setComposerText:@"Photo caption"];
    [self showChat:@"maya@example.invalid" message:nil];
    CheckUI(!_files.count && !_reply && !_once && !review.superview);
    [self showChat:@"trail@g.us" message:nil];
    CheckUI([_files.firstObject isEqual:photo] && [_reply[@"id"] isEqual:message[@"id"]] && _once);
    CheckUI([_input.string isEqual:@"Photo caption"]);
    MWPickerAccount *sibling=[MWPickerAccount new];
    sibling.uid=@"attachment-test"; sibling.demo=YES;
    [sibling.store apply:@{@"type":@"Link",@"state":@"Connected"}];
    [sibling.store apply:@{@"type":@"ChatUpdated",@"item":_store.chats[_shownChat]}];
    sibling.store.selection=_shownChat;
    [_accounts addObject:sibling];
    [self activate:sibling];
    CheckUI(!_files.count && !_reply && !_once && !_input.string.length);
    [self verifyStickerActions:sibling bytes:png];
    [self activate:primary];
    [_accounts removeObject:sibling];
    CheckUI([_files.firstObject isEqual:photo] && _once && [_input.string isEqual:@"Photo caption"]);
    [self attach:@[[NSURL fileURLWithPath:@"Tests/QR.json"]] documents:NO];
    [self submit:nil];
    CheckUI(_files.count==2 && _once && [_input.string isEqual:@"Photo caption"]);
    [self escape];
    CheckUI(!_files.count && !_once && _reply && [_input.string isEqual:@"Photo caption"]);
    [self resetComposer]; [self setComposerText:@""];
    [self showChat:@"maya@example.invalid" message:nil];
    [self receive:@[@{@"type":@"SendRefused",@"chat":@"trail@g.us",@"paths":@[photo.path],
        @"view_once":@YES,@"documents":@NO,@"text":@"Restored photo"}] account:primary];
    CheckUI(!_files.count && !_once && !_input.string.length);
    [self showChat:@"trail@g.us" message:nil];
    CheckUI(_files.count==1 && [_files.firstObject.path isEqual:photo.path] && _once && [_input.string isEqual:@"Restored photo"]);
    [self resetComposer]; [self setComposerText:caption];
    CheckUI([[NSData dataWithContentsOfURL:photo] isEqual:png]);
    CheckUI([NSFileManager.defaultManager removeItemAtURL:photo error:NULL]);
    [self uploadEvent:@{@"type":@"UploadProgress",@"chat":_shownChat,@"name":@"fixture.png",@"percent":@37,@"seconds_left":@72,@"id":@321} account:_active];
    CheckUI([_replyLabel.stringValue containsString:@"37%"] && [_replyLabel.stringValue containsString:@"1:12"]);
    [self uploadEvent:@{@"type":@"UploadEnded",@"id":@321} account:_active];
    CheckUI(_replyLabel.hidden);
    puts("PASS attachment preview, drafts, replies, chat and account isolation, view-once guard, progress and refused file restoration");
}
- (void)verifyStartChat {
    NSString *prior=_store.selection, *newID=@"fresh@example.invalid", *privateID=@"hidden@example.invalid";
    [self startChat:newID name:@"Fresh"];
    MWRow *created=_store.chats[newID];
    CheckUI([_store.selection isEqual:newID] && [created[@"name"] isEqual:@"Fresh"] && [created[@"kind"] isEqual:@"direct"]);
    CheckUI([created[@"last_activity"] isEqual:@0] && [created[@"unread"] isEqual:@0]);
    [self startChat:newID name:@"Replacement"];
    CheckUI(_store.chats[newID]==created);
    MWRow *hidden=@{@"id":privateID,@"locked":@YES,@"name":@"Private"};
    [_store apply:@{@"type":@"ChatUpdated",@"item":hidden}];
    [self startChat:privateID name:@"Replacement"];
    CheckUI(_store.chats[privateID]==hidden && [_store.selection isEqual:newID]);
    [self openNumber:@"+1 202 555 0111"];
    NSNumber *first=_active.pendingContactRequest;
    [self openNumber:@"+1 202 555 0112"];
    NSNumber *latest=_active.pendingContactRequest;
    CheckUI(first && latest && ![first isEqual:latest]);
    [self receive:@[@{@"type":@"ContactReady",@"request":first,@"id":@"stale@example.invalid"},
                    @{@"type":@"ContactFailed",@"request":first,@"error":@"Stale lookup"}] account:_active];
    CheckUI([_active.pendingContactRequest isEqual:latest] && !_store.chats[@"stale@example.invalid"]);
    CheckUI(![_noticeText.stringValue isEqual:@"Stale lookup"] && [_store.selection isEqual:newID]);
    NSString *resolved=@"resolved@example.invalid";
    [self receive:@[@{@"type":@"ContactReady",@"request":latest,@"id":resolved,@"name":@"Resolved"}] account:_active];
    CheckUI(!_active.pendingContactRequest && [_store.selection isEqual:resolved]);
    _active.pendingMessage=@"missing";
    [self receive:@[@{@"type":@"HistoryUnavailable",@"chat":newID}] account:_active];
    CheckUI(_active.pendingMessage);
    [self receive:@[@{@"type":@"HistoryUnavailable",@"chat":resolved}] account:_active];
    CheckUI(!_active.pendingMessage);
    [self openNumber:@"+1 202 555 0113"];
    NSNumber *cancelled=_active.pendingContactRequest;
    [self showChat:prior message:nil];
    [self receive:@[@{@"type":@"ContactReady",@"request":cancelled,@"id":newID}] account:_active];
    CheckUI([_store.selection isEqual:prior] && !_active.pendingContactRequest);
    puts("PASS immediate new chat, existing and locked rows, contact lookup ordering and unavailable history");
}
- (void)exerciseContactNames {
    NSString *draft=_input.string.copy;
    NSArray *beforeNames=[_transcript valueForKey:@"entries"];
    NSUInteger maya=[[_store.messages valueForKey:@"sender"] indexOfObject:@"maya@example.invalid"];
    CheckUI(maya!=NSNotFound && beforeNames.count==_store.messages.count);
    NSArray *snapshot=_store.messages;
    [self receive:@[@{@"type":@"Contacts",@"items":@[@{@"id":@"maya@example.invalid",@"full_name":@"מאיה כהן"}]}] account:_active];
    NSArray *afterNames=[_transcript valueForKey:@"entries"];
    CheckUI([_store.messages isEqual:snapshot] && beforeNames.firstObject==afterNames.firstObject);
    CheckUI([[afterNames[maya] valueForKey:@"senderTitle"] isEqual:@"מאיה כהן"]);
    CheckUI([draft isEqual:_input.string]);
    [self receive:@[@{@"type":@"Contacts",@"items":@[@{@"id":@"maya@example.invalid",@"full_name":@"Maya Chen"}]}] account:_active];
    puts("PASS delayed group contact names, stable unrelated messages and unchanged draft");
}
- (void)verifyTypingFocus {
    // Send keys directly to the offscreen demo window. The first two letters
    // could otherwise trigger sidebar type selection for Maya.
    NSString *chat=_store.selection, *draft=_input.string.copy;
    NSResponder *previous=_window.firstResponder;
    CheckUI(chat.length && [_shownChat isEqual:chat] && _input.editable && !_table.allowsTypeSelect);
    CheckUI(!_search.stringValue.length && !_chatSearch.stringValue.length);
    void (^type)(NSString *,unsigned short)=^(NSString *characters,unsigned short code) {
        NSEvent *key=[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
            modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
            windowNumber:self->_window.windowNumber context:nil characters:characters
            charactersIgnoringModifiers:characters isARepeat:NO keyCode:code];
        [self->_window sendEvent:key];
        CheckUI([self->_store.selection isEqual:chat] && [self->_shownChat isEqual:chat]);
    };
    [self setComposerText:@""];
    CheckUI([_window makeFirstResponder:_table]);
    type(@"m",46);
    CheckUI(_window.firstResponder==_input && [_input.string isEqual:@"m"]);
    type(@"a",0);
    CheckUI([_input.string isEqual:@"ma"]);
    [_transcript focusMessages];
    NSTableView *history=[_transcript valueForKey:@"table"];
    CheckUI(_window.firstResponder==history);
    type(@"ש",0);
    CheckUI(_window.firstResponder==_input && [_input.string isEqual:@"maש"]);
    [history deselectAll:nil];
    for (NSSearchField *field in @[_search,_chatSearch]) {
        CheckUI([_window makeFirstResponder:field]);
        type(@"m",46);
        CheckUI(field.currentEditor && _window.firstResponder==field.currentEditor);
        CheckUI([field.stringValue isEqual:@"m"] && [_input.string isEqual:@"maש"]);
        CheckUI([_window makeFirstResponder:_input]);
        if (field==_search) [self filter:_filter];
        else [self resetChatSearch];
    }
    [self setComposerText:@"abcd"];
    _input.selectedRange=NSMakeRange(2,0);
    CheckUI([_window makeFirstResponder:_table]);
    type(@"x",7);
    CheckUI(_window.firstResponder==_input && [_input.string isEqual:@"abxcd"]);
    CheckUI([_window makeFirstResponder:_table]);
    _input.editable=NO;
    type(@"m",46);
    CheckUI(_window.firstResponder==_table && [_input.string isEqual:@"abxcd"]);
    _input.editable=YES;
    [self resetComposer];
    [self setComposerText:draft];
    [_window makeFirstResponder:previous];
    puts("PASS typing from sidebar and transcript preserves recipient, first key, draft caret, Hebrew text, search focus and read-only state");
}
- (void)verifyAllChatSearch:(dispatch_block_t)completion {
    NSString *current=_store.selection;
    NSSegmentedControl *scope=[self->_chatResults valueForKey:@"scope"];
    CheckUI(scope.selectedSegment==0 && self->_chatSearch.searchMenuTemplate.numberOfItems==2);
    self->_chatSearch.stringValue=@"sourdough";
    scope.selectedSegment=1;
    [scope sendAction:scope.action to:scope.target];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,450*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        NSArray *all=[self->_chatResults valueForKey:@"hits"];
        CheckUI(all.count==1 && [all[0][@"name"] isEqual:@"Theo Brooks"]);
        CheckUI([self->_search.stringValue isEqual:@"Maya"] && [self->_input.string isEqual:@"Draft for this chat"]);
        [self chatSearchCommand:@selector(insertNewline:)];
        CheckUI([self->_store.selection isEqual:@"theo@example.invalid"] && !self->_chatResults.hidden);
        [self chatSearchCommand:@selector(cancelOperation:)];
        [self showChat:current message:nil];
        CheckUI([self->_input.string isEqual:@"Draft for this chat"] && self->_chatResults.hidden);
        puts("PASS All Chats scope searches past the sidebar filter, labels the source and jumps across chats");
        // Let the demo's LoadChat response restore the original conversation before testing replies.
        dispatch_async(dispatch_get_main_queue(),completion);
    });
}
- (void)exercise {
    CheckUI(_demo && !_active.engine);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 16*NSEC_PER_SEC),dispatch_get_main_queue(),^{ fprintf(stderr,"Timed out testing the offline window\n"); exit(2); });
    dispatch_async(dispatch_get_main_queue(),^{
        CheckUI(self->_rows.count>=10);
        CheckUI(self->_store.messages.count==8);
        [self exerciseContactNames];
        CheckUI(self->_cover.hidden && self->_empty.hidden);
        verifySounds(self,self->_active);
        [Prefs setBool:NO forKey:@"SharedGridView"];
        verifySharedWindow(self->_active);
        [self->_root layoutSubtreeIfNeeded];
        [self exerciseBackgroundEvents];
        [self verifyTypingFocus];
        [self->_transcript scrollToBottom];
        snapshot(self->_root,@"Chats.png");
        CheckUI(self->_table.numberOfRows>=10 && NSWidth(self->_transcript.frame)>420);
        MWRow *message=self->_store.messages.lastObject;
        [self action:@"reply" message:message value:nil];
        [self setComposerText:@"I’ll pack the *map*"];
        [self->_window setContentSize:NSMakeSize(886,596)];
        self->_window.appearance=[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        [self render]; snapshot(self->_root,@"Reply.png");
        CheckUI(!self->_send.hidden && !self->_replyLabel.hidden && self->_record.hidden);
        [self submit:nil];
        dispatch_async(dispatch_get_main_queue(),^{
            MWRow *reply=self->_store.messages.lastObject;
            CheckUI([reply[@"quoted"][@"id"] isEqual:message[@"id"]]);
            [self action:@"react" message:reply value:@"👏"];
            [self action:@"star" message:reply value:@YES];
            [self action:@"nearTop" message:reply value:nil];
            dispatch_async(dispatch_get_main_queue(),^{
                MWRow *updated=self->_store.messages.lastObject;
                CheckUI([updated[@"starred"] boolValue] && [updated[@"reactions"] count]);
                CheckUI(self->_store.messages.count>20);
                [self filter:@"Groups"]; CheckUI(self->_rows.count>=2);
                [self setComposerText:@"Draft for this chat"]; [self saveDraft];
                NSString *current=self->_store.selection;
                MWSharedSheet *browser=[self prepareSharedWindow:current];
                CheckUI(!self->_window.attachedSheet && !browser.sheetParent && self->_sharedBrowser==browser);
                [self showChat:@"maya@example.invalid" message:nil];
                CheckUI(!self->_input.string.length);
                CheckUI(![self->_store.selection isEqual:current] && self->_sharedBrowser==browser);
                [self setComposerText:@"Draft in another chat"];
                CheckUI([self->_input.string isEqual:@"Draft in another chat"]);
                [self setComposerText:@""];
                [browser setValue:current forKey:@"source"];
                [browser setValue:updated[@"id"] forKey:@"messageID"];
                void (^jump)(MWSharedSheet *)=[browser valueForKey:@"onJump"];
                jump(browser);
                CheckUI([self->_store.selection isEqual:current] && self->_sharedBrowser==browser);
                self->_active.pendingMessage=nil;
                [browser performClose:nil];
                CheckUI(!self->_sharedBrowser);
                puts("PASS nonmodal shared browser, typing in a different chat, returning to the source and native close");
                CheckUI([self->_input.string isEqual:@"Draft for this chat"]);
                [self filter:@"All"];
                self->_search.stringValue=@"Maya";
                self->_chatSearch.stringValue=@"map";
                [self controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:self->_chatSearch]];
                [self controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:self->_search]];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,400*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
                    CheckUI(!self->_store.hits.count && self->_rows.count && [self->_store.search isEqual:@"Maya"]);
                    for (MWRow *row in self->_rows) CheckUI(!row[@"hit"]);
                    NSArray *hits=[self->_chatResults valueForKey:@"hits"];
                    CheckUI(!self->_chatResults.hidden && hits.count && [hits.firstObject[@"id"] isEqual:updated[@"id"]]);
                    CheckUI([self->_input.string isEqual:@"Draft for this chat"]);
                    snapshot(self->_root,@"SearchSmall.png");
                    NSTableView *matches=[self->_chatResults valueForKey:@"table"];
                    CheckUI(matches.numberOfRows>0 && [matches viewAtColumn:0 row:0 makeIfNecessary:NO]!=nil);
                    [self->_window setContentSize:NSMakeSize(1250,732)];
                    self->_window.appearance=[NSAppearance appearanceNamed:NSAppearanceNameAqua];
                    snapshot(self->_root,@"SearchWide.png");
                    [self chatSearchCommand:@selector(moveDown:)];
                    [self chatSearchCommand:@selector(insertNewline:)];
                    [self chatSearchCommand:@selector(cancelOperation:)];
                    CheckUI(self->_chatResults.hidden && [self->_search.stringValue isEqual:@"Maya"]);
                    CheckUI([self->_input.string isEqual:@"Draft for this chat"]);
                    puts("PASS independent chat filter and conversation search with result navigation and draft preservation");
                    [self verifyAllChatSearch:^{
                    [self filter:@"All"];
                    [self setComposerText:@"Next draft"];
                    [self receive:@[@{@"type":@"SendRefused",@"chat":@"trail@g.us",@"text":@"Unsent"}] account:self->_active];
                    CheckUI([self->_input.string isEqual:@"Unsent\nNext draft"]);
                    self->_olderPending=YES;
                    [self receive:@[@{@"type":@"OlderFetched",@"chat":@"trail@g.us",@"silent":@YES},
                                    @{@"type":@"OlderFetched",@"chat":@"other",@"silent":@NO}] account:self->_active];
                    CheckUI(self->_olderPending);
                    [self receive:@[@{@"type":@"OlderFetched",@"chat":@"trail@g.us",@"silent":@NO}] account:self->_active];
                    CheckUI(!self->_olderPending);
                    [self verifyAttachmentDrafts];
                    [self verifyStartChat];
                    [self exerciseMutedGroups];
                    // Stale forwarding and receipt responses must never open a sheet.
                    self->_forwardIDs=@[@"old"];
                    [self chooseRecipients:@{@"from_chat":@"other", @"messages":@[@"old"],@"limit":@5}];
                    CheckUI(!self->_window.attachedSheet);
                    self->_receiptText=[NSTextView new]; self->_receiptID=@"old";
                    [self receipts:@{@"chat":@"other",@"message":@"old",@"recipients":@[]}];
                    CheckUI(!self->_receiptText.string.length);
                    [self receipts:@{@"chat":@"trail@g.us",@"message":@"old",@"recipients":@[@{@"id":@"other",@"read_at":@100}]}];
                    CheckUI([self->_receiptText.string containsString:@"Read"]);
                    [self lock:nil];
                    CheckUI(!self->_forwardIDs && !self->_receiptText);
                    CheckUI(!self->_cover.hidden && self->_sidebar.hidden && self->_conversation.hidden);
                    self->_locked=NO;
                    [self->_store apply:@{@"type":@"Link",@"state":@"Unlinked"}];
                    [self render]; CheckUI(!self->_cover.hidden);
                    [self receive:@[@{@"type":@"Link",@"state":@"Unlinked",@"pairing_phone":@"12025550123"}] account:self->_active];
                    CheckUI([[(NSTextField *)self->_cover.subviews[1] stringValue] containsString:@"Requesting"]);
                    [self receive:@[@{@"type":@"Link",@"state":@"Unlinked",@"pair_code":@"TEST1234"}] account:self->_active];
                    CheckUI(!self->_cover.subviews[3].hidden && self->_cover.subviews[4].hidden);
                    [self receive:@[@{@"type":@"Error",@"item":@"Pairing failed"},
                                    @{@"type":@"Link",@"state":@"Unlinked"}] account:self->_active];
                    CheckUI(!self->_notice.hidden && [self->_noticeText.stringValue isEqual:@"Pairing failed"]);
                    self->_notice.hidden=YES;
                    NSData *fixture=[NSData dataWithContentsOfFile:@"Tests/QR.json"];
                    CheckUI(fixture);
                    NSArray *modules=[NSJSONSerialization JSONObjectWithData:fixture options:0 error:NULL];
                    CheckUI(modules.count>=21);
                    [self->_store apply:@{@"type":@"Link",@"state":@"Unlinked",@"modules":modules}];
                    [self render]; snapshot(self->_root,@"Pairing.png");
                    CheckUI(!self->_cover.hidden && !self->_store.chats.count);
                    CheckUI([[self->_cover.subviews.firstObject.subviews.firstObject accessibilityLabel] isEqual:@"WhatsApp pairing QR code"]);
                    verifyQR(self->_cover.subviews.firstObject.subviews.firstObject, modules);
                    puts("PASS window, layout, replies, drafts, reactions, stars, filtering, pagination, search, stale responses, receipts, locking and pairing with or without a QR code");
                    exit(0);
                    }];
                });
            });
        });
    });
}
@end
