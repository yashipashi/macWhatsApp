#import "MWVoiceText.h"
#import "MWVoiceAPI.h"

const NSUInteger MWVoiceUploadLimit = 25000000;

// Never forward an underlying networking error, request headers or an API
// response body to the UI. They can contain credentials or private content.
static NSError *MWVoiceError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:@"org.macWhatsApp.VoiceAPI" code:code
                          userInfo:@{NSLocalizedDescriptionKey:message}];
}

// The first Ogg page must contain the Opus identification packet alone.
// A name ending in .ogg isn't sufficient evidence to send a local file.
static BOOL MWVoiceHasOpusHeader(NSData *data) {
    const uint8_t *bytes=data.bytes;
    return data.length>=47 && !memcmp(bytes,"OggS",4) && bytes[4]==0 && bytes[5]==2 &&
           bytes[26]==1 && bytes[27]>=19 && bytes[27]<255 && data.length>=28u+bytes[27] &&
           !memcmp(bytes+28,"OpusHead",8) && bytes[36]==1 && bytes[37]>0;
}

static NSURLRequest *MWVoiceRequest(NSData *ogg, NSString *key, NSError **error) {
    if (ogg.length>MWVoiceUploadLimit) {
        *error=MWVoiceError(413,@"Voice notes over 25 MB can’t be transcribed.");
        return nil;
    }
    if (!MWVoiceHasOpusHeader(ogg)) {
        *error=MWVoiceError(415,@"This voice note isn’t in Ogg/Opus format.");
        return nil;
    }
    key=[key stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!key.length || ![key canBeConvertedToEncoding:NSASCIIStringEncoding] ||
        [key rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location!=NSNotFound ||
        [key containsString:@" "]) {
        *error=MWVoiceError(401,@"Check your OpenAI API key in Settings.");
        return nil;
    }
    NSString *boundary=NSUUID.UUID.UUIDString;
    NSString *prefix=[NSString stringWithFormat:
        @"--%@\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\ngpt-transcribe\r\n"
         "--%@\r\nContent-Disposition: form-data; name=\"file\"; filename=\"recording.ogg\"\r\n"
         "Content-Type: audio/ogg\r\n\r\n",boundary,boundary];
    NSMutableData *body=[[prefix dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    [body appendData:ogg];
    NSString *suffix=[NSString stringWithFormat:@"\r\n--%@--\r\n",boundary];
    [body appendData:[suffix dataUsingEncoding:NSUTF8StringEncoding]];

    NSURL *endpoint=[NSURL URLWithString:@"https://api.openai.com/v1/audio/transcriptions"];
    NSMutableURLRequest *request=[NSMutableURLRequest requestWithURL:endpoint];
    request.HTTPMethod=@"POST";
    [request setValue:[@"Bearer " stringByAppendingString:key] forHTTPHeaderField:@"Authorization"];
    [request setValue:[@"multipart/form-data; boundary=" stringByAppendingString:boundary] forHTTPHeaderField:@"Content-Type"];
    request.HTTPBody=body;
    return request;
}

// Retry-After can contain seconds or an HTTP date. A bad header should
// never cause either rapid retries or an indefinite pause.
static NSTimeInterval MWVoiceDelay(NSHTTPURLResponse *response) {
    NSString *value=[[response valueForHTTPHeaderField:@"Retry-After"]
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!value.length || value.length>64) return 0;
    NSScanner *scanner=[NSScanner scannerWithString:value];
    scanner.locale=[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    double delay=0;
    if (![scanner scanDouble:&delay] || !scanner.isAtEnd) {
        NSDateFormatter *format=[NSDateFormatter new];
        format.locale=[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        format.timeZone=[NSTimeZone timeZoneForSecondsFromGMT:0];
        format.dateFormat=@"EEE, dd MMM yyyy HH:mm:ss 'GMT'";
        delay=[format dateFromString:value].timeIntervalSinceNow;
    }
    return isfinite(delay) && delay>0 && delay<=86400 ? ceil(delay) : 0;
}

static NSError *MWVoiceLimit(NSData *data, NSHTTPURLResponse *response) {
    id json=data.length && data.length<=65536 ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    id detail=[json isKindOfClass:NSDictionary.class] ? json[@"error"] : nil;
    if (![detail isKindOfClass:NSDictionary.class]) detail=nil;
    NSString *code=[detail[@"code"] isKindOfClass:NSString.class] ? detail[@"code"] : @"";
    NSString *type=[detail[@"type"] isKindOfClass:NSString.class] ? detail[@"type"] : @"";
    // The type can be insufficient_quota even when the code names a
    // specific spend limit. Only use recognized codes and local copy.
    NSDictionary *limits=@{
        @"credit_balance_exhausted":@"OpenAI API credits ran out. Check the billing balance for this key’s organization.",
        @"organization_spend_limit_exceeded":@"Your OpenAI organization reached its spending limit. Check the organization’s limits.",
        @"project_spend_limit_exceeded":@"This OpenAI project reached its spending limit. Check the project settings.",
        @"api_key_spend_limit_exceeded":@"This OpenAI API key reached its spending limit. Check the key’s settings.",
        @"organization_usage_limit_exceeded":@"Your OpenAI organization reached its usage limit. Check its approved usage limit.",
        @"insufficient_quota":@"OpenAI API quota unavailable. Check the credit balance and limits for this key’s project."
    };
    BOOL rate=[code isEqual:@"rate_limit_exceeded"] || [code isEqual:@"slow_down"];
    NSString *message=limits[code];
    if (!message && !rate && [type isEqual:@"insufficient_quota"]) message=limits[type];
    if (message) return [NSError errorWithDomain:@"org.macWhatsApp.VoiceAPI" code:429
        userInfo:@{NSLocalizedDescriptionKey:message, MWVoicePause:@YES}];

    NSTimeInterval delay=MWVoiceDelay(response);
    rate=rate || [type isEqual:@"rate_limit_error"] || [type isEqual:@"rate_limit_exceeded"];
    if (rate) {
        message=@"Temporary OpenAI rate limit. Wait a moment before retrying.";
    } else {
        message=@"OpenAI returned 429 without a recognized reason. Check API billing and limits before retrying.";
    }
    if (!delay) return MWVoiceError(429,message);
    NSString *time=[NSDateFormatter localizedStringFromDate:[NSDate dateWithTimeIntervalSinceNow:delay]
        dateStyle:NSDateFormatterNoStyle timeStyle:NSDateFormatterMediumStyle];
    NSString *limit=rate
        ? @"Temporary OpenAI rate limit." : @"OpenAI returned 429.";
    return [NSError errorWithDomain:@"org.macWhatsApp.VoiceAPI" code:429 userInfo:@{
        NSLocalizedDescriptionKey:[NSString stringWithFormat:@"%@ Retry after %@.",limit,time],
        MWVoiceRetryAfter:@(delay)}];
}

static NSString *MWVoiceResult(NSData *data, NSURLResponse *response, NSError *networkError, NSError **error) {
    if (networkError || ![response isKindOfClass:NSHTTPURLResponse.class]) {
        *error=MWVoiceError(networkError.code,networkError.code==NSURLErrorCancelled ?
            @"Transcription cancelled." : @"Couldn’t reach OpenAI. Try again later.");
        return nil;
    }
    NSInteger status=((NSHTTPURLResponse *)response).statusCode;
    if (status!=200) {
        NSString *reason=@"OpenAI couldn’t transcribe this voice note.";
        if (status==401 || status==403) reason=@"Check your OpenAI API key and its permissions in Settings.";
        if (status==429) {
            *error=MWVoiceLimit(data,(NSHTTPURLResponse *)response);
            return nil;
        }
        if (status==413) reason=@"This voice note is too large for OpenAI.";
        *error=MWVoiceError(status,reason);
        return nil;
    }
    id json=data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    id value=[json isKindOfClass:NSDictionary.class] ? json[@"text"] : nil;
    if (![value isKindOfClass:NSString.class]) {
        *error=MWVoiceError(0,@"OpenAI returned an unreadable transcription.");
        return nil;
    }
    NSString *text=[value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (MWVoiceHasWords(text)) return text;
    *error=MWVoiceError(0,@"OpenAI recognized no words in this voice note.");
    return nil;
}

@interface MWVoiceSessionDelegate : NSObject <NSURLSessionTaskDelegate>
@end
@implementation MWVoiceSessionDelegate
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
    completionHandler:(void (^)(NSURLRequest *))completionHandler {
    // A 307/308 could otherwise forward the entire voice note.
    completionHandler(nil);
}
@end

static NSURLSessionConfiguration *MWVoiceConfiguration(void) {
    NSURLSessionConfiguration *config=NSURLSessionConfiguration.ephemeralSessionConfiguration;
    config.URLCache=nil;
    config.HTTPCookieStorage=nil;
    config.HTTPShouldSetCookies=NO;
    config.URLCredentialStorage=nil;
    config.timeoutIntervalForResource=180;
    return config;
}

NSURLSessionDataTask *MWTranscribeVoice(NSData *ogg, NSString *apiKey,
                                       void (^completion)(NSString *, NSError *)) {
    NSError *invalid=nil;
    NSURLRequest *request=MWVoiceRequest(ogg,apiKey,&invalid);
    if (!request) {
        dispatch_async(dispatch_get_main_queue(),^{ completion(nil,invalid); });
        return nil;
    }
    NSURLSession *session=[NSURLSession sessionWithConfiguration:MWVoiceConfiguration()
                                                       delegate:[MWVoiceSessionDelegate new] delegateQueue:nil];
    NSURLSessionDataTask *task=[session dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *networkError) {
            NSError *error=nil;
            NSString *text=MWVoiceResult(data,response,networkError,&error);
            dispatch_async(dispatch_get_main_queue(),^{ completion(text,error); });
        }];
    [task resume];
    [session finishTasksAndInvalidate];
    return task;
}
