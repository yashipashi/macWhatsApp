#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
/// Search a downloaded document on a background queue. Returns a short text
/// excerpt only. Unavailable distinguishes a partial or unreadable document
/// from a complete search with no hits. Never starts a download or opens URLs.
FOUNDATION_EXPORT NSString * _Nullable MWDocumentMatch(NSDictionary *message, NSString *query,
    BOOL (^ _Nullable cancelled)(void), BOOL * _Nullable unavailable);
NS_ASSUME_NONNULL_END
