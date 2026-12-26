#pragma once
#import "MWStore.h"

// Sidebar-only collection. Never create a chat or send this identifier to
// the engine, even when this is the only tile in the pinned grid.
#define MWMutedGroupsID @"mw:muted-groups"
#define MWMutedGroupsFilter @"Muted Groups"

@interface MWMutedGroups : NSObject
- (instancetype)initWithAccount:(NSString *)uid defaults:(NSUserDefaults *)defaults;
@property (nonatomic) BOOL enabled;
@property (nonatomic, readonly) NSTimeInterval nextExpiry;
@property (nonatomic, readonly) NSArray<MWRow *> *chats, *groups;
@property (nonatomic, readonly) NSUInteger unread;
@property (nonatomic, readonly) BOOL markedUnread;
- (void)partition:(NSArray<MWRow *> *)visible;
- (BOOL)includes:(MWRow *)chat;
- (BOOL)keptInChats:(NSString *)jid;
- (void)setKeptInChats:(BOOL)keep forChat:(NSString *)jid;
@end
