#import <Foundation/Foundation.h>

// Merge raw rows before expanding Apple attachments. An entire multipart
// message must advance the database cursor exactly once.
NSArray<NSDictionary *> *MWMergeTimeline(NSArray *whatsapp, NSArray *apple, long long since);
NSArray<NSDictionary *> *MWExpandTimeline(NSArray *ordered);

// Keep both cursors in their own databases. Never insert a Messages row into
// MWStore, which also serves WhatsApp commands, receipts, search and export.
@interface MWTimeline : NSObject
@property (nonatomic, copy, readonly) NSArray<NSDictionary *> *apple;
@property (nonatomic, readonly) BOOL more;
- (void)setPage:(NSArray<NSDictionary *> *)rows older:(BOOL)older more:(BOOL)more;
- (BOOL)needsApplePageBefore:(NSDictionary *)oldestWhatsApp complete:(BOOL)complete;
- (NSArray<NSDictionary *> *)interleave:(NSArray<NSDictionary *> *)whatsapp complete:(BOOL)complete;
@end
