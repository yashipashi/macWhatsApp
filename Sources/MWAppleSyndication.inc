// Included by MWAppleAttachment.m so the separate Shared with You cache
// uses the same file validation, bounded ImageIO decoder and preview viewer.
// A page owns one lazy read-only lookup. Nothing is imported into the archive.
@implementation MWAppleSyndication {
    sqlite3 *_library;
    sqlite3_stmt *_lookup;
    BOOL _attempted;
}

- (instancetype)initWithMessagesDatabase:(NSURL *)database {
    if (!database.isFileURL || database.host.length ||
        ![database.path isEqual:[LiveMessagesFolder() stringByAppendingPathComponent:@"chat.db"]]) return nil;
    return [super init];
}

- (void)dealloc {
    sqlite3_finalize(_lookup);
    if (_library) sqlite3_close(_library);
}

- (BOOL)prepareLookup {
    if (_attempted) return _lookup!=NULL;
    _attempted=YES;
    NSString *root=SyndicationFolder(), *relative=@"database/Photos.sqlite";
    struct stat sb;
    int fd=OpenLocalFile(root,relative,YES,&sb,NULL);
    if (fd<0) return NO;
    close(fd);
    NSString *path=[root stringByAppendingPathComponent:relative];
    if (sqlite3_open_v2(path.fileSystemRepresentation,&_library,
                        SQLITE_OPEN_READONLY|SQLITE_OPEN_NOFOLLOW,NULL)!=SQLITE_OK) return NO;
    sqlite3_db_config(_library,SQLITE_DBCONFIG_DEFENSIVE,1,NULL);
    sqlite3_db_config(_library,SQLITE_DBCONFIG_TRUSTED_SCHEMA,0,NULL);
    sqlite3_busy_timeout(_library,40);
    if (sqlite3_exec(_library,"PRAGMA query_only=ON; PRAGMA temp_store=MEMORY; BEGIN",NULL,NULL,NULL)!=SQLITE_OK)
        return NO;
    // One indexed equality, never a filename search. Reject ambiguity even
    // when only one of the duplicates would otherwise be eligible.
    const char *sql=
        "SELECT a.ZUUID,a.ZKIND,a.ZBUNDLESCOPE,a.ZHIDDEN,a.ZTRASHEDSTATE,a.ZCLOUDDELETESTATE "
        "FROM ZADDITIONALASSETATTRIBUTES aa JOIN ZASSET a ON a.Z_PK=aa.ZASSET "
        "WHERE aa.ZSYNDICATIONIDENTIFIER=? COLLATE BINARY LIMIT 2";
    return sqlite3_prepare_v3(_library,sql,-1,SQLITE_PREPARE_NO_VTAB,&_lookup,NULL)==SQLITE_OK;
}

- (NSString *)assetForTransfer:(NSString *)transfer movie:(BOOL)movie {
    if (![self prepareLookup]) return nil;
    sqlite3_stmt *s=_lookup;
    NSString *asset=nil;
    if (sqlite3_bind_text(s,1,transfer.UTF8String,-1,SQLITE_TRANSIENT)==SQLITE_OK &&
        sqlite3_step(s)==SQLITE_ROW && sqlite3_column_type(s,0)==SQLITE_TEXT && sqlite3_column_bytes(s,0)==36) {
        // Kind 0 is a photo, 1 a video. Scope 3 is syndication. Require
        // explicit zero flags for hidden, trashed and cloud-deleted assets.
        int expected[]={movie ? 1 : 0,3,0,0,0};
        BOOL allowed=YES;
        for (int i=1;i<=5;i++)
            if (sqlite3_column_type(s,i)!=SQLITE_INTEGER || sqlite3_column_int64(s,i)!=expected[i-1]) allowed=NO;
        if (allowed) {
            asset=[[NSString alloc] initWithBytes:sqlite3_column_text(s,0) length:36 encoding:NSASCIIStringEncoding];
            if (sqlite3_step(s)!=SQLITE_DONE) asset=nil;
        }
    }
    sqlite3_reset(s);
    sqlite3_clear_bindings(s);
    return asset;
}

- (NSDictionary *)previewForFile:(NSString *)filename transfer:(NSString *)transfer
                         message:(NSString *)message mime:(NSString *)mime {
    NSString *root=LiveMessagesFolder();
    NSString *prefix=@"~/Library/Messages/Attachments/";
    if (![filename hasPrefix:prefix]) prefix=[root stringByAppendingString:@"/Attachments/"];
    if (![filename hasPrefix:prefix] || message.length!=36 || ![transfer hasPrefix:@"at_"] ||
        ![transfer hasSuffix:[@"_" stringByAppendingString:message]]) return nil;
    NSString *original=[filename substringFromIndex:prefix.length];
    if (!PreviewPaths(original).count || ![original.stringByDeletingLastPathComponent.lastPathComponent isEqual:transfer])
        return nil;
    NSString *ext=original.pathExtension.lowercaseString;
    BOOL video=[mime hasPrefix:@"video/"] || (!mime.length && [@[@"mov",@"mp4",@"m4v",@"mkv",@"3gp"] containsObject:ext]);
    BOOL photo=[mime hasPrefix:@"image/"] || (!mime.length && [[UTType typeWithFilenameExtension:ext] conformsToType:UTTypeImage]);
    if (!photo && !video) return nil;

    // Only an absent original can use this fallback. Do not mask an access
    // error, unsafe path, an unreadable file or an original that just arrived.
    struct stat sb;
    int fd=OpenAttachment(root,original,NO,&sb,NULL);
    if (fd>=0) { close(fd); return nil; }
    if (errno!=ENOENT && errno!=ENODATA) return nil;
    NSString *asset=[self assetForTransfer:transfer movie:video];
    NSString *jpeg=SyndicationJPEG(asset);
    if (!jpeg) return nil;
    fd=OpenLocalFile(SyndicationFolder(),jpeg,YES,&sb,NULL);
    if (fd<0) return nil;
    NSArray *identity=Identity(sb);
    NSArray *metadata=PreviewMetadata(fd,sb,identity,@"public.jpeg");
    close(fd);
    if (!metadata) return nil;
    NSString *name=original.lastPathComponent;
    NSDictionary *media=@{@"path":[SyndicationFolder() stringByAppendingPathComponent:jpeg],
        @"width":metadata[0],@"height":metadata[1],@"applePreview":@YES,@"appleVideoPoster":@(video),
        @"appleOriginal":original,@"appleRoot":root,@"appleFile":identity,@"appleSyndication":asset};
    NSDictionary *result=@{@"kind":@"image",@"name":name,@"file_name":name,@"media":media};
    return MWAppleAttachmentIsCurrent(result) ? result : nil;
}
@end
