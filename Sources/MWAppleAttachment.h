#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Resolve only downloaded, regular files inside the selected Messages folder.
/// Read media metadata off the main thread. No recorded absolute path is opened.
FOUNDATION_EXPORT NSDictionary * _Nullable MWAppleAttachment(NSURL *folder,
    NSString * _Nullable filename, NSString * _Nullable name, NSString * _Nullable mime,
    NSString * _Nullable uti);

/// As above, with a user-facing failure reason. Never expose a database path.
FOUNDATION_EXPORT NSDictionary * _Nullable MWAppleResolveAttachment(NSURL *folder,
    NSString * _Nullable filename, NSString * _Nullable name, NSString * _Nullable mime,
    NSString * _Nullable uti, NSString * _Nullable * _Nullable reason);

/// Test a visible, expanded message on a background queue.
FOUNDATION_EXPORT BOOL MWAppleAttachmentNeedsRefresh(NSDictionary *row);

/// Repeat containment and file identity checks immediately before each use.
FOUNDATION_EXPORT BOOL MWAppleAttachmentIsCurrent(NSDictionary *content);

/// Read one small metadata attachment in full. Reject files over maxBytes.
FOUNDATION_EXPORT NSData * _Nullable MWAppleAttachmentPrefix(NSDictionary *content, NSUInteger maxBytes);

NS_ASSUME_NONNULL_END
