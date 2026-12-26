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
@end
