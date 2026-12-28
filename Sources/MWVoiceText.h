#import <Foundation/Foundation.h>

// Some recognizers emit only pauses (", , , ,") or formatting marks. Keep
// even a single letter or number, including non-Latin text, but don't count
// combining marks or phonetic modifier letters such as the apostrophe ʼ.
static inline BOOL MWVoiceHasWords(NSString * _Nullable value) {
    return value.length && [value rangeOfString:@"[\\p{Lu}\\p{Ll}\\p{Lt}\\p{Lo}\\p{N}]"
        options:NSRegularExpressionSearch].location != NSNotFound;
}
