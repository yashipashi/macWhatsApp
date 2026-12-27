#import "MWYearDial.h"

@implementation MWYearDial {
    NSCalendar *_calendar;
    long long _first, _last, _highlight;
    NSInteger _year, _years, _active, _preview;
    BOOL _dragging, _hover, _fading, _keyboard;
    __weak NSResponder *_priorResponder;
    NSRect _available;
    NSBezierPath *_face;
    CGFloat _bow, _wheelTravel;
    NSTimeInterval _lastWheel;
    NSTrackingArea *_tracking;
    NSTimer *_hideTimer;
    NSString *_firstDate, *_lastDate;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if ((self=[super initWithFrame:frame])) {
        _calendar=[[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
        _calendar.timeZone=NSTimeZone.localTimeZone;
        _preview=-1;
        self.wantsLayer=YES;
        self.hidden=YES;
        self.accessibilityElement=YES;
        self.accessibilityRole=NSAccessibilitySliderRole;
        self.accessibilityLabel=@"Jump to a year";
        self.accessibilityHelp=@"Choose a year or jump to the beginning or latest message.";
    }
    return self;
}
- (BOOL)isFlipped { return YES; }
- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    self.needsDisplay=YES;
}
- (NSInteger)yearForTimestamp:(long long)value {
    return [_calendar component:NSCalendarUnitYear fromDate:[NSDate dateWithTimeIntervalSince1970:value]];
}
- (void)setFirstTimestamp:(long long)first lastTimestamp:(long long)last {
    if (_first==first && _last==last) return;
    _first=first;
    _last=last;
    _year=[self yearForTimestamp:first];
    _years=first>0 && last>=first ? [self yearForTimestamp:last]-_year+1 : 0;
    if (_years<=0 || _years>500) {
        _years=0;
        [self dismiss];
        return;
    }
    NSDateFormatter *format=[NSDateFormatter new];
    format.calendar=_calendar;
    format.dateStyle=NSDateFormatterMediumStyle;
    _firstDate=[format stringFromDate:[NSDate dateWithTimeIntervalSince1970:first]];
    _lastDate=[format stringFromDate:[NSDate dateWithTimeIntervalSince1970:last]];
    _active=0;
    [self highlightTimestamp:_highlight];
    _preview=_keyboard ? _active : -1;
    [self layoutInBounds:_available];
    self.needsDisplay=YES;
}
- (void)highlightTimestamp:(long long)timestamp {
    if (_highlight==timestamp && _active && _years) return;
    _highlight=timestamp;
    if (!_years) return;
    NSInteger slot=timestamp>0 ? [self yearForTimestamp:timestamp]-_year+1 : _years;
    slot=MIN(_years,MAX(1,slot));
    if (_active!=slot) { _active=slot; self.needsDisplay=YES; }
}
- (CGFloat)centerXAtY:(CGFloat)y {
    NSRect rail=self.rail;
    CGFloat t=(y-NSMidY(rail))/(NSHeight(rail)/2-15);
    return NSMinX(rail)+36+_bow*MIN(1,t*t);
}
// Bend both sides of the band along the same parabola as the ticks. The
// rounded ends are tangent to the sides. This is also the hit-test outline.
- (NSBezierPath *)dialFace {
    NSRect rail=self.rail;
    CGFloat r=15, half=NSHeight(rail)/2-r, mid=NSMidY(rail);
    CGFloat slope=2*_bow/half, handle=r*.55;
    NSBezierPath *path=[NSBezierPath bezierPath];
    [path moveToPoint:NSMakePoint(NSMaxX(rail)-72,mid-half)];
    for (NSInteger side=0;side<2;side++) {
        CGFloat sign=side ? -1 : 1;
        CGFloat x=NSMaxX(rail)-(side ? 0 : 72), other=x+sign*72;
        CGFloat y=mid+sign*half, end=y+sign*r;
        [path curveToPoint:NSMakePoint(x,y)
             controlPoint1:NSMakePoint(x-4*_bow/3,mid-sign*half/3)
             controlPoint2:NSMakePoint(x-4*_bow/3,mid+sign*half/3)];
        [path curveToPoint:NSMakePoint(x+sign*r,end)
             controlPoint1:NSMakePoint(x+slope*handle,y+sign*handle)
             controlPoint2:NSMakePoint(x+sign*(r-handle),end)];
        [path lineToPoint:NSMakePoint(other-sign*r,end)];
        [path curveToPoint:NSMakePoint(other,y)
             controlPoint1:NSMakePoint(other-sign*(r-handle),end)
             controlPoint2:NSMakePoint(other+slope*handle,y+sign*handle)];
    }
    [path closePath];
    return path;
}
- (void)layoutInBounds:(NSRect)bounds {
    _available=bounds;
    CGFloat width=MIN(232,NSWidth(bounds)-22);
    CGFloat height=MIN(MIN(428,NSHeight(bounds)-20),64+24*_years);
    if (!_years || width<80 || height<80) { [self dismiss]; self.frame=NSZeroRect; _face=nil; return; }
    BOOL resize=!NSEqualSizes(self.frame.size,NSMakeSize(width,height));
    self.frame=NSMakeRect(floor(NSMaxX(bounds)-width-14),floor(NSMidY(bounds)-height/2),width,height);
    if (resize || !_face) {
        _bow=MIN(MIN(34,width-80),(height-38)*.10);
        _face=[self dialFace];
        [self updateTrackingAreas];
        self.needsDisplay=YES;
    }
}
- (NSRect)rail {
    return NSMakeRect(NSWidth(self.bounds)-76-_bow,4,72+_bow,NSHeight(self.bounds)-8);
}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking) { [self removeTrackingArea:_tracking]; _tracking=nil; }
    if (self.hidden || NSIsEmptyRect(self.bounds)) return;
    _tracking=[[NSTrackingArea alloc] initWithRect:self.rail
        options:NSTrackingMouseEnteredAndExited|NSTrackingMouseMoved|NSTrackingActiveInKeyWindow|NSTrackingCursorUpdate
        owner:self userInfo:nil];
    [self addTrackingArea:_tracking];
}
- (NSView *)hitTest:(NSPoint)point {
    if (self.hidden || _fading || !_years || ![_face containsPoint:[self convertPoint:point fromView:self.superview]])
        return nil;
    return self;
}
- (void)scrollWheel:(NSEvent *)event {
    if (_scrollView) [_scrollView scrollWheel:event];
    else [super scrollWheel:event];
}
- (void)noteScrollEvent:(NSEvent *)event {
    if (!_years || _keyboard || _dragging || event.type!=NSEventTypeScrollWheel) return;
    CGFloat delta=event.scrollingDeltaY;
    if (!delta || fabs(delta)<fabs(event.scrollingDeltaX)) return;
    // Line wheels use detents, trackpads use points. Weight the last ~60 ms
    // of travel so high-refresh trackpads can trigger with several short
    // samples. Separate gestures and direction changes start a new burst.
    if (!event.hasPreciseScrollingDeltas) delta*=12;
    NSTimeInterval elapsed=event.timestamp-_lastWheel;
    _lastWheel=event.timestamp;
    if ((event.phase&NSEventPhaseBegan) || elapsed<=0 || elapsed>.15 || delta*_wheelTravel<0)
        _wheelTravel=0;
    else _wheelTravel*=exp(-elapsed/.060);
    _wheelTravel+=delta;
    if (fabs(_wheelTravel)>=100) [self reveal];
    else if (!self.hidden && fabs(_wheelTravel)<48 && event.momentumPhase==NSEventPhaseNone)
        [self dismiss]; // Let a flick's momentum tail run out the existing timer.
}
- (void)dismiss {
    if (_keyboard) [self.window makeFirstResponder:_priorResponder];
    _keyboard=NO;
    [_hideTimer invalidate]; _hideTimer=nil;
    _dragging=_hover=_fading=NO;
    _lastWheel=_wheelTravel=0;
    _preview=-1;
    self.hidden=YES;
    self.alphaValue=1;
    [self updateTrackingAreas];
}
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (!self.window) [self dismiss];
}
- (void)reveal {
    if (!_years || NSIsEmptyRect(self.frame)) return;
    if (self.hidden || _fading) {
        _fading=NO;
        self.alphaValue=1;
        self.hidden=NO;
        [self updateTrackingAreas];
    }
    if (_hover || _dragging || _keyboard) return;
    if (_hideTimer) { _hideTimer.fireDate=[NSDate dateWithTimeIntervalSinceNow:2.5]; return; }
    __weak MWYearDial *weak=self;
    _hideTimer=[NSTimer scheduledTimerWithTimeInterval:2.5 repeats:NO block:^(NSTimer *timer) {
        MWYearDial *dial=weak;
        if (!dial || dial->_hideTimer!=timer) return;
        dial->_hideTimer=nil;
        if (dial->_hover || dial->_dragging || dial->_keyboard) return;
        if (NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) { [dial dismiss]; return; }
        dial->_fading=YES;
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
            context.duration=.18;
            dial.animator.alphaValue=0;
        } completionHandler:^{
            if (dial->_fading) [dial dismiss];
        }];
    }];
}
// Keep the two endpoint labels clear even when years become dense.
- (CGFloat)yearStep {
    return _years>1 ? MIN(24,(NSHeight(self.rail)-64)/(_years-1)) : 24;
}
- (NSInteger)slotAtPoint:(NSPoint)point {
    NSRect rail=self.rail;
    if (point.y<NSMinY(rail)+22) return 0;
    if (point.y>=NSMaxY(rail)-22) return _years+1;
    CGFloat index=(point.y-NSMidY(rail))/self.yearStep+(_years+1)*.5;
    return MIN(_years,MAX(1,(NSInteger)round(index)));
}
- (NSString *)labelForSlot:(NSInteger)slot {
    if (slot==0) return @"Beginning";
    if (slot>_years) return @"Latest";
    return [NSString stringWithFormat:@"%ld",_year+slot-1];
}
- (void)chooseSlot:(NSInteger)slot {
    if (!_onSelect || !_years || slot<0 || slot>_years+1) return;
    if (!slot || slot>_years) { _onSelect(slot ? 0 : 1); return; }
    NSDate *date=[_calendar dateWithEra:1 year:_year+slot-1 month:1 day:1 hour:0 minute:0 second:0 nanosecond:0];
    if (date) _onSelect((long long)date.timeIntervalSince1970);
}
- (BOOL)acceptsFirstResponder { return !self.hidden && _years>0; }
- (void)focusDial {
    [self reveal];
    if (self.hidden || !self.window || _keyboard) return;
    _priorResponder=self.window.firstResponder;
    if ([self.window makeFirstResponder:self]) {
        _keyboard=YES;
        _preview=_active;
        self.needsDisplay=YES;
        NSAccessibilityPostNotification(self,NSAccessibilityFocusedUIElementChangedNotification);
    }
}
- (BOOL)resignFirstResponder {
    if (![super resignFirstResponder]) return NO;
    if (_keyboard) {
        _keyboard=NO;
        _preview=-1;
        _priorResponder=nil;
        self.needsDisplay=YES;
        [self reveal];
    }
    return YES;
}
- (void)keyDown:(NSEvent *)event {
    if (!_keyboard) { [super keyDown:event]; return; }
    NSInteger slot=_preview;
    switch (event.keyCode) {
        case 126: case 123: --slot; break; // Up / Left
        case 125: case 124: ++slot; break; // Down / Right
        case 115: slot=0; break; // Home
        case 119: slot=_years+1; break; // End
        case 36: case 76: case 49: // Return, keypad Enter, Space
            [self dismiss];
            [self chooseSlot:slot];
            return;
        case 53: [self dismiss]; return;
        default: [super keyDown:event]; return;
    }
    _preview=MAX(0,MIN(_years+1,slot));
    self.needsDisplay=YES;
    NSAccessibilityPostNotification(self,NSAccessibilityValueChangedNotification);
}
- (void)previewEvent:(NSEvent *)event {
    if (self.hidden || (_keyboard && !_dragging)) return;
    NSPoint point=[self convertPoint:event.locationInWindow fromView:nil];
    _hover=[_face containsPoint:point];
    NSInteger next=(_dragging || _hover) ? [self slotAtPoint:point] : -1;
    if (_preview!=next) { _preview=next; self.needsDisplay=YES; }
    [self reveal];
}
- (void)cursorUpdate:(NSEvent *)event {
    BOOL inside=[_face containsPoint:[self convertPoint:event.locationInWindow fromView:nil]];
    [(inside ? NSCursor.pointingHandCursor : NSCursor.arrowCursor) set];
}
- (void)mouseEntered:(NSEvent *)event { [self previewEvent:event]; }
- (void)mouseMoved:(NSEvent *)event { [self cursorUpdate:event]; [self previewEvent:event]; }
- (void)mouseExited:(NSEvent *)event {
    if (self.hidden) return;
    _hover=NO;
    if (!_dragging && !_keyboard) { _preview=-1; self.needsDisplay=YES; [self reveal]; }
}
- (void)mouseDown:(NSEvent *)event {
    if (_keyboard) [self.window makeFirstResponder:_priorResponder];
    _dragging=YES;
    [self previewEvent:event];
}
- (void)mouseDragged:(NSEvent *)event { if (_dragging) [self previewEvent:event]; }
- (void)mouseUp:(NSEvent *)event {
    if (!_dragging) return;
    [self previewEvent:event];
    NSInteger chosen=_preview;
    _dragging=NO;
    if (!_hover) { _preview=-1; self.needsDisplay=YES; [self reveal]; }
    [self chooseSlot:chosen];
}
- (id)accessibilityValue { return @(_keyboard ? _preview : _active); }
- (id)accessibilityMinValue { return @0; }
- (id)accessibilityMaxValue { return @(_years+1); }
- (NSString *)accessibilityValueDescription { return [self labelForSlot:_keyboard ? _preview : _active]; }
- (BOOL)accessibilityPerformIncrement { [self chooseSlot:_active+1]; return YES; }
- (BOOL)accessibilityPerformDecrement { [self chooseSlot:_active-1]; return YES; }

- (void)drawPanel:(NSBezierPath *)panel opacity:(CGFloat)opacity {
    NSWorkspace *workspace=NSWorkspace.sharedWorkspace;
    if (workspace.accessibilityDisplayShouldReduceTransparency ||
        workspace.accessibilityDisplayShouldIncreaseContrast) opacity=1;
    [NSGraphicsContext saveGraphicsState];
    NSShadow *shadow=[NSShadow new];
    shadow.shadowColor=[NSColor.blackColor colorWithAlphaComponent:.15];
    shadow.shadowBlurRadius=4;
    shadow.shadowOffset=NSMakeSize(0,-1);
    [shadow set];
    [[NSColor.controlBackgroundColor colorWithAlphaComponent:opacity] setFill];
    [panel fill];
    [NSGraphicsContext restoreGraphicsState];
    [NSColor.separatorColor setStroke];
    panel.lineWidth=.7;
    [panel stroke];
}
- (void)label:(NSString *)title at:(NSPoint)point size:(CGFloat)size active:(BOOL)active {
    NSFont *font=[NSFont monospacedDigitSystemFontOfSize:size weight:active?NSFontWeightSemibold:NSFontWeightMedium];
    NSDictionary *attrs=@{NSFontAttributeName:font,NSForegroundColorAttributeName:active ? NSColor.selectedMenuItemTextColor : NSColor.labelColor};
    NSSize text=[title sizeWithAttributes:attrs];
    [title drawAtPoint:NSMakePoint(round(point.x-text.width/2),round(point.y-text.height/2)) withAttributes:attrs];
}
// The marks point inward, normal to the curve rather than parallel to one another.
- (void)tickAtY:(CGFloat)y length:(CGFloat)length width:(CGFloat)width color:(NSColor *)color {
    CGFloat x=[self centerXAtY:y]-30;
    CGFloat half=NSHeight(self.rail)/2-15;
    CGFloat slope=2*_bow*(y-NSMidY(self.rail))/(half*half);
    NSBezierPath *mark=[NSBezierPath bezierPath];
    [mark moveToPoint:NSMakePoint(x,y)];
    [mark lineToPoint:NSMakePoint(x+length,y-length*slope)];
    mark.lineWidth=width;
    mark.lineCapStyle=NSLineCapStyleRound;
    [color setStroke];
    [mark stroke];
}
- (void)drawRect:(NSRect)dirty {
    if (!_years || !_face) return;
    NSRect rail=self.rail;
    [self drawPanel:_face opacity:.74];
    CGFloat step=self.yearStep;
    NSInteger selected=_preview>=0 ? _preview : _active;
    NSInteger stride=MAX(1,(NSInteger)ceil(19/step));
    NSInteger tickStride=MAX(1,(NSInteger)ceil(4/step));
    for (NSInteger slot=0;slot<=_years+1;slot++) {
        BOOL endpoint=!slot || slot>_years;
        BOOL active=slot==selected;
        CGFloat y=!slot ? NSMinY(rail)+12 : slot>_years ? NSMaxY(rail)-12 :
                         NSMidY(rail)+(slot-(_years+1)*.5)*step;
        CGFloat x=[self centerXAtY:y], labelX=x+(endpoint?0:6);
        BOOL label=active || endpoint || (slot%stride==0 &&
            (!selected || selected>_years || labs(slot-selected)*step>=17));
        if (!endpoint) {
            if (active || (slot%tickStride==0 && labs(slot-selected)*step>=3))
                [self tickAtY:y length:active?15:label?11:6 width:active?2.5:1.4
                        color:active?NSColor.controlAccentColor:NSColor.secondaryLabelColor];
            if (step>=16 && slot<_years) {
                for (NSInteger i=1;i<4;i++)
                    [self tickAtY:y+i*step/4 length:i==2?6:3 width:1 color:NSColor.tertiaryLabelColor];
            }
        }
        if (active) {
            CGFloat width=endpoint ? 64 : 44;
            NSRect pill=NSMakeRect(labelX-width/2,y-9,width,18);
            [NSColor.controlAccentColor setFill];
            [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:9 yRadius:9] fill];
        }
        if (label) [self label:[self labelForSlot:slot] at:NSMakePoint(labelX,y) size:endpoint?10:12 active:active];
        if (active && _preview>=0 && x>=151) {
            NSRect box=NSMakeRect(x-148,y-13,104,26);
            [self drawPanel:[NSBezierPath bezierPathWithRoundedRect:box xRadius:11 yRadius:11] opacity:.9];
            [self label:slot==0 ? _firstDate : slot>_years ? _lastDate : [self labelForSlot:slot]
                     at:NSMakePoint(NSMidX(box),y) size:endpoint?11:15 active:NO];
        }
    }
}
@end
