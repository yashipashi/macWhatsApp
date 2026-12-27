#import "MWSharedExport.h"
#import "MWAppleAttachment.h"
#import <copyfile.h>
#import <fcntl.h>
#import <sys/stat.h>
#import <unistd.h>

static NSURL *WebLink(id value) {
    if ([value isKindOfClass:NSURL.class]) value=[value absoluteString];
    if (![value isKindOfClass:NSString.class] || [value length]>65536 ||
        [value rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location!=NSNotFound) return nil;
    NSURL *url=[NSURL URLWithString:value];
    return url.host.length && [@[@"https",@"http"] containsObject:url.scheme.lowercaseString] ? url : nil;
}

static NSString *SafeName(id value) {
    if (![value isKindOfClass:NSString.class] || [value length]>4096) return nil;
    NSString *name=[[value lastPathComponent] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!name.length || [name hasPrefix:@"."] || [name containsString:@"/"] ||
        [name containsString:@":"] || [name containsString:@"\\"] ||
        [name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location!=NSNotFound ||
        [name.decomposedStringWithCanonicalMapping lengthOfBytesUsingEncoding:NSUTF8StringEncoding]>240) return nil;
    return name;
}

NSString *MWSharedExportName(NSDictionary *item) {
    NSString *name=SafeName(item[@"fileName"]);
    if (item[@"url"]) {
        name=name ?: SafeName(WebLink(item[@"url"]).host) ?: @"Link";
        return [name.pathExtension.lowercaseString isEqual:@"webloc"] ? name : [name stringByAppendingString:@".webloc"];
    }
    return name ?: SafeName(item[@"path"]) ?: @"Attachment";
}

// Same fields as the Messages reader's appleFile. Compare the actual open
// descriptor before and after the copy, even if the path changes meanwhile.
static NSArray *Identity(struct stat st) {
    return @[@(st.st_dev),@(st.st_ino),@(st.st_size),@(st.st_mtimespec.tv_sec),
             @(st.st_mtimespec.tv_nsec),@(st.st_ctimespec.tv_sec),@(st.st_ctimespec.tv_nsec)];
}

static int CopyAttachment(NSDictionary *item, int output, const struct stat *existing) {
    NSString *path=item[@"path"];
    if (![path isKindOfClass:NSString.class] || !path.isAbsolutePath ||
        [path rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location!=NSNotFound) return EINVAL;
    NSDictionary *apple=item[@"appleContent"];
    if (apple || [item[@"apple"] boolValue] || [item[@"id"] hasPrefix:@"apple:"]) {
        apple=apple ?: item[@"content"];
        if (![apple isKindOfClass:NSDictionary.class] || [apple[@"media"][@"applePreview"] boolValue] ||
            !MWAppleAttachmentIsCurrent(apple) ||
            ![path isEqual:apple[@"media"][@"path"]]) return ESTALE;
    }
    int input=open(path.fileSystemRepresentation,O_RDONLY|O_NONBLOCK|O_CLOEXEC|(apple ? O_NOFOLLOW_ANY : O_NOFOLLOW));
    if (input<0) return errno;
    struct stat src, after, written;
    int err=0;
    if (fstat(input,&src)) err=errno;
    else if (!S_ISREG(src.st_mode) || src.st_size<=0 || (src.st_flags&SF_DATALESS) ||
             (existing && existing->st_dev==src.st_dev && existing->st_ino==src.st_ino)) err=EINVAL;
    else if (apple && ![Identity(src) isEqual:apple[@"media"][@"appleFile"]]) err=ESTALE;
    else if (fcopyfile(input,output,NULL,COPYFILE_DATA) || fstat(input,&after) || fstat(output,&written)) err=errno ?: EIO;
    else if (written.st_size!=src.st_size || ![Identity(src) isEqual:Identity(after)] ||
             (apple && !MWAppleAttachmentIsCurrent(apple))) err=ESTALE;
    close(input);
    return err;
}

static int WriteLink(id value, int output) {
    NSURL *url=WebLink(value);
    if (!url) return EINVAL;
    NSData *data=[NSPropertyListSerialization dataWithPropertyList:@{@"URL":url.absoluteString}
        format:NSPropertyListXMLFormat_v1_0 options:0 error:NULL];
    if (!data.length) return EINVAL;
    return write(output,data.bytes,data.length)==(ssize_t)data.length ? 0 : EIO;
}

// Write a private sibling first. Any failed validation or I/O leaves the
// user's existing file alone. Never follow a destination symlink.
static int Save(NSDictionary *item, int directory, const char *name) {
    struct stat existing, current;
    BOOL replace=fstatat(directory,name,&existing,AT_SYMLINK_NOFOLLOW)==0;
    if (!replace && errno!=ENOENT) return errno;
    if (replace && !S_ISREG(existing.st_mode)) return EINVAL;
    NSString *stage=[@".macWhatsApp-" stringByAppendingString:NSUUID.UUID.UUIDString];
    const char *tmp=stage.fileSystemRepresentation;
    int output=openat(directory,tmp,O_WRONLY|O_CREAT|O_EXCL|O_CLOEXEC|O_NOFOLLOW,0600);
    if (output<0) return errno;
    int err=item[@"url"] ? WriteLink(item[@"url"],output) : CopyAttachment(item,output,replace ? &existing : NULL);
    if (!err && fsync(output)) err=errno;
    if (close(output) && !err) err=errno;
    if (!err && replace && (fstatat(directory,name,&current,AT_SYMLINK_NOFOLLOW) ||
        ![Identity(existing) isEqual:Identity(current)])) err=ESTALE;
    if (!err && renameatx_np(directory,tmp,directory,name,replace ? 0 : RENAME_EXCL)) err=errno;
    if (err) unlinkat(directory,tmp,0);
    return err;
}

BOOL MWExportSharedItem(NSDictionary *item, NSURL *destination, NSError **error) {
    int err=EINVAL;
    if (destination.isFileURL && (!destination.host.length || [destination.host.lowercaseString isEqual:@"localhost"]) &&
        destination.path.isAbsolutePath && !destination.hasDirectoryPath && destination.lastPathComponent.length) {
        int directory=open(destination.URLByDeletingLastPathComponent.fileSystemRepresentation,O_RDONLY|O_DIRECTORY|O_CLOEXEC);
        if (directory<0) err=errno;
        else {
            err=Save(item,directory,destination.lastPathComponent.fileSystemRepresentation);
            close(directory);
        }
    }
    if (err && error) *error=[NSError errorWithDomain:NSPOSIXErrorDomain code:err userInfo:nil];
    return err==0;
}
