#import "MWMediaEditor.h"
#import "MWLocalization.h"
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

// Palette, weights, shape geometry and pixelation grid follow ZapFast
// model.rs, ui/image_editor.rs and backend/picture_edit.rs (MIT).
static NSColor *Ink(NSInteger ink) {
    static const uint8_t rgb[][3] = {{235,64,52},{250,204,21},{34,197,94},{59,130,246},{168,85,247},{255,255,255},{17,17,17}};
    const uint8_t *p=rgb[(NSUInteger)ink % 7];
    return [NSColor colorWithSRGBRed:p[0]/255. green:p[1]/255. blue:p[2]/255. alpha:1];
}
static CGFloat Clamp(CGFloat x, CGFloat lo, CGFloat hi) { return MIN(MAX(x,lo),hi); }
static NSRect FrameFor(NSSize size) { return (NSRect){NSZeroPoint,size}; }
static NSRect Span(NSPoint a, NSPoint b) {
    return NSMakeRect(MIN(a.x,b.x),MIN(a.y,b.y),fabs(a.x-b.x),fabs(a.y-b.y));
}
static CGContextRef Bitmap(NSSize size) {
    CGColorSpaceRef color=CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c=CGBitmapContextCreate(NULL,size.width,size.height,8,0,color,
        kCGImageAlphaPremultipliedLast | (CGBitmapInfo)kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(color);
    return c;
}

@interface MWPictureMark : NSObject
@property MWPictureTool tool;
@property NSPoint start, end;
@property NSColor *color;
@property CGFloat width;
@property NSMutableArray<NSValue *> *points;
@end
@implementation MWPictureMark
@end

@interface MWPictureEdit () {
    NSData *_data, *_blocks;
    CGImageRef _image;
    NSMutableArray<MWPictureMark *> *_marks, *_undone;
    MWPictureMark *_drawing;
    NSUInteger _block, _cols;
}
- (BOOL)prepare;
- (BOOL)paint:(CGContextRef)c;
@end

@implementation MWPictureEdit
- (instancetype)initWithData:(NSData *)data sticker:(BOOL)sticker {
    if ((self=[super init])) {
        if (!data.length || data.length > 64*1024*1024) return nil;
        _data=data.copy;
        _sticker=sticker;
        _marks=[NSMutableArray array];
        _undone=[NSMutableArray array];
        if (![self prepare]) return nil;
        [self reset];
    }
    return self;
}
- (id)copyWithZone:(NSZone *)zone {
    // A saved recipe holds encoded input and immutable, finished marks only.
    // The editor works on a separate copy so Cancel discards every change.
    MWPictureEdit *copy=[MWPictureEdit new];
    copy->_data=_data; copy->_sourceSize=_sourceSize; copy->_sticker=_sticker;
    copy->_turns=_turns; copy->_crop=_crop;
    copy->_marks=_marks.mutableCopy; copy->_undone=_undone.mutableCopy;
    return copy;
}
- (BOOL)prepare {
    if (_image) return YES;
    CGImageSourceRef src=CGImageSourceCreateWithData((__bridge CFDataRef)_data,NULL);
    if (!src) return NO;
    NSDictionary *props=CGImageSourceGetCount(src) ? CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src,0,NULL)) : nil;
    CGFloat w=[props[(__bridge NSString *)kCGImagePropertyPixelWidth] doubleValue];
    CGFloat h=[props[(__bridge NSString *)kCGImagePropertyPixelHeight] doubleValue];
    if (w>=1 && h>=1 && MAX(w,h)<=32768 && w*h<=32000000) {
        // The Rust sticker worker crops the encoded orientation. Photos are
        // turned upright once, then keep that orientation in their PNG.
        NSDictionary *opts=@{(__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
                             (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize:@(MAX(w,h)),
                             (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform:@(!_sticker)};
        _image=CGImageSourceCreateThumbnailAtIndex(src,0,(__bridge CFDictionaryRef)opts);
    }
    CFRelease(src);
    if (!_image) return NO;
    _sourceSize=NSMakeSize(CGImageGetWidth(_image),CGImageGetHeight(_image));
    _block=MAX(8,floor(MAX(_sourceSize.width,_sourceSize.height)/60));
    _cols=ceil(_sourceSize.width/_block);
    return YES;
}
- (void)discardPreview {
    if (_image) CGImageRelease(_image);
    _image=NULL; _blocks=nil;
}
- (void)dealloc { if (_image) CGImageRelease(_image); }
- (NSSize)displayedSize { return (_turns&1) ? NSMakeSize(_sourceSize.height,_sourceSize.width) : _sourceSize; }
- (void)setCrop:(NSRect)rect {
    NSSize size=self.displayedSize;
    CGFloat w=Clamp(round(NSWidth(rect)),1,size.width), h=Clamp(round(NSHeight(rect)),1,size.height);
    if (_sticker) w=h=MIN(w,h);
    _crop=NSMakeRect(Clamp(round(NSMinX(rect)),0,size.width-w), Clamp(round(NSMinY(rect)),0,size.height-h),w,h);
}
- (void)resizeSquare:(CGFloat)side {
    side=Clamp(round(side),1,MIN(_sourceSize.width,_sourceSize.height));
    self.crop=NSMakeRect(floor(NSMidX(_crop))-floor(side/2),floor(NSMidY(_crop))-floor(side/2),side,side);
}
- (void)turnClockwise:(BOOL)right {
    if (_sticker) return;
    [self finish];
    NSSize size=self.displayedSize;
    NSRect r=_crop;
    _turns=(_turns+(right ? 1 : 3))%4;
    self.crop=NSMakeRect(right ? size.height-NSMaxY(r) : NSMinY(r),
                         right ? NSMinX(r) : size.width-NSMaxX(r),NSHeight(r),NSWidth(r));
}
- (void)reset {
    _drawing=nil;
    [_marks removeAllObjects]; [_undone removeAllObjects];
    _turns=0; _crop=FrameFor(_sourceSize);
    if (_sticker) {
        CGFloat side=MIN(_sourceSize.width,_sourceSize.height);
        self.crop=NSMakeRect(floor((_sourceSize.width-side)/2),floor((_sourceSize.height-side)/2),side,side);
    }
}
- (NSPoint)sourcePoint:(NSPoint)p {
    NSSize size=self.displayedSize;
    CGFloat x=Clamp(p.x,0,size.width),y=Clamp(p.y,0,size.height);
    switch (_turns) {
        case 1: return NSMakePoint(y,size.width-x);
        case 2: return NSMakePoint(size.width-x,size.height-y);
        case 3: return NSMakePoint(size.height-y,x);
        default: return NSMakePoint(x,y);
    }
}
- (void)begin:(MWPictureTool)tool at:(NSPoint)point ink:(NSInteger)ink weight:(NSInteger)weight {
    [self finish];
    if (_sticker || tool==MWCrop) return;
    _drawing=[MWPictureMark new]; _drawing.tool=tool;
    _drawing.start=_drawing.end=[self sourcePoint:point];
    _drawing.color=Ink(ink);
    _drawing.points=[NSMutableArray arrayWithObject:[NSValue valueWithPoint:_drawing.start]];
    CGFloat width=MAX(2,MAX(_sourceSize.width,_sourceSize.height)*(.004*(1 << ((NSUInteger)weight%3))));
    _drawing.width=width*(tool==MWHighlighter ? 3 : 1);
}
- (void)extend:(NSPoint)point step:(CGFloat)step {
    if (!_drawing) return;
    NSPoint p=[self sourcePoint:point], q=_drawing.end;
    if (_drawing.tool==MWHighlighter || _drawing.tool==MWPen) {
        if (hypot(q.x-p.x,q.y-p.y)<step) return;
        [_drawing.points addObject:[NSValue valueWithPoint:p]];
    }
    _drawing.end=p;
}
- (void)finish {
    MWPictureMark *m=_drawing;
    if (!m) return;
    if (m.tool==MWPen || m.tool==MWHighlighter || hypot(m.end.x-m.start.x,m.end.y-m.start.y)>=1) {
        [_marks addObject:m]; [_undone removeAllObjects];
    }
    _drawing=nil;
}
- (BOOL)canUndo { return _marks.count>0; }
- (BOOL)canRedo { return _undone.count>0; }
- (void)undo { if (self.canUndo) { [_undone addObject:_marks.lastObject]; [_marks removeLastObject]; } }
- (void)redo { if (self.canRedo) { [_marks addObject:_undone.lastObject]; [_undone removeLastObject]; } }

// Average premultiplied source pixels once. A pixelated region replaces the
// old pixels, including alpha. Blending transparent cells would leak detail.
- (BOOL)sample {
    if (_blocks) return YES;
    CGContextRef c=Bitmap(_sourceSize);
    if (!c) return NO;
    CGContextDrawImage(c,FrameFor(_sourceSize),_image);
    const uint8_t *src=CGBitmapContextGetData(c);
    NSUInteger stride=CGBitmapContextGetBytesPerRow(c);
    NSUInteger w=_sourceSize.width,h=_sourceSize.height;
    NSMutableData *data=[NSMutableData dataWithLength:_cols*ceil((double)h/_block)*4];
    uint8_t *dest=data.mutableBytes;
    for (NSUInteger y=0;y<h;y+=_block) for (NSUInteger x=0;x<w;x+=_block) {
        NSUInteger right=MIN(w,x+_block),bottom=MIN(h,y+_block);
        uint64_t sum[4]={0};
        for (NSUInteger j=y;j<bottom;j++) {
            const uint8_t *p=src+j*stride+x*4;
            for (NSUInteger i=x;i<right;i++) for (int k=0;k<4;k++) sum[k]+=*p++;
        }
        for (int k=0;k<3;k++) *dest++=sum[3] ? MIN(255,(sum[k]*255+sum[3]/2)/sum[3]) : 0;
        NSUInteger count=(right-x)*(bottom-y);
        *dest++=(sum[3]+count/2)/count;
    }
    CGContextRelease(c); _blocks=data;
    return YES;
}
- (BOOL)paintMark:(MWPictureMark *)m context:(CGContextRef)c {
    NSPoint a=m.start,b=m.end;
    NSRect r=Span(a,b);
    if (m.tool==MWPixelate) {
        if (![self sample]) return NO;
        CGContextSaveGState(c);
        CGContextSetShouldAntialias(c,false); CGContextSetBlendMode(c,kCGBlendModeCopy);
        for (NSUInteger y=floor(NSMinY(r)/_block); y*_block<NSMaxY(r); y++)
            for (NSUInteger x=floor(NSMinX(r)/_block); x*_block<NSMaxX(r); x++) {
                const uint8_t *p=(const uint8_t *)_blocks.bytes+4*(y*_cols+x);
                CGContextSetRGBFillColor(c,p[0]/255.,p[1]/255.,p[2]/255.,p[3]/255.);
                CGContextFillRect(c,CGRectMake(x*_block,y*_block,_block,_block));
            }
        CGContextRestoreGState(c);
        return YES;
    }
    CGContextSetLineWidth(c,m.width);
    CGContextSetLineCap(c,kCGLineCapRound); CGContextSetLineJoin(c,kCGLineJoinRound);
    CGContextSetStrokeColorWithColor(c,[m.color colorWithAlphaComponent:m.tool==MWHighlighter ? .4 : 1].CGColor);
    CGContextBeginPath(c);
    CGContextMoveToPoint(c,a.x,a.y);
    if (m.tool==MWRectangle) CGContextAddRect(c,r);
    else if (m.tool==MWArrow) {
        CGFloat angle=atan2(b.y-a.y,b.x-a.x),head=MIN(m.width*4,hypot(b.x-a.x,b.y-a.y)*.6);
        CGContextAddLineToPoint(c,b.x,b.y);
        for (int i=-1;i<=1;i+=2) {
            CGFloat t=angle+i*M_PI/6;
            CGContextMoveToPoint(c,b.x,b.y); CGContextAddLineToPoint(c,b.x-head*cos(t),b.y-head*sin(t));
        }
    } else for (NSValue *v in m.points) CGContextAddLineToPoint(c,v.pointValue.x,v.pointValue.y);
    CGContextStrokePath(c);
    return YES;
}
- (BOOL)paint:(CGContextRef)c {
    if (![self prepare]) return NO;
    CGContextSaveGState(c);
    NSSize s=self.displayedSize;
    CGContextClipToRect(c,FrameFor(s));
    CGContextTranslateCTM(c,(_turns==1 || _turns==2) ? s.width : 0,_turns>=2 ? s.height : 0);
    CGContextRotateCTM(c,_turns*M_PI_2);
    CGContextSaveGState(c);
    CGContextTranslateCTM(c,0,_sourceSize.height); CGContextScaleCTM(c,1,-1);
    CGContextDrawImage(c,FrameFor(_sourceSize),_image);
    CGContextRestoreGState(c);
    BOOL ok=YES;
    for (MWPictureMark *m in _marks) if (![self paintMark:m context:c]) { ok=NO; break; }
    if (ok && _drawing) ok=[self paintMark:_drawing context:c];
    CGContextRestoreGState(c);
    return ok;
}
- (NSData *)PNG {
    [self finish];
    CGContextRef c=Bitmap(_crop.size);
    if (!c) return nil;
    CGContextTranslateCTM(c,0,NSHeight(_crop)); CGContextScaleCTM(c,1,-1);
    CGContextTranslateCTM(c,-NSMinX(_crop),-NSMinY(_crop));
    CGImageRef image=[self paint:c] ? CGBitmapContextCreateImage(c) : NULL;
    CGContextRelease(c);
    if (!image) return nil;
    NSMutableData *data=[NSMutableData data];
    CGImageDestinationRef out=CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data,(__bridge CFStringRef)UTTypePNG.identifier,1,NULL);
    if (out) CGImageDestinationAddImage(out,image,NULL);
    BOOL ok=out && CGImageDestinationFinalize(out);
    if (out) CFRelease(out);
    CGImageRelease(image);
    return ok ? data : nil;
}
@end

NSArray<NSString *> *MWStickerEmojis(NSString *text) {
    NSMutableOrderedSet *emojis=[NSMutableOrderedSet orderedSet];
    NSRegularExpression *emoji=[NSRegularExpression regularExpressionWithPattern:@"\\p{Extended_Pictographic}|\\p{Regional_Indicator}|\\x{20E3}" options:0 error:NULL];
    [text enumerateSubstringsInRange:NSMakeRange(0,text.length) options:NSStringEnumerationByComposedCharacterSequences
        usingBlock:^(NSString *part,NSRange a,NSRange b,BOOL *stop) {
        if (part.length<=64 && [emoji firstMatchInString:part options:0 range:NSMakeRange(0,part.length)]) [emojis addObject:part];
        if (emojis.count>=30) *stop=YES;
    }];
    return emojis.array;
}

#pragma mark - Pointer interaction

typedef NS_OPTIONS(NSUInteger, MWCropGrip) { MWLeft=1, MWTop=2, MWRight=4, MWBottom=8, MWMove=16 };

@interface MWPictureCanvas : NSView
@property MWPictureEdit *edit;
@property MWPictureTool tool;
@property NSInteger ink, weight;
@property BOOL opaqueBackground;
@property (copy) void (^didChange)(void);
@end

@implementation MWPictureCanvas {
    NSPoint _anchor;
    NSRect _initial;
    MWCropGrip _grip;
    BOOL _tracking;
}
- (BOOL)isFlipped { return YES; }
- (NSRect)picture {
    NSSize s=_edit.displayedSize;
    NSRect room=NSInsetRect(self.bounds,16,16);
    CGFloat scale=MIN(NSWidth(room)/s.width,NSHeight(room)/s.height);
    return NSMakeRect(NSMidX(room)-s.width*scale/2,NSMidY(room)-s.height*scale/2,s.width*scale,s.height*scale);
}
- (CGFloat)scale { return NSWidth(self.picture)/_edit.displayedSize.width; }
- (NSRect)selection {
    NSRect p=self.picture, r=_edit.crop;
    CGFloat scale=self.scale;
    return NSMakeRect(NSMinX(p)+NSMinX(r)*scale, NSMinY(p)+NSMinY(r)*scale,NSWidth(r)*scale,NSHeight(r)*scale);
}
- (NSPoint)location:(NSEvent *)e { return [self convertPoint:e.locationInWindow fromView:nil]; }
- (NSPoint)pixelAt:(NSPoint)p {
    NSRect pic=self.picture;
    return NSMakePoint((p.x-NSMinX(pic))/self.scale,(p.y-NSMinY(pic))/self.scale);
}
- (void)resetCursorRects {
    [super resetCursorRects];
    if (_tool==MWCrop) {
        [self addCursorRect:self.selection cursor:NSCursor.openHandCursor];
        if (!_edit.sticker) {
            NSRect r=self.selection;
            for (int i=0;i<2;i++) {
                [self addCursorRect:NSMakeRect((i?NSMaxX(r):NSMinX(r))-6,NSMinY(r),12,NSHeight(r)) cursor:NSCursor.resizeLeftRightCursor];
                [self addCursorRect:NSMakeRect(NSMinX(r),(i?NSMaxY(r):NSMinY(r))-6,NSWidth(r),12) cursor:NSCursor.resizeUpDownCursor];
            }
        }
        return;
    }
    if (_tool==MWPixelate) { [self addCursorRect:self.picture cursor:NSCursor.crosshairCursor]; return; }
    CGFloat w=Clamp(MAX(2,MAX(_edit.sourceSize.width,_edit.sourceSize.height)*(.004*(1<<_weight)))*self.scale*
                    (_tool==MWHighlighter ? 3 : 1),5,70);
    NSColor *color=Ink(_ink);
    NSImage *pointer=[NSImage imageWithSize:NSMakeSize(w+4,w+4) flipped:NO drawingHandler:^BOOL(NSRect dst) {
        [NSColor.blackColor setFill]; [[NSBezierPath bezierPathWithOvalInRect:dst] fill];
        [NSColor.whiteColor setFill]; [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(dst,1,1)] fill];
        [color setFill]; [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(dst,2,2)] fill];
        return YES;
    }];
    [self addCursorRect:self.picture cursor:[[NSCursor alloc] initWithImage:pointer hotSpot:NSMakePoint(w/2+2,w/2+2)]];
}
- (void)drawRect:(NSRect)dirty {
    NSRect p=self.picture, r=self.selection;
    [[NSColor colorWithWhite:.115 alpha:1] setFill]; NSRectFill(self.bounds);
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(p);
    [NSColor.whiteColor setFill]; NSRectFill(p);
    if (!_opaqueBackground) {
        [[NSColor colorWithWhite:.86 alpha:1] setFill];
        for (int y=0;y<NSHeight(p);y+=12)
            for (int x=(y%24);x<NSWidth(p);x+=24) NSRectFill(NSMakeRect(NSMinX(p)+x,NSMinY(p)+y,12,12));
    }
    CGContextRef c=NSGraphicsContext.currentContext.CGContext;
    CGContextTranslateCTM(c,NSMinX(p),NSMinY(p)); CGContextScaleCTM(c,self.scale,self.scale);
    [_edit paint:c];
    [NSGraphicsContext restoreGraphicsState];
    NSBezierPath *shade=[NSBezierPath bezierPathWithRect:p];
    shade.windingRule=NSWindingRuleEvenOdd;
    [shade appendBezierPathWithRect:r];
    [[NSColor colorWithWhite:0 alpha:.60] setFill]; [shade fill];
    if (_tool==MWCrop) {
        [NSColor.whiteColor setStroke]; [NSColor.whiteColor setFill];
        NSBezierPath *frame=[NSBezierPath bezierPathWithRect:r]; frame.lineWidth=2; [frame stroke];
        for (int i=0;i<3;i++) for (int j=0;j<3;j++) {
            CGFloat x=NSMinX(r)+i*NSWidth(r)/2,y=NSMinY(r)+j*NSHeight(r)/2;
            if ((i==1 && j==1) || _edit.sticker) continue;
            NSBezierPath *handle=[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x-5,y-5,10,10)];
            [handle fill]; [[NSColor colorWithWhite:0 alpha:.5] setStroke]; [handle stroke];
        }
    }
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p=[self location:event]; _anchor=[self pixelAt:p];
    _initial=_edit.crop; _grip=0;
    if (_tool==MWCrop) {
        NSRect s=self.selection;
        if (!NSPointInRect(p,NSInsetRect(s,-12,-12))) return;
        if (!_edit.sticker) {
            CGFloat x=MIN(12,NSWidth(s)/3), y=MIN(12,NSHeight(s)/3);
            if (p.x<=NSMinX(s)+x) _grip|=MWLeft;
            else if (p.x>=NSMaxX(s)-x) _grip|=MWRight;
            if (p.y<=NSMinY(s)+y) _grip|=MWTop;
            else if (p.y>=NSMaxY(s)-y) _grip|=MWBottom;
        }
        if (!_grip) _grip=MWMove;
    } else {
        if (!NSPointInRect(p,self.picture)) return;
        [_edit begin:_tool at:_anchor ink:_ink weight:_weight];
    }
    _tracking=YES;
    self.needsDisplay=YES;
}
- (void)mouseDragged:(NSEvent *)event {
    if (!_tracking) return;
    NSPoint p=[self pixelAt:[self location:event]];
    CGFloat dx=p.x-_anchor.x,dy=p.y-_anchor.y;
    if (_grip==MWMove) _edit.crop=NSOffsetRect(_initial,dx,dy);
    else if (_grip) {
        CGFloat x=NSMinX(_initial),y=NSMinY(_initial),r=NSMaxX(_initial),b=NSMaxY(_initial);
        CGFloat least=MIN(16,MIN(_edit.displayedSize.width,_edit.displayedSize.height));
        if (_grip & MWLeft) x=Clamp(x+round(dx),0,MAX(0,r-least));
        if (_grip & MWRight) r=Clamp(r+round(dx),x+least,_edit.displayedSize.width);
        if (_grip & MWTop) y=Clamp(y+round(dy),0,MAX(0,b-least));
        if (_grip & MWBottom) b=Clamp(b+round(dy),y+least,_edit.displayedSize.height);
        _edit.crop=NSMakeRect(x,y,r-x,b-y);
    } else [_edit extend:p step:1.5/self.scale];
    self.needsDisplay=YES;
}
- (void)mouseUp:(NSEvent *)event {
    if (!_tracking) return;
    [self mouseDragged:event]; [_edit finish];
    _tracking=NO; _grip=0;
    if (_didChange) _didChange();
}
@end

#pragma mark - Native modal editor

@interface MWEditorSurface : NSView
@end
@implementation MWEditorSurface
- (BOOL)isOpaque { return YES; }
- (void)drawRect:(NSRect)dirty {
    [NSColor.windowBackgroundColor setFill];
    NSRectFill(self.bounds);
}
@end

@interface MWEditorWindow : NSWindow
@property (copy) void (^history)(BOOL undo);
@end
@implementation MWEditorWindow
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if ((event.keyCode==36 || event.keyCode==76) && [self.firstResponder isKindOfClass:NSButton.class]
        && !(event.modifierFlags & (NSEventModifierFlagCommand|NSEventModifierFlagControl|NSEventModifierFlagOption))) {
        [(NSButton *)self.firstResponder performClick:nil];
        return YES;
    }
    if (_history && (event.modifierFlags & (NSEventModifierFlagCommand|NSEventModifierFlagControl))) {
        NSString *key=event.charactersIgnoringModifiers.lowercaseString;
        if ([key isEqual:@"z"] || [key isEqual:@"y"]) {
            _history([key isEqual:@"z"] && !(event.modifierFlags & NSEventModifierFlagShift));
            return YES;
        }
    }
    return [super performKeyEquivalent:event];
}
@end

// Session defaults, never persisted across launches.
static MWPictureTool LastTool=MWPen;
static NSInteger LastInk=0, LastWeight=1;

@interface MWMediaEditor () <NSWindowDelegate>
@end
@implementation MWMediaEditor {
    MWPictureCanvas *_canvas;
    NSTextField *_emojis, *_warning;
    NSButton *_alpha, *_undo, *_redo;
    NSSegmentedControl *_tools, *_colors, *_weights;
    NSArray<NSString *> *_labels;
}
- (NSButton *)button:(NSString *)title symbol:(NSString *)symbol action:(SEL)action {
    NSButton *b=[NSButton buttonWithTitle:title target:self action:action];
    if (symbol) {
        b.image=[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:title];
        if (b.image) b.imagePosition=NSImageOnly;
        b.toolTip=title;
    }
    [b setAccessibilityLabel:title];
    [b sizeToFit];
    return b;
}
- (NSSegmentedControl *)segments:(NSArray<NSString *> *)names images:(NSArray<NSImage *> *)images action:(SEL)action {
    NSSegmentedControl *s=[NSSegmentedControl segmentedControlWithImages:images trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:action];
    s.controlSize=NSControlSizeLarge;
    for (NSInteger i=0;i<s.segmentCount;i++) {
        [s setToolTip:names[i] forSegment:i]; [s setWidth:35 forSegment:i];
    }
    [s sizeToFit]; return s;
}
- (void)row:(NSArray<NSView *> *)items top:(BOOL)top {
    NSStackView *stack=[NSStackView stackViewWithViews:items];
    stack.spacing=10; stack.orientation=NSUserInterfaceLayoutOrientationHorizontal;
    stack.userInterfaceLayoutDirection=MWRightToLeft() ? NSUserInterfaceLayoutDirectionRightToLeft : NSUserInterfaceLayoutDirectionLeftToRight;
    stack.alignment=NSLayoutAttributeCenterY;
    NSView *content=_window.contentView;
    stack.translatesAutoresizingMaskIntoConstraints=NO;
    [content addSubview:stack];
    NSLayoutYAxisAnchor *edge=top ? content.topAnchor : content.bottomAnchor;
    [NSLayoutConstraint activateConstraints:@[
        [stack.centerXAnchor constraintEqualToAnchor:content.centerXAnchor],
        [stack.centerYAnchor constraintEqualToAnchor:edge constant:top ? 28 : -28],
        [stack.widthAnchor constraintLessThanOrEqualToAnchor:content.widthAnchor constant:-20]
    ]];
}
- (instancetype)initWithEdit:(MWPictureEdit *)edit recipient:(NSString *)recipient {
    if (!(self=[super init]) || ![edit prepare]) return nil;
    NSRect screen=NSScreen.mainScreen.visibleFrame;
    CGFloat width=MIN(930,NSWidth(screen)-64),height=MIN(700,NSHeight(screen)-76);
    MWEditorWindow *w=[[MWEditorWindow alloc] initWithContentRect:NSMakeRect(0,0,width,height)
        styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskResizable
        backing:NSBackingStoreBuffered defer:NO];
    w.contentView=[[MWEditorSurface alloc] initWithFrame:NSMakeRect(0,0,width,height)];
    w.releasedWhenClosed=NO; w.restorable=NO; w.delegate=self;
    w.contentMinSize=NSMakeSize(680,384);
    _window=w; [w center];
    _canvas=[[MWPictureCanvas alloc] initWithFrame:NSMakeRect(0,56,width,height-112)];
    _canvas.translatesAutoresizingMaskIntoConstraints=NO;
    _canvas.clipsToBounds=YES;
    _canvas.edit=edit; _canvas.tool=edit.sticker ? MWCrop : LastTool;
    _canvas.ink=LastInk; _canvas.weight=LastWeight;
    [_canvas setAccessibilityElement:YES]; [_canvas setAccessibilityRole:NSAccessibilityImageRole];
    [_canvas setAccessibilityLabel:MWL(@"Edit picture")];
    [w.contentView addSubview:_canvas];
    [NSLayoutConstraint activateConstraints:@[
        [_canvas.leadingAnchor constraintEqualToAnchor:w.contentView.leadingAnchor],
        [_canvas.trailingAnchor constraintEqualToAnchor:w.contentView.trailingAnchor],
        [_canvas.topAnchor constraintEqualToAnchor:w.contentView.topAnchor constant:56],
        [_canvas.bottomAnchor constraintEqualToAnchor:w.contentView.bottomAnchor constant:-56]
    ]];
    __weak MWMediaEditor *weak=self;
    _canvas.didChange=^{ [weak refresh]; };
    NSButton *cancel=[self button:MWL(@"Cancel") symbol:nil action:@selector(cancel:)];
    NSButton *keep=[self button:edit.sticker ? MWL(@"Send") : MWL(@"Keep changes") symbol:nil action:@selector(keep:)];
    cancel.keyEquivalent=@"\e"; keep.keyEquivalent=@"\r";
    if (edit.sticker) {
        w.title=[NSString stringWithFormat:@"%@  ·  %@",MWL(@"Make a sticker"),recipient];
        _alpha=[NSButton checkboxWithTitle:MWL(@"Preserve transparency") target:self action:@selector(chooseAlpha:)];
        _alpha.state=NSControlStateValueOn;
        _emojis=[[NSTextField alloc] initWithFrame:NSMakeRect(0,0,140,24)];
        _emojis.placeholderString=MWL(@"Emojis");
        [_emojis setAccessibilityLabel:MWL(@"Emojis")];
        [_emojis.widthAnchor constraintEqualToConstant:145].active=YES;
        NSSlider *size=[NSSlider sliderWithValue:NSWidth(edit.crop) minValue:1 maxValue:MAX(2,NSWidth(edit.crop)) target:self action:@selector(resizeSquare:)];
        [size setAccessibilityLabel:MWL(@"Size")]; [size.widthAnchor constraintEqualToConstant:190].active=YES;
        [self row:@[[NSTextField labelWithString:MWL(@"Size")],size,_alpha] top:YES];
        [self row:@[_emojis,cancel,[self button:MWL(@"Add to favorites") symbol:nil action:@selector(favorite:)],keep] top:NO];
    } else {
        _labels=@[MWL(@"Crop"),MWL(@"Pen"),MWL(@"Highlighter"),MWL(@"Arrow"),MWL(@"Rectangle"),MWL(@"Pixelate")];
        NSArray *icons=@[@"crop",@"pencil.tip",@"highlighter",@"arrow.up.right",@"rectangle",@"squareshape.split.3x3"];
        NSMutableArray *images=[NSMutableArray array];
        for (NSUInteger i=0;i<icons.count;i++)
            [images addObject:[NSImage imageWithSystemSymbolName:icons[i] accessibilityDescription:_labels[i]] ?: [NSImage new]];
        _tools=[self segments:_labels images:images action:@selector(tool:)];
        _tools.selectedSegment=LastTool;
        [self row:@[_tools,cancel,keep] top:YES];
        NSArray *names=@[MWL(@"Red"),MWL(@"Yellow"),MWL(@"Green"),MWL(@"Blue"),MWL(@"Purple"),MWL(@"White"),MWL(@"Black")];
        [images removeAllObjects];
        for (int i=0;i<7;i++) {
            NSImage *ink=[NSImage imageWithSize:NSMakeSize(18,18) flipped:NO drawingHandler:^BOOL(NSRect r) {
                [Ink(i) setFill]; [NSColor.separatorColor setStroke];
                NSBezierPath *swatch=[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(r,1,1)];
                [swatch fill]; [swatch stroke]; return YES;
            }];
            ink.accessibilityDescription=names[i]; [images addObject:ink];
        }
        _colors=[self segments:names images:images action:@selector(ink:)];
        _colors.selectedSegment=LastInk;
        [images removeAllObjects];
        NSArray *weights=@[MWL(@"Thin"),MWL(@"Medium"),MWL(@"Thick")];
        for (int i=0;i<3;i++) {
            NSImage *line=[NSImage imageWithSize:NSMakeSize(20,18) flipped:NO drawingHandler:^BOOL(NSRect r) {
                [NSColor.blackColor setFill]; NSRectFill(NSInsetRect(r,0,8-(1<<i))); return YES;
            }];
            line.template=YES; line.accessibilityDescription=weights[i]; [images addObject:line];
        }
        _weights=[self segments:weights images:images action:@selector(weight:)];
        _weights.selectedSegment=LastWeight;
        _undo=[self button:MWL(@"Undo") symbol:@"arrow.uturn.backward" action:@selector(undo:)];
        _redo=[self button:MWL(@"Redo") symbol:@"arrow.uturn.forward" action:@selector(redo:)];
        [self row:@[_colors,_weights,_undo,_redo,[self button:MWL(@"Turn left") symbol:@"rotate.left" action:@selector(left:)],
          [self button:MWL(@"Turn right") symbol:@"rotate.right" action:@selector(right:)],
          [self button:MWL(@"Reset") symbol:nil action:@selector(reset:)]] top:NO];
        w.history=^(BOOL undo) { if (undo) [weak undo:nil]; else [weak redo:nil]; };
    }
    w.initialFirstResponder=keep;
    [self refresh];
    return self;
}
- (void)refresh {
    if (!_canvas.edit.sticker) {
        _undo.enabled=_canvas.edit.canUndo; _redo.enabled=_canvas.edit.canRedo;
        _colors.enabled=_weights.enabled=(_canvas.tool!=MWCrop && _canvas.tool!=MWPixelate);
        _window.title=[NSString stringWithFormat:@"%@  ·  %@",MWL(@"Edit picture"),_labels[_canvas.tool]];
    }
    [_window invalidateCursorRectsForView:_canvas];
    _canvas.needsDisplay=YES;
}
- (void)tool:(id)sender { [_canvas.edit finish]; _canvas.tool=LastTool=_tools.selectedSegment; [self refresh]; }
- (void)ink:(id)sender { _canvas.ink=LastInk=_colors.selectedSegment; [self refresh]; }
- (void)weight:(id)sender { _canvas.weight=LastWeight=_weights.selectedSegment; [self refresh]; }
- (void)chooseAlpha:(id)sender { _canvas.opaqueBackground=(_alpha.state!=NSControlStateValueOn); [self refresh]; }
- (void)resizeSquare:(NSSlider *)s { [_canvas.edit resizeSquare:s.doubleValue]; [self refresh]; }
- (void)undo:(id)sender { [_canvas.edit undo]; [self refresh]; }
- (void)redo:(id)sender { [_canvas.edit redo]; [self refresh]; }
- (void)left:(id)sender { [_canvas.edit turnClockwise:NO]; [self refresh]; }
- (void)right:(id)sender { [_canvas.edit turnClockwise:YES]; [self refresh]; }
- (void)reset:(id)sender { [_canvas.edit reset]; [self refresh]; }
- (void)cancel:(id)sender { [NSApp stopModalWithCode:NSModalResponseCancel]; }
- (void)keep:(id)sender { [_canvas.edit finish]; [NSApp stopModalWithCode:NSModalResponseOK]; }
- (void)favorite:(id)sender { [NSApp stopModalWithCode:MWStickerFavorite]; }
- (BOOL)windowShouldClose:(NSWindow *)sender { [self cancel:nil]; return NO; }
- (NSDictionary *)stickerFields {
    NSRect r=_canvas.edit.crop;
    return @{@"crop":@{@"x":@((NSUInteger)NSMinX(r)),@"y":@((NSUInteger)NSMinY(r)),@"side":@((NSUInteger)NSWidth(r))},
        @"transparent":_alpha.state==NSControlStateValueOn ? @YES : @NO, @"emojis":MWStickerEmojis(_emojis.stringValue)};
}
- (NSModalResponse)run:(NSString *)warning {
    if (warning.length) {
        if (!_warning) {
            _warning=[NSTextField labelWithString:@""];
            _warning.frame=NSMakeRect(0,56,NSWidth(_window.contentView.bounds),30);
            _warning.autoresizingMask=NSViewWidthSizable;
            _warning.drawsBackground=YES; _warning.backgroundColor=NSColor.systemRedColor;
            _warning.textColor=NSColor.whiteColor; _warning.alignment=NSTextAlignmentCenter;
            [_window.contentView addSubview:_warning];
        }
        _warning.stringValue=warning;
    }
    NSModalResponse result=[NSApp runModalForWindow:_window];
    [_window orderOut:nil];
    return result;
}
@end

#pragma mark - Sticker search

static NSString *StickerKey(NSString *text) {
    NSString *plain=[text stringByReplacingOccurrencesOfString:@"\ufe0f" withString:@""];
    return [plain stringByFoldingWithOptions:NSCaseInsensitiveSearch|NSDiacriticInsensitiveSearch
                                    locale:[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"]];
}

static NSString *StickerNames(NSString *emoji) {
    // Foundation exposes Unicode character names. Add common picker aliases
    // where people use other words for the glyph.
    NSString *name=[emoji stringByApplyingTransform:NSStringTransformToUnicodeName reverse:NO] ?: @"";
    static NSDictionary *aliases;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        aliases=@{@"😂":@"laugh laughing joy tears", @"🤣":@"laugh laughing rofl", @"😆":@"laugh laughing satisfied",
                  @"😍":@"heart eyes love", @"❤":@"love", @"🥰":@"love", @"👍":@"yes +1 thumbs up",
                  @"👎":@"no -1 thumbs down", @"😭":@"sob cry", @"🙏":@"pray thanks", @"😎":@"cool",
                  @"😄":@"smile happy", @"😊":@"smile blush happy", @"🙂":@"smile happy", @"🐱":@"cat kitty",
                  @"🥳":@"party birthday", @"🎉":@"party birthday tada", @"💩":@"poop", @"😠":@"mad angry"};
    });
    return [NSString stringWithFormat:@"%@ %@",StickerKey(name),aliases[emoji] ?: @""];
}

NSArray<NSString *> *MWStickerSearch(NSDictionary *library, NSString *query) {
    NSString *needle=StickerKey([query stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]);
    if (!needle.length) return @[];
    NSMutableOrderedSet *terms=[NSMutableOrderedSet orderedSet];
    for (NSString *word in [needle componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]) {
        if (!word.length) continue;
        if ([word rangeOfCharacterFromSet:NSCharacterSet.alphanumericCharacterSet].location!=NSNotFound) [terms addObject:word];
        else [word enumerateSubstringsInRange:NSMakeRange(0,word.length) options:NSStringEnumerationByComposedCharacterSequences
             usingBlock:^(NSString *piece,NSRange a,NSRange b,BOOL *stop){ [terms addObject:piece]; }];
    }
    NSMutableOrderedSet *all=[NSMutableOrderedSet orderedSet], *hits=[NSMutableOrderedSet orderedSet];
    [all addObjectsFromArray:library[@"favorites"] ?: @[]];
    [all addObjectsFromArray:library[@"recent"] ?: @[]];
    for (NSDictionary *pack in library[@"packs"]) [all addObjectsFromArray:pack[@"stickers"] ?: @[]];
    [all addObjectsFromArray:library[@"received"] ?: @[]];
    NSMutableDictionary *names=[NSMutableDictionary dictionary];
    for (NSString *path in all) {
        NSArray *tags=library[@"emojis"][path];
        if (!tags.count) continue;
        BOOL complete=YES;
        for (NSString *word in terms) {
            BOOL match=NO;
            for (NSString *tag in tags) {
                NSString *emoji=StickerKey(tag);
                if ([word isEqual:emoji]) { match=YES; break; }
                if (word.length<2) continue;
                if (!names[emoji]) names[emoji]=StickerNames(emoji);
                if ([names[emoji] containsString:word]) { match=YES; break; }
            }
            if (!match) { complete=NO; break; }
        }
        if (complete) [hits addObject:path];
    }
    for (NSDictionary *pack in library[@"packs"])
        if ([StickerKey(pack[@"name"]) containsString:needle]) [hits addObjectsFromArray:pack[@"stickers"] ?: @[]];
    return hits.array;
}
