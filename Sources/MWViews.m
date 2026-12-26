#import "MWLocalization.h"
#import "MWViews.h"
#import "MWFonts.h"
#import "MWFormatting.h"
#import <QuartzCore/QuartzCore.h>
#import <ImageIO/ImageIO.h>

NSColor *MWColor(unsigned rgb) {
    return [NSColor colorWithSRGBRed:((rgb>>16)&255)/255. green:((rgb>>8)&255)/255. blue:(rgb&255)/255. alpha:1];
}
NSColor *MWAdaptive(unsigned light, unsigned dark) {
    return [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *a) {
        BOOL dim=[[a bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua,NSAppearanceNameDarkAqua]] isEqual:NSAppearanceNameDarkAqua];
        return MWColor(dim ? dark : light);
    }];
}
NSColor *MWAccent(void) {
    unsigned color=(unsigned)[NSUserDefaults.standardUserDefaults integerForKey:@"Accent"];
    return color ? MWColor(color) : NSColor.controlAccentColor;
}
NSImage *MWSymbol(NSString *symbol, NSString *description, CGFloat size) {
    NSImage *i=[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:description];
    if (!i) i=[NSImage imageWithSystemSymbolName:@"circle" accessibilityDescription:description];
    return [i imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:size weight:NSFontWeightMedium]];
}
NSTextField *MWLabel(NSString *text, CGFloat size, NSFontWeight weight) {
    NSTextField *l=[NSTextField labelWithString:text]; l.font=[NSFont systemFontOfSize:size weight:weight];
    l.lineBreakMode=NSLineBreakByTruncatingTail; l.maximumNumberOfLines=1;
    return l;
}
@interface MWIconButton : NSButton
@property (copy) NSString *sourceTitle;
- (void)refreshLanguage;
@end
@implementation MWIconButton {
    NSTrackingArea *_hover;
    NSColor *_previousTint;
    BOOL _inside;
}
- (void)setTag:(NSInteger)tag {
    if (tag==902 && self.tag!=902) {
        _previousTint=self.contentTintColor;
        self.contentTintColor=NSColor.labelColor;
    } else if (tag!=902 && self.tag==902) {
        self.contentTintColor=_previousTint;
        _previousTint=nil;
    }
    [super setTag:tag];
}
- (void)refreshLanguage {
    self.toolTip=MWL(_sourceTitle);
    [self setAccessibilityLabel:self.toolTip];
}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_hover) [self removeTrackingArea:_hover];
    _hover=[[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseEnteredAndExited|NSTrackingActiveInKeyWindow|NSTrackingInVisibleRect owner:self userInfo:nil];
    [self addTrackingArea:_hover];
}
- (void)mouseEntered:(NSEvent *)event { _inside=YES; self.needsDisplay=YES; }
- (void)mouseExited:(NSEvent *)event { _inside=NO; self.needsDisplay=YES; }
- (void)drawRect:(NSRect)dirty {
    if (self.tag==902) {
        NSRect bounds=self.bounds;
        CGFloat d=MAX(0,MIN(NSWidth(bounds),NSHeight(bounds))-5);
        NSBezierPath *circle=[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMidX(bounds)-d/2,NSMidY(bounds)-d/2,d,d)];
        NSColor *fill=self.highlighted ? MWAdaptive(0xdedfe6,0x35363a) :
            (_inside && self.enabled) ? MWAdaptive(0xf2f3f7,0x55565c) : MWAdaptive(0xffffff,0x44454a);
        [NSGraphicsContext saveGraphicsState];
        NSShadow *shadow=[NSShadow new];
        shadow.shadowOffset=NSMakeSize(0,-.7);
        shadow.shadowBlurRadius=1.8;
        shadow.shadowColor=[NSColor.blackColor colorWithAlphaComponent:.14];
        [shadow set];
        [fill setFill]; [circle fill];
        [NSGraphicsContext restoreGraphicsState];
        [[NSColor.labelColor colorWithAlphaComponent:.08] setStroke];
        circle.lineWidth=.6; [circle stroke];
    } else if (self.tag==900 || self.tag==901 || (_inside && self.enabled)) {
        NSColor *c=self.tag==900 ? MWAccent() : self.tag==901 ? [MWAccent() colorWithAlphaComponent:0.15] : [NSColor.labelColor colorWithAlphaComponent:0.06];
        [c setFill]; [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds,1,1) xRadius:self.tag==900?20:10 yRadius:self.tag==900?20:10] fill];
    }
    [super drawRect:dirty];
}
@end
NSButton *MWButton(NSString *symbol, NSString *title, id target, SEL action) {
    MWIconButton *b=[[MWIconButton alloc] initWithFrame:NSMakeRect(0,0,34,34)];
    b.bordered=NO; b.title=@""; b.sourceTitle=title; [b refreshLanguage];
    b.image=MWSymbol(symbol,b.toolTip,17); b.imagePosition=NSImageOnly; b.imageScaling=NSImageScaleNone;
    b.target=target; b.action=action; b.contentTintColor=NSColor.secondaryLabelColor;
    return b;
}
@interface MWMenuItem : NSMenuItem
@property(copy) void (^run)(void);
@end
@implementation MWMenuItem
- (void)performBlock:(id)sender { if (_run) _run(); }
@end
NSMenuItem *MWItem(NSString *title, void (^handler)(void)) {
    MWMenuItem *i=[[MWMenuItem alloc] initWithTitle:title action:@selector(performBlock:) keyEquivalent:@""];
    i.target=i; i.run=handler; if (!handler) { i.action=NULL; i.enabled=NO; }
    return i;
}
NSMenuItem *MWCheck(NSString *title, BOOL checked, void (^handler)(void)) {
    NSMenuItem *i=MWItem(title,handler); i.state=checked?NSControlStateValueOn:NSControlStateValueOff; return i;
}
NSMenuItem *MWSubmenu(NSString *title, NSMenu *menu) {
    NSMenuItem *i=MWItem(title,nil); i.enabled=YES; i.submenu=menu; return i;
}
void MWPop(NSMenu *menu, NSView *v) {
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0,v.isFlipped ? v.bounds.size.height : 0) inView:v];
}
static NSAlert *MWPrompt(NSString *title, NSString *detail, NSString *verb) {
    NSAlert *a=[NSAlert new]; a.messageText=title; a.informativeText=detail;
    [a addButtonWithTitle:verb]; [a addButtonWithTitle:MWL(@"Cancel")]; return a;
}
BOOL MWConfirm(NSString *prompt, NSString *detail, NSString *verb) {
    NSAlert *a=MWPrompt(prompt,detail,verb);
    if ([@[MWL(@"Delete"),MWL(@"Clear"),MWL(@"Unlink"),MWL(@"Leave")] containsObject:verb]) { a.buttons[0].hasDestructiveAction=YES; a.buttons[0].keyEquivalent=@""; }
    return [a runModal]==NSAlertFirstButtonReturn;
}
NSString *MWAsk(NSString *title, NSString *prompt, NSString *initial, NSString *verb) {
    NSAlert *a=MWPrompt(title,prompt,verb);
    NSTextField *t=[[NSTextField alloc] initWithFrame:NSMakeRect(0,0,310,25)];
    t.stringValue=initial ?: @""; a.accessoryView=t; a.window.initialFirstResponder=t;
    return [a runModal]==NSAlertFirstButtonReturn ? [t.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : nil;
}
NSInteger MWChoose(NSString *title, NSArray<NSString *> *options, NSString *verb) {
    if (!options.count) { NSAlert *a=[NSAlert new]; a.messageText=MWL(@"No matches"); [a runModal]; return -1; }
    NSAlert *a=MWPrompt(title,@"",verb);
    NSPopUpButton *list=[[NSPopUpButton alloc] initWithFrame:NSMakeRect(0,0,330,28) pullsDown:NO];
    for (NSString *s in options) [list.menu addItemWithTitle:s action:NULL keyEquivalent:@""];
    [list selectItemAtIndex:0]; a.accessoryView=list;
    return [a runModal]==NSAlertFirstButtonReturn ? list.indexOfSelectedItem : -1;
}
@implementation MWPane
- (BOOL)isFlipped { return YES; }
- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    self.needsDisplay=YES;
    if (_appearanceChanged) _appearanceChanged();
}
- (void)layout { [super layout]; if (_place) _place(self.bounds.size.width,self.bounds.size.height); }
- (void)drawRect:(NSRect)dirty {
    NSBezierPath *path=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds,_stroke?0.5:0,_stroke?0.5:0) xRadius:_radius yRadius:_radius];
    if (_fill) { [_fill setFill]; [path fill]; }
    if (_stroke) { [_stroke setStroke]; [path stroke]; }
}
@end

// Both avatar sizes in the app fit a 96-pixel thumbnail on a Retina display.
// Decode before handing the image to AppKit so drawing never opens a file.
static NSImage *MWAvatarThumbnail(NSString *path, NSUInteger *cost) {
    NSURL *url=[NSURL fileURLWithPath:path];
    CGImageSourceRef source=CGImageSourceCreateWithURL((__bridge CFURLRef)url,NULL);
    if (!source) return nil;
    NSDictionary *options=@{(__bridge id)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
                             (__bridge id)kCGImageSourceThumbnailMaxPixelSize:@96,
                             (__bridge id)kCGImageSourceCreateThumbnailWithTransform:@YES,
                             (__bridge id)kCGImageSourceShouldCacheImmediately:@YES};
    CGImageRef thumbnail=CGImageSourceCreateThumbnailAtIndex(source,0,(__bridge CFDictionaryRef)options);
    CFRelease(source);
    if (!thumbnail) return nil;
    *cost=CGImageGetBytesPerRow(thumbnail)*CGImageGetHeight(thumbnail);
    NSImage *image=[[NSImage alloc] initWithCGImage:thumbnail size:NSZeroSize];
    CGImageRelease(thumbnail);
    return image;
}

// All subscriber/cache changes run on the main thread. The sidebar and
// header can share one decode. A reused cell leaves its old request.
@interface MWAvatarLoad : NSObject
@property NSBlockOperation *operation;
@property NSHashTable<MWAvatar *> *subscribers;
@end
@implementation MWAvatarLoad
@end

static NSCache<NSString *,NSImage *> *avatarImages;
static NSOperationQueue *avatarQueue;
static NSMutableDictionary<NSString *,MWAvatarLoad *> *avatarLoads;
static NSHashTable<MWAvatar *> *avatarViews;

static BOOL MWAnonymousContact(NSString *jid, NSString *name, NSString *kind) {
    if (![name length] || [kind isEqual:@"group"] || [kind isEqual:@"broadcast"] ||
        [jid hasSuffix:@"@g.us"] || [jid hasSuffix:@"@newsletter"] || [jid hasSuffix:@"@broadcast"]) return NO;
    if ([name isEqual:MWL(@"Unknown contact")] || MWPhone(name)) return YES;
    NSRange at=[name rangeOfString:@"@"];
    return at.location!=NSNotFound && at.location>0 && NSMaxRange(at)<name.length &&
           [name rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location==NSNotFound;
}
static void MWDrawAnonymousContact(NSRect bounds) {
    static NSGradient *gradient;
    static NSImage *person;
    if (!gradient) {
        gradient=[[NSGradient alloc] initWithStartingColor:MWColor(0x888ba3) endingColor:MWColor(0xbcbfd3)];
        person=[MWSymbol(@"person.fill",@"",24) imageWithSymbolConfiguration:
            [NSImageSymbolConfiguration configurationWithPaletteColors:@[NSColor.whiteColor]]];
    }
    [gradient drawInBezierPath:[NSBezierPath bezierPathWithOvalInRect:bounds] angle:90];
    CGFloat h=round(NSHeight(bounds)*.62),w=round(h*person.size.width/MAX(1,person.size.height));
    [person drawInRect:NSMakeRect(round(NSMidX(bounds)-w/2),round(NSMidY(bounds)-h/2),w,h)];
}
@implementation MWAvatar {
    NSString *_name,*_path,*_chatID;
    NSImage *_image;
    NSUInteger _shade;
    BOOL _anonymous;
    NSAttributedString *_initials;
    NSSize _initialsSize;
    CGFloat _diameter;
}
+ (void)initialize {
    if (self!=MWAvatar.class) return;
    avatarImages=[NSCache new];
    // Small contact photos can fit many more rows in the same pixel budget.
    avatarImages.countLimit=512;
    avatarImages.totalCostLimit=8*1024*1024;
    avatarQueue=[NSOperationQueue new];
    avatarQueue.name=@"org.macWhatsApp.avatar";
    avatarQueue.maxConcurrentOperationCount=2;
    avatarQueue.qualityOfService=NSQualityOfServiceUserInitiated;
    avatarLoads=[NSMutableDictionary dictionary];
    avatarViews=[NSHashTable weakObjectsHashTable];
}
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self=[super initWithFrame:frame])) [avatarViews addObject:self];
    return self;
}
- (void)detach {
    if (!_path) return;
    MWAvatarLoad *load=avatarLoads[_path];
    if (load) {
        [load.subscribers removeObject:self];
        // Cancel work that hasn't started. Once ImageIO is decoding, let a
        // replacement row subscribe to it, or cache it for a reverse scroll.
        // Explicit invalidation and account changes still discard that work.
        if (!load.subscribers.count && !load.operation.executing && !load.operation.finished) {
            [load.operation cancel];
            [avatarLoads removeObjectForKey:_path];
        }
    }
    _path=nil; _image=nil;
    self.needsDisplay=YES;
}
+ (void)invalidatePath:(NSString *)path {
    if (!path.length) return;
    [avatarImages removeObjectForKey:path];
    [avatarLoads[path].operation cancel];
    [avatarLoads removeObjectForKey:path];
    for (MWAvatar *v in avatarViews) if ([v->_path isEqual:path]) [v detach];
}
+ (void)purgeCache {
    [avatarQueue cancelAllOperations];
    [avatarLoads removeAllObjects];
    [avatarImages removeAllObjects];
    for (MWAvatar *v in avatarViews) [v detach];
}
- (void)setAvatarPath:(NSString *)path {
    if (!path.isAbsolutePath) path=nil;
    if (_path==path || [_path isEqual:path]) return;
    [self detach];
    if (!path) return;
    path=_path=path.copy;
    _image=[avatarImages objectForKey:path];
    if (_image) { self.needsDisplay=YES; return; }
    MWAvatarLoad *load=avatarLoads[path];
    if (load) { [load.subscribers addObject:self]; return; }
    load=[MWAvatarLoad new];
    load.subscribers=[NSHashTable weakObjectsHashTable];
    [load.subscribers addObject:self];
    avatarLoads[path]=load;
    __weak MWAvatarLoad *weak=load;
    load.operation=[NSBlockOperation blockOperationWithBlock:^{
        @autoreleasepool {
            NSUInteger cost=0;
            NSImage *image=MWAvatarThumbnail(path,&cost);
            dispatch_async(dispatch_get_main_queue(), ^{
                MWAvatarLoad *current=weak;
                if (!current || avatarLoads[path]!=current) return;
                [avatarLoads removeObjectForKey:path];
                if (image) [avatarImages setObject:image forKey:path cost:cost];
                for (MWAvatar *view in current.subscribers) {
                    if (![view->_path isEqual:path]) continue;
                    view->_image=image;
                    if (image) view.needsDisplay=YES;
                    else view->_path=nil; // allow retry after a missing or incomplete file
                }
            });
        }
    }];
    [avatarQueue addOperation:load.operation];
}
- (void)updateChatID:(NSString *)chatID name:(NSString *)name kind:(NSString *)kind path:(NSString *)path {
    if (![_chatID isEqual:chatID] || ![_name isEqual:name]) {
        _chatID=chatID.copy; _name=name.copy;
        _shade=[chatID hash]%6;
        _anonymous=MWAnonymousContact(chatID,name,kind);
        _initials=nil;
        self.needsDisplay=YES;
    }
    [self setAvatarPath:path];
}
- (void)update:(MWRow *)chat path:(NSString *)path {
    [self updateChatID:chat[@"id"] name:MWName(chat) kind:chat[@"kind"] path:path];
}
- (void)updateAvatarForChatID:(NSString *)chatID path:(NSString *)path {
    if ([_chatID isEqual:chatID]) [self setAvatarPath:path];
}
- (void)drawRect:(NSRect)dirty {
    if (_image) {
        [[NSBezierPath bezierPathWithOvalInRect:self.bounds] addClip];
        [_image drawInRect:self.bounds]; return;
    }
    if (_anonymous) { MWDrawAnonymousContact(self.bounds); return; }
    static const unsigned bg[]={0xcdeee4,0xe4ddfb,0xf9ded3,0xd8e6f9,0xf7e8c6,0xf6d9e7};
    static const unsigned fg[]={0x156555,0x5b429a,0x994321,0x24599c,0x835d13,0x8a375d};
    [MWColor(bg[_shade]) setFill]; [[NSBezierPath bezierPathWithOvalInRect:self.bounds] fill];
    CGFloat d=NSWidth(self.bounds);
    if (d<=0) return;
    if (!_initials || _diameter!=d) {
        _diameter=d;
        NSMutableString *initials=[NSMutableString string];
        for (NSString *s in [_name componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet]) {
            if (!s.length) continue;
            [initials appendString:[[s substringWithRange:[s rangeOfComposedCharacterSequenceAtIndex:0]] uppercaseString]];
            if (initials.length>=2) break;
        }
        NSDictionary *attrs=@{NSFontAttributeName:[NSFont systemFontOfSize:d*.36 weight:NSFontWeightSemibold], NSForegroundColorAttributeName:MWColor(fg[_shade])};
        _initials=[[NSAttributedString alloc] initWithString:initials attributes:attrs];
        _initialsSize=_initials.size;
    }
    [_initials drawAtPoint:NSMakePoint(round((d-_initialsSize.width)/2),round((d-_initialsSize.height)/2))];
}
@end

static NSString *MWDate(NSNumber *unixTime) {
    if (!unixTime.doubleValue) return @"";
    NSDate *date=[NSDate dateWithTimeIntervalSince1970:unixTime.doubleValue]; NSCalendar *cal=NSCalendar.currentCalendar;
    if ([cal isDateInYesterday:date]) return MWL(@"Yesterday");
    static NSDateFormatter *time,*day,*longDay;
    if (!time) {
        time=[NSDateFormatter new]; time.timeStyle=NSDateFormatterShortStyle;
        day=[NSDateFormatter new]; [day setLocalizedDateFormatFromTemplate:@"EEE"];
        longDay=[NSDateFormatter new]; longDay.dateStyle=NSDateFormatterShortStyle;
    }
    return [( [cal isDateInToday:date] ? time : date.timeIntervalSinceNow > -6*86400 ? day : longDay ) stringFromDate:date];
}
static BOOL MWChangeText(NSTextField *field,NSString *value) {
    if ([field.stringValue isEqual:value]) return NO;
    field.stringValue=value;
    return YES;
}
// A two-line label in the 348-point sidebar needs only a small prefix.
// Bound the work *before* copying a draft, normalizing line breaks or asking
// AppKit to wrap a search hit. Never split an emoji or a combining sequence.
static NSString *MWPreviewPrefix(NSString *body) {
    const NSUInteger limit=512;
    if (body.length<=limit) return body;
    NSUInteger end=[body rangeOfComposedCharacterSequenceAtIndex:limit].location;
    return [[body substringToIndex:end] stringByAppendingString:@"…"];
}
static NSImage *MWPinImage(BOOL muted, BOOL pinned) {
    static NSImage *muteIcon,*pinIcon,*starIcon;
    if (muted) return muteIcon ?: (muteIcon=MWSymbol(@"bell.slash.fill",@"",12));
    if (pinned) return pinIcon ?: (pinIcon=MWSymbol(@"pin.fill",@"",12));
    return starIcon ?: (starIcon=MWSymbol(@"star.fill",@"",12));
}
// Reserve the same line boxes during table sizing and layout. Some fonts
// (and the fallback glyphs used for emoji or Hebrew) exceed the point size.
static CGFloat MWChatLineHeight(NSFont *font) {
    return MAX(18,ceil(MAX(font.ascender-font.descender+font.leading,font.pointSize*1.25))+2);
}
CGFloat MWChatRowHeight(void) {
    NSFont *font=MWCustomFont(@"List");
    return font ? MAX(74,3*MWChatLineHeight(font)+15) : 74;
}
static NSColor *MWChatAccentText(unsigned accent) {
    if (!accent) return NSColor.controlAccentColor;
    // The custom palette is intended for solid backgrounds. Lighten just
    // the accent text in Dark Mode so draft and activity previews remain legible.
    NSColor *color=MWColor(accent);
    NSColor *light=[color blendedColorWithFraction:.43 ofColor:NSColor.whiteColor];
    return [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *appearance) {
        BOOL dark=[[appearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua,NSAppearanceNameDarkAqua]] isEqual:NSAppearanceNameDarkAqua];
        return dark ? light : color;
    }];
}
@implementation MWChatCell {
    MWAvatar *_avatar;
    NSTextField *_name,*_time,*_preview,*_count;
    MWPane *_badge,*_background;
    NSImageView *_pin;
    NSFont *_customFont;
    BOOL _configured, _muted, _highlightPreview, _rtl;
    NSInteger _accent;
    NSNumber *_timeStamp;
    NSString *_language;
    NSInteger _formattedMinute;
}
- (instancetype)initWithFrame:(NSRect)rect {
    if ((self=[super initWithFrame:rect])) {
        _background=[MWPane new]; _background.radius=10;
        _avatar=[MWAvatar new];
        _name=MWLabel(@"",NSFont.systemFontSize+1,NSFontWeightSemibold);
        _name.allowsExpansionToolTips=YES;
        _time=MWLabel(@"",12,NSFontWeightRegular); _time.alignment=NSTextAlignmentRight;
        _preview=[NSTextField wrappingLabelWithString:@""];
        _preview.font=MWListFont();
        _preview.maximumNumberOfLines=2;
        _preview.lineBreakMode=NSLineBreakByWordWrapping;
        _preview.cell.truncatesLastVisibleLine=YES;
        _preview.clipsToBounds=YES;
        _badge=[MWPane new]; _badge.radius=9;
        _count=MWLabel(@"",11,NSFontWeightBold); _count.alignment=NSTextAlignmentCenter;
        _count.textColor=NSColor.whiteColor;
        // A wrapping label is selectable by default. Its field editor can
        // intercept the row click and reveal text beyond the two-line limit.
        for (NSTextField *field in @[_name,_time,_preview,_count]) {
            field.editable=NO;
            field.selectable=NO;
        }
        [_badge addSubview:_count]; _pin=[NSImageView new]; _pin.contentTintColor=NSColor.tertiaryLabelColor;
        for (NSView *v in @[_background,_avatar,_name,_time,_preview,_badge,_pin]) [self addSubview:v];
        self.identifier=@"chat";
    }
    return self;
}
- (NSView *)hitTest:(NSPoint)point {
    // The whole cell is display-only. Let NSTableRowView and the table
    // handle mouse selection, double clicks, and context menus uniformly.
    return nil;
}
- (void)resetCursorRects {
    [self addCursorRect:self.visibleRect cursor:NSCursor.arrowCursor];
}
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    if (!_background.hidden) return;
    CGFloat line=1/(self.window.backingScaleFactor ?: 1);
    CGFloat leading=_rtl ? 16 : NSMinX(_name.frame);
    CGFloat trailing=_rtl ? NSMaxX(_name.frame) : NSWidth(self.bounds)-16;
    [NSColor.separatorColor setFill];
    NSRectFillUsingOperation(NSMakeRect(leading,NSHeight(self.bounds)-line,MAX(0,trailing-leading),line),NSCompositingOperationSourceOver);
}
- (void)layout {
    [super layout]; CGFloat w=self.bounds.size.width, h=self.bounds.size.height;
    _background.frame=NSMakeRect(6,1,MAX(0,w-12),MAX(0,h-2));
    _avatar.frame=NSMakeRect(16,round((h-40)/2),40,40);
    CGFloat title=MWChatLineHeight(_name.font), preview=MWChatLineHeight(_preview.font);
    CGFloat y=round((h-title-2*preview)/2)+1, leading=65, trailing=w-16;
    CGFloat timeWidth=_time.stringValue.length ? MIN(MAX(0,w-126),ceil(_time.intrinsicContentSize.width)+6) : 0;
    _time.frame=NSMakeRect(trailing-timeWidth,round(y+title/2)-9,timeWidth,18);
    _name.frame=NSMakeRect(leading,y,MAX(1,NSMinX(_time.frame)-leading-(timeWidth ? 3 : 0)),title);
    CGFloat extra=_badge.hidden ? (_pin.hidden ? 0 : 16) : MAX(19,ceil(_count.intrinsicContentSize.width)+10);
    y+=title;
    CGFloat center=round(y+preview*.8);
    _preview.frame=NSMakeRect(leading,y,MAX(1,trailing-leading-(extra ? extra+6 : 0)),2*preview);
    _badge.frame=NSMakeRect(trailing-extra,center-9,extra,18); _count.frame=NSMakeRect(0,1,extra,16);
    _pin.frame=NSMakeRect(trailing-16,center-8,16,16);
    BOOL rtl=MWRightToLeft();
    _name.alignment=_preview.alignment=rtl ? NSTextAlignmentRight : NSTextAlignmentNatural;
    _time.alignment=rtl ? NSTextAlignmentLeft : NSTextAlignmentRight;
    if (rtl) for (NSView *v in @[_avatar,_time,_name,_preview,_badge,_pin])
        [v setFrameOrigin:NSMakePoint(w-NSMaxX(v.frame),NSMinY(v.frame))];
}
- (void)updatePaletteWithAccent:(unsigned)accent active:(BOOL)active unread:(BOOL)unread muted:(BOOL)muted highlight:(BOOL)highlight {
    NSColor *fill=accent ? MWColor(accent) : NSColor.selectedContentBackgroundColor;
    NSColor *ink=accent ? NSColor.whiteColor : NSColor.alternateSelectedControlTextColor;
    NSColor *accentText=(unread || highlight) && !active ? MWChatAccentText(accent) : nil;
    _background.fill=fill;
    if (_background.hidden==active) self.needsDisplay=YES;
    _background.hidden=!active;
    _background.needsDisplay=YES;
    _name.textColor=active ? ink : NSColor.labelColor;
    _preview.textColor=active ? ink : highlight ? accentText : NSColor.secondaryLabelColor;
    _time.textColor=active ? ink : unread ? accentText : NSColor.secondaryLabelColor;
    _pin.contentTintColor=active ? ink : NSColor.secondaryLabelColor;
    _badge.fill=active ? ink : muted ? NSColor.systemGrayColor : fill;
    _count.textColor=active ? fill : muted ? NSColor.whiteColor : ink;
    _badge.needsDisplay=YES;
}
- (void)prepareForReuse {
    [super prepareForReuse];
    [_avatar updateChatID:nil name:@"" kind:nil path:nil];
}
- (void)updateAvatarForChatID:(NSString *)chatID path:(NSString *)path {
    [_avatar updateAvatarForChatID:chatID path:path];
}
- (void)configure:(MWRow *)c path:(NSString *)path draft:(NSString *)draft activity:(NSString *)activity active:(BOOL)active hit:(MWRow *)hit {
    NSString *name=MWName(c);
    [_avatar updateChatID:c[@"id"] name:name kind:c[@"kind"] path:path];
    MWChangeText(_name,name);
    NSInteger n=hit ? 0 : [c[@"unread"] integerValue];
    BOOL unread=n>0 || (!hit && [c[@"marked_unread"] boolValue]);
    BOOL muted=MWMuted(c), pinned=[c[@"pinned"] boolValue], rtl=MWRightToLeft();
    BOOL hidePin=unread || (!pinned && !muted && ![c[@"favorite"] boolValue]);
    BOOL highlight=!hit && (draft.length || activity);
    BOOL unreadChanged=!_configured || _badge.hidden==unread;
    BOOL reflow=unreadChanged || _pin.hidden!=hidePin || _rtl!=rtl;
    NSFont *font=MWCustomFont(@"List");
    if (_customFont!=font && ![_customFont isEqual:font]) {
        _customFont=font;
        _name.font=font ?: [NSFont systemFontOfSize:NSFont.systemFontSize+1 weight:NSFontWeightSemibold];
        _preview.font=font ?: MWListFont();
        reflow=YES;
    }
    if (_rtl!=rtl) self.needsDisplay=YES;
    _rtl=rtl;
    if (_pin.hidden!=hidePin) _pin.hidden=hidePin;
    if (!hidePin) {
        NSImage *symbol=MWPinImage(muted,pinned);
        if (_pin.image!=symbol) _pin.image=symbol;
    }
    NSInteger accent=[NSUserDefaults.standardUserDefaults integerForKey:@"Accent"];
    if (unreadChanged || _accent!=accent || _background.hidden==active || _muted!=muted || _highlightPreview!=highlight) {
        _accent=accent; _muted=muted; _highlightPreview=highlight;
        [self updatePaletteWithAccent:(unsigned)accent active:active unread:unread muted:muted highlight:highlight];
    }
    if (unreadChanged) _badge.hidden=!unread;
    if (unread && MWChangeText(_count,n>99 ? @"99+" : n ? @(n).stringValue : @"•")) reflow=YES;
    NSNumber *stamp=hit ? hit[@"timestamp"] : c[@"last_activity"];
    NSInteger minute=(NSInteger)(NSDate.date.timeIntervalSince1970/60);
    if (!_configured || _formattedMinute!=minute || ![_language isEqual:MWLanguage()] ||
        !(_timeStamp==stamp || [_timeStamp isEqual:stamp])) {
        _timeStamp=stamp;
        _formattedMinute=minute;
        _language=MWLanguage();
        if (MWChangeText(_time,MWDate(stamp))) reflow=YES;
    }
    NSString *preview;
    if (hit) preview=MWPreviewPrefix(MWText(hit));
    else if (activity) preview=[activity isEqual:@"RecordingAudio"] ? MWL(@"Recording…") : MWL(@"Typing…");
    else if (draft.length) preview=[MWL(@"Draft: ") stringByAppendingString:MWPreviewPrefix(draft)];
    else {
        preview=MWPreviewPrefix(c[@"last"][@"summary"] ?: MWL(@"Start a conversation"));
        if ([c[@"last"][@"from_me"] boolValue] && [c[@"kind"] isEqual:@"group"])
            preview=[MWL(@"You: ") stringByAppendingString:preview];
        else if (_previewAuthor.length) preview=[NSString stringWithFormat:@"%@: %@",MWPreviewPrefix(_previewAuthor),preview];
    }
    if ([preview containsString:@"\n"]) preview=[preview stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    MWChangeText(_preview,preview);
    _configured=YES;
    if (reflow) self.needsLayout=YES;
}
@end
@implementation MWList
- (NSMenu *)menuForEvent:(NSEvent *)event {
    NSInteger index=[self rowAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
    return index>=0 && _context ? _context(index) : nil;
}
@end

static NSArray *MWFiles(NSPasteboard *p) {
    return [p readObjectsForClasses:@[NSURL.class] options:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}];
}
@interface MWInput () <NSTextStorageDelegate>
@end
@implementation MWInput {
    NSUndoManager *_composerUndo;
}
// A window-wide manager can otherwise restore text from a different chat
// after a draft switch. Programmatic loads establish a new undo boundary.
- (NSUndoManager *)undoManager {
    if (!_composerUndo) _composerUndo=[NSUndoManager new];
    return _composerUndo;
}
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self=[super initWithFrame:frame])) {
        self.font=MWMessageFont();
        self.textStorage.delegate=self;
    }
    return self;
}
- (void)textStorage:(NSTextStorage *)storage willProcessEditing:(NSTextStorageEditActions)mask
             range:(NSRange)range changeInLength:(NSInteger)delta {
    if ((mask & NSTextStorageEditedCharacters) && !self.hasMarkedText) MWApplyParagraphLayout(storage,range);
}
- (void)setString:(NSString *)string {
    [super setString:string];
    [_composerUndo removeAllActions];
}
- (void)keyDown:(NSEvent *)e {
    NSEventModifierFlags mods=e.modifierFlags & (NSEventModifierFlagShift|NSEventModifierFlagCommand|NSEventModifierFlagControl|NSEventModifierFlagOption);
    NSString *characters=e.charactersIgnoringModifiers;
    if (!self.hasMarkedText && !mods && !self.string.length && e.keyCode==126 && !e.isARepeat &&
        _editPrevious && _editPrevious()) return;
    if (!self.hasMarkedText && _scrollHistory && ((!mods && (e.keyCode==116 || e.keyCode==121)) ||
        (!self.string.length && (!mods || mods==NSEventModifierFlagCommand) && (e.keyCode==115 || e.keyCode==119)))) {
        _scrollHistory(e.keyCode); return;
    }
    if (!self.hasMarkedText && self.editable && mods==NSEventModifierFlagControl &&
        ([characters isEqual:@"."] || [characters isEqual:@";"])) {
        if (!e.isARepeat) [NSApp orderFrontCharacterPalette:self];
        return;
    }
    if (!self.hasMarkedText && self.editable && characters.length==1 && mods==NSEventModifierFlagShift) {
        if ([characters characterAtIndex:0]==NSInsertFunctionKey) {
            if (!e.isARepeat) [self paste:self];
            return;
        }
        if ([characters characterAtIndex:0]==NSF10FunctionKey) {
            if (!e.isARepeat) {
                NSMenu *menu=[NSMenu new];
                [menu addItemWithTitle:MWL(@"Cut") action:@selector(cut:) keyEquivalent:@""].target=self;
                [menu addItemWithTitle:MWL(@"Copy") action:@selector(copy:) keyEquivalent:@""].target=self;
                [menu addItemWithTitle:MWL(@"Paste") action:@selector(paste:) keyEquivalent:@""].target=self;
                [menu addItemWithTitle:MWL(@"Paste as Plain Text") action:@selector(pasteAsPlainText:) keyEquivalent:@""].target=self;
                [menu addItemWithTitle:MWL(@"Select All") action:@selector(selectAll:) keyEquivalent:@""].target=self;
                [menu addItem:NSMenuItem.separatorItem];
                [MWInput addFormatsToMenu:menu target:self];
                NSRect caret=[self firstRectForCharacterRange:NSMakeRange(self.selectedRange.location,0) actualRange:NULL];
                NSPoint at=[self convertPoint:[self.window convertPointFromScreen:caret.origin] fromView:nil];
                [menu popUpMenuPositioningItem:nil atLocation:at inView:self];
            }
            return;
        }
    }
    if (!self.hasMarkedText && (e.keyCode==36 || e.keyCode==76)) {
        if (!self.editable) return;
        if (e.modifierFlags & (NSEventModifierFlagShift|NSEventModifierFlagOption)) [self insertNewlineIgnoringFieldEditor:self];
        else if (!e.isARepeat && _submit) _submit();
    } else if (e.keyCode==53 && !self.hasMarkedText && _escape) _escape();
    else [super keyDown:e];
}
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    // A plain NSTextView would disable Paste for a picture-only clipboard.
    if (item.action==@selector(paste:) && _attach) return self.editable;
    if (item.action==@selector(mwFormat:)) return self.editable && !self.hasMarkedText && self.selectedRange.length;
    return [super validateMenuItem:item];
}
+ (void)addFormatsToMenu:(NSMenu *)menu target:(id)target {
    for (NSArray *s in @[@[MWL(@"Bold"),@"b",@"*"],@[MWL(@"Italic"),@"i",@"_"],@[MWL(@"Strikethrough"),@"S",@"~"],
                         @[MWL(@"Monospace"),@"M",@"```"],@[MWL(@"Inline Code"),@"E",@"`"],@[MWL(@"Quote"),@"g",@"> "]]) {
        SEL action=[target isKindOfClass:MWInput.class] ? @selector(mwFormat:) : @selector(formatSelection:);
        NSMenuItem *item=[menu addItemWithTitle:s[0] action:action keyEquivalent:s[1]];
        item.representedObject=s[2]; item.target=target;
        if ([s[2] isEqual:@"> "]) item.keyEquivalentModifierMask=NSEventModifierFlagCommand|NSEventModifierFlagShift;
    }
}
- (NSMenu *)menuForEvent:(NSEvent *)event {
    NSMenu *menu=[[super menuForEvent:event] copy] ?: [NSMenu new];
    if (self.editable && self.selectedRange.length && !self.hasMarkedText) {
        NSMenu *formats=[NSMenu new];
        [MWInput addFormatsToMenu:formats target:self];
        [menu addItem:NSMenuItem.separatorItem];
        [menu addItem:MWSubmenu(MWL(@"Format Selection"),formats)];
    }
    return menu;
}
// Wrap each nonblank line independently, excluding edge whitespace.
// Triple-backtick code spans lines. Quotes begin at the physical line start.
- (void)mwFormat:(NSMenuItem *)sender {
    if (!self.editable || self.hasMarkedText) return;
    NSString *marker=sender.representedObject, *text=self.string;
    NSRange range=self.selectedRange;
    if (!marker.length || !range.length || range.location>text.length || range.length>text.length-range.location) return;
    BOOL quote=[marker isEqual:@"> "], code=[marker isEqual:@"```"];
    if (quote) range=[text lineRangeForRange:range];
    NSString *selection=[text substringWithRange:range];
    NSCharacterSet *nonspace=NSCharacterSet.whitespaceAndNewlineCharacterSet.invertedSet;
    NSMutableString *result=[NSMutableString string];
    NSUInteger first=NSNotFound, last=0;
    for (NSUInteger pos=0;pos<selection.length;) {
        NSUInteger end=selection.length;
        if (!code) [selection getLineStart:NULL end:&end contentsEnd:NULL forRange:NSMakeRange(pos,0)];
        NSRange line=NSMakeRange(pos,end-pos);
        NSRange left=[selection rangeOfCharacterFromSet:nonspace options:0 range:line];
        if (left.location==NSNotFound) {
            [result appendString:[selection substringWithRange:line]];
        } else {
            NSRange right=[selection rangeOfCharacterFromSet:nonspace options:NSBackwardsSearch range:line];
            NSUInteger begin=quote ? pos : left.location, finish=NSMaxRange(right);
            [result appendString:[selection substringWithRange:NSMakeRange(pos,begin-pos)]];
            [result appendString:marker];
            if (first==NSNotFound) first=result.length;
            [result appendString:[selection substringWithRange:NSMakeRange(begin,finish-begin)]];
            last=result.length;
            if (!quote) [result appendString:marker];
            [result appendString:[selection substringWithRange:NSMakeRange(finish,end-finish)]];
        }
        pos=end;
    }
    if (first==NSNotFound) return;
    [self breakUndoCoalescing];
    [self insertText:result replacementRange:range];
    [self breakUndoCoalescing];
    if (range.location+last<=self.string.length) self.selectedRange=NSMakeRange(range.location+first,last-first);
}
- (BOOL)mwPasteFrom:(NSPasteboard *)p plain:(BOOL)plain {
    if (!self.editable) return NO;
    if (!plain && _attach) {
        NSArray *files=MWFiles(p);
        if (files.count) { _attach(files); return YES; }
        // Finder often includes an icon alongside its URLs. A browser may
        // include the image URL as text. Stage just the preferred payload.
        NSPasteboardType imageType=[p availableTypeFromArray:@[NSPasteboardTypePNG,NSPasteboardTypeTIFF,@"public.jpeg"]];
        if (imageType) {
            NSData *data=[p dataForType:imageType];
            NSBitmapImageRep *image=data.length ? [NSBitmapImageRep imageRepWithData:data] : nil;
            NSData *png=[image representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
            if (!png.length) return NO;
            NSString *root=[NSTemporaryDirectory() stringByAppendingPathComponent:@"org.macWhatsApp.native.Paste"];
            if (![NSFileManager.defaultManager createDirectoryAtPath:root withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:NULL]) return NO;
            NSURL *url=[NSURL fileURLWithPath:[root stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingString:@".png"]]];
            if (![png writeToURL:url options:NSDataWritingWithoutOverwriting error:NULL]) return NO;
            _attach(@[url]); return YES;
        }
    }
    NSString *text=[p stringForType:NSPasteboardTypeString] ?: [p stringForType:NSPasteboardTypeURL];
    if (!text.length) return NO;
    text=[[text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"] stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    [self breakUndoCoalescing];
    [self insertText:text replacementRange:self.selectedRange];
    [self breakUndoCoalescing];
    return YES;
}
- (void)paste:(id)sender {
    if (!self.editable) return;
    NSEvent *event=NSApp.currentEvent;
    if (event.type==NSEventTypeKeyDown && event.isARepeat) return;
    if (![self mwPasteFrom:NSPasteboard.generalPasteboard plain:NO]) NSBeep();
}
- (void)pasteAsPlainText:(id)sender {
    if (!self.editable) return;
    [self mwPasteFrom:NSPasteboard.generalPasteboard plain:YES];
}
@end
@implementation MWDropPane
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender { return _dropFiles && MWFiles(sender.draggingPasteboard).count ? NSDragOperationCopy : NSDragOperationNone; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSArray *urls=MWFiles(sender.draggingPasteboard);
    if (!urls.count || !_dropFiles) return NO;
    _dropFiles(urls); return YES;
}
@end
