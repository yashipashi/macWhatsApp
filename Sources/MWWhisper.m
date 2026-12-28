#import "MWWhisper.h"
#import <Metal/Metal.h>
#include <whisper.h>
#include <fcntl.h>
#include <stdatomic.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

// whisper.cpp and its inference backends are statically linked. Do not let
// their process-wide diagnostics print filenames, model tokens or speech.
static void Quiet(enum ggml_log_level level, const char *text, void *context) {}

BOOL MWWhisperInstalled(void) { return YES; }

NSArray<NSString *> *MWWhisperLanguages(void) {
    static NSArray *languages;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        whisper_log_set(Quiet,NULL);
        NSMutableArray *tags=[NSMutableArray array];
        for (int i=0;i<=whisper_lang_max_id();i++) [tags addObject:@(whisper_lang_str(i))];
        languages=tags.copy;
    });
    return languages;
}

// The native GGML loader assumes a valid model and uses dimensions from
// the file for allocations. Check the header even for user-selected models.
typedef struct {
    uint32_t magic,vocabulary,audioContext,width,heads,layers,textContext,
        textWidth,textHeads,textLayers,mels,format,filterMels,filterBins;
} ModelHeader;

static BOOL ValidHeader(ModelHeader h) {
    unsigned format=h.format%GGML_QNT_VERSION_FACTOR;
    return h.magic==GGML_FILE_MAGIC && (h.vocabulary==51865 || h.vocabulary==51866) &&
        h.audioContext==1500 && h.textContext==448 && h.width==h.textWidth &&
        h.width>=384 && h.width<=1280 && h.heads==h.textHeads && h.heads==h.width/64 && h.width%64==0 &&
        (h.layers==4 || h.layers==6 || h.layers==12 || h.layers==24 || h.layers==32) &&
        h.textLayers>=2 && h.textLayers<=h.layers && h.mels==(h.vocabulary==51866 ? 128 : 80) &&
        h.filterMels==h.mels && h.filterBins==WHISPER_N_FFT/2+1 &&
        (format<=3 || format==7 || format==8 || format==9);
}

static int OpenModel(NSString *path, size_t *length) {
    if (!path.isAbsolutePath || ![path.pathExtension.lowercaseString isEqual:@"bin"]) return -1;
    int fd=open(path.fileSystemRepresentation,O_RDONLY|O_CLOEXEC|O_NONBLOCK|O_NOFOLLOW);
    if (fd<0) return -1;
    struct stat st;
    ModelHeader h;
    if (fstat(fd,&st) || !S_ISREG(st.st_mode) || st.st_size<16*1024*1024 ||
        st.st_size>4LL*1024*1024*1024 || pread(fd,&h,sizeof(h),0)!=sizeof(h) || !ValidHeader(h)) {
        close(fd);
        return -1;
    }
    *length=st.st_size;
    return fd;
}

NSString *MWWhisperResolvedModel(NSString *preferredPath) {
    NSString *path=preferredPath.length ? preferredPath :
        [NSBundle.mainBundle pathForResource:@"ggml-small" ofType:@"bin"];
    size_t length;
    int fd=OpenModel(path,&length);
    if (fd<0) return nil;
    close(fd);
    return path;
}

// Variable-length strings and tensors are unaligned. Check bounds and
// sizes before handing the same read-only mapping to whisper.cpp.
static uint32_t ReadWord(const uint8_t **cursor, const uint8_t *end) {
    uint32_t word;
    if (end-*cursor<sizeof(word)) return UINT32_MAX;
    memcpy(&word,*cursor,sizeof(word));
    *cursor+=sizeof(word);
    return word;
}

static BOOL ValidLayout(const ModelHeader *h, size_t length) {
    if (!ValidHeader(*h)) return NO;
    const uint8_t *end=(const uint8_t *)h+length;
    const uint8_t *cursor=(const uint8_t *)(h+1)+h->filterMels*h->filterBins*sizeof(float);
    uint32_t vocabulary=ReadWord(&cursor,end);
    if (vocabulary<50257 || vocabulary>h->vocabulary) return NO;
    for (unsigned i=0;i<vocabulary;i++) {
        uint32_t size=ReadWord(&cursor,end);
        if (size>1024 || size>end-cursor) return NO;
        cursor+=size;
    }
    unsigned tensors=0;
    while (cursor<end) {
        uint32_t dimensions=ReadWord(&cursor,end), name=ReadWord(&cursor,end), type=ReadWord(&cursor,end);
        if (!dimensions || dimensions>3 || !name || name>256 || ++tensors>2048) return NO;
        if (type!=GGML_TYPE_F16 && type!=GGML_TYPE_F32 && type!=GGML_TYPE_Q4_0 && type!=GGML_TYPE_Q4_1 &&
            type!=GGML_TYPE_Q5_0 && type!=GGML_TYPE_Q5_1 && type!=GGML_TYPE_Q8_0) return NO;
        size_t count=1;
        for (unsigned i=0;i<dimensions;i++) {
            uint32_t n=ReadWord(&cursor,end);
            if (!n || n>INT_MAX/count || (!i && n%ggml_blck_size(type))) return NO;
            count*=n;
        }
        size_t size=name+count/ggml_blck_size(type)*ggml_type_size(type);
        if (size>end-cursor) return NO;
        cursor+=size;
    }
    return tensors>0;
}

static BOOL Abort(void *context) {
    return atomic_load((atomic_bool *)context);
}

static int SampleCount(NSData *samples, NSUInteger seconds) {
    if (samples.length%sizeof(float)) return 0;
    NSUInteger count=samples.length/sizeof(float);
    if (count<WHISPER_SAMPLE_RATE/10 || count>WHISPER_SAMPLE_RATE*3600) return 0;
    count=MIN(count,WHISPER_SAMPLE_RATE*seconds);
    const float *pcm=samples.bytes;
    BOOL audible=NO;
    for (NSUInteger i=0;i<count;i++) {
        if (!isfinite(pcm[i])) return 0;
        if (fabsf(pcm[i])>0.0001f) audible=YES;
    }
    return audible ? (int)count : 0;
}

// Each job owns its model context and decoder state. The queue can call
// cancel from another thread, including while whisper_full is running.
@implementation MWWhisper {
    struct whisper_context *_context;
    atomic_bool _cancelled;
    int _threads, _languages;
}

- (instancetype)initWithModel:(NSString *)path {
    if (!(self=[super init])) return nil;
    atomic_init(&_cancelled,false);
    size_t length;
    int fd=OpenModel(path,&length);
    if (fd<0) return nil;
    void *bytes=mmap(NULL,length,PROT_READ,MAP_PRIVATE,fd,0);
    close(fd);
    if (bytes==MAP_FAILED) return nil;
    NSArray *languages=MWWhisperLanguages();
    if (ValidLayout(bytes,length)) {
        struct whisper_context_params params=whisper_context_default_params();
        // ggml can register a Metal backend even in a session without a
        // usable GPU. Its allocator assumes it can create shared buffers.
        id<MTLDevice> device=MTLCreateSystemDefaultDevice();
        params.use_gpu=device && [device newBufferWithLength:4096 options:MTLResourceStorageModeShared]!=nil;
        _context=whisper_init_from_buffer_with_params(bytes,length,params);
    }
    munmap(bytes,length);
    if (!_context || !whisper_is_multilingual(_context)) return nil;
    _threads=(int)MAX(1,MIN(4,NSProcessInfo.processInfo.activeProcessorCount));
    // Older multilingual models have 99 language tokens. The last v3
    // language ID would otherwise refer to their translation token.
    _languages=whisper_token_translate(_context)-whisper_token_lang(_context,0);
    if (_languages<=0 || _languages>languages.count) return nil;
    return self;
}

- (void)dealloc { if (_context) whisper_free(_context); }
- (void)cancel { atomic_store(&_cancelled,true); }

- (NSDictionary<NSString *,NSNumber *> *)probabilities:(NSData *)samples {
    if (Abort(&_cancelled)) return nil;
    int count=SampleCount(samples,WHISPER_CHUNK_SIZE);
    if (!count || whisper_pcm_to_mel(_context,samples.bytes,count,_threads)!=0 || Abort(&_cancelled)) return nil;
    NSArray *languages=MWWhisperLanguages();
    NSMutableData *storage=[NSMutableData dataWithLength:languages.count*sizeof(float)];
    float *scores=storage.mutableBytes;
    if (whisper_lang_auto_detect(_context,0,_threads,scores)<0 || Abort(&_cancelled)) return nil;
    double total=0;
    for (int i=0;i<_languages;i++) {
        if (!isfinite(scores[i]) || scores[i]<0) return nil;
        total+=scores[i];
    }
    if (!total) return nil;
    NSMutableDictionary *result=[NSMutableDictionary dictionaryWithCapacity:_languages];
    for (int i=0;i<_languages;i++) result[languages[i]]=@(scores[i]/total);
    return result.copy;
}

- (NSString *)transcribe:(NSData *)samples language:(NSString *)language {
    if (Abort(&_cancelled) || !language.length) return nil;
    NSString *tag=[language.lowercaseString componentsSeparatedByCharactersInSet:
        [NSCharacterSet characterSetWithCharactersInString:@"-_"]].firstObject;
    NSUInteger identifier=[MWWhisperLanguages() indexOfObject:tag];
    if (identifier>=_languages) return nil;
    int count=SampleCount(samples,3600);
    if (!count) return nil;
    struct whisper_full_params params=whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
    params.n_threads=_threads;
    params.language=whisper_lang_str((int)identifier);
    params.translate=false;
    params.no_context=true;
    params.print_progress=params.print_realtime=params.print_special=params.print_timestamps=false;
    params.abort_callback=Abort;
    params.abort_callback_user_data=&_cancelled;
    if (whisper_full(_context,params,samples.bytes,count)!=0 || Abort(&_cancelled)) return nil;
    NSMutableString *text=[NSMutableString string];
    int segments=whisper_full_n_segments(_context);
    for (int i=0;i<segments;i++) {
        const char *value=whisper_full_get_segment_text(_context,i);
        NSString *segment=value ? [NSString stringWithUTF8String:value] : nil;
        if (segment.length) [text appendString:segment];
    }
    return [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}
@end
