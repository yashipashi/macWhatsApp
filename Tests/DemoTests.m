// This target links only MWStore and MWDemo. No engine or application delegate.
#import "MWApp.h"
#import "MWDemo.h"

@implementation MWAccount
- (NSString *)name { return self.store.me[@"name"]; }
- (void)send:(MWRow *)command {
    [MWDemo handle:command account:self];
    // Deliver the batch MWDemo posted to the main queue.
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
}
@end

int main(void) {
    @autoreleasepool {
        MWAccount *account=[MWAccount new];
        MWStore *s=[MWStore new];
        account.demo=YES; account.store=s;
        __block NSUInteger batches=0;
        __block NSArray *sharedLinks;
        account.route=^(NSArray *batch) {
            batches++;
            for (MWRow *event in batch) {
                if ([event[@"type"] isEqual:@"ChatShared"]) sharedLinks=event[@"links"];
                [s apply:event];
            }
        };
        [MWDemo start:account];
        NSString *jid=@"trail@g.us";
        NSCAssert([s list:@"All"].count>=10 && [[s list:@"All"].firstObject[@"id"] isEqual:jid],@"Initial order");
        NSCAssert(s.drafts.count && s.contacts.count && [s list:@"Archived"].count,@"Roster");
        s.selection=jid;
        [account send:@{@"type":@"LoadChat",@"chat":jid}];
        NSCAssert(s.messages.count==8 && !s.archiveExhausted,@"First page");
        [account send:s.older];
        NSCAssert(s.messages.count>8 && s.archiveExhausted,@"History");
        NSString *poll=nil;
        for (MWRow *m in s.messages) if ([m[@"content"][@"kind"] isEqual:@"poll"]) poll=m[@"id"];
        NSCAssert(poll,@"Poll missing");
        [account send:@{@"type":@"VotePoll",@"chat":jid,@"message":poll,@"choices":@[@2]}];
        NSCAssert([[[s message:poll][@"content"][@"state"][@"counts"] lastObject] integerValue]==1,@"Vote");
        [account send:@{@"type":@"SendText",@"chat":jid,@"text":@"Spare boots?",@"quoting":poll}];
        MWRow *last=s.messages.lastObject;
        NSCAssert([last[@"quoted"][@"id"] isEqual:poll],@"Reply");
        [account send:@{@"type":@"EditText",@"chat":jid,@"text":@"Spare boots and socks?",@"id":last[@"id"]}];
        s.search=@"socks";
        [account send:@{@"type":@"SearchMessages",@"query":s.search}];
        NSCAssert([s.hits.firstObject[@"id"] isEqual:last[@"id"]],@"Edited search");
        [account send:@{@"type":@"React",@"chat":jid,@"message":last[@"id"],@"emoji":@"🥾"}];
        NSCAssert([[[s.messages.lastObject[@"reactions"] firstObject] objectForKey:@"emoji"] isEqual:@"🥾"],@"Reaction");
        [account send:@{@"type":@"DeleteLocal",@"chat":jid,@"id":last[@"id"]}];
        NSCAssert(![s message:last[@"id"]],@"Delete");
        [account send:@{@"type":@"ListChatShared",@"chat":jid}];
        NSCAssert(sharedLinks.count==1 && [s message:[sharedLinks.firstObject objectForKey:@"message"]],@"Shared links");
        [account send:@{@"type":@"UpdateLabel",@"id":@"outdoors",@"name":@"Parks",@"color_hex":@"#008767"}];
        NSCAssert([s.labels.firstObject[@"name"] isEqual:@"Parks"],@"Label edit");
        [account send:@{@"type":@"DeleteLabel",@"item":@"outdoors"}];
        NSCAssert(!s.labels.count && ![s.chats[jid][@"labels"] count],@"Remove label from chats");
        NSString *member=@"sample@example.invalid";
        [account send:@{@"type":@"AddGroupMembers",@"chat":jid,@"members":@[member]}];
        NSCAssert([s.chats[jid][@"participants"] containsObject:member],@"Member added");
        [account send:@{@"type":@"ChangeGroupMember",@"chat":jid,@"member":member,@"change":@"Promote"}];
        NSCAssert([s.chats[jid][@"group_settings"][@"admins"] containsObject:member],@"Member promoted");
        [account send:@{@"type":@"ChangeGroupMember",@"chat":jid,@"member":member,@"change":@"Remove"}];
        NSCAssert(![s.chats[jid][@"participants"] containsObject:member],@"Member removed");
        [account send:@{@"type":@"SetChatSound",@"chat":jid,@"sound":@"none"}];
        [account send:@{@"type":@"SetChatVoiceSpeed",@"chat":jid,@"speed":@1.5}];
        NSCAssert([s.chats[jid][@"notification_sound"] isEqual:@"none"] && [s.chats[jid][@"voice_speed"] floatValue]==1.5,@"Chat audio");
        [account send:@{@"type":@"SetChatSound",@"chat":jid}];
        [account send:@{@"type":@"SetChatVoiceSpeed",@"chat":jid}];
        NSCAssert(!s.chats[jid][@"notification_sound"] && !s.chats[jid][@"voice_speed"],@"Inherit audio settings");
        NSNumber *until=@((long long)NSDate.date.timeIntervalSince1970+28800);
        [account send:@{@"type":@"SetMuted",@"chat":jid,@"value":@YES,@"until":until}];
        NSCAssert(MWMuted(s.chats[jid]) && [s.chats[jid][@"muted_until"] isEqual:until],@"Timed mute");
        NSString *contact=s.contacts.firstObject[@"id"];
        [account send:@{@"type":@"SaveContact",@"id":contact,@"full_name":@"Sample Contact",@"first_name":@"Sample",@"to_phone":@YES}];
        NSCAssert([s.chats[contact][@"name"] isEqual:@"Sample Contact"] && [s.contacts.firstObject[@"first_name"] isEqual:@"Sample"],@"Offline contact");
        [account send:@{@"type":@"ClearChat",@"chat":contact}];
        NSCAssert(s.chats[contact] && !s.chats[contact][@"last"],@"Clear preserves chat");
        [account send:@{@"type":@"DeleteChat",@"chat":contact}];
        NSCAssert(!s.chats[contact] && s.chats[jid],@"Delete selected chat only");
        NSUInteger before=batches;
        account.demo=NO;
        [account send:@{@"type":@"SendText",@"chat":jid,@"text":@"Ignored"}];
        NSCAssert(batches==before,@"Demo must ignore live accounts");
        puts("Offline demo tests passed");
    }
    return 0;
}
