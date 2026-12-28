#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
// Objective-C surface of MWAppleSpeech.swift. All calls and callbacks are
// on the main queue. Only a validated snapshot of a voice note crosses it.
@interface MWAppleSpeech : NSObject
+ (void)locales:(void (^)(NSArray<NSString *> *identifiers))completion;
// contextLanguage is only a language tag. The conversation text stays in the caller.
+ (instancetype)transcribe:(NSData *)audio locale:(NSString *)locale
    contextLanguage:(NSString * _Nullable)contextLanguage useWhisper:(BOOL)useWhisper
    modelPath:(NSString * _Nullable)modelPath allowDownload:(BOOL)allowDownload
    tryOtherLanguages:(BOOL)tryOtherLanguages
    completion:(void (^)(NSString * _Nullable text, NSString * _Nullable problem, NSString * _Nullable recognizedLocale))completion;
- (void)cancel;
@end
NS_ASSUME_NONNULL_END
