// The queue uses synthetic local media, an in-memory key stub and a fake
// transport. Never link the network client or Keychain into this test.
#import "MWVoiceSession.m"
#import <assert.h>

const NSUInteger MWVoiceUploadLimit=25000000;
static BOOL consent=YES;
static NSInteger uploads, keyReads, localRuns, cancellations;
static BOOL keyAvailable=YES, download;
static MWVoiceMode mode=MWVoiceOpenAIOnly;
static NSString *accountLocale=@"he-IL", *lastLocale, *lastHint;
static NSString *whisperPath, *lastPath;
static NSNumber *expectedEngine;
static BOOL allowAlternates;
static void (^localReplyWithLanguage)(NSString *,NSString *,NSString *);
static void localReply(NSString *words, NSString *problem) { localReplyWithLanguage(words,problem,nil); }
static NSData *lastUpload;
MWVoiceMode MWVoiceModeForAccount(NSString *uid,NSString *owner) { return mode; }
NSString *MWVoiceLocale(NSString *uid,NSString *owner) { return accountLocale; }
NSString *MWVoiceWhisperModel(NSString *uid,NSString *owner) {
    return whisperPath;
}
BOOL MWVoiceAllowsModelDownload(NSString *uid,NSString *owner) { return download; }
@implementation MWAppleSpeech
+ (void)locales:(void (^)(NSArray<NSString *> *))completion { assert(0); }
+ (instancetype)transcribe:(NSData *)data locale:(NSString *)locale contextLanguage:(NSString *)hint
    useWhisper:(BOOL)whisper modelPath:(NSString *)path allowDownload:(BOOL)allow
    tryOtherLanguages:(BOOL)others completion:(void (^)(NSString *,NSString *,NSString *))done {
    assert(NSThread.isMainThread && consent && mode!=MWVoiceOpenAIOnly);
    assert(whisper==(expectedEngine ? expectedEngine.boolValue : mode==MWVoiceWhisperOnly));
    assert(data.length && locale.length && allow==(!whisper && download));
    assert(!path || whisper);
    lastLocale=locale; lastHint=hint; lastPath=path;
    allowAlternates=others;
    if (lastUpload) assert([lastUpload isEqual:data]);
    ++localRuns;
    localReplyWithLanguage=[done copy];
    return [self new];
}
- (void)cancel { ++cancellations; }
@end
static void (^reply)(NSString *,NSError *);
BOOL MWVoiceEnabled(NSString *uid,NSString *owner) { return consent && [uid isEqual:@"local"] && [owner isEqual:@"me"]; }
NSString *MWVoiceAPIKey(NSString *uid,NSString *owner) {
    assert(MWVoiceModeUsesCloud(mode));
    ++keyReads;
    return keyAvailable && MWVoiceEnabled(uid,owner) ? @"dummy" : nil;
}
NSURLSessionDataTask *MWTranscribeVoice(NSData *bytes,NSString *key,void (^done)(NSString *,NSError *)) {
    assert(MWVoiceModeUsesCloud(mode) && NSThread.isMainThread && [key isEqual:@"dummy"] && bytes.length>48);
    assert(!memcmp(bytes.bytes,"OggS",4));
    lastUpload=bytes;
    ++uploads;
    reply=[done copy];
    return nil;
}
static void Wait(BOOL (^finished)(void)) {
    NSDate *limit=[NSDate dateWithTimeIntervalSinceNow:4];
    while (!finished() && limit.timeIntervalSinceNow>0)
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
    assert(finished());
}
static void testLanguageContext(NSDictionary *note, NSDictionary *chats) {
    NSDictionary *he=@{@"id":@"b",@"chat":@"chat",@"from_me":@YES,@"timestamp":@100001,
                       @"content":@{@"kind":@"text",@"text":@"מתי אפשר לדבר היום?"}};
    NSDictionary *link=@{@"id":@"c",@"chat":@"chat",@"sender":@"person",@"timestamp":@99999,
                         @"content":@{@"kind":@"text",@"text":@"https://example.org/en/some-long-english-label"}};
    NSDictionary *caption=@{@"id":@"d",@"chat":@"chat",@"from_me":@YES,@"timestamp":@99990,
                            @"content":@{@"kind":@"image",@"caption":@"זה מה ששלחת לי?"}};
    NSDictionary *english=@{@"id":@"e",@"chat":@"chat",@"sender":@"person",@"timestamp":@100002,
        @"content":@{@"kind":@"text",@"text":@"Can we talk about the meeting tomorrow after lunch?"}};
    NSString *(^language)(NSArray *)=^NSString *(NSArray *rows) {
        return ContextLanguage(MWVoiceContextSamples(note,rows,chats,@[@"blocked"],@"chat"));
    };
    assert([language(@[caption,link,note,he]) isEqual:@"he"]);
    assert([language(@[note,he]) isEqual:@"he"] && [language(@[caption,note]) isEqual:@"he"]);
    assert([language(@[english,note]) isEqual:@"en"]);
    assert(!language(@[link,note]) && !language(@[note]) && !language(@[he]));
    assert(!language(@[he,note,english]));
    for (NSDictionary *changes in @[@{@"apple":@YES},@{@"deleted":@YES},@{@"view_once":@YES},
        @{@"status":@"pending"},@{@"sender":@"blocked"},@{@"timestamp":@1},
        @{@"chat":@"old",@"linkedChat":@"old"},@{@"disappearing":@YES},
        @{@"content":@{@"kind":@"text",@"text":@"הודעה חסויה",@"ephemeral_expiration":@120}},
        @{@"content":@{@"kind":@"document",@"file_name":@"letters everywhere today"}},
        @{@"content":@{@"kind":@"text",@"text":@"ok 123 😀"}},
        @{@"content":@{@"kind":@"text",@"text":@"person@example.com"}}]) {
        NSMutableDictionary *other=he.mutableCopy;
        [other addEntriesFromDictionary:changes];
        assert(!language(@[other,note]));
    }
    NSDictionary *group=@{@"chat":@{@"id":@"chat",@"kind":@"group"}};
    NSArray *same=MWVoiceContextSamples(note,@[he,note,english],group,@[],@"chat");
    assert(same.count==1 && [ContextLanguage(same) isEqual:@"en"]);
    assert(!MWVoiceContextSamples(note,@[he,note],chats,nil,@"chat").count);
    puts("PASS nearby text and captions, URL filtering, group speaker, privacy, mixed and stale context");
}

int main(void) {
    @autoreleasepool {
        NSFileManager *fm=NSFileManager.defaultManager;
        char base[PATH_MAX];
        assert(realpath(NSTemporaryDirectory().fileSystemRepresentation,base));
        NSString *root=[@(base) stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        assert([fm createDirectoryAtPath:root withIntermediateDirectories:NO attributes:nil error:NULL]);
        NSString *path=[root stringByAppendingPathComponent:@"note.ogg"];
        assert([fm copyItemAtPath:@"Tests/Silence.ogg" toPath:path error:NULL]);
        BOOL large=NO;
        assert(ReadNote(root,path,&large) && !large);
        assert(!ReadNote(root.stringByDeletingLastPathComponent,path,&large));
        NSString *link=[root stringByAppendingPathComponent:@"link.ogg"];
        assert([fm createSymbolicLinkAtPath:link withDestinationPath:path error:NULL]);
        assert(!ReadNote(root,link,&large));
        NSString *over=[root stringByAppendingPathComponent:@"large.ogg"];
        assert([fm createFileAtPath:over contents:nil attributes:nil]);
        NSFileHandle *big=[NSFileHandle fileHandleForWritingAtPath:over];
        [big truncateFileAtOffset:MWVoiceUploadLimit+1]; [big closeFile];
        assert(!ReadNote(root,over,&large) && large);

        NSDictionary *chats=@{@"chat":@{@"id":@"chat",@"kind":@"direct"},@"old":@{@"id":@"old",@"kind":@"direct"}};
        NSDictionary *content=@{@"kind":@"audio",@"voice_note":@YES,@"media":@{@"path":path}};
        NSDictionary *row=@{@"id":@"a",@"chat":@"chat",@"sender":@"person",@"content":content,@"timestamp":@100000};
        testLanguageContext(row,chats);
        assert(MWVoiceNoteAllowed(row,chats,@[],@"chat"));
        assert(!MWVoiceNoteAllowed(row,chats,nil,@"chat"));
        assert(!MWVoiceNoteAllowed(row,chats,@[@"person"],@"chat"));
        assert(!MWVoiceNoteAllowed(row,chats,@[@"chat"],@"chat"));
        assert(!MWVoiceNoteAllowed(row,chats,@[],@"old"));
        for (NSString *key in @[@"apple",@"view_once",@"deleted",@"revoked",@"disappearing",@"expires_at",@"ephemeral_expiration"]) {
            NSMutableDictionary *private=row.mutableCopy;
            private[key]=@YES;
            assert(!MWVoiceNoteAllowed(private,chats,@[],@"chat"));
        }
        for (NSString *key in @[@"locked",@"archived",@"left",@"ephemeral_expiration"]) {
            NSMutableDictionary *private=[chats[@"chat"] mutableCopy];
            private[key]=@YES;
            assert(!MWVoiceChatAllowed(private,@[]));
        }
        NSMutableDictionary *ordinary=row.mutableCopy,*file=content.mutableCopy;
        file[@"voice_note"]=@NO; ordinary[@"content"]=file;
        assert(!MWVoiceNoteAllowed(ordinary,chats,@[],@"chat"));
        file[@"voice_note"]=@YES; file[@"view_once"]=@YES;
        assert(!MWVoiceNoteAllowed(ordinary,chats,@[],@"chat"));
        NSDictionary *linked=@{@"id":@"display",@"originalID":@"a",@"chat":@"old",@"linkedChat":@"old",@"content":content};
        assert(MWVoiceNoteAllowed(linked,chats,@[],@"chat"));
        assert(!MWVoiceNoteAllowed(linked,chats,@[@"old"],@"chat"));
        assert(!MWVoiceNoteAllowed(linked,@{@"chat":chats[@"chat"]},@[],@"chat"));

        MWVoiceSession *session=[[MWVoiceSession alloc] initWithUID:@"local" owner:@"me" directory:root];
        __block NSArray *notes=@[row,linked];
        __block NSInteger changes=0;
        session.visible=^NSArray *{return notes;};
        session.changed=^{++changes;};
        session.languageContext=^NSArray *(NSDictionary *note){ assert(0 && "Cloud-only should never read context"); return @[]; };
        NSArray *(^display)(void)=^NSArray *{ return [session decorate:@[row,linked] chats:chats blocked:@[] selection:@"chat"]; };
        consent=NO; [session next]; assert(!changes && !uploads);
        consent=YES;
        [session next]; notes=@[];
        Wait(^BOOL{return changes==2;}); // Lost visibility during disk read.
        assert(!uploads);
        notes=@[row,linked];
        [session schedule]; [session schedule];
        Wait(^BOOL{return uploads==1;});
        [session next];
        assert([display()[0][@"voicePending"] boolValue] && !display()[1][@"voicePending"] && uploads==1);
        reply(@"hello שלום",nil);
        assert([display()[0][@"voiceTranscript"] isEqual:@"hello שלום"] && !row[@"voiceTranscript"]);
        [session next]; Wait(^BOOL{return uploads==2;});
        reply(nil,[NSError errorWithDomain:@"mock" code:429 userInfo:@{NSLocalizedDescriptionKey:@"Rate limited"}]);
        assert([display()[1][@"voiceError"] isEqual:@"Rate limited"]);
        notes=display();
        [session retry:notes[1]];
        Wait(^BOOL{return uploads==3;});
        [session cancel];
        reply(@"stale",nil);
        assert(!display()[1][@"voiceTranscript"] && !display()[1][@"voicePending"]);
        notes=@[row,linked];
        [session next]; Wait(^BOOL{return uploads==4;});
        reply(@"second",nil);
        [session next];
        assert([display()[1][@"voiceTranscript"] isEqual:@"second"] && uploads==4);
        NSDictionary *original=@{@"id":@"a",@"chat":@"old",@"content":content};
        NSDictionary *sameNote=[session decorate:@[original] chats:chats blocked:@[] selection:@"old"].firstObject;
        assert([sameNote[@"voiceTranscript"] isEqual:@"second"]);
        notes=@[original]; [session next]; assert(uploads==4 && !display()[0][@"voicePending"]);
        assert(![session decorate:@[linked] chats:chats blocked:@[@"old"] selection:@"chat"][0][@"voiceTranscript"]);
        [session cancel];
        // A hard quota failure pauses automatic requests across the account.
        // Retry has to target the selected note even with earlier notes visible.
        MWVoiceSession *limits=[[MWVoiceSession alloc] initWithUID:@"local" owner:@"me" directory:root];
        limits.visible=^NSArray *{return notes;};
        limits.changed=^{};
        notes=@[linked]; [limits next]; Wait(^BOOL{return uploads==5;});
        reply(nil,[NSError errorWithDomain:@"mock" code:429 userInfo:@{NSLocalizedDescriptionKey:@"No credit",MWVoicePause:@YES}]);
        notes=[limits decorate:@[row,linked] chats:chats blocked:@[] selection:@"chat"];
        assert([notes[0][@"voiceError"] isEqual:@"No credit"] && [notes[1][@"voiceError"] isEqual:@"No credit"]);
        [limits next];
        assert(uploads==5);
        [limits retry:notes[1]];
        Wait(^BOOL{return uploads==6;});
        NSArray *pending=[limits decorate:@[row,linked] chats:chats blocked:@[] selection:@"chat"];
        assert([pending[1][@"voicePending"] boolValue] && !pending[0][@"voicePending"]);
        reply(nil,[NSError errorWithDomain:@"mock" code:429 userInfo:@{NSLocalizedDescriptionKey:@"Slow down",MWVoiceRetryAfter:@2}]);
        notes=[limits decorate:@[row,linked] chats:chats blocked:@[] selection:@"chat"];
        [limits retry:notes[1]]; [limits next];
        NSArray *queued=[limits decorate:@[row,linked] chats:chats blocked:@[] selection:@"chat"];
        assert([queued[1][@"voiceQueued"] boolValue]);
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.0]];
        assert(uploads==6);
        Wait(^BOOL{return uploads==7;});
        reply(@"retried",nil);
        NSArray *done=[limits decorate:@[row,linked] chats:chats blocked:@[] selection:@"chat"];
        assert([done[1][@"voiceTranscript"] isEqual:@"retried"] && !done[0][@"voiceTranscript"]);
        [limits cancel];
        puts("PASS hard quota pauses uploads, explicit targeted retry, server retry delay");
        // Local-only must not consult a credential or make a request.
        mode=MWVoiceAppleOnly;
        NSInteger reads=keyReads;
        MWVoiceSession *local=[[MWVoiceSession alloc] initWithUID:@"local" owner:@"me" directory:root];
        local.visible=^NSArray *{ return notes; };
        local.changed=^{};
        notes=@[row,linked];
        [local next]; Wait(^BOOL{return localRuns==1;});
        [local cancel]; localReply(@"ignore",nil);
        assert(cancellations==1 && ![local decorate:notes chats:chats blocked:@[] selection:@"chat"][0][@"voiceTranscript"]);
        [local next]; Wait(^BOOL{return localRuns==2;});
        localReply(@"שלום",nil);
        NSDictionary *first=[local decorate:notes chats:chats blocked:@[] selection:@"chat"][0];
        assert([first[@"voiceTranscript"] isEqual:@"שלום"] && [first[@"voiceLocal"] boolValue]);
        assert(keyReads==reads && uploads==7);
        [local cancel];
        puts("PASS Apple-only never accesses the API key, cancellation rejects late results");

        mode=MWVoiceOpenAIThenApple;
        MWVoiceSession *fallback=[[MWVoiceSession alloc] initWithUID:@"local" owner:@"me" directory:root];
        fallback.visible=^NSArray *{return notes;};
        fallback.changed=^{};
        NSArray *(^shown)(void)=^NSArray *{return [fallback decorate:@[row,linked] chats:chats blocked:@[] selection:@"chat"];};
        [fallback next]; Wait(^BOOL{return uploads==8;});
        reply(nil,[NSError errorWithDomain:@"mock" code:429 userInfo:@{NSLocalizedDescriptionKey:@"No credit",MWVoicePause:@YES}]);
        assert(localRuns==3 && [shown()[0][@"voicePending"] boolValue] && [shown()[0][@"voiceLocal"] boolValue]);
        localReply(@"Local result",nil);
        [fallback next]; Wait(^BOOL{return localRuns==4;});
        localReply(nil,@"Model missing");
        assert([shown()[0][@"voiceTranscript"] isEqual:@"Local result"] && [shown()[1][@"voiceError"] isEqual:@"No credit Model missing"]);
        download=YES;
        [fallback localPreferencesChanged];
        [fallback next]; Wait(^BOOL{return localRuns==5;});
        assert(uploads==8 && keyReads==reads+1 && [shown()[0][@"voiceTranscript"] isEqual:@"Local result"]);
        localReply(@"Recovered",nil);
        assert([shown()[1][@"voiceTranscript"] isEqual:@"Recovered"]);
        [fallback cancel];
        puts("PASS same-note fallback, quota pauses only cloud, changing model settings avoids repeat charges");

        MWVoiceSession *throttled=[[MWVoiceSession alloc] initWithUID:@"local" owner:@"me" directory:root];
        throttled.visible=^NSArray *{return notes;};
        throttled.changed=^{};
        [throttled next]; Wait(^BOOL{return uploads==9;});
        notes=@[];
        reply(nil,[NSError errorWithDomain:@"mock" code:429 userInfo:@{NSLocalizedDescriptionKey:@"Wait",MWVoiceRetryAfter:@3600}]);
        assert(localRuns==5);
        notes=@[row,linked];
        [throttled next]; Wait(^BOOL{return localRuns==6;});
        localReply(nil,@"No speech");
        notes=[throttled decorate:notes chats:chats blocked:@[] selection:@"chat"];
        [throttled retry:notes[0]]; [throttled next]; Wait(^BOOL{return localRuns==7;});
        localReply(@"Recovered",nil);
        [throttled next]; Wait(^BOOL{return localRuns==8;});
        assert(uploads==9 && keyReads==reads+2);
        [throttled cancel];
        puts("PASS visibility recheck and local retries during server backoff");

        notes=@[row,linked];
        MWVoiceSession *unavailable=[[MWVoiceSession alloc] initWithUID:@"local" owner:@"me" directory:root];
        unavailable.visible=^NSArray *{return notes;};
        unavailable.changed=^{};
        keyAvailable=NO;
        [unavailable next]; Wait(^BOOL{return localRuns==9;});
        localReply(@"Offline",nil);
        [unavailable next]; Wait(^BOOL{return localRuns==10;});
        assert(uploads==9 && keyReads==reads+3);
        [unavailable cancel];
        puts("PASS unavailable key falls back without repeatedly reading Keychain");

        keyAvailable=YES;
        MWVoiceSession *working=[[MWVoiceSession alloc] initWithUID:@"local" owner:@"me" directory:root];
        working.visible=^NSArray *{return notes;};
        working.changed=^{};
        [working next]; Wait(^BOOL{return uploads==10;});
        reply(@"Cloud",nil);
        assert(localRuns==10 && ![[working decorate:notes chats:chats blocked:@[] selection:@"chat"][0][@"voiceLocal"] boolValue]);
        [working next]; Wait(^BOOL{return uploads==11;});
        reply(nil,[NSError errorWithDomain:@"mock" code:-1009 userInfo:@{NSLocalizedDescriptionKey:@"Offline"}]);
        assert(localRuns==11);
        localReply(@"Offline transcript",nil);
        [working cancel];
        puts("PASS cloud success skips Apple, network failure switches to Apple");
        // A real observed result was four commas. An invalid Apple output
        // must remain retryable without reopening an OpenAI request.
        accountLocale=@"en-US";
        download=NO;
        notes=@[row];
        MWVoiceSession *language=[[MWVoiceSession alloc] initWithUID:@"local" owner:@"me" directory:root];
        language.visible=^NSArray *{return notes;};
        language.changed=^{};
        NSArray *(^currentNote)(void)=^NSArray *{return [language decorate:@[row] chats:chats blocked:@[] selection:@"chat"];};
        [language next]; Wait(^BOOL{return uploads==12;});
        reply(nil,[NSError errorWithDomain:@"mock" code:429 userInfo:@{NSLocalizedDescriptionKey:@"No credit",MWVoicePause:@YES}]);
        assert(allowAlternates && [lastLocale isEqual:@"en-US"]);
        localReply(@", , , ,",nil);
        notes=currentNote();
        assert(!notes[0][@"voiceTranscript"] && [notes[0][@"voiceLocal"] boolValue] &&
            [notes[0][@"voiceError"] containsString:@"no words"] && [notes[0][@"voiceLocale"] isEqual:@"en-US"]);
        reads=keyReads;
        accountLocale=@"he-IL";
        [language localPreferencesChanged];
        [language next]; Wait(^BOOL{return localRuns==13;});
        assert([lastLocale isEqual:@"he-IL"] && allowAlternates);
        localReplyWithLanguage(@"א",nil,@"he-IL");
        assert([currentNote()[0][@"voiceTranscript"] isEqual:@"א"]);
        accountLocale=@"en-US";
        language.languageContext=^NSArray *(NSDictionary *note){
            assert(NSThread.isMainThread && [note[@"id"] isEqual:@"a"]);
            return @[@{@"text":@"מתי אפשר לדבר היום?",@"weight":@1}];
        };
        [language localPreferencesChanged];
        [language next]; Wait(^BOOL{return localRuns==14;});
        assert([lastHint isEqual:@"he"] && [lastLocale isEqual:@"en-US"] && allowAlternates);
        localReplyWithLanguage(@"בוקר טוב",nil,@"he-IL");
        notes=currentNote();
        assert([notes[0][@"voiceLocale"] isEqual:@"he-IL"]);
        [language retryOnDevice:notes.firstObject locale:@"de-DE"];
        [language next]; Wait(^BOOL{return localRuns==15;});
        assert([lastLocale isEqual:@"de-DE"] && !lastHint && !allowAlternates);
        localReplyWithLanguage(@"Guten Morgen",nil,@"de-DE");
        assert([currentNote()[0][@"voiceTranscript"] isEqual:@"Guten Morgen"]);
        assert([currentNote()[0][@"voiceLocale"] isEqual:@"de-DE"] && uploads==12 && keyReads==reads);
        [language cancel];
        puts("PASS punctuation-only failure, locale change, alternate language and one-note retry stay local");

        mode=MWVoiceWhisperOnly;
        download=YES; // Even a stale Apple setting must not request a model.
        notes=@[row];
        MWVoiceSession *whisper=[[MWVoiceSession alloc] initWithUID:@"local" owner:@"me" directory:root];
        whisper.visible=^NSArray *{return notes;};
        whisper.changed=^{};
        whisper.languageContext=language.languageContext;
        NSArray *(^whisperNote)(void)=^NSArray *{return [whisper decorate:@[row] chats:chats blocked:@[] selection:@"chat"];};
        [whisper next]; Wait(^BOOL{return localRuns==16;});
        assert(!lastPath && [lastHint isEqual:@"he"] && allowAlternates);
        assert([whisperNote()[0][@"voiceWhisper"] boolValue] && [whisperNote()[0][@"voicePending"] boolValue]);
        localReplyWithLanguage(@"שלום לכולם",nil,@"he");
        notes=whisperNote();
        assert([notes[0][@"voiceLocal"] boolValue] && [notes[0][@"voiceWhisper"] boolValue]);
        assert([notes[0][@"voiceLocale"] isEqual:@"he"] && [notes[0][@"voiceTranscript"] isEqual:@"שלום לכולם"]);
        [whisper retryOnDevice:notes.firstObject locale:@"en"];
        [whisper next]; Wait(^BOOL{return localRuns==17;});
        assert(!lastHint && !allowAlternates && [lastLocale isEqual:@"en"]);
        localReplyWithLanguage(@"Hello everyone",nil,@"en");
        accountLocale=@"fr";
        [whisper localPreferencesChanged];
        assert([whisperNote()[0][@"voiceTranscript"] isEqual:@"Hello everyone"]);
        whisperPath=@"/Models/test.bin";
        [whisper localPreferencesChanged];
        [whisper next]; Wait(^BOOL{return localRuns==18;});
        assert([lastPath isEqual:whisperPath] && !lastHint && !allowAlternates && [lastLocale isEqual:@"en"]);
        localReply(@"…",nil);
        notes=whisperNote();
        assert([notes[0][@"voiceError"] containsString:@"Whisper"] && [notes[0][@"voiceWhisper"] boolValue]);
        [whisper retry:notes.firstObject]; [whisper next]; Wait(^BOOL{return localRuns==19;});
        [whisper cancel];
        localReply(@"stale",nil);
        assert(!whisperNote()[0][@"voiceTranscript"] && uploads==12 && keyReads==reads);
        puts("PASS Whisper context, manual override, model refresh, retry and cancellation without credentials or uploads");
        if (@available(macOS 26.0,*)) {
            // Switching one linked note twice must never reopen a cloud request,
            // even if the user later retries a failed local transcription.
            mode=MWVoiceOpenAIThenApple;
            notes=@[linked];
            MWVoiceSession *engine=[[MWVoiceSession alloc] initWithUID:@"local" owner:@"me" directory:root];
            engine.visible=^NSArray *{return notes;};
            engine.changed=^{};
            NSArray *(^both)(void)=^NSArray *{return [engine decorate:@[linked,row] chats:chats blocked:@[] selection:@"chat"];};
            [engine next]; Wait(^BOOL{return uploads==13;});
            reply(nil,[NSError errorWithDomain:@"mock" code:429 userInfo:@{NSLocalizedDescriptionKey:@"No credit",MWVoicePause:@YES}]);
            assert(localRuns==20);
            localReplyWithLanguage(@"Apple",nil,@"he-IL");
            reads=keyReads;
            notes=both();
            expectedEngine=@YES;
            [engine retryOnDevice:notes[0] useWhisper:YES]; [engine next]; Wait(^BOOL{return localRuns==21;});
            assert(allowAlternates && [lastPath isEqual:whisperPath]);
            localReplyWithLanguage(@"Whisper",nil,@"he");
            notes=both();
            assert([notes[0][@"voiceWhisper"] boolValue] && [notes[0][@"voiceTranscript"] isEqual:@"Whisper"]);
            expectedEngine=nil;
            [engine next]; Wait(^BOOL{return localRuns==22;});
            localReplyWithLanguage(@"Other note",nil,@"en-US");
            notes=both();
            assert(!notes[1][@"voiceWhisper"] && [notes[0][@"voiceWhisper"] boolValue]);
            expectedEngine=@YES;
            [engine retryOnDevice:notes[0] locale:@"he"]; [engine next]; Wait(^BOOL{return localRuns==23;});
            localReply(@"…",nil);
            notes=both();
            expectedEngine=@NO;
            [engine retryOnDevice:notes[0] useWhisper:NO]; [engine next]; Wait(^BOOL{return localRuns==24;});
            assert(!allowAlternates && [lastLocale isEqual:@"he"] && !lastPath);
            localReply(nil,@"Try again");
            notes=both();
            assert(!notes[0][@"voiceWhisper"] && [notes[0][@"voiceLocal"] boolValue]);
            [engine retry:notes[0]]; [engine next]; Wait(^BOOL{return localRuns==25;});
            localReplyWithLanguage(@"Recovered",nil,@"he-IL");
            assert([both()[1][@"voiceTranscript"] isEqual:@"Other note"] && uploads==13 && keyReads==reads);
            [engine cancel];
            puts("PASS per-note Apple and Whisper switching in linked history remains local across retries");
        }
        assert([fm removeItemAtPath:root error:NULL]);
        puts("PASS voice consent, privacy, linked histories, safe reads, visibility, deduplication, retry, stale callbacks and literal text");
    }
    return 0;
}
