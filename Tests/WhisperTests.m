// Integration with the actual local model. The caller provides public or
// synthetic mono Float32 16 kHz speech fixtures, never account data.
#import "MWWhisper.h"
#include <assert.h>

static void checkRecording(NSString *model, NSString *file, NSString *language, NSString *word) {
    @autoreleasepool {
        MWWhisper *engine=[[MWWhisper alloc] initWithModel:model];
        assert(engine);
        NSData *pcm=[NSData dataWithContentsOfFile:file];
        assert(pcm.length);
        NSData *silence=[NSMutableData dataWithLength:16000*sizeof(float)];
        assert(![engine probabilities:silence]);
        assert(![engine transcribe:silence language:language]);
        assert(![engine probabilities:[pcm subdataWithRange:NSMakeRange(0,101)]]);
        assert(![engine transcribe:pcm language:@"unknown"]);

        NSDictionary<NSString *,NSNumber *> *scores=[engine probabilities:pcm];
        assert(scores.count>=99 && scores[@"he"] && scores[@"en"]);
        double total=0, expected=scores[language].doubleValue;
        for (NSNumber *number in scores.allValues) {
            assert(number.doubleValue>=0 && number.doubleValue<=expected);
            total+=number.doubleValue;
        }
        assert(fabs(total-1)<0.0001);
        NSString *text=[engine transcribe:pcm language:language];
        assert(text.length && [text.lowercaseString containsString:word]);
        printf("PASS local Whisper %s detection (%.3f), in-language transcription and normalized probabilities\n",
            language.UTF8String,expected);
        [engine cancel];
        assert(![engine probabilities:pcm] && ![engine transcribe:pcm language:language]);
    }
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        assert(argc==3 || argc==4);
        NSString *model=[NSURL fileURLWithPath:@(argv[1])].path;
        assert(MWWhisperInstalled() && [MWWhisperResolvedModel(model) isEqual:model]);
        assert([MWWhisperLanguages() containsObject:@"he"] && [MWWhisperLanguages() containsObject:@"en"]);
        assert(!MWWhisperResolvedModel(@"/dev/null"));
        assert(![[MWWhisper alloc] initWithModel:[NSURL fileURLWithPath:@(argv[2])].path]);
        checkRecording(model,@(argv[2]),@"en",@"country");
        if (argc==4) checkRecording(model,@(argv[3]),@"he",@"שלום");
        puts("PASS Whisper cancellation, silence, input and model validation");
    }
    return 0;
}
