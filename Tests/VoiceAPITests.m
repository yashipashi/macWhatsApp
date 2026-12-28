// Synthetic requests and responses only. No account, real token or network.
#import "../Sources/MWVoiceAPI.m"
#include <assert.h>

static NSData *utf8(NSString *s) { return [s dataUsingEncoding:NSUTF8StringEncoding]; }

static void checkLimits(NSURL *url) {
    NSHTTPURLResponse *response=[[NSHTTPURLResponse alloc] initWithURL:url statusCode:429
        HTTPVersion:nil headerFields:@{@"Retry-After":@"8"}];
    NSError *(^failure)(NSData *)=^NSError *(NSData *body) {
        NSError *error=nil;
        assert(!MWVoiceResult(body,response,nil,&error) && error.code==429);
        assert(error.localizedDescription.length && ![error.localizedDescription containsString:@"private"]);
        assert(![error.userInfo.description containsString:@"private"]);
        return error;
    };
    NSError *(^limit)(NSString *,NSString *)=^NSError *(NSString *code, NSString *type) {
        NSDictionary *fields=@{@"code":code ?: NSNull.null, @"type":type, @"message":@"private text sk-private-token"};
        return failure([NSJSONSerialization dataWithJSONObject:@{@"error":fields} options:0 error:NULL]);
    };
    NSDictionary *hard=@{@"credit_balance_exhausted":@"credit", @"organization_spend_limit_exceeded":@"organization",
        @"project_spend_limit_exceeded":@"project", @"api_key_spend_limit_exceeded":@"API key",
        @"organization_usage_limit_exceeded":@"usage", @"insufficient_quota":@"quota"};
    NSMutableSet *reasons=[NSMutableSet set];
    for (NSString *code in hard) {
        NSError *error=limit(code,@"rate_limit_error");
        assert([error.userInfo[@"MWVoicePause"] boolValue]);
        assert([error.localizedDescription localizedCaseInsensitiveContainsString:hard[code]]);
        [reasons addObject:error.localizedDescription];
    }
    assert(reasons.count==hard.count);
    NSError *quota=limit(nil,@"insufficient_quota");
    assert([quota.userInfo[@"MWVoicePause"] boolValue] && [quota.localizedDescription localizedCaseInsensitiveContainsString:@"quota"]);
    for (NSError *error in @[limit(@"rate_limit_exceeded",@"insufficient_quota"),
                             limit(@"slow_down",@"rate_limit_error"),limit(nil,@"rate_limit_error")]) {
        assert(![error.userInfo[@"MWVoicePause"] boolValue] && [error.userInfo[@"MWVoiceRetryAfter"] doubleValue]==8);
        assert([error.localizedDescription localizedCaseInsensitiveContainsString:@"rate"]);
        [reasons addObject:error.localizedDescription];
    }
    NSString *unknown=limit(@"private_unknown_code",@"private_type").localizedDescription;
    assert(![reasons containsObject:unknown]);
    assert([failure(nil).localizedDescription containsString:@"429"]);
    assert([failure(utf8(@"{private")).localizedDescription containsString:@"429"]);
}

int main(void) {
    @autoreleasepool {
        NSData *ogg=[NSData dataWithContentsOfFile:@"Tests/Silence.ogg"];
        NSError *error=nil;
        NSURLRequest *request=MWVoiceRequest(ogg,@" test-key \n",&error);
        assert(request && !error && [request.HTTPMethod isEqual:@"POST"]);
        assert([request.URL.absoluteString isEqual:@"https://api.openai.com/v1/audio/transcriptions"]);
        assert([[request valueForHTTPHeaderField:@"Authorization"] isEqual:@"Bearer test-key"]);
        NSString *type=[request valueForHTTPHeaderField:@"Content-Type"];
        NSString *boundary=[[type componentsSeparatedByString:@"multipart/form-data; boundary="] lastObject];
        assert(boundary.length && ![type isEqual:boundary]);
        NSData *body=request.HTTPBody;
        NSRange payload=[body rangeOfData:ogg options:0 range:NSMakeRange(0,body.length)];
        assert(payload.location!=NSNotFound);
        NSString *prefix=[[NSString alloc] initWithData:[body subdataWithRange:NSMakeRange(0,payload.location)]
                                             encoding:NSUTF8StringEncoding];
        assert([prefix containsString:@"name=\"model\"\r\n\r\ngpt-transcribe\r\n"]);
        assert([prefix hasSuffix:@"name=\"file\"; filename=\"recording.ogg\"\r\nContent-Type: audio/ogg\r\n\r\n"]);
        assert([prefix componentsSeparatedByString:boundary].count==3);
        assert(![prefix containsString:@"test-key"] && ![prefix containsString:@"Silence"]);
        NSData *end=[body subdataWithRange:NSMakeRange(NSMaxRange(payload),body.length-NSMaxRange(payload))];
        assert([end isEqual:utf8([NSString stringWithFormat:@"\r\n--%@--\r\n",boundary])]);
        NSURLSessionConfiguration *config=MWVoiceConfiguration();
        assert(!config.URLCache && !config.HTTPCookieStorage && !config.HTTPShouldSetCookies && !config.URLCredentialStorage);
        NSHTTPURLResponse *(^response)(NSInteger)=^NSHTTPURLResponse *(NSInteger status) {
            return [[NSHTTPURLResponse alloc] initWithURL:request.URL statusCode:status HTTPVersion:nil headerFields:nil];
        };
        NSURLSession *session=[NSURLSession sessionWithConfiguration:config];
        NSURLSessionDataTask *suspended=[session dataTaskWithRequest:request];
        __block BOOL refused=NO;
        [[MWVoiceSessionDelegate new] URLSession:session task:suspended willPerformHTTPRedirection:response(307) newRequest:request
            completionHandler:^(NSURLRequest *next) { refused=!next; }];
        assert(refused);
        [session invalidateAndCancel];

        assert(!MWVoiceRequest(utf8(@"OggS OpusHead"),@"key",&error) && error.code==415);
        NSMutableData *other=ogg.mutableCopy;
        [other replaceBytesInRange:NSMakeRange(28,8) withBytes:"NotVoice"];
        assert(!MWVoiceRequest(other,@"key",&error) && error.code==415);
        assert(!MWVoiceRequest([NSMutableData dataWithLength:MWVoiceUploadLimit+1],@"key",&error) && error.code==413);
        assert(!MWVoiceRequest(ogg,@"key\r\nX: other",&error) && error.code==401);
        __block BOOL completed=NO;
        NSURLSessionDataTask *task=MWTranscribeVoice(ogg,@"",^(NSString *text, NSError *failure) {
            assert(NSThread.isMainThread && !text && failure.code==401);
            completed=YES;
        });
        assert(!task && !completed);
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        assert(completed);

        error=nil;
        assert([MWVoiceResult(utf8(@"{\"text\":\" שלום\\nworld \"}"),response(200),nil,&error) isEqual:@"שלום\nworld"] && !error);
        for (NSString *bad in @[@"{\"text\":\", , , ,\"}", @"{\"text\":\"—… ! ʼ\"}", @"", @"[]", @"{}", @"{\"text\":null}", @"{\"text\":\" \"}"]) {
            assert(!MWVoiceResult(utf8(bad),response(200),nil,&error) && error);
        }
        for (NSNumber *code in @[@307,@401,@403,@413,@429,@500]) {
            assert(!MWVoiceResult(utf8(@"{\"text\":\"private\"}"),response(code.integerValue),nil,&error));
            assert(error.code==code.integerValue && ![error.localizedDescription containsString:@"private"]);
        }
        checkLimits(request.URL);
        NSError *cancelled=[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled
                                           userInfo:@{NSLocalizedDescriptionKey:@"private"}];
        assert(!MWVoiceResult(nil,nil,cancelled,&error) && error.code==NSURLErrorCancelled);
        assert(![error.localizedDescription containsString:@"private"]);
        puts("PASS private voice upload format, redirect refusal, local validation and simulated transcription responses");
    }
    return 0;
}
