#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT const NSUInteger MWVoiceUploadLimit;

// Sanitized limits in NSError.userInfo. Never expose the server's error body.
static NSString *const MWVoicePause = @"MWVoicePause";
static NSString *const MWVoiceRetryAfter = @"MWVoiceRetryAfter";

// Starts one request. Completion runs asynchronously on the main queue, even
// if local validation fails and no task is created. Cancel via the returned task.
FOUNDATION_EXPORT NSURLSessionDataTask * _Nullable MWTranscribeVoice(
    NSData *ogg, NSString *apiKey,
    void (^completion)(NSString * _Nullable text, NSError * _Nullable error));

NS_ASSUME_NONNULL_END
