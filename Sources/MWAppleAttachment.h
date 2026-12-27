#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// Resolve only local, regular files inside the selected Messages folder.
/// A photo with no local original may carry media.applePreview. Its path
/// identifies a display-only image. Never export it as the original file.
/// Read media metadata off the main thread. No recorded absolute path is opened.
FOUNDATION_EXPORT NSDictionary * _Nullable MWAppleAttachment(NSURL *folder,
    NSString * _Nullable filename, NSString * _Nullable name, NSString * _Nullable mime,
    NSString * _Nullable uti);

/// As above, with a user-facing failure reason. Never expose a database path.
FOUNDATION_EXPORT NSDictionary * _Nullable MWAppleResolveAttachment(NSURL *folder,
    NSString * _Nullable filename, NSString * _Nullable name, NSString * _Nullable mime,
    NSString * _Nullable uti, NSString * _Nullable * _Nullable reason);

/// Optional, read-only Shared with You preview lookup for a single page of
/// the live Messages store. Copied databases never access the Mac's cache.
@interface MWAppleSyndication : NSObject
- (nullable instancetype)initWithMessagesDatabase:(NSURL *)database;
- (instancetype)init NS_UNAVAILABLE;
- (nullable NSDictionary *)previewForFile:(NSString *)filename transfer:(NSString *)transfer
                                 message:(NSString *)message mime:(NSString *)mime;
@end

/// Test a visible, expanded message on a background queue.
FOUNDATION_EXPORT BOOL MWAppleAttachmentNeedsRefresh(NSDictionary *row);

/// Repeat containment and file identity checks immediately before each use.
FOUNDATION_EXPORT BOOL MWAppleAttachmentIsCurrent(NSDictionary *content);

/// Decode a verified, display-only Messages preview in memory on a worker queue.
FOUNDATION_EXPORT CGImageRef _Nullable MWApplePreviewCreateImage(NSDictionary *content,
    NSUInteger maxPixelSize) CF_RETURNS_RETAINED;

/// Read one small metadata attachment in full. Reject files over maxBytes.
FOUNDATION_EXPORT NSData * _Nullable MWAppleAttachmentPrefix(NSDictionary *content, NSUInteger maxBytes);

NS_ASSUME_NONNULL_END
