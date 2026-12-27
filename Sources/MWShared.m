#import "MWLocalization.h"
#import "MWApp.h"
#import "MWFormatting.h"
#import "MWThumbnails.h"
#import "MWAppleReader.h"
#import "MWAppleAttachment.h"
#import "MWAppleDownloads.h"
#import "MWYearDial.h"
#import "MWSharedExport.h"
#import <Quartz/Quartz.h>
#import <QuickLookThumbnailing/QuickLookThumbnailing.h>
#import <sys/stat.h>

// The worker pages in either direction. The browser always shows the oldest
// items at the top, like the transcript and year dial. Only an attachment's
// local media path can be previewed. Links, names and captions are labels.
static NSArray<NSString *> *sharedSections(void) { return @[MWL(@"Media"), MWL(@"Files"), MWL(@"Links")]; }
static NSArray<NSString *> *sharedKeys(void) { return @[@"media", @"docs", @"links"]; }

typedef NSDictionary *(^MWSharedRead)(NSDictionary *request);

// Each number has a separate continuation. Keep a single page per number on
// the worker queue. Wait for a head row (or EOF) from every source before
// emitting the next record, even if a sparse link scan returns an empty page.
@interface MWSharedSource : NSObject
@property NSString *jid, *cursor;
@property MWAppleHistory *apple;
@property NSArray *items;
@property NSUInteger index;
@property BOOL done;
@end
@implementation MWSharedSource
@end

@interface MWSharedPager : NSObject
@property (copy) MWSharedRead read;
@property NSString *account, *query;
@property NSInteger section;
@property NSArray<MWSharedSource *> *sources;
@property NSNumber *session;
@property BOOL more, newer;
@property NSUInteger limit;
@property long long at;
@property (atomic) BOOL cancelled;
@end

@implementation MWSharedPager
- (NSArray *)nextBatch {
    NSUInteger limit=_limit ?: 100;
    if (!_session) _session=_read(@{@"op":@"begin",@"account":_account})[@"session"];
    if (!_session) return nil;
    for (MWSharedSource *source in _sources) {
        if (self.cancelled) return nil;
        if (source.done || source.index<source.items.count) continue;
        NSMutableDictionary *request=[@{@"op":@"sharedPage",@"account":_account,@"session":_session,
            @"chat":source.jid,@"section":sharedKeys()[_section],@"limit":@(limit),
            @"older":MWBool(!_newer),@"posters":MWBool(limit>1 && !_query.length)} mutableCopy];
        if (_at>1) request[@"at"]=@(_at);
        if (source.cursor) request[@"cursor"]=source.cursor;
        // A Messages cursor never leaves its originating local reader.
        NSDictionary *result=source.apple ? [source.apple sharedPage:request] : _read(request);
        NSString *cursor=result[@"cursor"];
        BOOL more=[result[@"more"] boolValue];
        if (result[@"error"] || ![result[@"items"] isKindOfClass:NSArray.class] ||
            (more && (![cursor isKindOfClass:NSString.class] || !cursor.length || [source.cursor isEqual:cursor]))) return nil;
        source.items=result[@"items"];
        source.cursor=cursor;
        source.index=0;
        source.done=!more;
    }
    NSMutableArray *batch=[NSMutableArray array];
    _more=YES;
    while (batch.count<limit) {
        MWSharedSource *winner=nil;
        long long latest=INT64_MIN;
        for (MWSharedSource *source in _sources) {
            if (source.index==source.items.count) {
                if (!source.done) return batch;
                continue;
            }
            MWRow *row=source.items[source.index];
            long long time=[row[@"timestamp"] longLongValue];
            // Scan tied sources in opposite orders in each direction so
            // the displayed order stays identical across a year jump.
            if (!winner || (_newer ? time<=latest : time>latest)) { winner=source; latest=time; }
        }
        if (!winner) { _more=NO; break; }
        MWRow *row=winner.items[winner.index++];
        if (winner.index==winner.items.count) { winner.items=nil; winner.index=0; }
        if (row[@"chat"] && ![winner.jid isEqual:row[@"chat"]]) continue;
        if (!row[@"chat"] || winner.apple) {
            NSMutableDictionary *link=row.mutableCopy;
            link[@"chat"]=winner.jid;
            if (winner.apple) link[@"apple"]=@YES;
            row=link;
        }
        [batch addObject:row];
    }
    if (batch.count==limit) {
        _more=NO;
        for (MWSharedSource *source in _sources)
            if (!source.done || source.index<source.items.count) { _more=YES; break; }
    }
    return batch;
}
@end

static BOOL sharedPreviewOnly(MWRow *row) {
    return [row[@"apple"] boolValue] && [row[@"content"][@"media"][@"applePreview"] boolValue];
}

static BOOL sharedVideoStill(MWRow *row) {
    return sharedPreviewOnly(row) && [row[@"content"][@"media"][@"appleVideoPoster"] boolValue];
}

static NSURL *localAttachment(MWRow *row) {
    if (sharedPreviewOnly(row)) return nil;
    if ([row[@"apple"] boolValue] && !MWAppleAttachmentIsCurrent(row[@"content"])) return nil;
    NSString *path=row[@"path"];
    struct stat st;
    if (![path isKindOfClass:NSString.class] || !path.isAbsolutePath ||
        lstat(path.fileSystemRepresentation,&st)!=0 || !S_ISREG(st.st_mode) || !st.st_size ||
        access(path.fileSystemRepresentation,R_OK)!=0) return nil;
    return [NSURL fileURLWithPath:path isDirectory:NO];
}

static BOOL sharedCanPreview(MWRow *row) {
    return sharedPreviewOnly(row) ? MWAppleAttachmentIsCurrent(row[@"content"]) : localAttachment(row)!=nil;
}

static MWRow *sharedRow(MWRow *record, NSInteger section, NSDateFormatter *dates, MWStore *store) {
    NSString *mid=section==2 ? record[@"message"] : record[@"id"];
    if (!mid.length || [record[@"view_once"] boolValue] || [record[@"content"][@"view_once"] boolValue] ||
        [record[@"content"][@"kind"] isEqual:@"revoked"]) return nil;
    MWRow *content=record[@"content"];
    NSString *symbol=@"link", *title=record[@"title"], *detail=record[@"url"];
    if (section==2) {
        if (!title.length) { title=detail; detail=MWL(@"Web link"); }
    } else if ([content[@"kind"] isEqual:@"text"]) {
        // An unavailable iPhone-backup file has a descriptive placeholder.
        title=content[@"text"];
        symbol=@"exclamationmark.triangle";
        detail=[store authorForMessage:record];
    } else {
        BOOL video=[content[@"kind"] isEqual:@"video"] || sharedVideoStill(record), audio=[content[@"kind"] isEqual:@"audio"];
        symbol=section==1 ? @"doc.text" : audio ? @"waveform" : video ? @"video" : @"photo";
        NSString *kind=section==1 ? MWL(@"Document") : audio ? ([content[@"voice_note"] boolValue] ? MWL(@"Voice message") : MWL(@"Audio")) :
            [content[@"gif"] boolValue] ? @"GIF" : video ? MWL(@"Video") : MWL(@"Photo");
        NSString *caption=content[@"caption"];
        title=section==1 ? content[@"file_name"] : caption;
        if (!title.length) title=kind;
        NSMutableArray *parts=[NSMutableArray array];
        if (sharedPreviewOnly(record)) [parts addObject:sharedVideoStill(record) ? MWL(@"Video still") : MWL(@"Preview only")];
        NSString *sender=[store authorForMessage:record];
        if (sender.length) [parts addObject:sender];
        if (![title isEqual:kind] && section!=1 && !sharedVideoStill(record)) [parts addObject:kind];
        long long bytes=[content[@"media"][@"size"] longLongValue];
        if (bytes>0 && !sharedPreviewOnly(record)) [parts addObject:[NSByteCountFormatter stringFromByteCount:bytes countStyle:NSByteCountFormatterCountStyleFile]];
        if (section==1 && caption.length) [parts addObject:caption];
        detail=[parts componentsJoinedByString:@"  ·  "];
    }
    if (!title.length) return nil;
    NSString *medium=[record[@"apple"] boolValue] ? record[@"medium"] ?: MWL(@"Messages") : @"WhatsApp";
    detail=detail.length ? [NSString stringWithFormat:@"%@  ·  %@",medium,detail] : medium;
    NSString *date=record[@"timestamp"] ? [dates stringFromDate:[NSDate dateWithTimeIntervalSince1970:[record[@"timestamp"] doubleValue]]] : @"";
    NSMutableDictionary *item=[@{@"id":mid,@"symbol":symbol,@"heading":title,@"detail":detail ?: @"",@"date":date} mutableCopy];
    if (record[@"chat"]) item[@"chat"]=record[@"chat"];
    if (record[@"timestamp"]) item[@"timestamp"]=record[@"timestamp"];
    item[@"medium"]=medium;
    if (section==2 && record[@"url"]) item[@"url"]=record[@"url"];
    if (content[@"file_name"]) item[@"fileName"]=content[@"file_name"];
    if ([record[@"apple"] boolValue]) {
        item[@"apple"]=@YES;
        if (content) item[@"content"]=content;
        if (record[@"appleGUID"]) item[@"appleGUID"]=record[@"appleGUID"];
        if (record[@"appleRefresh"]) item[@"appleRefresh"]=record[@"appleRefresh"];
        if (record[@"appleFetch"]) item[@"appleFetch"]=record[@"appleFetch"];
    }
    if (section<2 && [@[@"image",@"video",@"document",@"audio"] containsObject:content[@"kind"]]) {
        item[@"kind"]=content[@"kind"];
        NSString *path=content[@"media"][@"path"];
        // A preview texture is never an original file. Keep it out of the
        // native Quick Look gallery and the list of exportable paths.
        if (path.isAbsolutePath && !sharedPreviewOnly(record)) item[@"path"]=path;
    }
    return item;
}

static BOOL sharedMatches(MWRow *row,NSString *query) {
    return !query.length || [row[@"heading"] localizedStandardContainsString:query] ||
        [row[@"detail"] localizedStandardContainsString:query] || [row[@"date"] localizedStandardContainsString:query];
}

static NSString *sharedTransferText(MWAppleFetchStatus status) {
    switch (status) {
        case MWFetchQueued: return MWL(@"Queued");
        case MWFetchPaused: return MWL(@"Messages requests paused");
        case MWFetchRequesting: return MWL(@"Requesting from Messages…");
        case MWFetchArrived: return MWL(@"Checking local file…");
        case MWFetchNoFile: return MWL(@"Messages returned no file");
        case MWFetchTimedOut: return MWL(@"Messages request timed out");
        case MWFetchUnsupported: return MWL(@"Messages downloads unavailable");
        case MWFetchWorkerError: return MWL(@"Download helper unavailable");
        case MWFetchPathUnavailable: return MWL(@"Local folder unavailable");
        case MWFetchNoSpace: return MWL(@"Not enough disk space");
        case MWFetchFailed: return MWL(@"Couldn’t request this file");
        case MWFetchIdle: return MWL(@"Not downloaded from Messages");
    }
}

@interface MWSharedCell : NSTableCellView
@property NSTextField *date, *detail;
@property (nonatomic) BOOL grid, highlighted;
@property QLThumbnailGenerationRequest *request;
@end
@implementation MWSharedCell
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self=[super initWithFrame:frame])) {
        self.identifier=@"shared";
        NSImageView *icon=[[NSImageView alloc] initWithFrame:NSMakeRect(8,6,44,44)];
        icon.imageScaling=NSImageScaleProportionallyDown;
        icon.wantsLayer=YES;
        icon.layer.cornerRadius=5;
        icon.layer.masksToBounds=YES;
        NSTextField *heading=MWLabel(@"",14,NSFontWeightMedium);
        _detail=MWLabel(@"",12,NSFontWeightRegular);
        _date=MWLabel(@"",11,NSFontWeightRegular);
        _date.alignment=NSTextAlignmentRight;
        _date.textColor=_detail.textColor=NSColor.secondaryLabelColor;
        for (NSView *v in @[icon,heading,_detail,_date]) [self addSubview:v];
        self.imageView=icon;
        self.textField=heading;
    }
    return self;
}
- (void)layout {
    [super layout];
    CGFloat width=NSWidth(self.bounds), height=NSHeight(self.bounds);
    CGFloat side=MIN(width-10,height-(_grid?32:12));
    self.imageView.frame=NSMakeRect(_grid?floor((width-side)/2):8,_grid?25:6,side,side);
    _date.hidden=_detail.hidden=_grid;
    self.textField.alignment=_grid?NSTextAlignmentCenter:NSTextAlignmentNatural;
    self.textField.font=[NSFont systemFontOfSize:_grid?12:14 weight:NSFontWeightMedium];
    if (_grid) {
        self.textField.frame=NSMakeRect(6,5,MAX(0,width-12),17);
    } else {
        CGFloat left=side+18, y=floor(height/2);
        self.textField.frame=NSMakeRect(left,y-1,MAX(0,width-left-180),20);
        _date.frame=NSMakeRect(width-178,y,169,17);
        _detail.frame=NSMakeRect(left,y-20,MAX(0,width-left-9),17);
    }
}
- (void)setHighlighted:(BOOL)value {
    if (_highlighted==value) return;
    _highlighted=value;
    self.needsDisplay=YES;
}
- (void)drawRect:(NSRect)rect {
    if (_grid && _highlighted) {
        NSBezierPath *outline=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds,2,2) xRadius:8 yRadius:8];
        [[NSColor.controlAccentColor colorWithAlphaComponent:0.16] setFill]; [outline fill];
        [NSColor.controlAccentColor setStroke]; outline.lineWidth=2; [outline stroke];
    }
    [super drawRect:rect];
}
- (void)showTransfer:(MWRow *)item {
    if (!item[@"appleFetch"] || ![item[@"content"][@"kind"] isEqual:@"text"]) return;
    MWAppleFetchStatus state=MWAppleFetchState(item[@"appleFetch"]);
    NSString *status=sharedTransferText(state);
    NSString *heading=item[@"heading"];
    if ([heading containsString:@"Not downloaded from Messages"]) {
        heading=[heading stringByReplacingOccurrencesOfString:@"Not downloaded from Messages" withString:status];
        self.textField.stringValue=heading;
    }
    BOOL active=state==MWFetchRequesting || state==MWFetchArrived;
    NSString *icon=active ? @"arrow.down.circle" : state==MWFetchQueued ? @"clock" :
        state==MWFetchPaused ? @"pause.circle" : @"icloud.and.arrow.down";
    self.imageView.image=MWSymbol(icon,nil,23);
    self.imageView.contentTintColor=active ? NSColor.controlAccentColor : NSColor.secondaryLabelColor;
    self.toolTip=[NSString stringWithFormat:@"%@\n%@\n%@",heading,item[@"detail"],item[@"date"]];
    if (state==MWFetchTimedOut || state==MWFetchPaused) {
        NSString *info=state==MWFetchPaused ?
            MWL(@"Two requests timed out. New requests pause for five minutes. Local files can still appear.") :
            MWL(@"No reply within 12 seconds. This item will update if the file arrives on this Mac.");
        self.toolTip=[self.toolTip stringByAppendingFormat:@"\n%@",info];
    }
    self.accessibilityLabel=self.toolTip;
}
- (void)cancelDocumentThumbnail {
    if (_request) [QLThumbnailGenerator.sharedGenerator cancelRequest:_request];
    _request=nil;
}
- (void)loadDocument:(NSURL *)url scale:(CGFloat)scale appleContent:(NSDictionary *)content {
    QLThumbnailGenerationRequest *request=[[QLThumbnailGenerationRequest alloc]
        initWithFileAtURL:url size:self.imageView.bounds.size scale:scale
        representationTypes:QLThumbnailGenerationRequestRepresentationTypeThumbnail];
    _request=request;
    __weak typeof(self) weak=self;
    [QLThumbnailGenerator.sharedGenerator generateBestRepresentationForRequest:request
        completionHandler:^(QLThumbnailRepresentation *thumbnail,NSError *error) {
        dispatch_async(dispatch_get_main_queue(),^{
            MWSharedCell *cell=weak;
            if (cell.request!=request) return;
            cell.request=nil;
            if (thumbnail.NSImage && (!content || MWAppleAttachmentIsCurrent(content))) cell.imageView.image=thumbnail.NSImage;
        });
    }];
}
@end

@interface MWSharedPreview : NSObject <QLPreviewItem>
@property NSString *previewItemTitle;
@property NSURL *previewItemURL;
@property NSInteger row;
@end
@implementation MWSharedPreview
@end

static char MWSharedPreviewIndex;

@interface MWSharedScrollView : NSScrollView
@property (weak) MWYearDial *dial;
@end
@implementation MWSharedScrollView
- (void)scrollWheel:(NSEvent *)event {
    [super scrollWheel:event];
    [_dial noteScrollEvent:event];
}
@end

@interface MWSharedSheet : NSWindow <NSTableViewDelegate, NSTableViewDataSource, NSSearchFieldDelegate,
                                     QLPreviewPanelDataSource, QLPreviewPanelDelegate, NSWindowDelegate>
@property (weak) MWAccount *owner;
@property (copy) NSString *chat;
@property (copy) NSArray<NSString *> *chats;
@property (copy) NSString *account;
@property MWAppleHistory *apple;
@property NSNumber *requestID;
@property (copy) NSString *messageID;
@property NSString *source;
@property long long timestamp;
- (instancetype)initForChat:(NSString *)chat owner:(MWAccount *)owner;
- (void)loadSnapshot:(MWRow *)event;
- (void)loadArchive:(NSArray *)chats account:(NSString *)account read:(MWSharedRead)read;
- (void)jumpToTimestamp:(long long)timestamp;
- (void)readDirection:(BOOL)newer;
- (NSInteger)selectedItem;
- (NSInteger)firstVisibleItem;
- (NSInteger)tableRow:(NSInteger)item;
- (void)selectItem:(NSInteger)item scroll:(BOOL)scroll;
- (void)updateActions;
- (BOOL)canOpen;
- (BOOL)canLook;
- (NSMenu *)menuAtPoint:(NSPoint)point;
- (NSInteger)itemAtPoint:(NSPoint)point;
- (void)selectAtPoint:(NSPoint)point;
- (void)discardPreviews;
@property (copy) void (^onJump)(MWSharedSheet *);
@property (copy) void (^onClose)(MWSharedSheet *);
@property id sessionLease;
@property BOOL pendingJump;
@property NSDictionary *messagesConfig, *linksConfig;
@end

@interface MWSharedTable : NSTableView
@end
@implementation MWSharedTable
- (void)mouseDown:(NSEvent *)event {
    if (self.numberOfColumns>1) {
        NSPoint point=[self convertPoint:event.locationInWindow fromView:nil];
        MWSharedSheet *browser=(id)self.window;
        if ([browser itemAtPoint:point]<0) return;
        [browser selectAtPoint:point];
    }
    [super mouseDown:event];
}
- (NSMenu *)menuForEvent:(NSEvent *)event {
    return [(MWSharedSheet *)self.window menuAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
}
@end

@implementation MWSharedSheet {
    NSSegmentedControl *_tabs;
    NSSearchField *_filter;
    NSSegmentedControl *_mode;
    NSSlider *_size;
    MWSharedScrollView *_scroll;
    NSInteger _columns, _selectedColumn;
    BOOL _reflowing;
    NSTableView *_list;
    MWYearDial *_yearDial;
    NSProgressIndicator *_spinner;
    NSTextField *_status, *_empty;
    MWThumbnails *_thumbnails;
    MWPhotoPreviewPanel *_photoPreview;
    __weak QLPreviewPanel *_previewPanel;
    NSMutableArray<NSNumber *> *_previewRows;
    NSInteger _previewIndex;
    BOOL _movingPreview, _wasModal;
    NSArray<NSArray *> *_sections;
    NSArray<MWRow *> *_rows;
    NSArray<NSNumber *> *_truncated;
    NSOperationQueue *_queue;
    MWSharedRead _read;
    MWSharedPager *_pager, *_newerPager, *_boundsPager;
    NSTimer *_appleTimer;
    NSBlockOperation *_appleCheck;
    NSMutableDictionary<NSNumber *, MWRow *> *_appleArrivals;
    NSUInteger _appleOffset, _appleRounds;
    BOOL _applePublished;
    NSMutableArray *_results;
    NSDateFormatter *_dates;
    NSCache *_posters;
    BOOL _busy, _more, _moreNewer, _failed, _focusDialWhenReady;
    NSInteger _advancePreview;
    NSUInteger _examined;
}
- (instancetype)initForChat:(NSString *)chat owner:(MWAccount *)owner {
    if (!(self=[super initWithContentRect:NSMakeRect(0,0,720,590) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable
                                  backing:NSBackingStoreBuffered defer:NO])) return nil;
    self.releasedWhenClosed=NO;
    self.restorable=NO;
    self.title=[NSString stringWithFormat:@"%@ — %@",MWName(owner.store.chats[chat]),MWL(@"Photos, files and links")];
    self.contentMinSize=NSMakeSize(500,330);
    self.tabbingMode=NSWindowTabbingModeDisallowed;
    self.delegate=self;
    _owner=owner;
    _thumbnails=[MWThumbnails new];
    _posters=[NSCache new];
    _posters.totalCostLimit=4*1024*1024;
    _posters.countLimit=200;
    _dates=[NSDateFormatter new];
    _dates.dateStyle=NSDateFormatterMediumStyle;
    _dates.timeStyle=NSDateFormatterShortStyle;
    _chat=chat.copy;
    _chats=@[_chat];
    static uint64_t serial=0; // All sheet creation is on the main thread.
    _requestID=@(++serial);
    _tabs=[NSSegmentedControl segmentedControlWithLabels:sharedSections() trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(changed:)];
    _tabs.segmentDistribution=NSSegmentDistributionFillEqually;
    _tabs.selectedSegment=0;
    _tabs.enabled=NO;
    _tabs.accessibilityLabel=MWL(@"Shared content type");
    _tabs.toolTip=MWL(@"Command-1 for media, Command-2 for files, Command-3 for links");
    _mode=[NSSegmentedControl segmentedControlWithImages:@[MWSymbol(@"list.bullet",nil,14), MWSymbol(@"square.grid.2x2",nil,14)]
        trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(changeMode:)];
    _mode.accessibilityLabel=MWL(@"View as");
    [_mode setToolTip:MWL(@"List view") forSegment:0];
    [_mode setToolTip:MWL(@"Thumbnail view") forSegment:1];
    _mode.selectedSegment=[Prefs boolForKey:@"SharedGridView"] ? 1 : 0;
    _mode.segmentDistribution=NSSegmentDistributionFillEqually;
    _size=[NSSlider sliderWithValue:44 minValue:36 maxValue:100 target:self action:@selector(changeSize:)];
    _size.accessibilityLabel=_size.toolTip=MWL(@"Thumbnail size");
    _size.continuous=YES;
    _filter=[[NSSearchField alloc] initWithFrame:NSMakeRect(22,389,596,27)];
    _filter.delegate=self;
    _filter.placeholderString=MWL(@"Search shared content");
    _filter.sendsSearchStringImmediately=YES;
    _filter.accessibilityLabel=MWL(@"Search the selected category");
    _filter.enabled=NO;
    MWSharedScrollView *scroll=_scroll=[[MWSharedScrollView alloc] initWithFrame:NSMakeRect(0,40,720,464)];
    scroll.hasVerticalScroller=YES;
    scroll.borderType=NSNoBorder;
    _list=[[MWSharedTable alloc] initWithFrame:scroll.contentView.bounds];
    _list.headerView=nil;
    _list.style=NSTableViewStylePlain;
    _list.rowHeight=56;
    _list.intercellSpacing=NSZeroSize;
    _list.usesAlternatingRowBackgroundColors=YES;
    _columns=1;
    _list.columnAutoresizingStyle=NSTableViewNoColumnAutoresizing;
    NSTableColumn *column=[[NSTableColumn alloc] initWithIdentifier:@"item"];
    column.width=NSWidth(scroll.contentView.bounds);
    [_list addTableColumn:column];
    _list.delegate=self;
    _list.dataSource=self;
    _list.target=self;
    _list.doubleAction=@selector(quickLookItem:);
    _list.accessibilityLabel=MWL(@"Shared items");
    scroll.documentView=_list;
    _empty=MWLabel(MWL(@"Loading shared content…"),14,NSFontWeightRegular);
    _empty.alignment=NSTextAlignmentCenter;
    _empty.textColor=NSColor.secondaryLabelColor;
    _empty.frame=NSMakeRect(37,213,566,24);
    _status=MWLabel(@"",12,NSFontWeightRegular);
    _status.textColor=NSColor.secondaryLabelColor;
    _status.frame=NSMakeRect(22,25,190,20);
    _spinner=[[NSProgressIndicator alloc] initWithFrame:NSMakeRect(22,27,16,16)];
    _spinner.style=NSProgressIndicatorStyleSpinning;
    _spinner.controlSize=NSControlSizeSmall;
    _spinner.displayedWhenStopped=NO;
    [self.contentView addSubview:_spinner];
    for (NSView *v in @[_mode,_tabs,_filter,scroll,_empty,_status,_size]) [self.contentView addSubview:v];
    for (NSInteger i=0;i<2;i++) {
        NSImageView *symbol=[NSImageView imageViewWithImage:MWSymbol(@"square",nil,i?15:9)];
        symbol.contentTintColor=NSColor.secondaryLabelColor;
        symbol.frame=NSMakeRect(i?683:497,10,20,20);
        symbol.autoresizingMask=NSViewMinXMargin|NSViewMaxYMargin;
        [self.contentView addSubview:symbol];
    }
    _yearDial=[MWYearDial new];
    scroll.dial=_yearDial;
    _yearDial.scrollView=scroll;
    __weak typeof(self) weak=self;
    _yearDial.onSelect=^(long long timestamp){ [weak jumpToTimestamp:timestamp]; };
    [self.contentView addSubview:_yearDial];
    [_yearDial layoutInBounds:scroll.frame];
    scroll.contentView.postsBoundsChangedNotifications=YES;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(sharedScrolled:)
        name:NSViewBoundsDidChangeNotification object:scroll.contentView];
    _tabs.nextKeyView=_filter;
    _filter.nextKeyView=_list;
    _list.nextKeyView=_size;
    _size.nextKeyView=_mode;
    _mode.nextKeyView=_tabs;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(transferStateChanged:)
        name:MWAppleFetchChanged object:nil];
    self.initialFirstResponder=_list;
    [self restoreSize];
    [self layoutBrowser];
    [self center];
    return self;
}
- (void)transferStateChanged:(NSNotification *)notification {
    if (!_apple || !_columns || !self.visible || _failed || !_owner) return;
    NSRange visible=[_list rowsInRect:_list.visibleRect];
    if (visible.location==NSNotFound || !visible.length) return;
    NSString *arrival=notification.userInfo[@"arrivedTransfer"];
    NSUInteger end=MIN(_rows.count,NSMaxRange(visible)*_columns);
    for (NSUInteger i=visible.location*_columns;i<end;i++) {
        MWRow *item=_rows[i];
        if (!item[@"appleFetch"]) continue;
        MWSharedCell *cell=[_list viewAtColumn:i%_columns row:i/_columns makeIfNecessary:NO];
        [cell showTransfer:item];
        if (arrival.length && [item[@"appleFetch"][@"transfer"] isEqual:arrival] &&
            item[@"appleRefresh"] && item[@"appleGUID"] && !_busy && [self canCheckAppleItems]) {
            if (!_appleArrivals) _appleArrivals=[NSMutableDictionary dictionary];
            _appleArrivals[@(i)]=item;
        }
    }
    // Defer to the active read (or the initial viewport settle) when necessary.
    if (arrival.length && _applePublished && _appleArrivals.count) [self checkVisibleAppleItems];
}
- (void)visibleAppleItemsSettled:(NSArray<MWRow *> *)items {
#if !MW_DEMO
    __weak typeof(self) weak=self;
    __weak MWAppleHistory *source=_apple;
    BOOL (^allowed)(void)=^BOOL{
        MWSharedSheet *sheet=weak;
        MWAccount *account=sheet.owner;
        return account && !account.demo && source && source==sheet.apple &&
            [account.store visible:sheet.chat] && ![account.store.chats[sheet.chat][@"locked"] boolValue] &&
            ![account.blocked containsObject:sheet.chat] && MWAutoMediaEnabled(Prefs,account.uid);
    };
    MWAppleVisibleDownloads(self,allowed() ? items : @[],allowed);
#endif
}
#include "MWSharedViews.inc"

- (void)cachePoster:(MWRow *)record forItem:(MWRow *)item {
    NSString *jpeg=record[@"poster"];
    if (!item[@"apple"] && !item[@"path"] && item[@"kind"] && jpeg.length && jpeg.length<=128*1024)
        [_posters setObject:jpeg forKey:@[item[@"chat"] ?: _chat,item[@"id"]] cost:jpeg.length];
}
// The offline demo still supplies its own small, complete fixture.
- (void)loadSnapshot:(MWRow *)event {
    if (_sections || _read) return;
    if (event[@"error"]) {
        _empty.stringValue=MWL(@"Unable to load shared content. Close and try again.");
        return;
    }
    NSMutableArray *sections=[NSMutableArray array], *truncated=[NSMutableArray array];
    NSInteger first=-1;
    for (NSInteger i=0;i<3;i++) {
        NSString *key=sharedKeys()[i];
        NSMutableArray *rows=[NSMutableArray array];
        for (MWRow *record in event[key]) {
            if (record[@"chat"] && ![record[@"chat"] isEqual:_chat]) continue;
            MWRow *row=sharedRow(record,i,_dates,_owner.store);
            if (row) { [self cachePoster:record forItem:row]; [rows addObject:row]; }
        }
        [sections addObject:rows.reverseObjectEnumerator.allObjects];
        BOOL cut=[event[[key stringByAppendingString:@"_truncated"]] boolValue];
        [truncated addObject:@(cut)];
        if (rows.count && first<0) first=i;
        [_tabs setLabel:[NSString stringWithFormat:@"%@  %lu%@",sharedSections()[i],(unsigned long)rows.count,cut?@"+":@""] forSegment:i];
    }
    _sections=sections; _truncated=truncated;
    _tabs.enabled=_filter.enabled=YES;
    _tabs.selectedSegment=MAX(first,0);
    [self changed:nil];
    [self makeFirstResponder:[self canLook] ? (NSResponder *)_list : _filter];
}
- (void)loadArchive:(NSArray *)chats account:(NSString *)account read:(MWSharedRead)read {
    if (!_queue) {
        _queue=[NSOperationQueue new];
        _queue.name=@"org.macWhatsApp.local-shared";
        _queue.maxConcurrentOperationCount=1;
        _queue.qualityOfService=NSQualityOfServiceUserInitiated;
    }
    _account=account.copy;
    _read=[read copy];
    _chats=[NSOrderedSet orderedSetWithArray:chats].array;
    _tabs.enabled=_filter.enabled=YES;
    [self changed:nil];
    [self makeFirstResponder:_list];
}
- (MWSharedPager *)pagerForQuery:(NSString *)query newer:(BOOL)newer at:(long long)timestamp {
    MWSharedPager *pager=[MWSharedPager new];
    pager.read=_read;
    pager.section=_tabs.selectedSegment;
    pager.account=_account;
    pager.query=query;
    pager.at=timestamp;
    pager.newer=newer;
    NSMutableArray *sources=[NSMutableArray array];
    for (NSString *jid in _chats) {
        MWSharedSource *source=[MWSharedSource new];
        source.jid=jid;
        [sources addObject:source];
    }
    if (_apple) {
        MWSharedSource *source=[MWSharedSource new];
        source.jid=_chat;
        source.apple=_apple;
        [sources addObject:source];
    }
    pager.sources=sources;
    return pager;
}
- (void)cancelSharedReads {
    [self stopAppleChecks];
    _pager.cancelled=_newerPager.cancelled=_boundsPager.cancelled=YES;
    [_queue cancelAllOperations];
    _pager=_newerPager=_boundsPager=nil;
    _more=_moreNewer=_busy=NO;
}
- (void)setDialFirst:(long long)first last:(long long)last {
    [_yearDial setFirstTimestamp:first lastTimestamp:last];
    [_yearDial layoutInBounds:_yearDial.scrollView.frame];
    if (_focusDialWhenReady && first>0 && last>=first) {
        _focusDialWhenReady=NO;
        [_yearDial focusDial];
    }
}
// The newest row is already on screen. Probe just the opposite endpoint,
// yielding between sparse scans so scrolling always gets a turn.
- (void)readFirstTimestamp {
    MWSharedPager *bounds=_boundsPager;
    __weak typeof(self) weak=self;
    [_queue addOperationWithBlock:^{ @autoreleasepool {
        NSArray *batch=[bounds nextBatch];
        dispatch_async(dispatch_get_main_queue(),^{
            MWSharedSheet *sheet=weak;
            if (!sheet || sheet->_boundsPager!=bounds || !sheet.owner) return;
            if (!batch) {
                [sheet cancelSharedReads];
                [sheet appendBatch:nil newer:NO];
                return;
            }
            if (!batch.count && bounds.more) { [sheet readFirstTimestamp]; return; }
            sheet->_boundsPager=nil;
            [sheet setDialFirst:[batch.firstObject[@"timestamp"] longLongValue]
                           last:[sheet->_rows.lastObject[@"timestamp"] longLongValue]];
        });
    }}];
}
- (void)resetResults:(NSString *)query at:(long long)timestamp {
    [self cancelSharedReads];
    _pager=[self pagerForQuery:query newer:NO at:timestamp];
    if (timestamp>0) _newerPager=[self pagerForQuery:query newer:YES at:timestamp];
    _failed=NO;
    _advancePreview=0;
    _examined=0;
    _more=timestamp!=1;
    _moreNewer=timestamp>0;
    [_posters removeAllObjects];
    _rows=_results=[NSMutableArray array];
    [_list deselectAll:nil];
    [_list reloadData];
    [_list scrollPoint:NSZeroPoint];
    [self updateActions];
    for (NSInteger i=0;i<3;i++) [_tabs setLabel:sharedSections()[i] forSegment:i];
    [self updateCount];
    if (!query.length) { [self readDirection:_moreNewer]; return; }
    // A search scans the whole category. Coalesce typing before issuing
    // any reads, and discard both queued and in-flight work on a change.
    __weak typeof(self) weak=self;
    __weak MWSharedPager *current=_pager;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,180*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        MWSharedSheet *sheet=weak;
        if (sheet && current && sheet->_pager==current) [sheet readMore];
    });
}
- (void)jumpToTimestamp:(long long)timestamp {
    [self hidePreview];
    [self makeFirstResponder:_list];
    if (_read && !_pager.query.length) {
        [self resetResults:@"" at:timestamp];
        return;
    }
    // Search results and demo snapshots are complete. Match the first
    // item on or after the requested date, including timestamp ties.
    if (!_rows.count) return;
    NSUInteger row=timestamp ? 0 : _rows.count-1;
    if (timestamp>1) {
        NSUInteger end=_rows.count-1;
        while (row<end) {
            NSUInteger mid=row+(end-row)/2;
            if ([_rows[mid][@"timestamp"] longLongValue]<timestamp) row=mid+1;
            else end=mid;
        }
    }
    [self selectItem:row scroll:YES];
    [_yearDial highlightTimestamp:[_rows[row][@"timestamp"] longLongValue]];
}
- (void)updateCount {
    BOOL search=_pager.query.length>0, more=_more || _moreNewer;
    NSString *count=more && !_rows.count ? @"…" :
        [NSString stringWithFormat:@"%lu%@",(unsigned long)_rows.count,more?@"+":@""];
    [_tabs setLabel:[NSString stringWithFormat:@"%@  %@",sharedSections()[_pager.section],count] forSegment:_pager.section];
    _empty.hidden=_rows.count>0;
    NSString *loading=search ? MWL(@"Searching…") : MWL(@"Loading shared content…");
    _empty.stringValue=_failed ? MWL(@"Unable to load shared content. Close and try again.") : more ? loading :
        search ? MWL(@"No matches in this category.") :
        @[MWL(@"No shared photos, videos or audio."),MWL(@"No shared files."),MWL(@"No shared links.")][_pager.section];
    _status.stringValue=(_failed || (!_rows.count && !_examined)) ? @"" :
        search && more ? [NSString stringWithFormat:@"%@  %lu",loading,(unsigned long)_examined] :
        [NSString stringWithFormat:@"%@ %@",count,_rows.count==1 && !more ? @"item" : @"items"];
}
- (void)readMore { [self readDirection:NO]; }
- (void)readDirection:(BOOL)newer {
    if (!_pager || _busy || _failed || !(newer ? _moreNewer : _more)) return;
    [_spinner startAnimation:nil];
    _busy=YES;
    [self layoutStatus];
    MWSharedPager *pager=newer ? _newerPager : _pager;
    if (!pager.session) pager.session=newer ? _pager.session : _newerPager.session;
    __weak typeof(self) weak=self;
    [_queue addOperationWithBlock:^{ @autoreleasepool {
        NSArray *batch=[pager nextBatch];
        dispatch_async(dispatch_get_main_queue(),^{
            MWSharedSheet *sheet=weak;
            if (!sheet || (newer ? sheet->_newerPager : sheet->_pager)!=pager || !sheet.owner) return;
            [sheet appendBatch:batch newer:newer];
        });
    }}];
}
- (void)sharedScrolled:(NSNotification *)notification {
    if (_reflowing || !_rows.count) return;
    if (notification) [self appleViewportChanged];
    NSRange visible=[_list rowsInRect:_list.visibleRect];
    NSInteger first=[self firstVisibleItem];
    if (first<0 || first>=(NSInteger)_rows.count || !visible.length) return;
    [_yearDial highlightTimestamp:[_rows[first][@"timestamp"] longLongValue]];
    if (_busy || !_pager || _pager.query.length) return;
    if (_more && first<16) [self readMore];
    else if (_moreNewer && NSMaxRange(visible)>[self tableRow:MAX(0,(NSInteger)_rows.count-16)]) [self readDirection:YES];
}
- (void)appendBatch:(NSArray *)batch newer:(BOOL)newer {
    _examined+=batch.count;
    _failed=!batch;
    if (newer) _moreNewer=batch && _newerPager.more;
    else _more=batch && _pager.more;
    if (_failed) {
        [self stopAppleChecks];
        // Access can be withdrawn between pages. Never keep displaying a
        // linked number's old rows or preview after the worker refuses a read.
        _more=_moreNewer=NO;
        _boundsPager.cancelled=YES;
        _boundsPager=nil;
        [self setDialFirst:0 last:0];
        [self hidePreview];
        [_thumbnails reset];
        [_posters removeAllObjects];
        [_results removeAllObjects];
        [_list reloadData];
        _pager.sources=_newerPager.sources=nil;
    }
    NSUInteger before=_rows.count;
    NSMutableArray *accepted=[NSMutableArray array];
    for (MWRow *record in batch) {
        MWRow *row=sharedRow(record,_pager.section,_dates,_owner.store);
        if (!row || !sharedMatches(row,_pager.query)) continue;
        [self cachePoster:record forItem:row];
        [accepted addObject:row];
    }
    if (accepted.count) {
        NSInteger selection=[self selectedItem];
        NSPoint origin=_list.visibleRect.origin;
        // Only older pages arrive in reverse chronological order. Keep
        // the same item at the same height while inserting above it.
        if (!newer) {
            NSInteger anchor=before ? MAX(0,[self firstVisibleItem]) : 0;
            CGFloat top=before ? NSMinY([_list rectOfRow:[self tableRow:anchor]]) : 0;
            [_results insertObjects:accepted.reverseObjectEnumerator.allObjects
                         atIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0,accepted.count)]];
            _movingPreview=YES;
            [_list reloadData];
            if (before) {
                if (selection>=0) [self selectItem:selection+accepted.count scroll:NO];
                origin.y+=NSMinY([_list rectOfRow:[self tableRow:anchor+accepted.count]])-top;
                [_list scrollPoint:origin];
            }
            _movingPreview=NO;
        } else {
            [_results addObjectsFromArray:accepted];
            [_list noteNumberOfRowsChanged];
            if (before%_columns) {
                [_list reloadDataForRowIndexes:[NSIndexSet indexSetWithIndex:[self tableRow:before]]
                    columnIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0,_columns)]];
            }
        }
        if (!before) {
            NSInteger initial=newer ? 0 : _rows.count-1;
            [self selectItem:initial scroll:YES];
            [_yearDial highlightTimestamp:[_rows[initial][@"timestamp"] longLongValue]];
            if (!_pager.query.length && !_pager.at && _more) {
                _boundsPager=[self pagerForQuery:@"" newer:YES at:0];
                _boundsPager.limit=1;
                _boundsPager.session=_pager.session;
                [self readFirstTimestamp];
            }
        }
    }
    if (!_failed && !_more && !_moreNewer && !_boundsPager)
        [self setDialFirst:[_rows.firstObject[@"timestamp"] longLongValue] last:[_rows.lastObject[@"timestamp"] longLongValue]];
    [self updateCount];
    [self updateActions];
    if (_previewRows && accepted.count) {
        if (!newer) {
            [_previewRows removeAllObjects];
            [self addPreviewRowsFrom:0];
            NSUInteger index=[_previewRows indexOfObject:@([self selectedItem])];
            if (index!=NSNotFound) _previewIndex=index;
        } else [self addPreviewRowsFrom:before];
        [self reloadPreview];
    }
    _busy=NO;
    // A source may need several empty continuation pages before its next
    // matching item. Only the cursor signals exhaustion.
    if (_advancePreview) [self stepPreview:_advancePreview];
    else if (!accepted.count && (newer ? _moreNewer : _more)) [self readDirection:newer];
    else if (_pager.query.length) [self readMore];
    else if (!before && newer && accepted.count && _more) [self readMore];
    else if (_rows.count<24) [self readDirection:_moreNewer && (newer || !_more)];
    else [self sharedScrolled:nil];
    if (!_busy) {
        [_spinner stopAnimation:nil];
        [self layoutStatus];
        [self appleViewportChanged];
    }
}
- (void)controlTextDidChange:(NSNotification *)notification { [self changed:nil]; }
- (void)changed:(id)sender {
    NSInteger i=_tabs.selectedSegment;
    if ((!_sections && !_read) || i<0 || i>=3) return;
    [self hidePreview];
    NSString *query=[_filter.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    _filter.placeholderString=@[MWL(@"Search captions or senders"),MWL(@"Search file names, captions or senders"),MWL(@"Search web addresses or titles")][i];
    _focusDialWhenReady=NO;
    [self setDialFirst:0 last:0];
    if (_read) { [self resetResults:query at:0]; return; }
    NSArray *original=_sections[i];
    _rows=!query.length ? original : [original filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(MWRow *r,NSDictionary *bindings) {
        return sharedMatches(r,query);
    }]];
    [_list reloadData];
    if (_rows.count) {
        [self selectItem:_rows.count-1 scroll:YES];
    } else [_list deselectAll:nil];
    _empty.hidden=_rows.count>0;
    _empty.stringValue=query.length ? MWL(@"No matches in this category.") : @[MWL(@"No shared photos or videos."),MWL(@"No shared files."),MWL(@"No shared links.")][i];
    [self updateActions];
    [self setDialFirst:[_rows.firstObject[@"timestamp"] longLongValue] last:[_rows.lastObject[@"timestamp"] longLongValue]];
    NSString *count=[NSString stringWithFormat:@"%lu %@",(unsigned long)_rows.count,_rows.count==1?@"item":@"items"];
    _status.stringValue=_truncated[i].boolValue ? [count stringByAppendingFormat:@"  ·  Most recent %lu only",(unsigned long)original.count] : count;
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)view { return (_rows.count+_columns-1)/_columns; }
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    NSInteger col=[table.tableColumns indexOfObjectIdenticalTo:column];
    if (col==NSNotFound || col>=_columns) return nil;
    row=row*_columns+col;
    if (row>=_rows.count) return nil;
    if (!_reflowing) [self prefetchAround:row];
    MWSharedCell *cell=[table makeViewWithIdentifier:@"shared" owner:nil] ?: [[MWSharedCell alloc] initWithFrame:NSMakeRect(0,0,column.width,56)];
    MWRow *item=_rows[row];
    cell.grid=[self grid];
    cell.highlighted=cell.grid && row==[self selectedItem];
    cell.frame=NSMakeRect(0,0,column.width,table.rowHeight);
    cell.needsLayout=YES;
    [cell layoutSubtreeIfNeeded];
    [cell cancelDocumentThumbnail];
    [_thumbnails detach:cell.imageView];
    cell.imageView.toolTip=nil;
    cell.imageView.contentTintColor=nil;
    cell.imageView.image=MWSymbol(item[@"symbol"],nil,19);
    NSURL *url=localAttachment(item);
    if (sharedPreviewOnly(item)) {
        [_thumbnails load:item into:cell.imageView];
    } else if (url && [item[@"kind"] isEqual:@"document"]) {
        [cell loadDocument:url scale:self.backingScaleFactor appleContent:item[@"content"]];
    } else if (url && ![item[@"kind"] isEqual:@"audio"]) {
        [_thumbnails load:item[@"apple"] ? item : @{@"content":@{@"kind":item[@"kind"],@"media":@{@"path":item[@"path"]}}} into:cell.imageView];
    } else if (!item[@"apple"]) {
        // Never pass a missing or non-regular path on to the image decoder.
        // Even without the original file the archive may have a JPEG poster.
        NSString *poster=[_posters objectForKey:@[item[@"chat"] ?: _chat,item[@"id"]]];
        if (poster) [_thumbnails load:@{@"poster":poster,@"content":@{@"kind":@"image"}} into:cell.imageView];
    }
    NSString *heading=item[@"heading"];
    if (cell.grid && [item[@"date"] length] &&
        ([heading isEqual:MWL(@"Photo")] || [heading isEqual:MWL(@"Video")])) heading=item[@"date"];
    if (cell.grid && sharedPreviewOnly(item))
        heading=[NSString stringWithFormat:@"%@ · %@",sharedVideoStill(item) ? MWL(@"Video still") : MWL(@"Preview only"),heading];
    cell.textField.stringValue=heading;
    cell.detail.stringValue=item[@"detail"];
    cell.date.stringValue=item[@"date"];
    cell.toolTip=[NSString stringWithFormat:@"%@\n%@\n%@",item[@"heading"],item[@"detail"],item[@"date"]];
    cell.accessibilityLabel=cell.toolTip;
    [cell showTransfer:item];
    return cell;
}
- (void)tableView:(NSTableView *)table didRemoveRowView:(NSTableRowView *)view forRow:(NSInteger)row {
    for (NSInteger i=0;i<view.numberOfColumns;i++) {
        MWSharedCell *cell=[view viewAtColumn:i];
        if (![cell isKindOfClass:MWSharedCell.class]) continue;
        [cell cancelDocumentThumbnail];
        [_thumbnails detach:cell.imageView];
    }
}
- (void)tableViewSelectionDidChange:(NSNotification *)notification {
    [self updateActions];
    if (_movingPreview || (!_previewRows && !_photoPreview.visible)) return;
    _advancePreview=NO;
    if ([self canLook]) [self previewRow:[self selectedItem]];
    else [self hidePreview];
}
#pragma mark - Native Quick Look popup

// The browser and transcript share macOS's Quick Look panel. Keep the list,
// search field and native scroll position intact beneath the popup.
- (void)addPreviewRowsFrom:(NSUInteger)start {
    for (NSUInteger i=start;i<_rows.count;i++)
        if (_rows[i][@"path"]) [_previewRows addObject:@(i)];
}
- (void)prefetchAround:(NSInteger)row {
    if (_more && row<20) [self readMore];
    else if (_moreNewer && row+16>=_rows.count) [self readDirection:YES];
}
- (void)syncSelection:(NSInteger)index {
    if (index<0 || index>=(NSInteger)_previewRows.count) return;
    _previewIndex=index;
    NSInteger row=_previewRows[index].integerValue;
    _movingPreview=YES;
    if ([self selectedItem]!=row) [self selectItem:row scroll:YES];
    _movingPreview=NO;
    [self prefetchAround:row];
}
- (void)reloadPreview {
    QLPreviewPanel *panel=_previewPanel;
    if (!panel || panel.dataSource!=self) return;
    _movingPreview=YES;
    [panel reloadData];
    panel.currentPreviewItemIndex=_previewIndex;
    _movingPreview=NO;
}
- (QLPreviewPanel *)attachmentPanel {
    // Quick Look needs a display backing scale even for a hidden window.
    return NSScreen.screens.count ? QLPreviewPanel.sharedPreviewPanel : nil;
}
- (void)presentPreview {
    QLPreviewPanel *panel=[self attachmentPanel];
    if (!panel) { [self hidePreview]; return; }
    if (panel.currentController==self) panel.currentPreviewItemIndex=_previewIndex;
    else [panel updateController];
    [panel makeKeyAndOrderFront:nil];
}
- (void)previewRow:(NSInteger)row {
    if (row<0 || row>=(NSInteger)_rows.count) return;
    if (!_owner || !sharedCanPreview(_rows[row])) {
        [self hidePreview];
        [self updateActions];
        NSBeep();
        return;
    }
    if (![self makeFirstResponder:_list]) return;
    if (_photoPreview || sharedPreviewOnly(_rows[row])) [self hidePreview];
    if (sharedPreviewOnly(_rows[row])) {
        [self selectItem:row scroll:YES];
        _photoPreview=[[MWPhotoPreviewPanel alloc] initWithMessage:_rows[row] loader:_thumbnails screen:self.screen];
        __weak typeof(self) weak=self;
        _photoPreview.step=^(NSInteger direction){ [weak stepPreview:direction]; };
        [_photoPreview makeKeyAndOrderFront:nil];
        return;
    }
    if (!_previewRows) {
        _previewRows=[NSMutableArray array];
        [self addPreviewRowsFrom:0];
    }
    NSUInteger index=[_previewRows indexOfObject:@(row) inSortedRange:NSMakeRange(0,_previewRows.count)
        options:0 usingComparator:^NSComparisonResult(NSNumber *a,NSNumber *b){ return [a compare:b]; }];
    if (index==NSNotFound) { [self hidePreview]; return; }
    [self syncSelection:index];
    [self presentPreview];
}
- (BOOL)acceptsPreviewPanelControl:(QLPreviewPanel *)panel {
    return _previewRows.count && _owner && self.visible && !_failed;
}
- (void)beginPreviewPanelControl:(QLPreviewPanel *)panel {
    _previewPanel=panel;
    _wasModal=panel.worksWhenModal;
    panel.worksWhenModal=YES;
    panel.delegate=self;
    panel.dataSource=self;
    [panel addObserver:self forKeyPath:@"currentPreviewItemIndex" options:0 context:&MWSharedPreviewIndex];
    [self reloadPreview];
}
- (void)observeValueForKeyPath:(NSString *)path ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (context!=&MWSharedPreviewIndex) {
        [super observeValueForKeyPath:path ofObject:object change:change context:context];
        return;
    }
    if (!_movingPreview && object==_previewPanel) [self syncSelection:_previewPanel.currentPreviewItemIndex];
}
- (void)endPreviewPanelControl:(QLPreviewPanel *)panel {
    if (_previewPanel!=panel) return;
    [panel removeObserver:self forKeyPath:@"currentPreviewItemIndex" context:&MWSharedPreviewIndex];
    panel.worksWhenModal=_wasModal;
    if (panel.dataSource==self) panel.dataSource=nil;
    if (panel.delegate==self) panel.delegate=nil;
    _previewPanel=nil;
    _previewRows=nil;
    _advancePreview=NO;
}
- (void)hidePreview {
    [_photoPreview close];
    _photoPreview=nil;
    QLPreviewPanel *panel=_previewPanel;
    _advancePreview=NO;
    _previewRows=nil;
    if (panel && panel.currentController==self) {
        if (panel.inFullScreenMode) [panel exitFullScreenModeWithOptions:nil];
        [panel orderOut:nil];
        [panel updateController];
    }
}
- (NSInteger)numberOfPreviewItemsInPreviewPanel:(QLPreviewPanel *)panel {
    return _previewRows.count;
}
- (id<QLPreviewItem>)previewPanel:(QLPreviewPanel *)panel previewItemAtIndex:(NSInteger)index {
    if (!_owner || index<0 || index>=(NSInteger)_previewRows.count) return nil;
    NSInteger row=_previewRows[index].integerValue;
    NSURL *file=localAttachment(_rows[row]);
    if (!file) return nil;
    MWSharedPreview *item=[MWSharedPreview new];
    item.row=row;
    item.previewItemURL=file;
    item.previewItemTitle=_rows[row][@"heading"];
    return item;
}
- (NSRect)previewPanel:(QLPreviewPanel *)panel sourceFrameOnScreenForPreviewItem:(id<QLPreviewItem>)item {
    if (![item isKindOfClass:MWSharedPreview.class]) return NSZeroRect;
    NSInteger row=((MWSharedPreview *)item).row;
    if (row<0 || row>=(NSInteger)_rows.count) return NSZeroRect;
    MWSharedCell *cell=[_list viewAtColumn:row%_columns row:[self tableRow:row] makeIfNecessary:NO];
    if (![cell isKindOfClass:MWSharedCell.class]) return NSZeroRect;
    NSImageView *image=cell.imageView;
    if (NSIsEmptyRect(image.visibleRect)) return NSZeroRect;
    return [self convertRectToScreen:[image convertRect:image.bounds toView:nil]];
}
- (void)togglePreview:(id)sender {
    if (_previewRows || _photoPreview.visible) [self hidePreview];
    else [self previewRow:[self selectedItem]];
}
- (void)stepPreview:(NSInteger)direction {
    _advancePreview=NO;
    if ((!_previewRows && !_photoPreview.visible) || !direction) return;
    // Use browser order, including previews that have no exportable URL.
    NSInteger row=[self selectedItem];
    if (row<0) return;
    for (NSInteger i=row+direction;i>=0 && i<(NSInteger)_rows.count;i+=direction) {
        if (!sharedCanPreview(_rows[i])) continue;
        // Keep an already open native gallery alive when moving between
        // originals. Only a change of viewer needs a new presentation.
        NSUInteger index=_previewRows ? [_previewRows indexOfObject:@(i)] : NSNotFound;
        if (index!=NSNotFound) {
            [self syncSelection:index];
            if (_previewPanel.currentController==self) _previewPanel.currentPreviewItemIndex=index;
        } else [self previewRow:i];
        return;
    }
    if (direction>0 ? _moreNewer : _more) {
        _advancePreview=direction;
        [self readDirection:direction>0];
    }
}
- (BOOL)previewPanel:(QLPreviewPanel *)panel handleEvent:(NSEvent *)event {
    if (!_previewRows || event.type!=NSEventTypeKeyDown ||
        event.modifierFlags & (NSEventModifierFlagCommand|NSEventModifierFlagControl|NSEventModifierFlagOption|NSEventModifierFlagShift))
        return NO;
    switch (event.keyCode) {
        case 49: case 53: if (!event.isARepeat) [self hidePreview]; return YES;
        case 123: case 126: [self stepPreview:-1]; return YES;
        case 124: case 125: [self stepPreview:1]; return YES;
        default: return NO;
    }
}
- (void)discardPreviews {
    [self cancelSharedReads];
    [_yearDial dismiss];
    [_spinner stopAnimation:nil];
    _read=nil;
    [_posters removeAllObjects];
    [self hidePreview];
    [_thumbnails reset];
    [_list enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *view,NSInteger row) {
        for (NSInteger i=0;i<view.numberOfColumns;i++) {
            MWSharedCell *cell=[view viewAtColumn:i];
            if (![cell isKindOfClass:MWSharedCell.class]) continue;
            [cell cancelDocumentThumbnail];
            cell.imageView.image=nil;
        }
    }];
}
- (void)close {
    if (self.attachedSheet) [self endSheet:self.attachedSheet returnCode:NSModalResponseCancel];
    [self discardPreviews];
    [super close];
    if (_onClose) _onClose(self);
    _onClose=nil;
    _onJump=nil;
    _sessionLease=nil;
}
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    NSString *key=event.charactersIgnoringModifiers;
    if (!(event.modifierFlags & (NSEventModifierFlagCommand|NSEventModifierFlagControl|NSEventModifierFlagOption|NSEventModifierFlagShift))) {
        if ([key isEqual:@" "] && (_previewRows || self.firstResponder==_list) && [self canLook]) {
            if (!event.isARepeat) [self togglePreview:nil];
            return YES;
        }
        if (!_previewRows && self.firstResponder==_list && [self grid] && key.length==1 && _rows.count) {
            NSInteger delta=0;
            switch ([key characterAtIndex:0]) {
                case NSLeftArrowFunctionKey: delta=-1; break;
                case NSRightArrowFunctionKey: delta=1; break;
                case NSUpArrowFunctionKey: delta=-_columns; break;
                case NSDownArrowFunctionKey: delta=_columns; break;
            }
            if (delta) {
                [self selectItem:MAX(0,MIN([self selectedItem]+delta,(NSInteger)_rows.count-1)) scroll:YES];
                return YES;
            }
        }
        if (_previewRows && key.length==1) {
            switch ([key characterAtIndex:0]) {
                case 27: [self hidePreview]; return YES;
                case NSLeftArrowFunctionKey: case NSUpArrowFunctionKey: [self stepPreview:-1]; return YES;
                case NSRightArrowFunctionKey: case NSDownArrowFunctionKey: [self stepPreview:1]; return YES;
            }
        }
    }
    if ((event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask) == NSEventModifierFlagCommand && (_sections || _read)) {
        if ([key isEqual:@"j"]) {
            [self hidePreview];
            _focusDialWhenReady=_boundsPager || (!_rows.count && _busy) || (_pager.query.length && _more);
            if (!_focusDialWhenReady) [_yearDial focusDial];
            return YES;
        }
        if ([key isEqual:@"f"]) { [self hidePreview]; [self makeFirstResponder:_filter]; [_filter selectText:nil]; return YES; }
        if (key.integerValue>=1 && key.integerValue<=3) {
            _tabs.selectedSegment=key.integerValue-1;
            [self changed:nil];
            return YES;
        }
    }
    return [super performKeyEquivalent:event];
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)editor doCommandBySelector:(SEL)selector {
    if (selector==@selector(moveDown:) && _rows.count) { [self makeFirstResponder:_list]; return YES; }
    if (selector==@selector(insertNewline:)) { [self openMessage:nil]; return YES; }
    return NO;
}
- (void)cancelOperation:(id)sender {
    if ((_previewRows || _photoPreview.visible) && !sender) { [self hidePreview]; return; }
    [self hidePreview];
    [self performClose:nil];
}
- (void)openMessage:(id)sender {
    NSInteger i=[self targetItem:sender];
    if (i<0 || i>=(NSInteger)_rows.count) return;
    _messageID=_rows[i][@"id"];
    _source=_rows[i][@"chat"] ?: _chat;
    _timestamp=[_rows[i][@"timestamp"] longLongValue];
    [self hidePreview];
    if (_onJump) _onJump(self);
}
@end

@implementation MWApp (SharedContent)
- (NSArray *)sharedChats:(NSString *)jid {
    return [@[jid] arrayByAddingObjectsFromArray:[self linkedWhatsAppChats:jid] ?: @[]];
}
- (void)startSharedArchive:(MWSharedSheet *)sheet chats:(NSArray *)chats {
    MWEngine *engine=_active.engine;
    sheet.apple=[self appleHistory];
    // Retain the security-scoped folder while the user chats elsewhere.
    // The session timer is invalidated by resetMessagesSession as usual.
    sheet.sessionLease=sheet.apple ? _messagesSession : nil;
    sheet.messagesConfig=[Prefs dictionaryForKey:[_active.uid stringByAppendingString:@".MessagesHistory"]] ?: @{};
    sheet.linksConfig=[Prefs dictionaryForKey:[_active.uid stringByAppendingString:@".WhatsAppHistoryLinks"]] ?: @{};
    [sheet loadArchive:chats account:_store.me[@"id"] ?: @"" read:^NSDictionary *(NSDictionary *request) {
        return MWClean([engine phoneArchive:request]);
    }];
}
- (void)jumpFromBrowser:(MWSharedSheet *)browser {
    if (browser!=_sharedBrowser || !browser.messageID.length || _locked || !_cover.hidden ||
        _active!=browser.owner || ![_store visible:browser.chat] || _window.attachedSheet) return;
    if (NSApp.activationPolicy!=NSApplicationActivationPolicyProhibited) [_window makeKeyAndOrderFront:nil];
    if (_demo) { [self showChat:browser.chat message:browser.messageID]; return; }
    if (![browser.account isEqual:_store.me[@"id"]]) return;
    if (![_store.selection isEqual:browser.chat]) [self showChat:browser.chat message:nil];
    if (browser!=_sharedBrowser || ![_store.selection isEqual:browser.chat]) return;
    // Switching back may first need to resolve the selected contact. Wait
    // for the new session to authorize the source before jumping.
    if ([self resolvingHistoryLinks]) { browser.pendingJump=YES; return; }
    if ([[self sharedChats:browser.chat] containsObject:browser.source] &&
        (![browser.messageID hasPrefix:@"apple:"] || [self appleHistory]))
        [self showSharedMessage:browser.messageID source:browser.source primary:browser.chat timestamp:browser.timestamp];
}
- (void)openSharedContent:(NSString *)jid {
    if (_locked || !_cover.hidden || _window.attachedSheet || ![_store visible:jid]) return;
    MWSharedSheet *sheet=(id)_sharedBrowser;
    if (sheet.owner==_active && [sheet.chat isEqual:jid]) { [sheet makeKeyAndOrderFront:nil]; return; }
    [sheet close];
    [self showChat:jid message:nil];
    if (![jid isEqual:_store.selection]) return;
    sheet=[self prepareSharedWindow:jid];
    [sheet makeKeyAndOrderFront:nil];
}
- (MWSharedSheet *)prepareSharedWindow:(NSString *)jid {
    MWSharedSheet *sheet=[[MWSharedSheet alloc] initForChat:jid owner:_active];
    _sharedBrowser=sheet;
    __weak typeof(self) weak=self;
    sheet.onClose=^(MWSharedSheet *browser) {
        MWApp *app=weak;
        if (app && app->_sharedBrowser==browser) app->_sharedBrowser=nil;
    };
    sheet.onJump=^(MWSharedSheet *browser) { [weak jumpFromBrowser:browser]; };
    if (_demo) [self send:@{@"type":@"ListChatShared",@"chat":jid,@"request":sheet.requestID}];
    else [self startSharedArchive:sheet chats:[self sharedChats:jid]];
    return sheet;
}
- (void)sharedResults:(MWRow *)event {
    MWSharedSheet *sheet=(id)_sharedBrowser;
    if (!sheet) return;
    NSString *type=event[@"type"];
    MWRow *message=event[@"item"];
    BOOL removed=[sheet.chats containsObject:event[@"chat"]] && ([type isEqual:@"MessageDeleted"] ||
                 [type isEqual:@"ChatCleared"] || [type isEqual:@"ChatRemoved"]);
    BOOL revoked=[type isEqual:@"MessageUpdated"] && [sheet.chats containsObject:message[@"chat"]] &&
                 [message[@"content"][@"kind"] isEqual:@"revoked"];
    BOOL unavailable=[type isEqual:@"Link"] && ![@[@"Connected",@"Connecting",@"Disconnected"] containsObject:event[@"state"]];
    for (NSString *jid in sheet.chats)
        if (![_store visible:jid] || (![jid isEqual:sheet.chat] && [_store.chats[jid][@"locked"] boolValue])) removed=YES;
    if (_locked || !_cover.hidden || sheet.owner!=_active ||
        ![_store visible:sheet.chat] || removed || revoked || unavailable ||
        (!_demo && ![sheet.account isEqual:_store.me[@"id"]])) {
        [sheet close];
        return;
    }
    if (!_demo) {
        // Keep the browser at the same item while the original contact is
        // being resolved again. An explicit settings change takes precedence.
        BOOL selected=[_store.selection isEqual:sheet.chat];
        if (!selected || [self resolvingHistoryLinks]) {
            if (!selected) sheet.pendingJump=NO;
            BOOL changed=![sheet.messagesConfig isEqual:[Prefs dictionaryForKey:[_active.uid stringByAppendingString:@".MessagesHistory"]] ?: @{}] ||
                ![sheet.linksConfig isEqual:[Prefs dictionaryForKey:[_active.uid stringByAppendingString:@".WhatsAppHistoryLinks"]] ?: @{}];
            if (!changed) return;
            if (!selected) { [sheet close]; return; }
        }
        NSArray *chats=[self sharedChats:sheet.chat];
        MWAppleHistory *apple=[self appleHistory];
        if (![sheet.chats isEqual:chats] || (sheet.apple!=apple && ![sheet.apple hasSameSelection:apple]))
            [self startSharedArchive:sheet chats:chats];
        else if (apple) sheet.sessionLease=_messagesSession;
        if (sheet.pendingJump && ![self resolvingHistoryLinks]) {
            sheet.pendingJump=NO;
            __weak typeof(self) weak=self;
            dispatch_async(dispatch_get_main_queue(),^{
                MWApp *app=weak;
                if (app && [app->_store.selection isEqual:sheet.chat]) [app jumpFromBrowser:sheet];
            });
        }
        return;
    }
    if (![type isEqual:@"ChatShared"]) return;
    if (!event[@"error"] && ![sheet.chat isEqual:event[@"chat"]]) return;
    [sheet loadSnapshot:event];
}
@end
