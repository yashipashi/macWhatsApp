#import "MWAppleAttachment.h"
#import <AVFoundation/AVFoundation.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <sys/mount.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>
#import <errno.h>
#import <sqlite3.h>

static BOOL PlainPath(NSString *path) {
    return [path isKindOfClass:NSString.class] && path.length && path.length<PATH_MAX &&
        ![path containsString:@"\\"] && ![path containsString:@":"] && ![path containsString:@"//"] &&
        [path rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location==NSNotFound &&
        ![path.pathComponents containsObject:@".."] && ![path.pathComponents containsObject:@"."];
}

// Never resolve the database's URL or expand ~ on the host. A copied database
// may reference a different user's home. Take just the suffix beneath Attachments.
static NSString *RelativePath(NSString *root, NSString *folder, NSString *raw) {
    if (![raw isKindOfClass:NSString.class] || raw.length>3*PATH_MAX) return nil;
    NSString *path=raw;
    if ([raw.lowercaseString hasPrefix:@"file:"]) {
        NSURLComponents *parts=[NSURLComponents componentsWithString:raw];
        if (!parts || parts.port || parts.password || parts.user || parts.query || parts.fragment ||
            (parts.host.length && ![parts.host.lowercaseString isEqual:@"localhost"])) return nil;
        path=parts.path;
        if (![path hasPrefix:@"/"]) return nil;
    }
    if (!PlainPath(path) || [path hasSuffix:@"/"]) return nil;
    // Some migrated stores retain the iPhone or Data volume prefix.
    // Map only the exact standard prefixes to the selected local tree.
    if ([path hasPrefix:@"/System/Volumes/Data/Users/"])
        path=[path substringFromIndex:@"/System/Volumes/Data".length];
    for (NSString *base in @[root,folder,@"~/Library/Messages",@"Library/Messages",
                              @"/private/var/mobile/Library/SMS",@"/var/mobile/Library/SMS",@"~/Library/SMS"]) {
        NSString *prefix=[base stringByAppendingString:@"/Attachments/"];
        if ([path hasPrefix:prefix]) return [path substringFromIndex:prefix.length];
    }
    if ([path hasPrefix:@"Attachments/"]) return [path substringFromIndex:@"Attachments/".length];
    NSArray<NSString *> *parts=path.pathComponents;
    if (parts.count>6 && [parts[0] isEqual:@"/"] && [parts[1] isEqual:@"Users"] &&
        [parts[3] isEqual:@"Library"] && [parts[4] isEqual:@"Messages"] && [parts[5] isEqual:@"Attachments"])
        return [[parts subarrayWithRange:NSMakeRange(6,parts.count-6)] componentsJoinedByString:@"/"];
    return nil;
}

static int Denied(int error, NSString **reason) {
    if (reason) {
        if (error==EPERM || error==EACCES) *reason=@"Access to the local attachment was denied";
        else if (error==ENOENT) *reason=@"File missing at the path recorded by Messages";
        else if (error==ENODATA) *reason=@"Not downloaded · Open in Messages";
        else *reason=@"Couldn’t verify the local attachment";
    }
    errno=error;
    return -1;
}

// A descriptor walk avoids following even an intermediate symlink. Refuse
// other mounts, hard links, devices, pipes and unmaterialized cloud files.
static int OpenLocalFile(NSString *root, NSString *relative, BOOL owned, struct stat *metadata, NSString **reason) {
    if (!root.isAbsolutePath || !PlainPath(root) || !PlainPath(relative) || relative.isAbsolutePath)
        return Denied(EINVAL,reason);
    int flags=O_RDONLY|O_NOFOLLOW_ANY|O_NONBLOCK|O_CLOEXEC;
    int fd=open(root.fileSystemRepresentation,flags|O_DIRECTORY);
    if (fd<0) return Denied(errno,reason);
    struct statfs fs;
    struct stat base;
    if (fstatfs(fd,&fs) || !(fs.f_flags&MNT_LOCAL) || fstat(fd,&base) || (owned && base.st_uid!=getuid())) {
        close(fd); return Denied(EINVAL,reason);
    }
    NSArray *parts=relative.pathComponents;
    for (NSUInteger i=0;i<parts.count;i++) {
        BOOL last=i+1==parts.count;
        const char *component=[parts[i] fileSystemRepresentation];
        struct stat sb;
        if (!component || fstatat(fd,component,&sb,AT_SYMLINK_NOFOLLOW)) {
            int error=component ? errno : EINVAL;
            close(fd); return Denied(error,reason);
        }
        if (sb.st_dev!=base.st_dev || (owned && sb.st_uid!=getuid()) ||
            (last ? !S_ISREG(sb.st_mode) : !S_ISDIR(sb.st_mode))) {
            close(fd); return Denied(EINVAL,reason);
        }
        if (sb.st_flags&SF_DATALESS) { close(fd); return Denied(ENODATA,reason); }
        int next=openat(fd,component,flags|(last ? 0 : O_DIRECTORY));
        int error=errno;
        close(fd);
        if (next<0) return Denied(error,reason);
        fd=next;
        if (fstat(fd,metadata) || metadata->st_dev!=base.st_dev || metadata->st_ino!=sb.st_ino ||
            (last && metadata->st_nlink!=1)) { close(fd); return Denied(EINVAL,reason); }
        if ((metadata->st_flags&SF_DATALESS) || (last && metadata->st_size<=0)) {
            close(fd); return Denied(ENODATA,reason);
        }
    }
    return fd;
}

static int OpenAttachment(NSString *root, NSString *relative, BOOL preview, struct stat *metadata, NSString **reason) {
    if (!PlainPath(relative) || relative.isAbsolutePath) return Denied(EINVAL,reason);
    NSString *tree=preview ? @"Caches/Previews" : @"Attachments";
    return OpenLocalFile(root,[tree stringByAppendingPathComponent:relative],NO,metadata,reason);
}

static NSArray *Identity(struct stat s) {
    return @[@(s.st_dev),@(s.st_ino),@(s.st_size),@(s.st_mtimespec.tv_sec),@(s.st_mtimespec.tv_nsec),
             @(s.st_ctimespec.tv_sec),@(s.st_ctimespec.tv_nsec)];
}

// Older stores use at_<part>_<UUID> as the attachment directory. Preserve
// the part number and UUID spelling when deriving both types of cache key.
// Never enumerate the cache or look up a file by its basename alone.
static NSArray<NSString *> *PreviewPaths(NSString *original) {
    if (!PlainPath(original) || original.isAbsolutePath) return nil;
    NSArray<NSString *> *parts=original.pathComponents;
    if (parts.count!=4) return nil;
    NSString *identifier=parts[2], *guid=identifier;
    BOOL numbered=[identifier hasPrefix:@"at_"];
    if (numbered) {
        NSArray<NSString *> *fields=[identifier componentsSeparatedByString:@"_"];
        if (fields.count!=3 || !fields[1].length || fields[1].length>20 ||
            [fields[1] rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"0123456789"].invertedSet].location!=NSNotFound)
            return nil;
        guid=fields[2];
    }
    NSUUID *uuid=guid.length==36 ? [[NSUUID alloc] initWithUUIDString:guid] : nil;
    if (!uuid || [guid caseInsensitiveCompare:uuid.UUIDString]!=NSOrderedSame) return nil;
    NSCharacterSet *nonHex=[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"].invertedSet;
    for (NSUInteger i=0;i<2;i++)
        if (parts[i].length!=2 || [parts[i] rangeOfCharacterFromSet:nonHex].location!=NSNotFound) return nil;
    if ([parts[3] hasPrefix:@"."] || !parts[3].pathExtension.length) return nil;
    NSString *stem=[@"Attachments" stringByAppendingPathComponent:original.stringByDeletingPathExtension];
    NSArray *paths=@[[stem stringByAppendingString:@"-preview.ktx"],[stem stringByAppendingString:@"-preflight.ktx"]];
    if (!numbered) return paths;
    return [paths arrayByAddingObject:[NSString stringWithFormat:@"Search/Photos-%@.png",identifier]];
}

static NSString *LiveMessagesFolder(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Messages"];
}

static NSString *SyndicationFolder(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Photos/Libraries/Syndication.photoslibrary"];
}

// Derive the only allowed JPEG path from the asset UUID. No database
// filename or arbitrary Photos library path is ever followed.
static NSString *SyndicationJPEG(NSString *asset) {
    if (![asset isKindOfClass:NSString.class] || asset.length!=36 ||
        ![[[NSUUID alloc] initWithUUIDString:asset].UUIDString isEqual:asset]) return nil;
    return [NSString stringWithFormat:@"scopes/syndication/resources/derivatives/masters/%@/%@_4_5005_c.jpeg",
            [asset substringToIndex:1],asset];
}

static int OpenCurrent(NSDictionary *content, struct stat *sb) {
    NSDictionary *media=content[@"media"];
    if (![media isKindOfClass:NSDictionary.class]) return -1;
    NSString *root=media[@"appleRoot"], *path=media[@"path"];
    if (![root isKindOfClass:NSString.class] || ![path isKindOfClass:NSString.class]) return -1;
    BOOL preview=[media[@"applePreview"] boolValue];
    if (media[@"appleSyndication"]) {
        NSString *jpeg=SyndicationJPEG(media[@"appleSyndication"]);
        if (!preview || ![root isEqual:LiveMessagesFolder()] || !jpeg ||
            ![path isEqual:[SyndicationFolder() stringByAppendingPathComponent:jpeg]] ||
            !PreviewPaths(media[@"appleOriginal"]).count) return -1;
        int fd=OpenLocalFile(SyndicationFolder(),jpeg,YES,sb,NULL);
        if (fd>=0 && ![Identity(*sb) isEqual:media[@"appleFile"]]) { close(fd); return -1; }
        return fd;
    }
    NSString *prefix=[root stringByAppendingString:preview ? @"/Caches/Previews/" : @"/Attachments/"];
    if (![path hasPrefix:prefix]) return -1;
    NSString *relative=[path substringFromIndex:prefix.length];
    if (preview && ![PreviewPaths(media[@"appleOriginal"]) containsObject:relative]) return -1;
    int fd=OpenAttachment(root,relative,preview,sb,NULL);
    if (fd>=0 && ![Identity(*sb) isEqual:media[@"appleFile"]]) { close(fd); return -1; }
    return fd;
}

BOOL MWAppleAttachmentIsCurrent(NSDictionary *content) {
    struct stat sb;
    int fd=OpenCurrent(content,&sb);
    if (fd<0) return NO;
    close(fd);
    return YES;
}

static NSData *ReadSmallFile(NSDictionary *content, NSUInteger maxBytes) {
    struct stat sb;
    int fd=OpenCurrent(content,&sb);
    if (fd<0) return nil;
    NSMutableData *data=nil;
    if ((uint64_t)sb.st_size<=maxBytes && sb.st_size<=8*1024*1024) {
        data=[NSMutableData dataWithLength:(NSUInteger)sb.st_size];
        if (pread(fd,data.mutableBytes,data.length,0)!=sb.st_size || fstat(fd,&sb) ||
            ![Identity(sb) isEqual:content[@"media"][@"appleFile"]]) data=nil;
    }
    close(fd);
    return data;
}

NSData *MWAppleAttachmentPrefix(NSDictionary *content, NSUInteger maxBytes) {
    if ([content[@"media"][@"applePreview"] boolValue]) return nil;
    return ReadSmallFile(content,maxBytes);
}

static size_t ReadAt(void *info, void *buffer, off_t offset, size_t count) {
    ssize_t bytes=pread(*(int *)info,buffer,count,offset);
    return bytes>0 ? (size_t)bytes : 0;
}

static const NSUInteger PreviewByteLimit=8*1024*1024;
static const NSUInteger PreviewSideLimit=4096;

static NSString *PreviewType(NSString *path) {
    if ([path hasSuffix:@".jpeg"]) return @"public.jpeg";
    return [path hasSuffix:@".png"] ? @"public.png" : @"com.apple.atx";
}

static BOOL ImageDimensions(CGImageSourceRef source, CGSize *size, NSString *previewType) {
    NSString *type=(__bridge NSString *)CGImageSourceGetType(source);
    if (previewType && (![type isEqual:previewType] || CGImageSourceGetCount(source)!=1)) return NO;
    if (!type || [type isEqual:@"com.adobe.pdf"] || [type isEqual:@"public.svg-image"]) return NO;
    NSDictionary *properties=CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source,0,NULL));
    CGFloat w=[properties[(__bridge NSString *)kCGImagePropertyPixelWidth] doubleValue];
    CGFloat h=[properties[(__bridge NSString *)kCGImagePropertyPixelHeight] doubleValue];
    NSInteger orientation=[properties[(__bridge NSString *)kCGImagePropertyOrientation] integerValue];
    *size=orientation>=5 && orientation<=8 ? CGSizeMake(h,w) : CGSizeMake(w,h);
    CGFloat limit=previewType ? PreviewSideLimit : 100000;
    return w>0 && h>0 && w<=limit && h<=limit;
}

static BOOL ImageSize(int fd, off_t length, CGSize *size, NSString *previewType) {
    CGDataProviderDirectCallbacks callbacks={ .getBytesAtPosition=ReadAt };
    CGDataProviderRef data=CGDataProviderCreateDirect(&fd,length,&callbacks);
    if (!data) return NO;
    CGImageSourceRef source=CGImageSourceCreateWithDataProvider(data,NULL);
    CGDataProviderRelease(data);
    if (!source) return NO;
    BOOL valid=ImageDimensions(source,size,previewType);
    CFRelease(source);
    return valid;
}

CGImageRef MWApplePreviewCreateImage(NSDictionary *content, NSUInteger maxPixelSize) {
    if (![content[@"media"][@"applePreview"] boolValue] || !maxPixelSize) return NULL;
    NSData *bytes=ReadSmallFile(content,PreviewByteLimit);
    if (!bytes) return NULL;
    CGImageSourceRef source=CGImageSourceCreateWithData((__bridge CFDataRef)bytes,NULL);
    if (!source) return NULL;
    CGImageRef image=NULL;
    CGSize size=CGSizeZero;
    if (ImageDimensions(source,&size,PreviewType(content[@"media"][@"path"]))) {
        NSDictionary *options=@{(__bridge id)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
            (__bridge id)kCGImageSourceCreateThumbnailWithTransform:@YES,
            (__bridge id)kCGImageSourceShouldCacheImmediately:@YES,
            (__bridge id)kCGImageSourceThumbnailMaxPixelSize:@(MIN(maxPixelSize,PreviewSideLimit))};
        image=CGImageSourceCreateThumbnailAtIndex(source,0,(__bridge CFDictionaryRef)options);
    }
    CFRelease(source);
    if (image && !MWAppleAttachmentIsCurrent(content)) { CGImageRelease(image); return NULL; }
    return image;
}

// Read just track metadata on the history queue. Never follow external
// QuickTime references or aliases inside a local attachment.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
static NSString *MovieOrAudio(NSString *path, CGSize *size, NSInteger *seconds) {
    if ([@[@"caf",@"aiff",@"wav",@"aac",@"mp3",@"amr",@"flac"] containsObject:path.pathExtension.lowercaseString]) {
        AVAudioFile *audio=[[AVAudioFile alloc] initForReading:[NSURL fileURLWithPath:path] error:NULL];
        double rate=audio.fileFormat.sampleRate;
        if (rate>0 && audio.length>0 && audio.length/rate<INT_MAX) {
            *seconds=(NSInteger)ceil(audio.length/rate);
            return @"audio";
        }
    }
    AVURLAsset *asset=[AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:path] options:@{
        AVURLAssetReferenceRestrictionsKey:@(AVAssetReferenceRestrictionForbidAll),
        AVURLAssetShouldSupportAliasDataReferencesKey:@NO,
        AVURLAssetPreferPreciseDurationAndTimingKey:@NO}];
    AVAssetTrack *track=[asset tracksWithMediaType:AVMediaTypeVideo].firstObject;
    if (!track && ![asset tracksWithMediaType:AVMediaTypeAudio].count) return nil;
    double duration=CMTimeGetSeconds(asset.duration);
    if (duration>0 && duration<INT_MAX) *seconds=(NSInteger)ceil(duration);
    if (!track) return @"audio";
    CGSize transformed=CGSizeApplyAffineTransform(track.naturalSize,track.preferredTransform);
    CGFloat w=fabs(transformed.width),h=fabs(transformed.height);
    if (w>0 && w<=100000 && h>0 && h<=100000) *size=CGSizeMake(round(w),round(h));
    return @"video";
}
#pragma clang diagnostic pop

// Cache metadata only. Every lookup, including a cache hit, still opens
// the requested file through the verified tree and checks its identity.
static NSCache *MediaMetadata(void) {
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache=[NSCache new];
        cache.countLimit=512;
    });
    return cache;
}

static NSArray *PreviewMetadata(int fd, struct stat sb, NSArray *identity, NSString *expected) {
    NSArray *key=@[identity,expected];
    NSArray *metadata=[MediaMetadata() objectForKey:key];
    if (!metadata) {
        CGSize size=CGSizeZero;
        if (sb.st_size<=PreviewByteLimit && ImageSize(fd,sb.st_size,&size,expected)) {
            metadata=@[@(size.width),@(size.height)];
            [MediaMetadata() setObject:metadata forKey:key];
        }
    }
    return metadata;
}

#include "MWAppleSyndication.inc"

static NSDictionary *PhotoPreview(NSString *root, NSString *original, NSString *name,
                                  NSArray *partial, NSString *beforePath) {
    for (NSString *relative in PreviewPaths(original)) {
        NSString *path=[[root stringByAppendingPathComponent:@"Caches/Previews"] stringByAppendingPathComponent:relative];
        if ([path isEqual:beforePath]) break;
        struct stat sb;
        int fd=OpenAttachment(root,relative,YES,&sb,NULL);
        if (fd<0) continue;
        NSArray *identity=Identity(sb);
        NSArray *metadata=PreviewMetadata(fd,sb,identity,PreviewType(relative));
        close(fd);
        if (!metadata) continue;
        NSMutableDictionary *media=[@{@"path":path,@"width":metadata[0],@"height":metadata[1],@"applePreview":@YES,
            @"appleOriginal":original,@"appleRoot":root,@"appleFile":identity} mutableCopy];
        if (partial) media[@"applePartial"]=partial;
        NSDictionary *result=@{@"kind":@"image",@"name":name,@"file_name":name,@"media":media.copy};
        if (MWAppleAttachmentIsCurrent(result)) return result;
    }
    return nil;
}

BOOL MWAppleAttachmentNeedsRefresh(NSDictionary *row) {
    if (![row[@"apple"] boolValue]) return NO;
    NSDictionary *content=row[@"content"];
    NSDictionary *media=content[@"media"];
    if ([row[@"appleUnavailable"] boolValue] || (media && !MWAppleAttachmentIsCurrent(content))) return YES;
    if (![media[@"applePreview"] boolValue]) return NO;
    // Downloads and higher-quality previews can arrive without a WAL write.
    // Avoid repeatedly decoding an incomplete original until it changes.
    NSString *root=media[@"appleRoot"], *original=media[@"appleOriginal"];
    struct stat sb;
    int fd=OpenAttachment(root,original,NO,&sb,NULL);
    if (fd>=0) {
        close(fd);
        if (![media[@"applePartial"] isEqual:Identity(sb)]) return YES;
    }
    if ([media[@"path"] hasSuffix:@"-preview.ktx"]) return NO;
    if ([media[@"appleVideoPoster"] boolValue]) return NO;
    return PhotoPreview(root,original,content[@"name"] ?: @"",nil,media[@"path"])!=nil;
}

NSDictionary *MWAppleAttachment(NSURL *folder, NSString *filename, NSString *name, NSString *mime, NSString *uti) {
    return MWAppleResolveAttachment(folder,filename,name,mime,uti,NULL);
}

NSDictionary *MWAppleResolveAttachment(NSURL *folder, NSString *filename, NSString *name, NSString *mime,
                                        NSString *uti, NSString **reason) {
    if (reason) *reason=@"Couldn’t verify the local attachment";
    if (![filename isKindOfClass:NSString.class] || !filename.length) {
        if (reason) *reason=@"Unavailable · Messages has no local file path";
        return nil;
    }
    if (!folder.isFileURL || (folder.host.length && ![folder.host.lowercaseString isEqual:@"localhost"])) return nil;
    // Resolve the system's /var and /tmp aliases, never the Attachments tree.
    char parent[PATH_MAX];
    if (!realpath(folder.URLByDeletingLastPathComponent.fileSystemRepresentation,parent)) {
        Denied(errno,reason); return nil;
    }
    NSString *root=[[NSString stringWithUTF8String:parent] stringByAppendingPathComponent:folder.lastPathComponent];
    NSString *relative=RelativePath(root,folder.path,filename);
    if (!relative.length) return nil;
    struct stat sb;
    NSString *failure=nil;
    int fd=OpenAttachment(root,relative,NO,&sb,&failure);
    int error=errno;
    // A plain path can contain an escaped leaf even outside a file URL.
    // Prefer a literal file. Decode once only when Messages independently
    // supplies that exact transfer name, never changing the parent directory.
    if (fd<0 && error==ENOENT &&
        ![filename.lowercaseString hasPrefix:@"file:"] && [relative.lastPathComponent containsString:@"%"] &&
        PlainPath(name) && ![name containsString:@"/"] &&
        [relative.lastPathComponent.stringByRemovingPercentEncoding isEqual:name]) {
        relative=[relative.stringByDeletingLastPathComponent stringByAppendingPathComponent:name];
        fd=OpenAttachment(root,relative,NO,&sb,&failure);
        error=errno;
    }
    if (!PlainPath(name) || name.length>255 || [name containsString:@"/"]) name=relative.lastPathComponent;
    UTType *type=uti.length ? [UTType typeWithIdentifier:uti] : nil;
    UTType *ext=relative.pathExtension.length ? [UTType typeWithFilenameExtension:relative.pathExtension] : nil;
    NSString *kind=@"document";
    NSInteger seconds=0;
    CGSize size=CGSizeZero;
    NSString *lower=mime.lowercaseString;
    NSString *suffix=relative.pathExtension.lowercaseString;
    NSArray *images=@[@"jpg",@"jpeg",@"png",@"bmp",@"tiff",@"tif",@"heic",@"heif",@"gif",@"webp",@"avif"];
    NSArray *movies=@[@"mov",@"mp4",@"m4v",@"3gp",@"m4a",@"mp3",@"aac",@"caf",@"aiff",@"amr",@"wav",@"flac"];
    BOOL image=[images containsObject:suffix] || [lower hasPrefix:@"image/"] ||
               [type conformsToType:UTTypeImage] || [ext conformsToType:UTTypeImage];
    BOOL canPreview=image && (!lower.length || [lower hasPrefix:@"image/"]);
    if (fd<0) {
        // Do not fall back after a permission error, unsafe file, or invalid path.
        NSDictionary *preview=nil;
        if ((error==ENOENT || error==ENODATA) && canPreview)
            preview=PhotoPreview(root,relative,name,nil,nil);
        if (reason) *reason=preview ? nil : failure;
        return preview;
    }
    NSString *path=[[root stringByAppendingPathComponent:@"Attachments"] stringByAppendingPathComponent:relative];
    BOOL av=[movies containsObject:suffix] || [lower hasPrefix:@"video/"] || [lower hasPrefix:@"audio/"] ||
            [type conformsToType:UTTypeAudiovisualContent] || [ext conformsToType:UTTypeAudiovisualContent];
    NSArray *identity=Identity(sb);
    if (image || av) {
        NSArray *key=@[identity, image ? @"image" : @"av"];
        NSArray *metadata=[MediaMetadata() objectForKey:key];
        if (metadata) {
            kind=metadata[0];
            size=CGSizeMake([metadata[1] doubleValue],[metadata[2] doubleValue]);
            seconds=[metadata[3] integerValue];
        } else {
            kind=image ? (ImageSize(fd,sb.st_size,&size,nil) ? @"image" : nil) : MovieOrAudio(path,&size,&seconds);
            if (kind) [MediaMetadata() setObject:@[kind,@(size.width),@(size.height),@(seconds)] forKey:key];
        }
    }
    close(fd);
    if (!kind) {
        NSDictionary *preview=canPreview ? PhotoPreview(root,relative,name,identity,nil) : nil;
        if (reason) *reason=preview ? nil : @"Local file couldn’t be decoded";
        return preview;
    }
    NSDictionary *result=@{@"kind":kind,@"name":name,@"file_name":name,@"seconds":@(seconds),
        @"media":@{@"path":path,@"size":@(sb.st_size),@"width":@(size.width),@"height":@(size.height),
                   @"appleRoot":root,@"appleFile":identity}};
    if (!MWAppleAttachmentIsCurrent(result)) return nil;
    if (reason) *reason=nil;
    return result;
}
