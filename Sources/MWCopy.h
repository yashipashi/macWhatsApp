#import <Foundation/Foundation.h>

// A missing hint requests display-name fallback. An empty hint requests
// the actual name for a mention. Only an outgoing message header sets own.
typedef NSString *(^MWCopyResolver)(NSString *sender, NSString *hint, BOOL own);

// Pass nil to copy the entire row, including messages outside the viewport.
NSString *MWCopyLine(NSDictionary *message, NSString *selectedBody, MWCopyResolver resolve);
NSString *MWPlainBody(NSDictionary *message, MWCopyResolver resolve);
