#import "MWVoiceSession.h"
#import "MWVoiceAPI.h"
#import "MWAppleSpeech.h"
#import "MWVoiceText.h"
#import "MWVoiceSettings.h"
#import "MWLocalization.h"
#import <NaturalLanguage/NaturalLanguage.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>

static BOOL Private(NSDictionary *row) {
    return [row[@"locked"] boolValue] || [row[@"deleted"] boolValue] || [row[@"revoked"] boolValue] ||
        [row[@"view_once"] boolValue] || [row[@"disappearing"] boolValue] ||
        [row[@"ephemeral_expiration"] longLongValue]>0 || [row[@"expires_at"] longLongValue]>0;
}

BOOL MWVoiceChatAllowed(NSDictionary *chat, NSArray *blocked) {
    return [blocked isKindOfClass:NSArray.class] && [chat[@"id"] length] && ([chat[@"kind"] isEqual:@"direct"] || [chat[@"kind"] isEqual:@"group"]) &&
        !Private(chat) && ![chat[@"archived"] boolValue] && ![chat[@"left"] boolValue] &&
        ![blocked containsObject:chat[@"id"]];
}

static BOOL EligibleRow(NSDictionary *row, NSDictionary *chats, NSArray *blocked, NSString *selection) {
    NSDictionary *c=row[@"content"];
    NSString *source=row[@"chat"];
    return ![row[@"apple"] boolValue] && ![row[@"backupMissing"] boolValue] &&
        [row[@"id"] length] && source.length && selection.length &&
        [source isEqual:row[@"linkedChat"] ?: selection] &&
        MWVoiceChatAllowed(chats[selection],blocked) && MWVoiceChatAllowed(chats[source],blocked) &&
        ![blocked containsObject:row[@"sender"]] && !Private(row) && !Private(c) &&
        ![row[@"status"] isEqual:@"failed"] && ![row[@"status"] isEqual:@"pending"];
}

BOOL MWVoiceNoteAllowed(NSDictionary *row, NSDictionary *chats, NSArray *blocked, NSString *selection) {
    NSDictionary *c=row[@"content"];
    return [c[@"kind"] isEqual:@"audio"] && [c[@"voice_note"] boolValue] &&
        EligibleRow(row,chats,blocked,selection) &&
        [c[@"media"][@"path"] isAbsolutePath];
}

// The controller supplies only the loaded window centered on this exact
// note. Never use contact names, service text, quotes or earlier transcripts.
NSArray *MWVoiceContextSamples(NSDictionary *note, NSArray *neighbors, NSDictionary *chats,
                               NSArray *blocked, NSString *selection) {
    NSUInteger center=[neighbors indexOfObjectIdenticalTo:note];
    double time=[note[@"timestamp"] doubleValue];
    if (center==NSNotFound || time<=0 || !MWVoiceNoteAllowed(note,chats,blocked,selection)) return @[];
    BOOL group=[chats[note[@"chat"]][@"kind"] isEqual:@"group"];
    NSMutableArray *samples=[NSMutableArray array];
    for (NSUInteger i=0;i<neighbors.count;i++) {
        NSDictionary *row=neighbors[i], *content=row[@"content"];
        if (i==center || ![row[@"chat"] isEqual:note[@"chat"]] || !EligibleRow(row,chats,blocked,selection)) continue;
        double timestamp=[row[@"timestamp"] doubleValue], seconds=fabs(timestamp-time);
        if (timestamp<=0 || seconds>86400) continue;
        BOOL sameSpeaker=[row[@"from_me"] boolValue]==[note[@"from_me"] boolValue];
        if (group && (!sameSpeaker || (![note[@"from_me"] boolValue] &&
            (![note[@"sender"] length] || ![note[@"sender"] isEqual:row[@"sender"]])))) continue;
        NSString *text=[content[@"kind"] isEqual:@"text"] ? content[@"text"] : content[@"caption"];
        if (![text isKindOfClass:NSString.class] || !text.length) continue;
        // Limit the influence of long pastes and distant conversation turns.
        double distance=i>center ? i-center : center-i;
        double weight=(sameSpeaker ? 1.6 : 1.0)/((1+0.32*(distance-1))*(1+seconds/1800));
        [samples addObject:@{@"text":[text substringToIndex:MIN(text.length,384)],@"weight":@(weight)}];
    }
    return samples;
}

// This worker is entirely local. Only the winning BCP-47 language tag
// survives this call. Ambiguous or very short context leaves the audio in charge.
static NSString *ContextLanguage(NSArray *samples) {
    if (!samples.count) return nil;
    static NSRegularExpression *noise;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        noise=[NSRegularExpression regularExpressionWithPattern:
            @"(?i)(?:https?://|www\\.|\\S*@|[a-z0-9-]+\\.[a-z]{2,}\\b)\\S*|[^\\p{L}\\p{M}']+"
            options:0 error:NULL];
    });
    NLLanguageRecognizer *recognizer=[NLLanguageRecognizer new];
    NSMutableDictionary<NSString *,NSNumber *> *scores=[NSMutableDictionary dictionary];
    double total=0, best=0;
    NSString *winner=nil;
    for (NSDictionary *sample in samples) {
        NSString *text=sample[@"text"];
        if ([text containsString:@"```"] || [text containsString:@"/Applications/"] ||
            [text containsString:@"#!/"] || [text containsString:@"&&"]) continue;
        NSString *clean=[noise stringByReplacingMatchesInString:text options:0 range:NSMakeRange(0,text.length) withTemplate:@" "];
        NSUInteger letters=0, hebrew=0;
        for (NSUInteger i=0;i<clean.length;i++) {
            unichar ch=[clean characterAtIndex:i];
            if ([NSCharacterSet.letterCharacterSet characterIsMember:ch]) letters++;
            if (ch>=0x05D0 && ch<=0x05EA) hebrew++;
        }
        if (letters<3) continue;
        NSString *tag;
        if (hebrew*2>letters) tag=@"he";
        else {
            if (letters<6) continue;
            [recognizer reset];
            [recognizer processString:clean];
            tag=recognizer.dominantLanguage;
            if (!tag || [tag isEqual:NLLanguageUndetermined] ||
                [[recognizer languageHypothesesWithMaximum:2][tag] doubleValue]<0.65) continue;
        }
        double score=[sample[@"weight"] doubleValue]*MIN(1.0,letters/10.0);
        total+=score;
        double combined=[scores[tag] doubleValue]+score;
        scores[tag]=@(combined);
        if (combined>best) { winner=tag; best=combined; }
    }
    return best>=0.55 && best>=total*0.65 ? winner : nil;
}

// A linked row has a display ID distinct from its native message ID.
static NSArray *NoteID(NSDictionary *row) {
    return @[row[@"chat"], row[@"originalID"] ?: row[@"id"], row[@"timestamp"] ?: @0, row[@"content"][@"media"][@"path"]];
}

// Do not allow a message to nominate an arbitrary file for upload. Open a
// regular file directly under this account's media directory without following
// symlinks, bound the actual read, and reject a concurrent replacement/write.
static NSData *ReadNote(NSString *directory, NSString *path, BOOL *tooLarge) {
    if (!directory.isAbsolutePath || ![path.stringByDeletingLastPathComponent isEqual:directory] ||
        ![path isEqual:[directory stringByAppendingPathComponent:path.lastPathComponent]]) return nil;
    int fd=open(path.fileSystemRepresentation,O_RDONLY|O_CLOEXEC|O_NONBLOCK|O_NOFOLLOW_ANY);
    if (fd<0) return nil;
    NSFileHandle *file=[[NSFileHandle alloc] initWithFileDescriptor:fd closeOnDealloc:YES];
    struct stat before,after;
    if (fstat(fd,&before) || !S_ISREG(before.st_mode) || before.st_nlink!=1 || before.st_size<=0) return nil;
    if (before.st_size>(off_t)MWVoiceUploadLimit) { *tooLarge=YES; return nil; }
    NSData *bytes=[file readDataUpToLength:(NSUInteger)before.st_size error:NULL];
    if (bytes.length!=(NSUInteger)before.st_size || fstat(file.fileDescriptor,&after) ||
        before.st_size!=after.st_size || before.st_mtimespec.tv_sec!=after.st_mtimespec.tv_sec ||
        before.st_mtimespec.tv_nsec!=after.st_mtimespec.tv_nsec) return nil;
    return bytes;
}

@implementation MWVoiceSession {
    NSString *_uid, *_directory;
    NSMutableDictionary<NSArray *,NSString *> *_results, *_errors;
    // Pausing uploads must leave the on-device queue running. Keep
    // failed uploads separate until the fallback finishes, even across locks.
    NSMutableDictionary<NSArray *,NSString *> *_cloudFailures;
    // A previous local attempt stays local across language changes. Keep
    // the requested override separate from the model that recognized words.
    NSMutableDictionary<NSArray *,NSString *> *_localLanguages, *_overrides;
    // An explicit choice of either engine pins just this note to local
    // processing. In particular, @NO (Apple) is distinct from no choice.
    NSMutableDictionary<NSArray *,NSNumber *> *_engineOverrides;
    NSString *_accountLanguage, *_currentHint, *_modelPath;
    BOOL _defaultWhisper;
    MWAppleSpeech *_local;
    NSTimer *_timer, *_timeout;
    NSArray *_current;
    NSURLSessionDataTask *_task;
    NSUInteger _generation;
    NSString *_pauseReason, *_delayReason;
    NSArray *_retry;
    NSTimeInterval _resumeAt, _serverDeadline;
}
- (instancetype)initWithUID:(NSString *)uid owner:(NSString *)owner directory:(NSString *)directory {
    if ((self=[super init])) {
        _uid=uid.copy; _owner=owner.copy; _directory=directory.copy;
        _cloudFailures=[NSMutableDictionary dictionary];
        _localLanguages=[NSMutableDictionary dictionary]; _overrides=[NSMutableDictionary dictionary];
        _accountLanguage=MWVoiceLocale(uid,owner);
        // Switching the transcription service creates a new session.
        _engineOverrides=[NSMutableDictionary dictionary];
        _defaultWhisper=MWVoiceModeForAccount(uid,owner)==MWVoiceWhisperOnly;
        _modelPath=MWVoiceWhisperModel(uid,owner);
        _results=[NSMutableDictionary dictionary]; _errors=[NSMutableDictionary dictionary];
    }
    return self;
}
- (void)cancel {
    ++_generation;
    [_timer invalidate]; _timer=nil;
    // A submitted request may already have been billed. Don't submit it
    // automatically again after an account switch or lock.
    if (_task && _current) _errors[_current]=MWL(@"Transcription interrupted.");
    [_timeout invalidate]; _timeout=nil;
    [_local cancel]; _local=nil;
    [_task cancel]; _task=nil; _current=nil; _currentHint=nil; _retry=nil;
}
- (BOOL)usesWhisper:(NSArray *)key {
    NSNumber *choice=_engineOverrides[key];
    return choice ? choice.boolValue : _defaultWhisper;
}
- (void)localPreferencesChanged {
    // Language overrides survive fallback changes. A new Whisper model
    // refreshes only Whisper results and still honors explicit overrides.
    if (_local) [self cancel];
    NSString *language=MWVoiceLocale(_uid,_owner);
    NSString *path=MWVoiceWhisperModel(_uid,_owner);
    BOOL changedModel=![(path ?: @"") isEqual:(_modelPath ?: @"")];
    BOOL changedLanguage=![_accountLanguage isEqual:language];
    if (changedModel || changedLanguage) {
        _accountLanguage=language;
        _modelPath=path;
        for (NSArray *key in _localLanguages)
            if ((changedModel && [self usesWhisper:key]) || (changedLanguage && !_overrides[key]))
                [_results removeObjectForKey:key];
    }
    [_errors removeObjectsForKeys:_localLanguages.allKeys];
    [_errors removeObjectsForKeys:_cloudFailures.allKeys];
    [self schedule];
}
- (void)queueLocal:(NSDictionary *)message locale:(NSString *)locale engine:(NSNumber *)engine {
    if (MWVoiceModeForAccount(_uid,_owner)==MWVoiceOpenAIOnly ||
        !MWVoiceEnabled(_uid,_owner) || ![_visible() containsObject:message]) return;
    NSArray *key=NoteID(message);
    if (!_localLanguages[key] || [_current isEqual:key] || (!_results[key] && !_errors[key])) return;
    if (locale) _overrides[key]=locale;
    if (engine) _engineOverrides[key]=engine;
    [_results removeObjectForKey:key];
    [_errors removeObjectForKey:key];
    _retry=key;
    _changed();
    [self schedule];
}
- (void)retryOnDevice:(NSDictionary *)message locale:(NSString *)locale {
    if (locale.length) [self queueLocal:message locale:locale engine:nil];
}
- (void)retryOnDevice:(NSDictionary *)message useWhisper:(BOOL)whisper {
    if (whisper) [self queueLocal:message locale:nil engine:@YES];
    else if (@available(macOS 26.0,*)) [self queueLocal:message locale:nil engine:@NO];
}
- (void)retry:(NSDictionary *)message {
    if (![_visible() containsObject:message]) return;
    // Only the note selected by the user can restart a paused account.
    // An explicit retry can skip our default delay, never the server's.
    _retry=NoteID(message);
    if (!_engineOverrides[_retry] && !_overrides[_retry]) _resumeAt=_serverDeadline;
    _changed();
    [self schedule];
}
- (NSArray *)decorate:(NSArray *)rows chats:(NSDictionary *)chats blocked:(NSArray *)blocked selection:(NSString *)selection {
    if (!_results.count && !_errors.count && !_current && !_pauseReason && !_retry) return rows;
    NSString *blockedCloud=MWVoiceModeForAccount(_uid,_owner)==MWVoiceOpenAIOnly ? _pauseReason : nil;
    NSMutableArray *decorated=nil;
    NSUInteger i=0;
    for (NSDictionary *row in rows) {
        NSUInteger index=i++;
        if (!MWVoiceNoteAllowed(row,chats,blocked,selection)) continue;
        NSArray *key=NoteID(row);
        NSString *text=_results[key], *error=_errors[key] ?: blockedCloud;
        BOOL retry=[_retry isEqual:key];
        if (!text && !error && !retry && ![_current isEqual:key]) continue;
        if (!decorated) decorated=rows.mutableCopy;
        NSMutableDictionary *item=row.mutableCopy;
        if (_localLanguages[key] && (text || error)) {
            item[@"voiceLocal"]=@YES;
            item[@"voiceLocale"]=_localLanguages[key];
        }
        if (text) item[@"voiceTranscript"]=text;
        else if (retry) item[@"voiceQueued"]=@YES;
        else if (error) item[@"voiceError"]=error;
        else {
            item[@"voicePending"]=@YES;
            if (_local) item[@"voiceLocal"]=@YES;
        }
        if (item[@"voiceLocal"] && [self usesWhisper:key]) item[@"voiceWhisper"]=@YES;
        decorated[index]=item.copy;
    }
    return decorated ?: rows;
}
- (BOOL)currentVisible {
    if (!MWVoiceEnabled(_uid,_owner)) return NO;
    for (NSDictionary *row in _visible()) if ([NoteID(row) isEqual:_current]) return YES;
    return NO;
}
- (void)finish:(NSString *)text error:(NSString *)error {
    ++_generation;
    [_timeout invalidate]; _timeout=nil;
    if (text.length) {
        _results[_current]=text;
        [_cloudFailures removeObjectForKey:_current];
    } else if (error.length) _errors[_current]=error;
    _task=nil; _local=nil; _current=nil; _currentHint=nil;
    _changed();
    [self schedule];
}
- (void)finishLocal:(NSString *)text problem:(NSString *)problem {
    BOOL whisper=[self usesWhisper:_current];
    if (text && !MWVoiceHasWords(text)) {
        text=nil;
        problem=whisper ? @"Whisper recognized no words. Try another language from the message menu." :
            @"Apple recognized no words. Try another language from the message menu.";
    }
    NSString *cloud=_cloudFailures[_current];
    NSString *failure=problem.length ? MWL(problem) :
        MWL(whisper ? @"Whisper couldn’t transcribe this recording." : @"Apple Speech couldn’t transcribe this recording.");
    if (cloud.length && !text.length) failure=[NSString stringWithFormat:@"%@ %@",cloud,failure];
    [self finish:text error:text.length ? nil : failure];
}
- (void)useLocal:(NSData *)data cloudError:(NSString *)cloud {
    _task=nil;
    if (MWVoiceModeForAccount(_uid,_owner)==MWVoiceOpenAIOnly) {
        [self finish:nil error:cloud];
        return;
    }
    if (cloud.length) _cloudFailures[_current]=cloud;
    // Scrolling away while a request was in flight defers local processing
    // until the recording becomes visible again, without a second upload.
    if (![self currentVisible]) { [self finish:nil error:nil]; return; }
    NSUInteger generation=++_generation;
    __weak typeof(self) weak=self;
    BOOL whisper=[self usesWhisper:_current];
    BOOL install=!whisper && MWVoiceAllowsModelDownload(_uid,_owner);
    NSString *specific=_overrides[_current];
    _localLanguages[_current]=specific ?: _accountLanguage;
    _local=[MWAppleSpeech transcribe:data locale:_localLanguages[_current]
        contextLanguage:specific ? nil : _currentHint useWhisper:whisper modelPath:whisper ? _modelPath : nil allowDownload:install
        tryOtherLanguages:!specific completion:^(NSString *text, NSString *problem, NSString *recognizedLocale) {
            MWVoiceSession *session=weak;
            if (!session || session->_generation!=generation || !MWVoiceEnabled(session->_uid,session->_owner)) return;
            if (recognizedLocale.length) session->_localLanguages[session->_current]=recognizedLocale;
            [session finishLocal:text problem:problem];
        }];
    _timeout=[NSTimer scheduledTimerWithTimeInterval:install ? 600 : 300 repeats:NO block:^(NSTimer *timer) {
        MWVoiceSession *session=weak;
        if (!session || session->_generation!=generation) return;
        [session->_local cancel];
        [session finishLocal:nil problem:whisper ? @"Whisper timed out. Try again later." :
            @"Apple Speech timed out. Try again later."];
    }];
    _changed();
}
- (void)cloudFailed:(NSError *)error data:(NSData *)data {
    NSInteger code=error.code;
    BOOL pause=code==401 || code==403 || [error.userInfo[MWVoicePause] boolValue];
    NSString *reason=error.localizedDescription ?: MWL(@"OpenAI couldn’t transcribe this voice note.");
    NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
    NSTimeInterval delay=[error.userInfo[MWVoiceRetryAfter] doubleValue];
    _serverDeadline=delay>0 ? now+delay : 0;
    if (pause) _pauseReason=reason;
    else if (code==429 || code>=500 || code<0) {
        _resumeAt=delay>0 ? _serverDeadline : now+(code==429 ? 60 : 15);
        _delayReason=reason;
    }
    [self useLocal:data cloudError:reason];
}
- (void)next {
    if (_current || !MWVoiceEnabled(_uid,_owner)) return;
    MWVoiceMode mode=MWVoiceModeForAccount(_uid,_owner);
    BOOL waiting=_resumeAt>NSProcessInfo.processInfo.systemUptime;
    if (mode==MWVoiceOpenAIOnly) {
        if (_pauseReason && !_retry) return;
        if (waiting) { [self schedule]; return; }
    }
    NSArray *samples=nil;
    for (NSDictionary *row in _visible()) {
        NSArray *key=NoteID(row);
        if (_results[key] || (_retry ? ![_retry isEqual:key] : _errors[key]!=nil)) continue;
        _current=key;
        if (mode!=MWVoiceOpenAIOnly && !_overrides[key] && _languageContext) samples=_languageContext(row);
        break;
    }
    BOOL retry=_retry!=nil;
    _retry=nil;
    if (!_current) {
        if (retry) { _changed(); [self schedule]; }
        return;
    }
    [_errors removeObjectForKey:_current];
    NSString *previous=retry ? nil : (_cloudFailures[_current] ?: _pauseReason);
    if (!previous && waiting) previous=_delayReason ?: MWL(@"OpenAI is temporarily rate limited.");
    BOOL local=!MWVoiceModeUsesCloud(mode) || previous.length || _overrides[_current] || _engineOverrides[_current] ||
        (!retry && _localLanguages[_current]);
    NSUInteger generation=++_generation;
    NSString *uid=_uid,*owner=_owner,*directory=_directory,*path=_current.lastObject;
    _changed();
    __weak typeof(self) weak=self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
        BOOL large=NO;
        NSData *data=ReadNote(directory,path,&large);
        NSString *token=data && !local ? MWVoiceAPIKey(uid,owner) : nil;
        NSString *hint=data ? ContextLanguage(samples) : nil;
        dispatch_async(dispatch_get_main_queue(),^{
            MWVoiceSession *session=weak;
            if (!session || session->_generation!=generation) return;
            // Re-check visibility and consent after the disk and Keychain reads.
            if (![session currentVisible] || MWVoiceModeForAccount(uid,owner)!=mode) {
                [session finish:nil error:nil]; return;
            }
            if (!data) {
                [session finish:nil error:large ? MWL(@"Voice notes over 25 MB can’t be transcribed.") :
                    MWL(@"Couldn’t read this voice note.")]; return;
            }
            session->_currentHint=hint;
            if (local) { [session useLocal:data cloudError:previous]; return; }
            [session->_cloudFailures removeObjectForKey:session->_current];
            [session->_localLanguages removeObjectForKey:session->_current];
            session->_pauseReason=nil;
            if (!token.length) {
                session->_pauseReason=MWL(@"Check your OpenAI API key in Settings.");
                [session useLocal:data cloudError:session->_pauseReason]; return;
            }
            session->_task=MWTranscribeVoice(data,token,^(NSString *text, NSError *error){
                MWVoiceSession *current=weak;
                if (!current || current->_generation!=generation || !MWVoiceEnabled(uid,owner)) return;
                if (text.length) {
                    current->_serverDeadline=0;
                    [current finish:text error:nil];
                } else [current cloudFailed:error data:data];
            });
        });
    });
}
- (void)schedule {
    if (_current) return;
    BOOL cloudOnly=MWVoiceModeForAccount(_uid,_owner)==MWVoiceOpenAIOnly;
    if (cloudOnly && _pauseReason && !_retry) return;
    [_timer invalidate];
    __weak typeof(self) weak=self;
    NSTimeInterval delay=cloudOnly ? MAX(.75,_resumeAt-NSProcessInfo.processInfo.systemUptime) : .75;
    _timer=[NSTimer scheduledTimerWithTimeInterval:delay repeats:NO block:^(NSTimer *timer) { [weak next]; }];
}
@end
