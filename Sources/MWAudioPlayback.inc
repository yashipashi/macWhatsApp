#import <AVFoundation/AVFoundation.h>
#import <dlfcn.h>
#import <fcntl.h>
#import <sys/stat.h>
#import <unistd.h>

// Decode on a worker. Use the archive's bounded Opus decoder even if the
// system player would accept the container but fail when starting playback.
static NSData *MWDecodeVoiceWAV(NSString *path) {
    float *(*decode)(const char *, size_t *) = dlsym(RTLD_DEFAULT, "mw_decode_voice");
    void (*release)(float *, size_t) = dlsym(RTLD_DEFAULT, "mw_free_voice");
    if (!decode || !release) return nil;
    size_t count = 0;
    float *samples = decode(path.fileSystemRepresentation, &count);
    if (!samples) return nil;
    if (count == 0 || count > 48000 * 3600) { release(samples, count); return nil; }
    // RIFF/WAVE header in little-endian order on both supported Mac architectures.
    const uint32_t header[] = { 0x46464952, (uint32_t)(36 + 2 * count), 0x45564157, 0x20746d66,
        16, 0x00010001, 48000, 96000, 0x00100002, 0x61746164, (uint32_t)(2 * count) };
    NSMutableData *wav = [NSMutableData dataWithLength:sizeof(header) + 2 * count];
    memcpy(wav.mutableBytes, header, sizeof(header));
    int16_t *output = (int16_t *)((uint8_t *)wav.mutableBytes + sizeof(header));
    for (size_t i = 0; i < count; ++i) output[i] = (int16_t)(32767 * fmaxf(-1, fminf(samples[i], 1)));
    release(samples, count);
    return wav;
}

static AVAudioPlayer *MWOpenAudio(NSString *path, BOOL *unreadable) {
    *unreadable = YES;
    if (!path.isAbsolutePath) return nil;
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC | O_NONBLOCK);
    if (fd < 0) return nil;
    struct stat info;
    char header[4];
    ssize_t n = fstat(fd, &info) == 0 && S_ISREG(info.st_mode) ? read(fd, header, sizeof(header)) : -1;
    close(fd);
    if (n <= 0) return nil;
    *unreadable = NO;
    if (n == sizeof(header) && !memcmp(header, "OggS", sizeof(header))) {
        NSData *wav = MWDecodeVoiceWAV(path);
        if (wav) return [[AVAudioPlayer alloc] initWithData:wav error:nil];
    }
    return [[AVAudioPlayer alloc] initWithContentsOfURL:[NSURL fileURLWithPath:path] error:nil];
}

static AVAudioPlayer *MWFreshAudio(AVAudioPlayer *player) {
    NSData *wav = player.data;
    if (wav) return [[AVAudioPlayer alloc] initWithData:wav error:nil];
    return player.url ? [[AVAudioPlayer alloc] initWithContentsOfURL:player.url error:nil] : nil;
}

// Only the main thread touches the output device. A failed rate-enabled
// player may already have an audio graph, so retry once with a fresh player
// and leave both rate properties entirely untouched on that second player.
static AVAudioPlayer *MWStartAudio(AVAudioPlayer *player, float speed, NSTimeInterval position,
                                    AVAudioPlayer *(^retry)(void)) {
    if (!player) return nil;
    if (retry) {
        player.enableRate = YES;
        if (speed != 1) player.rate = speed;
    }
    if (position > 0 && position < player.duration) player.currentTime = position;
    if ([player prepareToPlay] && [player play]) return player;
    [player stop];
    return retry ? MWStartAudio(retry(), 1, position, nil) : nil;
}
