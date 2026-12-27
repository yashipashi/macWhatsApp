// Synthetic files only. Never open a user's archive or contact a link.
#import "MWAppleAttachment.h"
#import "MWSharedExport.h"
#import "ApplePreviewFixture.h"
#import <assert.h>
#import <sys/stat.h>

static void reject(NSDictionary *item, NSURL *destination) {
    NSError *error=nil;
    assert(!MWExportSharedItem(item,destination,&error) && error);
}

int main(void) {
    @autoreleasepool {
        NSFileManager *fm=NSFileManager.defaultManager;
        NSURL *dir=[fm.temporaryDirectory URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
        NSURL *attachments=[dir URLByAppendingPathComponent:@"Attachments" isDirectory:YES];
        assert([fm createDirectoryAtURL:attachments withIntermediateDirectories:YES attributes:nil error:NULL]);
        NSURL *src=[attachments URLByAppendingPathComponent:@"report.bin"];
        NSURL *dest=[dir URLByAppendingPathComponent:@"copy.bin"];
        NSMutableData *data=[NSMutableData dataWithLength:9*1024*1024+13];
        memset(data.mutableBytes,0x5A,data.length);
        assert([data writeToURL:src atomically:YES]);
        NSDictionary *file=@{@"path":src.path,@"fileName":@"../Export.bin"};
        assert([MWSharedExportName(file) isEqual:@"Export.bin"]);
        assert([MWSharedExportName(@{@"path":src.path,@"fileName":@"foo:bar"}) isEqual:@"report.bin"]);
        assert([MWSharedExportName(@{@"fileName":@".hidden"}) isEqual:@"Attachment"]);
        assert(MWExportSharedItem(file,dest,NULL));
        assert([[NSData dataWithContentsOfURL:dest] isEqual:data]);
        reject(file,src);
        reject(file,attachments);
        reject(file,[NSURL URLWithString:@"https://example.invalid/"]);
        assert([[NSData dataWithContentsOfURL:src] isEqual:data]);
        NSURL *alias=[dir URLByAppendingPathComponent:@"alias"];
        assert([fm createSymbolicLinkAtURL:alias withDestinationURL:src error:NULL]);
        reject(file,alias);
        reject(@{@"path":alias.path},dest);
        reject(@{@"path":@"relative.bin"},dest);
        NSURL *pipe=[dir URLByAppendingPathComponent:@"pipe"];
        assert(mkfifo(pipe.fileSystemRepresentation,0600)==0);
        reject(@{@"path":pipe.path},dest);
        assert([[NSData dataWithContentsOfURL:dest] isEqual:data]);

        NSDictionary *apple=MWAppleAttachment(dir,src.path,@"Report.bin",nil,nil);
        assert(apple && MWAppleAttachmentIsCurrent(apple));
        NSString *path=apple[@"media"][@"path"];
        NSDictionary *row=@{@"path":path,@"appleContent":apple};
        assert(MWExportSharedItem(row,dest,NULL));
        assert((MWExportSharedItem(@{@"path":path,@"apple":@YES,@"content":apple},dest,NULL)));
        reject(@{@"path":dest.path,@"appleContent":apple},src);
        reject(@{@"path":path,@"apple":@YES},dest);
        reject(@{@"path":path,@"id":@"apple:13:part:1"},dest);
        assert([@"changed" writeToURL:src atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
        reject(row,dest);
        assert([[NSData dataWithContentsOfURL:dest] isEqual:data]);

        NSURL *location=[dir URLByAppendingPathComponent:@"site.webloc"];
        NSDictionary *link=@{@"url":@"https://example.invalid/path?x=1&y=2"};
        assert([MWSharedExportName(link) isEqual:@"example.invalid.webloc"]);
        assert(MWExportSharedItem(link,location,NULL));
        for (NSString *bad in @[@"file:///private/",@"javascript:alert(1)",@"invalid",@"https://"])
            reject(@{@"url":bad},location);
        assert([[NSDictionary dictionaryWithContentsOfURL:location error:NULL][@"URL"] isEqual:link[@"url"]]);
        assert([fm contentsOfDirectoryAtPath:dir.path error:NULL].count==5);
        NSDictionary *preview=MWTestPreviewContent(dir);
        reject(@{@"apple":@YES,@"content":preview,@"path":preview[@"media"][@"path"]},dest);
        reject(@{@"appleContent":preview,@"path":preview[@"media"][@"path"]},dest);
        assert([[NSData dataWithContentsOfURL:dest] isEqual:data]);
        assert([fm removeItemAtURL:dir error:NULL]);
        puts("PASS shared Save As copies, Messages identity, web locations and atomic failure handling");
    }
    return 0;
}
