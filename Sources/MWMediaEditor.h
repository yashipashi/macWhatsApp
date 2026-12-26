#import <Cocoa/Cocoa.h>

// Coordinates use top-left origins. Crop lives in the turned picture, marks
// live in the unturned source so that re-opening never flattens past edits.
typedef NS_ENUM(NSInteger, MWPictureTool) {
    MWCrop, MWPen, MWHighlighter, MWArrow, MWRectangle, MWPixelate
};
@interface MWPictureEdit : NSObject <NSCopying>
- (instancetype)initWithData:(NSData *)data sticker:(BOOL)sticker;
@property (readonly) NSSize sourceSize, displayedSize;
@property (readonly) NSInteger turns;
@property (readonly) BOOL canUndo, canRedo, sticker;
@property (nonatomic) NSRect crop;
- (void)resizeSquare:(CGFloat)side;
- (void)turnClockwise:(BOOL)right;
- (void)reset;
- (void)begin:(MWPictureTool)tool at:(NSPoint)point ink:(NSInteger)ink weight:(NSInteger)weight;
- (void)extend:(NSPoint)point step:(CGFloat)step;
- (void)finish;
- (void)undo;
- (void)redo;
- (NSData *)PNG;
- (void)discardPreview;
@end

enum { MWStickerFavorite = 503 };
@interface MWMediaEditor : NSObject
- (instancetype)initWithEdit:(MWPictureEdit *)edit recipient:(NSString *)recipient;
@property (readonly) NSWindow *window;
@property (readonly) NSDictionary *stickerFields;
- (NSModalResponse)run:(NSString *)warning;
@end
NSArray<NSString *> *MWStickerEmojis(NSString *text);
// Search is local to one account's most recent Stickers event.
NSArray<NSString *> *MWStickerSearch(NSDictionary *library, NSString *query);
