#import <Foundation/Foundation.h>

/// Parse a shared Maps link, geo URI, or a verified local pin vCard without
/// contacting Maps. The two coordinates are optional for a URL-only place.
NSDictionary * _Nullable MWAppleLocation(NSString * _Nullable text,
                                         NSDictionary * _Nullable attachmentContent);
