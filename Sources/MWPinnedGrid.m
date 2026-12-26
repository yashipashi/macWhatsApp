#import "MWPinnedGrid.h"
#import "MWFonts.h"
#import "MWLocalization.h"
#import "MWViews.h"

enum { Columns=3, Margin=9, Gap=6, Inset=6, LabelInset=1 };

static BOOL isCollection(MWRow *chat) {
    return [chat[@"kind"] isEqual:@"mutedGroups"];
}

// Keep the avatar and label inside one native button so that the entire
// tile is a single hit target and VoiceOver announces the chat only once.
@interface MWPinButton : NSButton
@property MWRow *chat;
@property MWAvatar *avatar;
@property NSTextField *label;
@property NSSize measuredLabel;
@property BOOL active, unread;
@end

@interface MWPinnedGrid ()
- (BOOL)moveFrom:(MWPinButton *)button key:(unichar)key;
@end

@implementation MWPinButton
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self=[super initWithFrame:frame])) {
        self.bordered=NO;
        self.title=@"";
        _avatar=[MWAvatar new];
        _label=[NSTextField wrappingLabelWithString:@""];
        _label.maximumNumberOfLines=2;
        _label.lineBreakMode=NSLineBreakByWordWrapping;
        _label.cell.truncatesLastVisibleLine=YES;
        _label.baseWritingDirection=NSWritingDirectionNatural;
        _label.alignment=NSTextAlignmentCenter;
        _label.accessibilityElement=NO;
        _avatar.accessibilityElement=NO;
        [self addSubview:_avatar];
        [self addSubview:_label];
    }
    return self;
}
- (BOOL)isFlipped { return YES; }
- (CGFloat)labelHeightForWidth:(CGFloat)width {
    if (width<=0) return 0;
    if (_measuredLabel.width!=width) {
        NSSize size=[_label.cell cellSizeForBounds:NSMakeRect(0,0,width,CGFLOAT_MAX)];
        _measuredLabel=NSMakeSize(width,ceil(size.height)+2);
    }
    return _measuredLabel.height;
}
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)acceptsFirstResponder { return self.enabled; }
- (NSView *)hitTest:(NSPoint)point { return [super hitTest:point] ? self : nil; }
- (NSBezierPath *)shape {
    return [NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:17 yRadius:17];
}
- (NSRect)focusRingMaskBounds { return self.bounds; }
- (void)drawFocusRingMask { [[self shape] fill]; }
- (void)drawCollectionInRect:(NSRect)circle {
    if (NSIsEmptyRect(circle)) return;
    static NSImage *people;
    static NSColor *background, *sidebar;
    if (!people) {
        background=MWAdaptive(0xd5e5fa,0x233e60);
        sidebar=MWAdaptive(0xeeeeef,0x252526);
        people=[MWSymbol(@"person.3.fill",@"",24) imageWithSymbolConfiguration:
            [NSImageSymbolConfiguration configurationWithPaletteColors:@[MWAdaptive(0x005ebe,0x84c3ff)]]];
    }
    [background setFill];
    [[NSBezierPath bezierPathWithOvalInRect:circle] fill];
    CGFloat width=round(NSWidth(circle)*.70), height=round(width*people.size.height/MAX(1,people.size.width));
    NSRect icon=NSMakeRect(round(NSMidX(circle)-width/2),round(NSMidY(circle)-height/2),width,height);
    [people drawInRect:icon fromRect:NSZeroRect operation:NSCompositingOperationSourceOver
              fraction:1 respectFlipped:YES hints:nil];

    NSUInteger unread=[_chat[@"unread"] unsignedIntegerValue];
    if (!unread) return;
    NSString *text=unread>99 ? @"99+" : @(unread).stringValue;
    NSDictionary *style=@{NSFontAttributeName:[NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightBold],
                          NSForegroundColorAttributeName:_active ? NSColor.systemBlueColor : NSColor.whiteColor};
    NSSize size=[text sizeWithAttributes:style];
    CGFloat h=18, w=MAX(h,ceil(size.width)+8);
    CGFloat x=MWRightToLeft() ? MAX(2,NSMinX(circle)-4) : MIN(NSWidth(self.bounds)-2,NSMaxX(circle)+4)-w;
    NSRect badge=NSMakeRect(x,NSMinY(circle)-2,w,h);
    [(_active ? NSColor.systemBlueColor : sidebar) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(badge,-1.5,-1.5) xRadius:10.5 yRadius:10.5] fill];
    [(_active ? NSColor.whiteColor : NSColor.systemBlueColor) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:badge xRadius:h/2 yRadius:h/2] fill];
    [text drawAtPoint:NSMakePoint(round(NSMidX(badge)-size.width/2),round(NSMidY(badge)-size.height/2))
        withAttributes:style];
}
- (void)drawRect:(NSRect)dirty {
    if (_active || self.highlighted) {
        [(_active?NSColor.systemBlueColor:NSColor.quaternaryLabelColor) setFill];
        [[self shape] fill];
    }
    if (isCollection(_chat)) [self drawCollectionInRect:_avatar.frame];
    else if (_unread) {
        CGFloat x=MWRightToLeft()?NSMinX(_avatar.frame):NSMaxX(_avatar.frame)-9;
        [(_active?NSColor.whiteColor:NSColor.systemBlueColor) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x,Inset,9,9)] fill];
    }
}
- (NSMenu *)pinMenu {
    MWPinnedGrid *grid=(id)self.superview;
    return grid.context ? grid.context(_chat) : nil;
}
- (NSMenu *)menuForEvent:(NSEvent *)event { return [self pinMenu]; }
// AppKit can redirect a table cell's mouse-down to row selection unless
// its control handles the event. Keep native button tracking for drags.
- (void)mouseDown:(NSEvent *)event {
    if (event.modifierFlags & NSEventModifierFlagControl) [self rightMouseDown:event];
    else [super mouseDown:event];
}
- (void)rightMouseDown:(NSEvent *)event {
    NSMenu *menu=[self pinMenu];
    if (menu) [NSMenu popUpContextMenu:menu withEvent:event forView:self];
}
- (BOOL)accessibilityPerformShowMenu {
    NSMenu *menu=[self pinMenu];
    return [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(NSMidX(self.bounds),NSMidY(self.bounds)) inView:self];
}
- (void)keyDown:(NSEvent *)event {
    NSString *chars=event.charactersIgnoringModifiers;
    if (chars.length==1 && !(event.modifierFlags & (NSEventModifierFlagCommand|NSEventModifierFlagControl|NSEventModifierFlagOption))) {
        unichar key=[chars characterAtIndex:0];
        if (key==NSCarriageReturnCharacter || key==NSEnterCharacter || key==' ') {
            [self performClick:nil];
            return;
        }
        if (key==NSF10FunctionKey && (event.modifierFlags & NSEventModifierFlagShift)) {
            [self accessibilityPerformShowMenu];
            return;
        }
        if ([(MWPinnedGrid *)self.superview moveFrom:self key:key]) return;
    }
    [super keyDown:event];
}
@end

@implementation MWPinnedGrid {
    NSArray<MWPinButton *> *_buttons;
    CGFloat _labelHeight;
}
- (BOOL)isFlipped { return YES; }
- (void)configure:(NSArray<MWRow *> *)chats avatars:(NSDictionary *)paths selected:(NSString *)selected {
    // Preserve the button (including keyboard focus and any avatar load)
    // when pins move or ordinary chat metadata changes.
    NSMutableDictionary *previous=[NSMutableDictionary dictionary];
    for (MWPinButton *button in _buttons) previous[button.chat[@"id"]]=button;
    NSMutableArray *next=[NSMutableArray arrayWithCapacity:chats.count];
    NSFont *font=MWListFont();
    _labelHeight=ceil(MAX(font.pointSize*1.25,font.ascender-font.descender+font.leading))+2;
    for (MWRow *chat in chats) {
        NSString *jid=chat[@"id"];
        if (!jid.length) continue;
        MWPinButton *button=previous[jid];
        if (button) [previous removeObjectForKey:jid];
        else {
            button=[MWPinButton new];
            button.target=self;
            button.action=@selector(openPin:);
            [self addSubview:button];
        }
        [next addObject:button];
        NSString *name=MWName(chat);
        BOOL collection=isCollection(chat);
        button.avatar.hidden=collection;
        if (!collection) [button.avatar update:chat path:paths[jid]];
        // Keep both words legible in the narrowest column even when the
        // conversation list uses a large fixed-width font.
        NSFont *labelFont=collection ? [NSFont systemFontOfSize:MIN(15,MAX(13,font.pointSize))
                                                        weight:NSFontWeightSemibold] : font;
        NSInteger count=[chat[@"unread"] integerValue];
        BOOL unread=count>0 || [chat[@"marked_unread"] boolValue], active=[jid isEqual:selected];
        if (![button.label.stringValue isEqual:name] || ![button.label.font isEqual:labelFont]) {
            button.label.stringValue=name;
            button.label.font=labelFont;
            button.measuredLabel=NSZeroSize;
            button.toolTip=name;
            button.accessibilityLabel=name;
        }
        if (!button.chat || button.active!=active || button.unread!=unread) {
            button.label.textColor=active?NSColor.whiteColor:NSColor.labelColor;
            button.accessibilitySelected=active;
            button.active=active;
            button.unread=unread;
            button.needsDisplay=YES;
        }
        NSString *help=count>0 ? MWLCount(@"{} unread message",@"{} unread messages",count)
            : unread ? MWL(@"Unread") : nil;
        if (collection) {
            NSString *groups=MWLCount(@"{} group",@"{} groups",[chat[@"count"] unsignedIntegerValue]);
            help=help ? [NSString stringWithFormat:@"%@ · %@",groups,help] : groups;
            NSString *tip=[NSString stringWithFormat:@"%@\n%@",name,help];
            if (![button.toolTip isEqual:tip]) button.toolTip=tip;
            if (count!=[button.chat[@"unread"] integerValue]) button.needsDisplay=YES;
        }
        button.accessibilityHelp=help;
        button.chat=chat;
    }
    for (MWPinButton *button in previous.allValues) {
        if (!isCollection(button.chat)) [button.avatar update:button.chat path:nil];
        [button removeFromSuperview];
    }
    _buttons=next;
    self.needsLayout=YES;
}
- (void)openPin:(MWPinButton *)button {
    if (button.superview==self && _openChat) _openChat(button.chat[@"id"]);
}
- (void)updateAvatarForChatID:(NSString *)jid path:(NSString *)path {
    for (MWPinButton *button in _buttons)
        if ([button.chat[@"id"] isEqual:jid] && !isCollection(button.chat))
            [button.avatar update:button.chat path:path];
}
- (NSMenu *)menuForEvent:(NSEvent *)event {
    NSPoint p=[self convertPoint:event.locationInWindow fromView:nil];
    for (MWPinButton *button in _buttons)
        if (NSPointInRect(p,button.frame)) return [button menuForEvent:event];
    return nil;
}
- (BOOL)moveFrom:(MWPinButton *)button key:(unichar)key {
    NSInteger index=[_buttons indexOfObjectIdenticalTo:button], target=index;
    if (index==NSNotFound) return NO;
    if (key==NSUpArrowFunctionKey) target-=Columns;
    else if (key==NSDownArrowFunctionKey) target+=Columns;
    else if (key==NSLeftArrowFunctionKey || key==NSRightArrowFunctionKey) {
        target+=((key==NSRightArrowFunctionKey)!=MWRightToLeft())?1:-1;
        if (index/Columns!=target/Columns) return NO;
    } else return NO;
    if (target<0 || target>=(NSInteger)_buttons.count) return NO;
    MWPinButton *next=_buttons[target];
    [next scrollRectToVisible:next.bounds];
    return [self.window makeFirstResponder:next];
}
static CGFloat diameter(CGFloat width) {
    CGFloat column=floor((width-2*Margin-(Columns-1)*Gap)/Columns);
    return MAX(0,MIN(64,column-10));
}
// Measure each label at the actual rounded column width. Only rows with a
// wrapped name grow taller. All first baselines remain aligned in each row.
- (CGFloat)layoutForWidth:(CGFloat)width apply:(BOOL)apply {
    if (!_buttons.count) return 0;
    CGFloat d=diameter(width), y=Inset;
    CGFloat step=MAX(0,(width-2*Margin+Gap)/Columns);
    BOOL rtl=MWRightToLeft();
    for (NSUInteger start=0;start<_buttons.count;start+=Columns) {
        NSUInteger count=MIN(Columns,_buttons.count-start);
        CGFloat rowLabelHeight=_labelHeight;
        NSRect cells[Columns];
        for (NSUInteger i=0;i<count;i++) {
            NSUInteger col=rtl ? Columns-1-i : i;
            CGFloat x=Margin+round(col*step), w=MAX(0,round((col+1)*step)-round(col*step)-Gap);
            cells[i]=NSMakeRect(x,y,w,0);
            CGFloat h=[_buttons[start+i] labelHeightForWidth:w-2*LabelInset];
            rowLabelHeight=MAX(rowLabelHeight,h);
        }
        CGFloat height=d+rowLabelHeight+2*Inset+4;
        if (apply) for (NSUInteger i=0;i<count;i++) {
            MWPinButton *button=_buttons[start+i];
            CGFloat w=NSWidth(cells[i]);
            cells[i].size.height=height;
            button.frame=cells[i];
            button.avatar.frame=NSMakeRect(round((w-d)/2),Inset,d,d);
            button.label.frame=NSMakeRect(LabelInset,Inset+d+4,MAX(0,w-2*LabelInset),
                                          MAX(_labelHeight,button.measuredLabel.height));
        }
        y+=height+Gap;
    }
    return y-Gap+Inset;
}
- (CGFloat)heightForWidth:(CGFloat)width { return [self layoutForWidth:width apply:NO]; }
- (void)layout {
    [super layout];
    [self layoutForWidth:NSWidth(self.bounds) apply:YES];
}
@end
