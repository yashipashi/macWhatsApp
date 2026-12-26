#import "MWLocalization.h"
#import "MWApp.h"
#import "MWMutedGroups.h"
#import "MWFormatting.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@interface MWApp (SharedContent)
- (void)openSharedContent:(NSString *)jid;
@end

static NSArray *names(NSArray *rows) {
    NSMutableArray *out=[NSMutableArray array];
    for (MWRow *r in rows) [out addObject:MWName(r)];
    return out;
}

@implementation MWApp (Actions)
- (void)action:(NSString *)action message:(MWRow *)m value:(id)value {
    NSString *chat=_store.selection, *mid=m[@"id"];
    if (_locked || !chat || !_cover.hidden) return;
    if ([action isEqual:@"older"] || [action isEqual:@"nearTop"]) {
        if (![action isEqual:@"nearTop"] || ![Prefs boolForKey:@"NoHistory"]) {
            if (_messagesSession && [self pageMessagesHistory]) return;
        }
        if (!_olderPending) {
            MWRow *request=_store.older;
            // Approaching the edge can read one local page. Never turn it
            // into an explicit history request to the phone.
            if ([action isEqual:@"nearTop"] && (![request[@"type"] isEqual:@"LoadChat"] ||
                ![m[@"chat"] isEqual:chat] || [Prefs boolForKey:@"NoHistory"])) return;
            _olderPending=YES; [self send:request];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC),dispatch_get_main_queue(),^{ self->_olderPending=NO; });
        }
        return;
    }
    if (!mid || [m[@"apple"] boolValue] || ![m[@"chat"] isEqual:chat]) return;
    if ([self attachmentAction:action message:m]) return;
    if ([action isEqual:@"reply"] || [action isEqual:@"edit"]) {
        if (!_input.editable) return;
        [self saveDraft]; [self resetComposer];
        if ([action isEqual:@"edit"]) { _editing=m; [self setComposerText:m[@"content"][@"text"]]; }
        else _reply=m;
        [self composeLayout]; [_window makeFirstResponder:_input]; return;
    }
    if ([action isEqual:@"quote"]) { [self showChat:value[@"chat"] ?: chat message:value[@"id"]]; return; }
    if ([action isEqual:@"info"]) { [self messageInformation:m]; return; }
    if ([action isEqual:@"forward"]) { [self requestForward:value ?: @[mid]]; return; }
    if ([action isEqual:@"delete"] || [action isEqual:@"revoke"]) {
        BOOL all=[action isEqual:@"revoke"];
        if (MWConfirm(all?MWL(@"Delete for everyone?"):MWL(@"Delete for me?"),all?MWL(@"WhatsApp may reject older deletions."):MWL(@"Remove this message from your linked devices."),MWL(@"Delete")))
            [self send:@{@"type":all?@"Revoke":@"DeleteLocal",@"chat":chat,@"id":mid}];
        return;
    }
    NSMutableDictionary *cmd=[@{@"chat":chat,@"message":mid} mutableCopy];
    if ([action isEqual:@"react"]) { cmd[@"type"]=@"React"; cmd[@"emoji"]=value; }
    if ([action isEqual:@"star"]) { cmd[@"type"]=@"SetStar"; cmd[@"starred"]=MWBool([value boolValue]); }
    if ([action isEqual:@"pin"]) {
        cmd[@"type"]=@"SetMessagePinned";
        if ([value boolValue]) {
            NSInteger i=MWChoose(MWL(@"Pin message for"), @[MWL(@"24 hours"),MWL(@"7 days"),MWL(@"30 days")],MWL(@"Pin")); if (i<0) return;
            cmd[@"duration"]=@[@"Hours24",@"Days7",@"Days30"][i];
        }
    }
    if ([action isEqual:@"interactive"]) { cmd[@"type"]=@"ReplyInteractive"; [cmd addEntriesFromDictionary:value]; }
    if ([action isEqual:@"download"]) {
        cmd[@"type"]=@"Download"; cmd[@"manual"]=@YES;
        [_transcript transfer:mid state:@0];
    }
    if ([action isEqual:@"played"]) { cmd[@"type"]=@"MarkPlayed"; cmd[@"sender"]=m[@"sender"]; cmd[@"receipts"]=MWBool(_active.receipts && _store.mayRead); }
    if ([action isEqual:@"vote"]) { cmd[@"type"]=@"VotePoll"; cmd[@"choices"]=value; }
    if (cmd[@"type"]) [self send:cmd];
}
- (void)openNumber:(NSString *)input {
    if (_locked || !_cover.hidden) return;
    _active.pendingContactRequest=nil;
    NSString *number=MWPhone(input); if (!number) { [self toast:MWL(@"Use a phone number with country code")]; return; }
    NSString *jid=[number stringByAppendingString:@"@s.whatsapp.net"];
    if (_store.chats[jid]) { [self startChat:jid name:nil]; return; }
    _active.contactSequence+=1;
    _active.pendingContactRequest=@(_active.contactSequence);
    [self send:@{@"type":@"NewContact",@"request":_active.pendingContactRequest,@"phone":number,@"to_phone":@NO}];
}
- (NSArray *)contacts {
    NSMutableArray *people=[NSMutableArray array];
    for (MWRow *p in _store.contacts) {
        NSString *jid=p[@"id"];
        if (!jid || (_store.chats[jid] && ![_store visible:jid])) continue;
        NSString *name=p[@"full_name"] ?: p[@"push_name"] ?: p[@"first_name"] ?: MWShortID(jid);
        [people addObject:@{@"id":jid,@"name":name}];
    }
    [people sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES selector:@selector(localizedCaseInsensitiveCompare:)]]];
    return people;
}
- (NSArray *)chooseMembers {
    NSMutableArray *candidates=self.contacts.mutableCopy, *members=[NSMutableArray array];
    while (candidates.count) {
        NSInteger i=MWChoose(members.count?MWL(@"Add another member or cancel to finish"):MWL(@"Choose a group member"),names(candidates),MWL(@"Add"));
        if (i<0) break;
        [members addObject:candidates[i][@"id"]]; [candidates removeObjectAtIndex:i];
        if (!candidates.count || !MWConfirm(MWL(@"Add another member?"),MWL(@"The next step lets you confirm the group."),MWL(@"Add another"))) break;
    }
    return members;
}
- (void)newChat:(id)sender {
    if (_locked || !_cover.hidden) return;
    MWAccount *owner=_active;
    owner.pendingContactRequest=nil;
    NSMenu *menu=[NSMenu new];
    [menu addItem:MWItem(MWL(@"Phone number…"),^{
        NSString *input=MWAsk(MWL(@"New conversation"),MWL(@"Include the country code."),@"",MWL(@"Start chat"));
        if (input.length && self->_active==owner) [self openNumber:input];
    })];
    [menu addItem:MWItem(MWL(@"Choose a contact…"),^{
        NSArray *contacts=self.contacts;
        NSInteger i=MWChoose(MWL(@"New conversation"),names(contacts),MWL(@"Open"));
        if (i<0 || self->_active!=owner) return;
        MWRow *c=contacts[i];
        [self startChat:c[@"id"] name:c[@"name"]];
    })];
    [menu addItem:MWItem(MWL(@"New group…"),^{
        NSArray *members=[self chooseMembers]; if (!members.count) return;
        NSString *name=MWAsk(MWL(@"New group"),MWLFill(@"Enter a group name for {count} selected members.",@{@"count":@(members.count).stringValue}),@"",MWL(@"Create group"));
        if (name.length) [self send:@{@"type":@"CreateGroup",@"subject":name,@"members":members}];
    })];
    [menu addItem:MWItem(MWL(@"Join from an invite…"),^{
        NSString *input=MWAsk(MWL(@"Group invitation"),MWL(@"Paste a chat.whatsapp.com link."),@"",MWL(@"Preview"));
        NSURL *url=input?[NSURL URLWithString:input]:nil;
        if ([url.host.lowercaseString isEqual:@"chat.whatsapp.com"] && url.lastPathComponent.length)
            [self send:@{@"type":@"PreviewInvite",@"code":url.lastPathComponent}];
        else if (input) [self toast:MWL(@"Enter a WhatsApp group link")];
    })];
    if (_store.me[@"id"]) [menu addItem:MWItem(MWL(@"Message yourself"),^{
        if (self->_active==owner) [self startChat:self->_store.me[@"id"] name:@"You"];
    })];
    MWPop(menu,_new);
}
- (NSMenu *)mutedGroupsMenu {
    NSMenu *menu=[NSMenu new];
    MWAccount *owner=_active;
    if (_mutedGroups.enabled && (_mutedGroupPin || [_filter isEqual:MWMutedGroupsFilter])) {
        BOOL inside=[_filter isEqual:MWMutedGroupsFilter];
        [menu addItem:MWItem(inside ? MWL(@"Back to Chats") : MWL(@"Open Muted Groups"),^{
            if (owner==self->_active && !self->_locked && self->_cover.hidden)
                [self filter:inside ? @"All" : MWMutedGroupsFilter];
        })];
    }
    [menu addItem:MWCheck(MWL(@"Group muted chats under one pin"),_mutedGroups.enabled,^{
        if (owner!=self->_active || self->_locked || !self->_cover.hidden) return;
        self->_mutedGroups.enabled=!self->_mutedGroups.enabled;
        if ([self->_filter isEqual:MWMutedGroupsFilter]) [self backToChats:nil];
        else [self refreshList];
    })];
    return menu;
}
- (void)options:(id)sender {
    if (_locked) return;
    NSMenu *menu=[NSMenu new];
    [menu addItem:MWItem(_subtitle.stringValue,nil)];
    for (NSMenuItem *item in _chips) {
        [item.menu removeItem:item];
        [menu addItem:item];
    }
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItem:MWSubmenu(MWL(MWMutedGroupsFilter),[self mutedGroupsMenu])];
    [menu addItem:NSMenuItem.separatorItem];
    for (NSUInteger i=1;i<_nav.count;i++) {
        NSMenuItem *item=_nav[i];
        item.state=(i==4 && [_filter isEqual:@"Starred"]) || (i==5 && [_filter isEqual:@"Archived"]) ||
            (i==6 && [_filter isEqual:@"Locked"]) ? NSControlStateValueOn : NSControlStateValueOff;
        [item.menu removeItem:item];
        [menu addItem:item];
    }
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItem:MWItem(MWL(@"New label…"),^{
        NSString *name=MWAsk(MWL(@"Create a label"),MWL(@"Use labels to organize your chats on this Mac."),@"",MWL(@"Create"));
        if (name.length) [self send:@{@"type":@"CreateLabel",@"name":name,@"color_hex":@"#008767"}];
    })];
    for (MWRow *label in _store.labels) {
        NSMenu *sub=[NSMenu new];
        [sub addItem:MWItem(MWL(@"Show chats"),^{[self filter:[@"label:" stringByAppendingString:label[@"id"]]];})];
        [sub addItem:MWItem(MWL(@"Rename…"),^{
            NSString *name=MWAsk(MWL(@"Rename label"),MWL(@"Name"),label[@"name"],MWL(@"Save"));
            if (name.length) [self send:@{@"type":@"UpdateLabel",@"id":label[@"id"],@"name":name,@"color_hex":label[@"color_hex"]}];
        })];
        [sub addItem:MWItem(MWL(@"Delete…"),^{ if (MWConfirm(MWL(@"Delete this label?"),label[@"name"],MWL(@"Delete"))) [self send:@{@"type":@"DeleteLabel",@"item":label[@"id"]}]; })];
        [menu addItem:MWSubmenu(label[@"name"],sub)];
    }
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItem:MWItem(MWL(@"Accounts"),^{ [self showAccounts:nil]; })];
    [menu addItem:MWItem(MWL(@"Reconnect"),^{[self send:@{@"type":@"Reconnect"}];})];
    [menu addItem:MWItem(MWL(@"Settings…"),^{[self settings:nil];})];
    [menu addItem:MWItem(MWL(@"Lock window"),^{[self lock:nil];})]; MWPop(menu,_options);
}
- (NSMenu *)groupMenu:(MWRow *)chat {
    NSString *jid=chat[@"id"]; NSMenu *menu=[NSMenu new];
    [menu addItem:MWItem(MWL(@"Change group name…"),^{
        NSString *name=MWAsk(MWL(@"Group name"),MWL(@"Everyone in the group will see this change."),MWName(chat),MWL(@"Change name"));
        if (name.length) [self send:@{@"type":@"SetGroupName",@"chat":jid,@"name":name}];
    })];
    [menu addItem:MWItem(MWL(@"Edit description…"),^{
        NSString *desc=MWAsk(MWL(@"Group description"),MWL(@"Everyone in the group will see this change."),chat[@"group_description"],MWL(@"Update"));
        if (desc) [self send:@{@"type":@"SetGroupDescription",@"chat":jid,@"description":desc}];
    })];
    [menu addItem:MWItem(MWL(@"Change group photo…"),^{
        NSOpenPanel *p=NSOpenPanel.openPanel; p.allowedContentTypes=@[UTTypeJPEG]; p.prompt=MWL(@"Set group photo");
        if ([p runModal]==NSModalResponseOK) [self send:@{@"type":@"SetGroupPicture",@"chat":jid,@"path":p.URL.path}];
    })];
    [menu addItem:MWItem(MWL(@"Invite link…"),^{[self send:@{@"type":@"GroupInviteLink",@"chat":jid}];})];
    [menu addItem:MWItem(MWL(@"Add members…"),^{
        NSArray *members=[self chooseMembers]; if (members.count && MWConfirm(MWL(@"Add members?"),MWName(chat),MWL(@"Add")))
            [self send:@{@"type":@"AddGroupMembers",@"chat":jid,@"members":members}];
    })];
    NSMenu *roster=[NSMenu new];
    for (NSString *member in chat[@"participants"]) {
        NSString *title=[_store authorForMessage:@{@"sender":member}];
        if (![chat[@"admin"] boolValue]) { [roster addItem:MWItem(title,nil)]; continue; }
        NSMenu *tools=[NSMenu new];
        for (NSString *op in @[@"Promote",@"Demote",@"Remove"]) {
            [tools addItem:MWItem(MWL(op),^{ if (MWConfirm([NSString stringWithFormat:@"%@ %@?",MWL(op),title],MWName(chat),MWL(op)))
                [self send:@{@"type":@"ChangeGroupMember",@"chat":jid,@"member":member,@"change":op}]; })];
        }
        [roster addItem:MWSubmenu(title,tools)];
    }
    [menu addItem:MWSubmenu(MWL(@"Members"),roster)];
    if ([chat[@"admin"] boolValue]) {
        NSMenu *perms=[NSMenu new];
        NSDictionary *titles=@{@"EditInfo":MWL(@"Edit group info"),@"SendMessages":MWL(@"Send messages"),@"AddMembers":MWL(@"Add members")};
        for (NSString *key in titles) [perms addItem:MWItem(titles[key],^{
            NSInteger i=MWChoose(titles[key],@[MWL(@"All members"),MWL(@"Only admins")],MWL(@"Apply"));
            if (i>=0) [self send:@{@"type":@"SetGroupPermission",@"chat":jid,@"permission":key,@"members":MWBool(i==0)}];
        })];
        [menu addItem:MWSubmenu(MWL(@"Permissions"),perms)];
    }
    [menu addItem:MWItem(MWL(@"Leave group…"),^{ if (MWConfirm(MWL(@"Leave this group?"),MWName(chat),MWL(@"Leave"))) [self send:@{@"type":@"LeaveGroup",@"chat":jid,@"archive":@YES}]; })];
    return menu;
}
- (void)editChatContact:(MWRow *)chat {
    MWAccount *account=_active;
    NSString *jid=chat[@"id"];
    MWRow *contact=nil;
    for (MWRow *row in _store.contacts) if ([row[@"id"] isEqual:jid]) { contact=row; break; }
    NSAlert *alert=[NSAlert new];
    alert.messageText=[contact[@"saved"] boolValue]?MWL(@"Edit contact"):MWL(@"Save contact");
    alert.informativeText=MWL(@"Save this name to your WhatsApp contacts.");
    NSView *form=[[NSView alloc] initWithFrame:NSMakeRect(0,0,320,96)];
    NSTextField *name=[[NSTextField alloc] initWithFrame:NSMakeRect(0,68,320,24)];
    name.placeholderString=MWL(@"Full name");
    name.stringValue=contact[@"full_name"] ?: contact[@"push_name"] ?: chat[@"name"] ?: @"";
    [name setAccessibilityLabel:MWL(@"Full name")];
    NSTextField *first=[[NSTextField alloc] initWithFrame:NSMakeRect(0,37,320,24)];
    first.placeholderString=MWL(@"First name (optional)");
    first.stringValue=contact[@"first_name"] ?: @"";
    [first setAccessibilityLabel:MWL(@"First name")];
    NSButton *phone=[NSButton checkboxWithTitle:MWL(@"Also save to my phone’s address book") target:nil action:nil];
    phone.frame=NSMakeRect(0,4,320,24);
    [form addSubview:name]; [form addSubview:first]; [form addSubview:phone];
    [alert addButtonWithTitle:MWL(@"Save")]; [alert addButtonWithTitle:MWL(@"Cancel")];
    alert.accessoryView=form; alert.window.initialFirstResponder=name;
    if ([alert runModal]!=NSAlertFirstButtonReturn || _active!=account || _locked || ![_store visible:jid]) return;
    NSString *full=[name.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString *shortName=[first.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!full.length) { [self toast:MWL(@"Enter a contact name")]; return; }
    NSMutableDictionary *command=[@{@"type":@"SaveContact",@"id":jid,@"full_name":full,
        @"to_phone":MWBool(phone.state==NSControlStateValueOn)} mutableCopy];
    if (shortName.length) command[@"first_name"]=shortName;
    [self send:command];
}
- (NSMenu *)chatAudioMenu:(MWRow *)chat {
    NSString *jid=chat[@"id"];
    NSMenu *menu=[NSMenu new];
    NSMenu *sounds=[NSMenu new], *speeds=[NSMenu new];
    for (NSArray *entry in @[@[MWL(@"Default"),@""], @[MWL(@"Message sound"),@"receive"], @[MWL(@"Alert"),@"alert"], @[MWL(@"System sound"),@"system"], @[MWL(@"Silent"),@"none"]]) {
        NSString *sound=entry[1];
        BOOL checked=sound.length?[sound isEqual:chat[@"notification_sound"]]:!chat[@"notification_sound"];
        [sounds addItem:MWCheck(entry[0],checked,^{
            NSMutableDictionary *command=[@{@"type":@"SetChatSound",@"chat":jid} mutableCopy];
            if (sound.length) command[@"sound"]=sound;
            [self send:command];
        })];
    }
    BOOL custom=[chat[@"notification_sound"] isKindOfClass:NSDictionary.class];
    [sounds addItem:MWCheck(MWL(@"Choose sound…"),custom,^{ [self chooseSoundForChat:jid]; })];
    for (NSNumber *speed in @[@0,@1,@1.25,@1.5,@1.75,@2]) {
        NSString *title=speed.floatValue?[NSString stringWithFormat:@"%@×",speed]:MWL(@"Default");
        [speeds addItem:MWCheck(title,[chat[@"voice_speed"] floatValue]==speed.floatValue,^{
            NSMutableDictionary *command=[@{@"type":@"SetChatVoiceSpeed",@"chat":jid} mutableCopy];
            if (speed.floatValue) command[@"speed"]=speed;
            [self send:command];
        })];
    }
    [menu addItem:MWSubmenu(MWL(@"Notification sound"),sounds)];
    [menu addItem:MWSubmenu(MWL(@"Voice message speed"),speeds)];
    return menu;
}
- (NSMenu *)menuForChat:(MWRow *)c {
    if (_locked || !c || ![_store visible:c[@"id"]]) return nil;
    NSString *jid=c[@"id"]; NSMenu *menu=[NSMenu new];
    MWAccount *owner=_active;
    BOOL contact=[c[@"kind"] isEqual:@"direct"] && ![jid isEqual:_store.me[@"id"]] && ![jid isEqual:_store.me[@"lid"]];
    [menu addItem:MWItem(MWName(c),nil)];
    if (contact) {
        if (!_demo && [jid isEqual:_store.selection]) {
            [menu addItem:MWItem(@"Messages Addresses…",^{
                if (owner==self->_active && [jid isEqual:self->_store.selection]) [self messagesAddresses:nil];
            })];
        }
        BOOL saved=NO;
        for (MWRow *row in _store.contacts) if ([row[@"id"] isEqual:jid]) { saved=[row[@"saved"] boolValue]; break; }
        [menu addItem:MWItem(saved?MWL(@"Edit contact…"):MWL(@"Save contact…"),^{
            if (self->_active==owner && !self->_locked) [self editChatContact:c];
        })];
    }
    if ([c[@"kind"] isEqual:@"group"]) {
        [menu addItem:MWSubmenu(MWL(@"Group details"),[self groupMenu:c])];
        if (_mutedGroups.enabled && MWMuted(c) && ![c[@"pinned"] boolValue] &&
            ![c[@"archived"] boolValue] && ![c[@"locked"] boolValue]) {
            BOOL keep=![_mutedGroups keptInChats:jid];
            [menu addItem:MWItem(keep ? MWL(@"Keep in Chats") : MWL(@"Move to Muted Groups"),^{
                if (self->_locked || !self->_cover.hidden || owner!=self->_active || ![self->_store visible:jid]) return;
                [self->_mutedGroups setKeptInChats:keep forChat:jid];
                [self refreshList];
            })];
        }
    }
    [menu addItem:MWItem(MWL(@"Photos, files and links…"),^{
        if (self->_active==owner) [self openSharedContent:jid];
    })];
    if ([jid isEqual:_store.selection] && _store.pins.count) {
        NSMenu *pins=[NSMenu new];
        for (MWRow *p in _store.pins) [pins addItem:MWItem(p[@"text"] ?: MWL(@"Pinned message"),^{ [self showChat:jid message:p[@"id"]]; })];
        [menu addItem:MWSubmenu(MWL(@"Pinned messages"),pins)];
    }
    [menu addItem:NSMenuItem.separatorItem];
    for (NSArray *fields in @[@[@"pinned",@"SetPinned",MWL(@"Pin"),MWL(@"Unpin")],@[@"favorite",@"SetFavorite",MWL(@"Add to favorites"),MWL(@"Remove from favorites")],@[@"muted_until",@"SetMuted",MWL(@"Mute"),MWL(@"Unmute")],@[@"archived",@"SetArchived",MWL(@"Archive"),MWL(@"Unarchive")],@[@"locked",@"SetLocked",MWL(@"Lock chat"),MWL(@"Unlock chat")]]) {
        BOOL set=[fields[0] isEqual:@"muted_until"] ? MWMuted(c) : [c[fields[0]] boolValue];
        if (!set && [fields[0] isEqual:@"muted_until"]) {
            NSMenu *mute=[NSMenu new];
            for (NSArray *period in @[@[MWL(@"8 hours"),@28800],@[MWL(@"1 week"),@604800],@[MWL(@"Always"),@0]]) {
                [mute addItem:MWItem(period[0],^{
                    long long seconds=[period[1] longLongValue];
                    long long until=seconds?(long long)NSDate.date.timeIntervalSince1970+seconds:0;
                    [self send:@{@"type":@"SetMuted",@"chat":jid,@"value":@YES,@"until":@(until)}];
                })];
            }
            [menu addItem:MWSubmenu(MWL(@"Mute"),mute)];
            continue;
        }
        [menu addItem:MWItem(fields[set?3:2],^{
            if (self->_active!=owner || self->_locked) return;
            if (!set && [fields[0] isEqual:@"pinned"] && owner.chatPinLimit) {
                NSUInteger count=0;
                for (MWRow *row in owner.store.chats.allValues) if ([row[@"pinned"] boolValue]) count++;
                if (count>=owner.chatPinLimit) {
                    [self toast:MWLFill(@"You can pin up to {limit} chats. Unpin a chat first.",@{@"limit":@(owner.chatPinLimit).stringValue})];
                    return;
                }
            }
            MWRow *cmd=@{@"type":fields[1],@"chat":jid,@"value":MWBool(!set)};
            if ([fields[0] isEqual:@"locked"]) {
                MWAccount *account=self->_active;
                [self authenticateChats:MWL(@"Change chat lock") completion:^{ if (account==self->_active) [self send:cmd]; }];
            } else [self send:cmd];
        })];
    }
    BOOL unread=[c[@"unread"] integerValue]>0 || [c[@"marked_unread"] boolValue];
    [menu addItem:MWItem(unread?MWL(@"Mark read"):MWL(@"Mark unread"),^{
        [self send:@{@"type":unread?@"MarkRead":@"MarkUnread",@"chat":jid,@"receipts":MWBool(self->_active.receipts && self->_store.mayRead)}];
    })];
    [menu addItem:MWSubmenu(MWL(@"Audio"),[self chatAudioMenu:c])];
    if (_store.labels.count) {
        NSMenu *labels=[NSMenu new];
        for (MWRow *label in _store.labels) {
            NSString *uid=label[@"id"]; BOOL has=[c[@"labels"] containsObject:uid];
            [labels addItem:MWCheck(label[@"name"],has,^{
                NSMutableArray *ids=[c[@"labels"] mutableCopy] ?: [NSMutableArray array];
                if (has) [ids removeObject:uid]; else [ids addObject:uid];
                [self send:@{@"type":@"SetChatLabels",@"chat":jid,@"labels":ids}];
            })];
        }
        [menu addItem:MWSubmenu(MWL(@"Labels"),labels)];
    }
    [menu addItem:MWItem(MWL(@"Disappearing messages…"),^{
        NSInteger i=MWChoose(MWL(@"New messages disappear after"),@[MWL(@"Off"),MWL(@"24 hours"),MWL(@"7 days"),MWL(@"90 days")],MWL(@"Update"));
        if (i>=0) [self send:@{@"type":@"SetDisappearingTimer",@"chat":jid,@"seconds":@[@0,@86400,@604800,@7776000][i]}];
    })];
    NSMenu *exports=[NSMenu new];
    for (NSNumber *media in @[@NO,@YES]) [exports addItem:MWItem(media.boolValue?MWL(@"ZIP with downloaded media…"):MWL(@"Text only…"),^{
        [self send:@{@"type":@"ExportChat",@"chat":jid,@"include_media":media}];
    })];
    if (_active.exporting) [menu addItem:MWItem(MWL(@"Cancel chat export"),^{ [self send:@{@"type":@"CancelChatExport"}]; })];
    else [menu addItem:MWSubmenu(MWL(@"Export chat"),exports)];
    [menu addItem:NSMenuItem.separatorItem];
    if (contact) {
        BOOL blocked=[_active.blocked containsObject:jid];
        [menu addItem:MWItem(blocked?MWL(@"Unblock…"):MWL(@"Block…"),^{
            NSString *verb=blocked?MWL(@"Unblock"):MWL(@"Block");
            if (MWConfirm(blocked ? MWL(@"Unblock this contact?") : MWL(@"Block this contact?"),MWName(c),verb)) [self send:@{@"type":@"SetBlocked",@"chat":jid,@"blocked":MWBool(!blocked)}];
        })];
    }
    for (NSString *command in @[@"ClearChat",@"DeleteChat"]) {
        BOOL clear=[command isEqual:@"ClearChat"];
        NSString *verb=clear?MWL(@"Clear"):MWL(@"Delete");
        [menu addItem:MWItem(clear ? MWL(@"Clear chat…") : MWL(@"Delete chat…"),^{
            NSString *prompt=[NSString stringWithFormat:@"%@ “%@”?",verb,MWName(c)];
            NSString *warning=clear?MWL(@"Remove all messages from this chat on your phone and this Mac. The chat will stay in your list. This can’t be undone."):MWL(@"Remove this chat and its messages from your phone and this Mac. This can’t be undone.");
            if (MWConfirm(prompt,warning,verb) && owner==self->_active && [self->_store visible:jid])
                [self send:@{@"type":command,@"chat":jid}];
        })];
    }
    return menu;
}
- (void)more:(id)sender {
    if (!_store.selection || _locked) return;
    NSMenu *menu=[self menuForChat:_store.chats[_store.selection]];
    if (!menu) return;
    NSMenuItem *voice=[menu insertItemWithTitle:MWL(@"Voice call") action:@selector(call:) keyEquivalent:@"" atIndex:1];
    voice.image=MWSymbol(@"phone",voice.title,13); voice.target=self;
    NSMenuItem *search=[menu insertItemWithTitle:MWL(@"Find in conversation") action:@selector(find:) keyEquivalent:@"" atIndex:2];
    search.image=MWSymbol(@"magnifyingglass",search.title,13); search.target=self; search.tag=1;
    [menu insertItem:NSMenuItem.separatorItem atIndex:3];
    MWPop(menu,_more);
}
@end
