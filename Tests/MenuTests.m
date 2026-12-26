#import "MWApp.h"
static NSDictionary *last;
@implementation MWApp
- (void)send:(MWRow *)cmd { last=cmd; }
- (NSMenu *)testMenu {
    _active=[MWAccount new];
    _store=[MWStore new];
    MWRow *chat=@{@"id":@"fake@example.invalid", @"name":@"Fixture", @"kind":@"direct"};
    [_store apply:@{@"type":@"Chats",@"items":@[chat]}];
    return [self menuForChat:chat];
}
@end
@implementation MWAccount
- (NSString *)name { return @"Test"; }
- (void)send:(MWRow *)cmd { abort(); }
@end
static void tap(NSMenu *menu,NSString *title) {
    last=nil;
    NSMenuItem *item=[menu itemWithTitle:title];
    NSCAssert(item.action && item.target,@"Missing command");
    [NSApp sendAction:item.action to:item.target from:item];
    NSCAssert([last[@"chat"] isEqual:@"fake@example.invalid"],@"Command must target original chat");
}
int main(void) {
 @autoreleasepool {
    [NSApplication.sharedApplication setActivationPolicy:NSApplicationActivationPolicyProhibited];
    MWApp *app=[MWApp new]; NSMenu *menu=[app testMenu];
    NSMenu *audio=[menu itemWithTitle:@"Audio"].submenu;
    NSMenu *sound=[audio itemWithTitle:@"Notification sound"].submenu;
    NSMenu *speed=[audio itemWithTitle:@"Voice message speed"].submenu;
    tap(speed,@"1.5×"); NSCAssert([last[@"type"] isEqual:@"SetChatVoiceSpeed"] && [last[@"speed"] isEqual:@1.5],@"speed");
    tap(speed,@"Default"); NSCAssert(!last[@"speed"],@"reset speed");
    tap(sound,@"Silent"); NSCAssert([last[@"type"] isEqual:@"SetChatSound"] && [last[@"sound"] isEqual:@"none"],@"silent");
    tap(sound,@"Default"); NSCAssert(!last[@"sound"],@"reset sound");
    tap([menu itemWithTitle:@"Mute"].submenu,@"8 hours");
    NSCAssert([last[@"type"] isEqual:@"SetMuted"] && [last[@"until"] doubleValue]>NSDate.date.timeIntervalSince1970+28798,@"mute");
    NSCAssert([menu itemWithTitle:@"Save contact…"] && [menu itemWithTitle:@"Clear chat…"] && [menu itemWithTitle:@"Delete chat…"],@"contacts and history");
    puts("Chat menu checks passed");
 }
 return 0;
}
