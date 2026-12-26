#import <Foundation/Foundation.h>

// Shared by the AppKit controllers on the main thread. Only pass display
// strings to MWL. Identifiers, message text and names stay in their own form.
NSArray<NSString *> *MWLanguageCodes(void);
NSArray<NSString *> *MWLanguageNames(void);
NSString *MWResolveLanguage(NSString *choice, NSArray<NSString *> *preferred);
BOOL MWConfigureLanguage(NSString *choice, NSArray<NSString *> *preferred, NSURL *resources);
NSString *MWLanguage(void);
BOOL MWRightToLeft(void);
NSString *MWL(NSString *source);
NSString *MWLC(NSString *context, NSString *source);
NSString *MWLCount(NSString *one, NSString *many, NSUInteger count);
NSString *MWLFill(NSString *source, NSDictionary<NSString *,NSString *> *values);
