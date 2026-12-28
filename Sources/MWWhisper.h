#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
// Local inference only. Samples are mono 16 kHz float32, kept in memory.
NSString * _Nullable MWWhisperResolvedModel(NSString * _Nullable preferredPath);
BOOL MWWhisperInstalled(void);
NSArray<NSString *> *MWWhisperLanguages(void);

@interface MWWhisper : NSObject
- (nullable instancetype)initWithModel:(NSString *)path NS_SWIFT_NAME(init(model:));
- (nullable NSDictionary<NSString *,NSNumber *> *)probabilities:(NSData *)samples NS_SWIFT_NAME(probabilities(_:));
- (nullable NSString *)transcribe:(NSData *)samples language:(NSString *)language NS_SWIFT_NAME(transcribe(_:language:));
- (void)cancel;
@end
NS_ASSUME_NONNULL_END
