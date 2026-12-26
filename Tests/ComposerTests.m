// Synthetic pasteboard only. Never read or write a user's clipboard.
#import "MWViews.h"
#include <assert.h>
#include <unistd.h>

@interface MWInput (EditingTests)
- (void)mwFormat:(NSMenuItem *)sender;
- (BOOL)mwPasteFrom:(NSPasteboard *)source plain:(BOOL)plain;
@end

@interface MWClipboardFixture : NSObject
@property NSArray *files;
@property NSString *text;
@property NSData *image;
@property NSUInteger mediaReads;
@end
@implementation MWClipboardFixture
- (NSArray *)readObjectsForClasses:(NSArray *)classes options:(NSDictionary *)options {
    _mediaReads++;
    return _files;
}
- (NSPasteboardType)availableTypeFromArray:(NSArray *)types {
    _mediaReads++;
    return _image ? NSPasteboardTypePNG : nil;
}
- (NSData *)dataForType:(NSPasteboardType)type { _mediaReads++; return _image; }
- (NSString *)stringForType:(NSPasteboardType)type { return [type isEqual:NSPasteboardTypeString] ? _text : nil; }
@end

static void checkFormat(MWInput *view, NSString *marker, NSString *text, NSRange input, NSString *expected, NSString *selected) {
    view.string=text;
    view.selectedRange=input;
    NSMenuItem *item=[NSMenuItem new];
    item.representedObject=marker;
    [view mwFormat:item];
    assert([view.string isEqual:expected]);
    assert([[view.string substringWithRange:view.selectedRange] isEqual:selected]);
}
static CGFloat glyphX(MWInput *view, NSUInteger index) {
    NSLayoutManager *lm=view.layoutManager;
    [lm ensureLayoutForTextContainer:view.textContainer];
    NSUInteger glyph=[lm glyphIndexForCharacterAtIndex:index];
    NSRect frame=[lm boundingRectForGlyphRange:NSMakeRange(glyph,1) inTextContainer:view.textContainer];
    return NSMidX(frame);
}
static void testLogs(MWInput *view, MWClipboardFixture *board) {
    view.string=@"";
    board.text=@"[10:12, 10/14/2023] נועה: מחר?\n[9:03, 2/8/2026] אבי: 🙂 (👍 דנה)\nEnglish\nעוד שורה";
    assert([view mwPasteFrom:(id)board plain:YES]);
    assert([view.string isEqual:board.text]);
    for (NSUInteger pass=0; pass<2; pass++) {
        for (NSString *start in @[@"[10:",@"[9:"]) {
            NSUInteger offset=[view.string rangeOfString:start].location;
            NSRange row=[view.string paragraphRangeForRange:NSMakeRange(offset,0)];
            NSUInteger end=[view.string rangeOfString:@"]" options:0 range:row].location;
            CGFloat x=glyphX(view,offset);
            for (NSUInteger i=offset+1;i<=end;i++) {
                CGFloat next=glyphX(view,i);
                if (x>=next) fprintf(stderr,"Bad timestamp glyph %lu: %.1f vs %.1f\n",i,x,next);
                assert(x<next);
                x=next;
            }
            assert(x>NSWidth(view.bounds)-24 && glyphX(view,end+2)<glyphX(view,offset));
        }
        assert(glyphX(view,[view.string rangeOfString:@"English"].location)<20);
        assert(glyphX(view,[view.string rangeOfString:@"עוד"].location)>NSWidth(view.bounds)-24);
        view.string=board.text; // draft restore
    }
    [view insertText:@"A" replacementRange:NSMakeRange(0,0)];
    assert(glyphX(view,0)<20);
    [view.undoManager undo];
    assert([view.string isEqual:board.text] && glyphX(view,18)>NSWidth(view.bounds)-24);
    puts("PASS Hebrew log glyph positions, LTR timestamps, mixed paragraphs, draft restore and undo");
}
int main(void) {
    @autoreleasepool {
        [NSApplication.sharedApplication setActivationPolicy:NSApplicationActivationPolicyProhibited];
        MWInput *view=[[MWInput alloc] initWithFrame:NSMakeRect(0,0,420,120)];
        view.richText=NO; view.editable=YES; view.allowsUndo=YES;
        __block BOOL submitted=NO;
        view.submit=^{submitted=YES;};
        checkFormat(view,@"*",@"say hello there",NSMakeRange(3,7),@"say *hello* there",@"hello");
        checkFormat(view,@"_",@"one \n\n  two é\n",NSMakeRange(0,14),@"_one_ \n\n  _two é_\n",@"one_ \n\n  _two é");
        checkFormat(view,@"~",@"👋 a\nb 👋",NSMakeRange(3,3),@"👋 ~a~\n~b~ 👋",@"a~\n~b");
        checkFormat(view,@"\x60\x60\x60",@" a\nb ",NSMakeRange(0,5),@" \x60\x60\x60" @"a\nb\x60\x60\x60 ",@"a\nb");
        checkFormat(view,@"> ",@"one\nשני\nthree",NSMakeRange(2,4),@"> one\n> שני\nthree",@"one\n> שני");
        checkFormat(view,@"*",@"a  \n b",NSMakeRange(1,4),@"a  \n b",@"  \n ");
        checkFormat(view,@"*",@"draft",NSMakeRange(3,0),@"draft",@"");
        MWClipboardFixture *board=[MWClipboardFixture new];
        testLogs(view,board);
        view.string=@"Hi 🙂!";
        view.selectedRange=NSMakeRange(3,2);
        board.text=@"hello\r\nשלום\r👋";
        assert([view mwPasteFrom:(id)board plain:NO]);
        assert([view.string isEqual:@"Hi hello\nשלום\n👋!"]);
        [view.undoManager undo]; assert([view.string isEqual:@"Hi 🙂!"]);
        [view.undoManager redo]; assert([view.string isEqual:@"Hi hello\nשלום\n👋!"]);
        view.string=@"caption";
        assert(!view.undoManager.canUndo);
        __block NSArray<NSURL *> *attached=nil;
        view.attach=^(NSArray *files){ attached=files; };
        board.text=@"https://example.invalid/picture";
        board.files=@[[NSURL fileURLWithPath:@"/synthetic/document.pdf"]];
        NSBitmapImageRep *pixel=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:1 pixelsHigh:1 bitsPerSample:8 samplesPerPixel:3 hasAlpha:NO isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
        memset(pixel.bitmapData,0,pixel.bytesPerRow);
        board.image=[pixel representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        assert([view mwPasteFrom:(id)board plain:NO]);
        assert([attached isEqual:board.files] && board.mediaReads==1 && [view.string isEqual:@"caption"]);
        board.files=nil; attached=nil;
        assert([view mwPasteFrom:(id)board plain:NO]);
        assert(attached.count==1 && [attached.firstObject.pathExtension isEqual:@"png"] && [view.string isEqual:@"caption"]);
        assert(unlink(attached.firstObject.fileSystemRepresentation)==0);
        board.mediaReads=0; attached=nil; view.selectedRange=NSMakeRange(0,view.string.length);
        assert([view mwPasteFrom:(id)board plain:YES]);
        assert([view.string isEqual:board.text] && !attached && !board.mediaReads);
        view.string=@"A🙂B"; view.selectedRange=NSMakeRange(3,0);
        [view keyDown:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:NSEventModifierFlagShift
            timestamp:0 windowNumber:0 context:nil characters:@"\r" charactersIgnoringModifiers:@"\r" isARepeat:NO keyCode:36]];
        assert([view.string isEqual:@"A🙂\nB"]);
        [view keyDown:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
            timestamp:0 windowNumber:0 context:nil characters:@"\r" charactersIgnoringModifiers:@"\r" isARepeat:YES keyCode:36]];
        view.editable=NO;
        assert(![view mwPasteFrom:(id)board plain:NO] && !board.mediaReads);
        assert(!submitted);
        puts("PASS Unicode, multiline formatting, quote, undo isolation, file and image priority, plain paste, no automatic send");
    }
}
