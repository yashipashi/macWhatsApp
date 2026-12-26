#import "MWEngine.h"
#import "mw.h"
#include <sys/file.h>
#include <unistd.h>

id MWClean(id obj) {
    if ([obj isKindOfClass:NSDictionary.class]) {
        NSMutableDictionary *clean = [NSMutableDictionary dictionaryWithCapacity:[obj count]];
        for (NSString *key in obj) if (obj[key] != NSNull.null) clean[key] = MWClean(obj[key]);
        return clean;
    }
    if ([obj isKindOfClass:NSArray.class]) {
        NSMutableArray *array = [NSMutableArray arrayWithCapacity:[obj count]];
        for (id value in obj) if (value != NSNull.null) [array addObject:MWClean(value)];
        return array;
    }
    return obj == NSNull.null ? nil : obj;
}

NSString *MWCommandJSON(NSDictionary *command) {
    // Handle flags passed through generic controls (menus, preferences) too.
    // Do not blanket-convert 0/1, which are also valid IDs, indexes and times.
    static NSSet *flags;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        flags=[NSSet setWithArray:@[@"value",@"on",@"receipts",@"composing",@"starred",@"blocked",
            @"include_media",@"manual",@"explicit",@"full",@"force",@"reset",@"documents",@"view_once",
            @"to_phone",@"multiple",@"transparent",@"archive",@"remove",@"video"]];
    });
    NSMutableDictionary *fixed=nil;
    for (NSString *key in command) {
        if (![flags containsObject:key] &&
            !([key isEqual:@"member"] && [command[@"type"] isEqual:@"SetStickerPack"]) &&
            !([key isEqual:@"members"] && [command[@"type"] isEqual:@"SetGroupPermission"])) continue;
        id value=command[key];
        if (![value isKindOfClass:NSNumber.class] || !([value isEqual:@0] || [value isEqual:@1])) return nil;
        if (CFGetTypeID((__bridge CFTypeRef)value)!=CFBooleanGetTypeID()) {
            if (!fixed) fixed=command.mutableCopy;
            fixed[key]=MWBool([value boolValue]);
        }
    }
    NSData *data=[NSJSONSerialization dataWithJSONObject:fixed ?: command options:0 error:NULL];
    return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
}

@implementation MWEngine {
    NSString *_identifier;
    dispatch_queue_t _queue;
    dispatch_source_t _timer;
    dispatch_source_t _signal;
    void *_handle;
    int _fd;
    BOOL _stopped;
}

- (instancetype)initWithAccountID:(NSString *)identifier {
    if ((self = [super init])) {
        NSParameterAssert([[NSUUID alloc] initWithUUIDString:identifier]);
        _identifier = identifier.copy;
        _queue = dispatch_queue_create("org.macWhatsApp.backend", DISPATCH_QUEUE_SERIAL);
        _fd = -1;
    }
    return self;
}

- (NSDictionary *)phoneArchive:(NSDictionary *)request {
#if !MW_DEMO
    NSAssert(!NSThread.isMainThread, @"The import queue waits for the archive");
    NSString *json=MWCommandJSON(request);
    if (!json) return nil;
    __block void *ticket=NULL;
    dispatch_sync(_queue, ^{
        if (self->_handle) ticket=mw_phone_submit(self->_handle,json.UTF8String);
    });
    if (!ticket) return nil;
    char *bytes=mw_phone_wait(ticket);
    if (!bytes) return nil;
    NSData *data=[NSData dataWithBytesNoCopy:bytes length:strlen(bytes) freeWhenDone:NO];
    id result=[NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    mw_free(bytes);
    return [result isKindOfClass:NSDictionary.class] ? result : nil;
#else
    return nil;
#endif
}
- (void)removeVoiceFileWhenSent:(NSURL *)url {
    if (url.isFileURL) dispatch_async(_queue, ^{ [NSFileManager.defaultManager removeItemAtURL:url error:NULL]; });
}

#if !MW_DEMO
- (void)emit:(NSArray *)events {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self->_stopped && self.events) self.events(events);
    });
}
- (void)fail:(NSString *)why {
    [self emit:@[@{@"type":@"Link", @"state":@"Failed", @"reason":why}]];
}
- (void)start {
    // Queue the start before any send. Opening the archive and initializing
    // the runtime must not block the first AppKit frame.
    __weak MWEngine *weak=self;
    dispatch_source_t signal=dispatch_source_create(DISPATCH_SOURCE_TYPE_DATA_ADD,0,0,_queue);
    _signal=signal;
    dispatch_source_set_event_handler(signal, ^{ @autoreleasepool { [weak poll]; } });
    dispatch_resume(signal);
    dispatch_async(_queue, ^{
        NSFileManager *fm = NSFileManager.defaultManager;
        NSURL *support = [fm URLForDirectory:NSApplicationSupportDirectory inDomain:NSUserDomainMask appropriateForURL:nil create:YES error:NULL];
        NSURL *root = [[support URLByAppendingPathComponent:@"org.macWhatsApp.native/Accounts"] URLByAppendingPathComponent:self->_identifier];
        if (!root || ![fm createDirectoryAtURL:root withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:NULL]) {
            [self fail:@"Cannot create the private account directory."]; return;
        }
        self->_fd = open([root URLByAppendingPathComponent:@".lock"].fileSystemRepresentation,O_RDWR|O_CREAT|O_CLOEXEC|O_NOFOLLOW,0600);
        if (self->_fd < 0 || flock(self->_fd, LOCK_EX|LOCK_NB) < 0) {
            [self fail:@"Could not lock this account. Check for another running instance."]; return;
        }
        self->_handle = mw_start_waking(root.fileSystemRepresentation,(__bridge void *)signal);
        if (!self->_handle) { [self fail:@"The account could not start."]; return; }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self->_stopped) return;
            self->_timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,0,self->_queue);
            dispatch_source_set_event_handler(self->_timer, ^{ @autoreleasepool { [weak poll]; } });
            [self setInCall:NO];
            dispatch_resume(self->_timer);
        });
    });
}

- (void)setInCall:(BOOL)inCall {
    _inCall = inCall;
    // Worker wakeups drive event delivery. This timer only catches producers
    // that omit a wakeup, or a missed frame while starting a call.
    if (_timer) dispatch_source_set_timer(_timer, DISPATCH_TIME_NOW, (inCall ? 100 : 2000)*NSEC_PER_MSEC, (inCall ? 8 : 180)*NSEC_PER_MSEC);
}
- (void)poll {
    if (!_handle) return;
    char *bytes = mw_poll(_handle);
    if (!bytes) return;
    NSData *data = [NSData dataWithBytesNoCopy:bytes length:strlen(bytes) freeWhenDone:NO];
    NSArray *batch = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    mw_free(bytes);
    if ([batch isKindOfClass:NSArray.class] && batch.count) [self emit:MWClean(batch)];
}
- (void)send:(NSDictionary *)command {
    NSString *json=MWCommandJSON(command);
    if (!json) {
        [self emit:@[@{@"type":@"Error", @"item":@"Couldn’t prepare this action. Please try again."}]];
        return;
    }
    dispatch_source_t signal=_signal;
    dispatch_async(_queue, ^{
        if (self->_handle) {
            mw_send(self->_handle,json.UTF8String);
            // Validation errors are emitted locally, outside the worker.
            if (signal) dispatch_source_merge_data(signal,1);
        }
    });
}
- (NSImage *)frame:(BOOL)local { return [self frame:local peer:nil]; }
- (NSImage *)frameForPeer:(NSString *)peer { return peer.length ? [self frame:NO peer:peer] : nil; }
- (NSImage *)frame:(BOOL)local peer:(NSString *)peer {
    __block CGImageRef frame = NULL;
    dispatch_sync(_queue, ^{
        if (!self->_handle) return;
        size_t w=0,h=0;
        unsigned char *pixels = peer ? mw_peer_frame(self->_handle,peer.UTF8String,&w,&h) :
                                           mw_frame(self->_handle,local,&w,&h);
        if (!pixels) return;
        if (w && h && w <= 8192 && h <= 8192) {
            CGColorSpaceRef space=CGColorSpaceCreateDeviceRGB();
            CGContextRef ctx=CGBitmapContextCreate(pixels,w,h,8,w*4,space,kCGImageAlphaNoneSkipLast | (CGBitmapInfo)kCGBitmapByteOrder32Big);
            if (ctx) { frame=CGBitmapContextCreateImage(ctx); CGContextRelease(ctx); }
            CGColorSpaceRelease(space);
        }
        mw_free_frame(pixels,w,h);
    });
    if (!frame) return nil;
    NSImage *image=[[NSImage alloc] initWithCGImage:frame size:NSZeroSize];
    CGImageRelease(frame);
    return image;
}
- (void)stop { [self finish:NO]; }
- (BOOL)removeAfterAcknowledgement { return [self finish:YES]; }
- (BOOL)finish:(BOOL)remove {
    __block BOOL success=NO;
    _stopped = YES;
    if (_timer) { dispatch_source_cancel(_timer); _timer=nil; }
    if (_signal) { dispatch_source_cancel(_signal); _signal=nil; }
    dispatch_sync(_queue, ^{
        if (self->_handle) {
            if (remove) success=mw_remove_account(self->_handle); else mw_stop(self->_handle);
            self->_handle=NULL;
        }
        if (self->_fd >= 0) { close(self->_fd); self->_fd=-1; }
    });
    return success;
}
#else
- (void)start {}
- (void)send:(NSDictionary *)command { NSAssert(NO, @"Demo must never submit protocol commands"); }
- (NSImage *)frame:(BOOL)local { return nil; }
- (NSImage *)frameForPeer:(NSString *)peer { return nil; }
- (void)stop {}
- (BOOL)removeAfterAcknowledgement { return NO; }
#endif
@end
