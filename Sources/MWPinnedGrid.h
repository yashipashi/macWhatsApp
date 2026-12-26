#pragma once
#import <AppKit/AppKit.h>
#import "MWStore.h"

@interface MWPinnedGrid : NSView
@property (copy) void (^openChat)(NSString *jid);
@property (copy) NSMenu *(^context)(MWRow *chat);
- (void)configure:(NSArray<MWRow *> *)chats avatars:(NSDictionary *)paths selected:(NSString *)selected;
- (CGFloat)heightForWidth:(CGFloat)width;
- (void)updateAvatarForChatID:(NSString *)jid path:(NSString *)path;
@end
