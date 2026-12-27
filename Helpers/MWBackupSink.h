#import <Foundation/Foundation.h>

// All reads and writes must consume exactly length bytes or return NO.
typedef BOOL (^MWBackupRead)(void *buffer, uint32_t length);
typedef BOOL (^MWBackupWrite)(const void *buffer, uint32_t length);

@interface MWBackupSink : NSObject
- (instancetype)initWithRoot:(NSURL *)session device:(NSString *)udid
                       limit:(uint64_t)limit extra:(NSArray<NSString *> *)extra;
- (BOOL)receiveFiles:(MWBackupRead)read;
- (NSDictionary *)sendFiles:(NSArray *)array write:(MWBackupWrite)write;
- (id)handleMessage:(NSArray *)array;
@property (readonly) BOOL outOfSpace;
@property (readonly) BOOL finished;
// The phone asked for actual bytes from a completed, filtered file.
@property (nonatomic, readonly) BOOL filteredReadback;
// Counts are local to one backup pass. Include discarded file data in the
// stream totals. Retained bytes track the current files, including partials.
@property (nonatomic, readonly) uint64_t payloadBytes, completedFiles, retainedBytes;
@end
