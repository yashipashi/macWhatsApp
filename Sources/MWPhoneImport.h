#import <Foundation/Foundation.h>
@class MWPhoneBackup, MWPhoneChats;

// A private, immutable snapshot and its plan live only for one import.
// All methods except cancel run on the serial import queue.
FOUNDATION_EXPORT NSErrorDomain const MWPhoneImportDomain;
enum { MWPhonePrivacyPending = 2 };
@interface MWPhoneImport : NSObject
- (instancetype)initWithAccount:(NSString *)account archive:(NSDictionary *(^)(NSDictionary *))archive;
// Set before inspecting a selective USB snapshot. Each pass gets an independent
// plan, including its own recheck of account, permissions and wireless history.
@property (nonatomic) BOOL selectiveUSB;
- (MWPhoneImport *)freshPlan;
@property (readonly) NSArray<NSString *> *missingFileIDs;
// Total requested payload bytes. Zero with a nonempty list means unknown size.
@property (readonly) unsigned long long missingBytes;
// Peak extra space while committing, after recycling eligible staged USB files.
@property (readonly) unsigned long long additionalBytes;
@property (readonly) NSUInteger messages, attachments, unavailable, scanned, imported, copied;
@property (readonly) unsigned long long estimatedBytes, mediaBytes;
@property (readonly) BOOL verified;
// Inspection visits rows from the source. Its total includes unsupported rows.
@property (copy) void (^progress)(NSUInteger scanned, NSUInteger total);
// Import visits the unique selected rows, including attachment-only repairs.
// Processed counts acknowledged rows. Imported and copied count actual saves.
// Finishing marks the successful end of the scan, before the archive refresh.
@property (copy) void (^commitProgress)(NSUInteger processed, NSUInteger total,
                                       NSUInteger imported, NSUInteger copied, BOOL finishing);
- (BOOL)inspect:(MWPhoneBackup *)backup error:(NSError **)error;
- (BOOL)commit:(NSError **)error;
- (void)cancel;
- (void)close;
@end

unsigned long long MWImportFreeBytes(void);
BOOL MWImportHasRoom(unsigned long long available, unsigned long long bytes);
