#import "MWMediaEditor.h"

#define Check(...) do { if (!(__VA_ARGS__)) { fprintf(stderr,"Editor failed at %d: %s\n",__LINE__,#__VA_ARGS__); exit(1); } } while(0)

static NSData *source(void) {
    NSBitmapImageRep *rep=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:128 pixelsHigh:96
        bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:32];
    for (NSInteger y=0;y<96;y++) for (NSInteger x=0;x<128;x++) {
        NSUInteger rgba[4]={220,220,220,255};
        if (x<8 && y<8) { rgba[0]=255; rgba[1]=rgba[2]=0; }
        if (x>=120 && y>=88) { rgba[0]=rgba[1]=0; rgba[2]=255; }
        if (x<8 && y>=88) memset(rgba,0,sizeof(rgba));
        if (x>=16 && x<24 && y>=16 && y<24) rgba[0]=rgba[1]=rgba[2]=((x+y)%2)*255;
        [rep setPixel:rgba atX:x y:y];
    }
    return [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
}
static NSBitmapImageRep *render(MWPictureEdit *edit) {
    NSBitmapImageRep *rep=[NSBitmapImageRep imageRepWithData:edit.PNG];
    Check(rep && rep.pixelsWide==NSWidth(edit.crop) && rep.pixelsHigh==NSHeight(edit.crop));
    return rep;
}
static NSUInteger channel(NSBitmapImageRep *rep, NSInteger x, NSInteger y, int i) {
    NSUInteger channels[5]={0}; [rep getPixel:channels atX:x y:y]; return channels[i];
}
static void stroke(MWPictureEdit *e, MWPictureTool tool, NSPoint from, NSPoint to) {
    [e begin:tool at:from ink:0 weight:1];
    [e extend:to step:1];
    [e finish];
}
static void picture(void) {
    NSData *data=source();
    Check(![[MWPictureEdit alloc] initWithData:[NSData data] sticker:NO]);
    Check(![[MWPictureEdit alloc] initWithData:[@"invalid" dataUsingEncoding:NSUTF8StringEncoding] sticker:NO]);
    MWPictureEdit *edit=[[MWPictureEdit alloc] initWithData:data sticker:NO];
    Check(NSEqualSizes(edit.displayedSize,NSMakeSize(128,96)));
    NSBitmapImageRep *r=render(edit);
    Check(channel(r,2,2,0)>250 && channel(r,2,2,2)<10 && channel(r,3,93,3)==0);
    Check(channel(r,122,90,2)>250 && channel(r,122,90,0)<10);
    Check(!edit.canUndo && !edit.canRedo);
    stroke(edit,MWPen,NSMakePoint(20,30),NSMakePoint(72,30));
    Check(edit.canUndo && channel(render(edit),50,30,1)<75);
    [edit undo]; Check(edit.canRedo && channel(render(edit),50,30,1)>190);
    [edit redo]; Check(!edit.canRedo && channel(render(edit),50,30,1)<75);
    stroke(edit,MWHighlighter,NSMakePoint(10,40),NSMakePoint(88,40));
    NSUInteger green=channel(render(edit),40,40,1);
    Check(green>95 && green<188);
    stroke(edit,MWArrow,NSMakePoint(30,60),NSMakePoint(90,60));
    Check(channel(render(edit),70,60,1)<75);
    stroke(edit,MWRectangle,NSMakePoint(88,8),NSMakePoint(110,20));
    Check(channel(render(edit),90,8,1)<75 && channel(render(edit),90,12,1)>190);
    stroke(edit,MWPixelate,NSMakePoint(22,22),NSMakePoint(18,18));
    r=render(edit);
    // A tiny reversed drag expands to whole eight-pixel cells.
    for (int y=16;y<24;y++) for (int x=16;x<24;x++) {
        Check(channel(r,x,y,1)>=125 && channel(r,x,y,1)<=130);
    }
    Check(channel(r,24,24,1)>190);
    [edit turnClockwise:YES];
    Check(NSEqualSizes(edit.displayedSize,NSMakeSize(96,128)));
    r=render(edit);
    Check(channel(r,93,2,0)>250 && channel(r,93,2,1)<10);
    Check(channel(r,2,2,3)==0 && channel(r,65,40,1)<75);
    Check(channel(r,75,20,1)>=125 && channel(r,75,20,1)<=130);
    stroke(edit,MWPen,NSMakePoint(35,72),NSMakePoint(35,110));
    [edit turnClockwise:NO]; Check(channel(render(edit),100,60,1)<75);
    edit.crop=NSMakeRect(10,15,90,40);
    [edit turnClockwise:YES]; Check(NSEqualRects(edit.crop,NSMakeRect(41,10,40,90)));
    Check(channel(render(edit),24,30,1)<75);
    [edit turnClockwise:NO]; Check(NSEqualRects(edit.crop,NSMakeRect(10,15,90,40)));
    [edit discardPreview];
    MWPictureEdit *copy=edit.copy;
    Check([edit.PNG isEqual:copy.PNG]);
    [copy reset]; Check(copy.turns==0 && !copy.canUndo && !copy.canRedo && NSWidth(copy.crop)==128);
    Check(edit.canUndo && NSWidth(edit.crop)==90);
    [edit undo]; Check(edit.canRedo);
    stroke(edit,MWPen,NSMakePoint(50,45),NSMakePoint(50,45));
    Check(!edit.canRedo && channel(render(edit),40,30,1)<130);
    [edit reset];
    for (int i=0;i<4;i++) [edit turnClockwise:NO];
    Check([edit.PNG isEqual:copy.PNG] && [data isEqual:source()]);
    puts("PASS six picture tools, color sampling, rotation, re-edit, reset, crop, alpha, undo/redo");
}
static void sticker(void) {
    MWPictureEdit *e=[[MWPictureEdit alloc] initWithData:source() sticker:YES];
    Check(NSEqualRects(e.crop,NSMakeRect(16,0,96,96)));
    [e resizeSquare:48]; Check(NSEqualRects(e.crop,NSMakeRect(40,24,48,48)));
    e.crop=NSOffsetRect(e.crop,-800,500);
    Check(NSEqualRects(e.crop,NSMakeRect(0,48,48,48)));
    [e turnClockwise:YES]; Check(!e.turns);
    [e resizeSquare:200]; Check(NSEqualRects(e.crop,NSMakeRect(0,0,96,96)));
    Check([MWStickerEmojis(@"😂 lol 😂🐸 ❤️ אב 👍🏽 🇮🇱 👨‍👩‍👦 12") isEqual:@[@"😂",@"🐸",@"❤️",@"👍🏽",@"🇮🇱",@"👨‍👩‍👦"]]);
    NSDictionary *shelf=@{@"favorites":@[@"joy"],@"recent":@[@"frog",@"joy"],@"received":@[@"cat"],
        @"packs":@[@{@"name":@"Café",@"stickers":@[@"duck",@"coffee"]}],
        @"emojis":@{@"joy":@[@"😂"],@"frog":@[@"🐸"],@"duck":@[@"🦆",@"😂"],@"cat":@[@"🐱",@"❤️"]}};
    Check([MWStickerSearch(shelf,@"laugh") isEqual:@[@"joy",@"duck"]]);
    Check([MWStickerSearch(shelf,@"duck laugh") isEqual:@[@"duck"]]);
    Check([MWStickerSearch(shelf,@"😂🦆") isEqual:@[@"duck"]]);
    Check([MWStickerSearch(shelf,@"CAFE") isEqual:@[@"duck",@"coffee"]]);
    Check([MWStickerSearch(shelf,@"❤") isEqual:@[@"cat"]]);
    Check(!MWStickerSearch(shelf,@"   ").count && !MWStickerSearch(shelf,@"unknown").count);
    puts("PASS sticker sizing, clamping, compound emoji, duplicate filtering and sticker search");
}
static void editorWindow(BOOL sticker) {
    MWPictureEdit *edit=[[MWPictureEdit alloc] initWithData:source() sticker:sticker];
    MWMediaEditor *ui=[[MWMediaEditor alloc] initWithEdit:edit recipient:@"Test"];
    Check(ui.window && !ui.window.visible);
    if (sticker) {
        NSDictionary *fields=ui.stickerFields;
        Check([fields[@"crop"] isEqual:@{@"x":@16,@"y":@0,@"side":@96}]);
        Check([fields[@"transparent"] isEqual:@YES] && ![fields[@"emojis"] count]);
    }
    [ui.window setContentSize:NSMakeSize(700,420)];
    NSView *view=ui.window.contentView;
    [view layoutSubtreeIfNeeded];
    NSUInteger stacks=0;
    for (NSView *v in view.subviews) if ([v isKindOfClass:NSStackView.class]) {
        stacks++;
        Check(NSWidth(v.frame)>240 && NSHeight(v.frame)>10 && NSContainsRect(view.bounds,v.frame));
        for (NSView *item in [(NSStackView *)v arrangedSubviews]) Check(NSWidth(item.frame)>12);
    }
    Check(stacks==2);
    NSView *canvas=view.subviews.firstObject;
    Check(NSEqualRects(canvas.frame,NSMakeRect(0,56,700,308)));
    NSPoint center=NSMakePoint(NSMidX(canvas.bounds),NSMidY(canvas.bounds));
    NSPoint from=[canvas convertPoint:center toView:nil];
    NSPoint to=NSMakePoint(from.x+30,from.y-30);
    NSInteger window=ui.window.windowNumber;
    NSEvent *(^mouse)(NSEventType,NSPoint)=^NSEvent *(NSEventType type,NSPoint point) {
        return [NSEvent mouseEventWithType:type location:point modifierFlags:0 timestamp:0 windowNumber:window
                                  context:nil eventNumber:1 clickCount:1 pressure:1];
    };
    [canvas mouseDown:mouse(NSEventTypeLeftMouseDown,from)];
    [canvas mouseDragged:mouse(NSEventTypeLeftMouseDragged,to)];
    [canvas mouseUp:mouse(NSEventTypeLeftMouseUp,to)];
    if (sticker) Check(NSMinX(edit.crop)>16 && NSMinY(edit.crop)==0);
    else {
        Check(edit.canUndo && channel(render(edit),65,49,1)<95);
        NSEvent *key=[NSEvent keyEventWithType:NSEventTypeKeyDown location:from modifierFlags:NSEventModifierFlagCommand
                                   timestamp:0 windowNumber:window context:nil characters:@"z" charactersIgnoringModifiers:@"z" isARepeat:NO keyCode:6];
        Check([ui.window performKeyEquivalent:key] && !edit.canUndo && edit.canRedo);
    }
    NSBitmapImageRep *rep=[view bitmapImageRepForCachingDisplayInRect:view.bounds];
    [view cacheDisplayInRect:view.bounds toBitmapImageRep:rep];
    Check(rep && rep.pixelsWide>=700);
    if (NSProcessInfo.processInfo.environment[@"MW_TEST_IMAGES"]) {
        NSData *image=[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        Check([image writeToFile:sticker?@"build/StickerEditor.png":@"build/PhotoEditor.png" atomically:YES]);
    }
}
int main(void) {
    @autoreleasepool {
        [NSApplication.sharedApplication setActivationPolicy:NSApplicationActivationPolicyProhibited];
        picture(); sticker();
        editorWindow(NO); editorWindow(YES);
        puts("PASS offscreen photo and sticker controls, layout and worker fields");
    }
    return 0;
}
