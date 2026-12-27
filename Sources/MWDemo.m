#import "MWDemo.h"
#import "MWApp.h"
#import <objc/runtime.h>

// These IDs cannot be dialled. All state is owned by the demo account and
// disappears with it. User actions feed the same event reducer as live data.
static char MWDemoKey;
static NSString *const me = @"you@example.invalid";
static NSString *const trail = @"trail@g.us";
static NSString *const maya = @"maya@example.invalid";
static NSString *const theo = @"theo@example.invalid";
static NSString *const ana = @"ana@example.invalid";

static MWRow *textBody(NSString *text) { return @{@"kind":@"text", @"text":text ?: @""}; }
static MWRow *changed(MWRow *original, MWRow *changes) {
    NSMutableDictionary *copy = original.mutableCopy ?: [NSMutableDictionary dictionary];
    [copy addEntriesFromDictionary:changes];
    return copy.copy;
}
static MWRow *item(NSString *type, id data) { return @{@"type":type, @"item":data}; }
static MWRow *items(NSString *type, NSArray *data) { return @{@"type":type, @"items":data}; }
static MWRow *poll(NSString *question, NSArray *options, BOOL multiple, NSArray *counts, NSArray *selected) {
    return @{@"kind":@"poll", @"question":question, @"options":options,
             @"state":@{@"can_vote":@YES, @"selectable":multiple?@(options.count):@1,
                        @"counts":counts, @"selected":selected}};
}
static MWRow *quote(MWRow *message) {
    return @{@"id":message[@"id"], @"summary":MWText(message), @"sender":message[@"sender"],
             @"sender_name":message[@"sender_name"]};
}
static MWRow *reaction(NSString *sender, NSString *emoji) {
    return @{@"sender":sender, @"emoji":emoji, @"from_me":@([sender isEqual:me])};
}

@implementation MWDemo {
    NSMutableDictionary<NSString *, MWRow *> *_chats;
    NSMutableDictionary<NSString *, NSMutableArray<MWRow *> *> *_history;
    NSMutableDictionary<NSString *, NSString *> *_drafts;
    NSMutableDictionary<NSString *, MWRow *> *_pins;
    NSMutableArray<MWRow *> *_labels, *_contacts;
    NSMutableSet<NSString *> *_stars, *_blocked;
    NSArray<MWRow *> *_calls, *_updates, *_communities;
    NSUInteger _sequence;
}

+ (void)start:(MWAccount *)a {
    if (!a.demo || !a.route) return;
    MWDemo *source = [MWDemo new];
    objc_setAssociatedObject(a, &MWDemoKey, source, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [source seed];
    a.route([source initialEvents]);
}
+ (NSArray<MWRow *> *)searchRows:(MWAccount *)account {
    MWDemo *source=objc_getAssociatedObject(account,&MWDemoKey);
    if (!source || !account.demo) return @[];
    NSMutableArray *rows=[NSMutableArray array];
    for (NSString *jid in source->_history)
        if ([account.store visible:jid] && ![account.store.chats[jid][@"locked"] boolValue])
            [rows addObjectsFromArray:source->_history[jid]];
    return [rows sortedArrayUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"timestamp" ascending:YES]]];
}
+ (void)handle:(MWRow *)command account:(MWAccount *)a {
    MWDemo *source = objc_getAssociatedObject(a, &MWDemoKey);
    if (!source || !a.demo || !command) return;
    NSArray *batch = [source apply:command];
    if (!batch.count) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (a.demo && a.route && source == objc_getAssociatedObject(a, &MWDemoKey)) a.route(batch);
    });
}

- (MWRow *)message:(MWRow *)content sender:(NSString *)sender chat:(NSString *)jid at:(NSInteger)timestamp {
    BOOL own = [sender isEqual:me];
    NSString *name = own ? @"You" : _chats[sender][@"name"] ?: @"Noah";
    return @{@"id":[NSString stringWithFormat:@"sample-%06lu",(unsigned long)++_sequence],
             @"chat":jid, @"sender":sender, @"sender_name":name, @"from_me":@(own),
             @"timestamp":@(timestamp), @"content":content, @"reactions":@[],
             @"status":own?@"read":@"none"};
}
- (MWRow *)updatePreview:(NSString *)jid {
    MWRow *last = _history[jid].lastObject;
    NSMutableDictionary *summary = [_chats[jid] mutableCopy];
    if (last) {
        summary[@"last_activity"] = last[@"timestamp"];
        summary[@"last"] = @{@"summary":MWText(last), @"from_me":last[@"from_me"],
                              @"sender":last[@"sender"], @"sender_name":last[@"sender_name"],
                              @"status":last[@"status"]};
    } else [summary removeObjectForKey:@"last"];
    _chats[jid] = summary.copy;
    return item(@"ChatUpdated",_chats[jid]);
}
- (void)addChat:(NSString *)jid name:(NSString *)name unread:(NSNumber *)unread {
    BOOL group = [jid hasSuffix:@"@g.us"];
    _chats[jid] = @{@"id":jid, @"name":name, @"kind":group?@"group":@"direct",
                    @"last_activity":@0, @"pinned":@NO, @"pinned_at":@0, @"favorite":@NO,
                    @"unread":unread, @"labels":@[], @"participants":group?@[me,maya,theo,ana]:@[]};
    _history[jid] = [NSMutableArray array];
    if (!group) [_contacts addObject:@{@"id":jid, @"full_name":name, @"saved":@YES}];
}

- (void)seed {
    _chats=[NSMutableDictionary dictionary]; _history=[NSMutableDictionary dictionary];
    _drafts=[NSMutableDictionary dictionary]; _stars=[NSMutableSet set]; _pins=[NSMutableDictionary dictionary];
    _contacts=[NSMutableArray array]; _blocked=[NSMutableSet set];
    _labels=[@[@{@"id":@"outdoors",@"name":@"Outdoors",@"color_hex":@"#008767"}] mutableCopy];
    NSInteger now=(NSInteger)NSDate.date.timeIntervalSince1970;
    // ID, name, unread count, minutes ago, previous line, latest line.
    NSArray *rows = @[
        @[maya,@"Maya Chen",@2,@6,@"I finally developed that roll!",@"The lake photos came out so well 📷"],
        @[@"studio@g.us",@"Design Studio",@0,@19,@"I moved the type down a little.",@"Love the new cover."],
        @[theo,@"Theo Brooks",@1,@38,@"Just back from the market.",@"Do you still want sourdough?"],
        @[@"family@g.us",@"Family",@4,@61,@"We can all fit at my table.",@"Lunch at ours on Sunday 💛"],
        @[ana,@"Ana Torres",@0,@92,@"Are you coming to the opening?",@"I’ll save you a seat!"],
        @[@"book@g.us",@"Book Club",@0,@140,@"Who has the library copy?",@"Just finished chapter eight."],
        @[@"jamie@example.invalid",@"Jamie Davis",@0,@202,@"Still good for a ride?",@"Meet by the bridge at 4?"],
        @[@"garden@g.us",@"Community Garden",@5,@330,@"Anyone around this weekend?",@"The new planters are here 🌱"],
        @[@"zoe@example.invalid",@"Zoë Park",@0,@940,@"I tried the soup you sent me.",@"That recipe is a keeper."],
        @[@"basketball@g.us",@"Thursday Hoops",@0,@1600,@"Last game was so close!",@"Same court next week?"],
        @[@"elias@example.invalid",@"Elias King",@0,@2350,@"The key is in the blue pot.",@"Got it, thanks!"],
        @[@"nina@example.invalid",@"Nina Patel",@0,@3150,@"Just got the prints back.",@"Can we hang them tomorrow?"],
        @[@"trip@g.us",@"Coast Road Trip",@0,@8400,@"Made it back safely!",@"Let’s do this again next year."]
    ];
    for (NSArray *entry in rows) [self addChat:entry[0] name:entry[1] unread:entry[2]];
    for (NSArray *entry in rows) {
        NSString *jid=entry[0];
        NSString *other=[jid hasSuffix:@"@g.us"]?ana:jid;
        NSInteger time=now-[entry[3] integerValue]*60;
        [_history[jid] addObject:[self message:textBody(entry[4]) sender:other chat:jid at:time-260]];
        [_history[jid] addObject:[self message:textBody(entry[5]) sender:[entry[2] integerValue]?other:me chat:jid at:time]];
        [self updatePreview:jid];
    }
    [self addChat:trail name:@"Weekend Hikes" unread:@0];
    _chats[trail]=changed(_chats[trail],@{@"pinned":@YES,@"pinned_at":@(now-800),@"favorite":@YES,
        @"labels":@[@"outdoors"],@"group_description":@"Day trips, trail notes and post-hike snacks.",@"admin":@YES});
    _chats[maya]=changed(_chats[maya],@{@"favorite":@YES});
    _chats[@"garden@g.us"]=changed(_chats[@"garden@g.us"],@{@"muted_until":@0,@"labels":@[@"outdoors"]});
    _chats[@"trip@g.us"]=changed(_chats[@"trip@g.us"],@{@"archived":@YES});
    _drafts[ana]=@"I should be there by 7";
    NSMutableArray *history=_history[trail];
    NSArray *earlier=@[
        @[ana,@"What about a loop by the reservoir this time?"],
        @[me,@"I’m in. Short enough to be back for lunch?"],
        @[theo,@"Yep! There’s a shortcut past the old stone wall. https://trails.example.invalid/reservoir"],
        @[maya,@"Is that the one with the wooden bridge?"],
        @[theo,@"Exactly. There’s a heron nesting by the reeds."],
        @[me,@"I’ll bring the binoculars."],
        @[ana,@"Anyone up for a picnic at the overlook?"],
        @[maya,@"I can make sandwiches. Any requests?"],
        @[theo,@"Pesto and mozzarella, please 🙏"],
        @[me,@"Same. I’ll bring apples for everyone."],
        @[ana,@"My car has room for two more people."],
        @[maya,@"Perfect, I’ll ride with you."],
        @[theo,@"I’ll take the train to the village."],
        @[me,@"I’ll pick you up at the station."],
        @[theo,@"Thank you! I’ll text when I’m close."],
        @[ana,@"Can someone share the plan?"],
    ];
    NSInteger t=now-86400;
    for (NSArray *row in earlier) {
        [history addObject:[self message:textBody(row[1]) sender:row[0] chat:trail at:t]];
        t+=180;
    }
    NSString *plan=@"*Sunday route*\n```Stop          Miles\nTrailhead      0.0\nOverlook       2.8\nReservoir      4.6\nTrailhead      6.1```";
    [history addObject:[self message:textBody(plan) sender:me chat:trail at:now-4500]];
    [_stars addObject:[history.lastObject objectForKey:@"id"]];
    [history addObject:[self message:textBody(@"I checked the forecast. We should have clear skies all morning ☀️") sender:ana chat:trail at:now-2100]];
    [history addObject:[self message:textBody(@"Let’s do the *reservoir loop* on Sunday. The view from the ridge is worth the climb!") sender:maya chat:trail at:now-1500]];
    MWRow *question=poll(@"When should we meet?",@[@"8:00 AM",@"8:30 AM",@"9:00 AM"],NO,@[@1,@3,@0],@[@1]);
    [history addObject:[self message:question sender:theo chat:trail at:now-1240]];
    MWRow *meeting=[self message:textBody(@"8:30 works for me. Same spot by the red barn?") sender:me chat:trail at:now-890];
    [history addObject:meeting];
    [history addObject:changed([self message:textBody(@"Yes, the little parking lot across the road.") sender:maya chat:trail at:now-670],
        @{@"quoted":quote(meeting)})];
    [history addObject:changed([self message:textBody(@"I’ll bring hot coffee and banana bread ☕️") sender:ana chat:trail at:now-350],
        @{@"reactions":@[reaction(me,@"❤️"),reaction(theo,@"🙌")]})];
    [history addObject:[self message:textBody(@"I’ve got the cups. See you all there! 🥾") sender:me chat:trail at:now-95]];
    [self updatePreview:trail];
    _calls=@[[self message:@{@"kind":@"call",@"status":@"missed",@"video":@NO,@"duration":@0} sender:maya chat:maya at:now-1350],
             [self message:@{@"kind":@"call",@"status":@"answered",@"video":@YES,@"duration":@281} sender:me chat:theo at:now-91200]];
    _updates=@[@{@"id":@"morning",@"sender":maya,@"sender_name":@"Maya Chen",@"timestamp":@(now-6900),
                 @"content":textBody(@"Spent the whole morning in the darkroom 📷"),@"background":@(0xff436488),@"viewed":@NO,@"from_me":@NO},
               @{@"id":@"market",@"sender":theo,@"sender_name":@"Theo Brooks",@"timestamp":@(now-11600),
                 @"content":textBody(@"Fresh bread at the Saturday market!"),@"background":@(0xff856340),@"viewed":@NO,@"from_me":@NO}];
    _communities=@[@{@"id":@"neighborhood@g.us",@"name":@"Around the neighborhood",@"subgroups":@[
        @{@"id":trail,@"name":@"Weekend Hikes"},@{@"id":@"garden@g.us",@"name":@"Community Garden"}]}];
}
- (NSArray *)initialEvents {
    return @[@{@"type":@"Link",@"state":@"Connected"},@{@"type":@"Me",@"id":me,@"name":@"Alex Morgan"},
        items(@"Chats",_chats.allValues),items(@"Contacts",_contacts.copy),
        items(@"Drafts",@[@[ana,_drafts[ana]]]),items(@"Labels",_labels.copy),items(@"Communities",_communities),
        @{@"type":@"Presence",@"id":maya,@"online":@YES}];
}

- (MWRow *)lookup:(NSString *)identifier in:(NSString *)jid {
    for (MWRow *m in _history[jid]) if ([m[@"id"] isEqual:identifier]) return m;
    return nil;
}
- (MWRow *)pins:(NSString *)jid {
    return @{@"type":@"Pins",@"chat":jid,@"items":_pins[jid]?@[_pins[jid]]:@[]};
}
- (MWRow *)starredList {
    NSMutableArray *result=[NSMutableArray array];
    for (NSArray *history in _history.allValues) for (MWRow *m in history) {
        if ([_stars containsObject:m[@"id"]]) [result addObject:@{@"message":m,@"starred_at":m[@"timestamp"]}];
    }
    return items(@"StarredList",result);
}
- (NSArray *)load:(MWRow *)cmd {
    NSString *jid=cmd[@"chat"];
    NSArray *all=_history[jid] ?: @[], *before=cmd[@"before"];
    NSUInteger end=all.count;
    if (before.count==2) {
        NSUInteger boundary=[[all valueForKey:@"id"] indexOfObject:before.lastObject];
        if (boundary!=NSNotFound) end=boundary;
    }
    NSUInteger start=(!before && end>8 && [cmd[@"type"] isEqual:@"LoadChat"]) ? end-8 : 0;
    NSArray *page=[all subarrayWithRange:NSMakeRange(start,end-start)];
    NSMutableArray *ids=[NSMutableArray array];
    for (MWRow *m in all) if ([_stars containsObject:m[@"id"]]) [ids addObject:m[@"id"]];
    return @[@{@"type":@"Messages",@"chat":jid,@"messages":page,@"older":@(before!=nil),@"complete":@(start==0)},
             @{@"type":@"Stars",@"chat":jid,@"ids":ids}, [self pins:jid]];
}
- (NSArray *)append:(MWRow *)body command:(MWRow *)cmd {
    NSString *jid=cmd[@"chat"];
    if (!_history[jid]) return @[];
    MWRow *out=[self message:body sender:me chat:jid at:(NSInteger)NSDate.date.timeIntervalSince1970];
    if (cmd[@"quoting"]) {
        MWRow *original=[self lookup:cmd[@"quoting"] in:cmd[@"quote_chat"] ?: jid];
        if (original) out=changed(out,@{@"quoted":quote(original)});
    }
    if (cmd[@"forwarded"]) out=changed(out,@{@"forwarded":@YES});
    [_history[jid] addObject:out];
    [_drafts removeObjectForKey:jid];
    return @[[self updatePreview:jid],item(@"MessageUpdated",out)];
}
- (NSArray *)search:(MWRow *)cmd {
    NSMutableArray *hits=[NSMutableArray array];
    NSString *jid=cmd[@"chat"], *q=cmd[@"query"] ?: @"";
    for (NSString *key in _history) {
        if (jid && ![key isEqual:jid]) continue;
        for (MWRow *m in _history[key].reverseObjectEnumerator) {
            if (q.length && [MWText(m) localizedStandardContainsString:q]) [hits addObject:m];
        }
    }
    [hits sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"timestamp" ascending:NO]]];
    if (jid) return @[@{@"type":@"ChatHits",@"chat":jid,@"query":q,@"messages":hits,@"truncated":@NO}];
    return @[@{@"type":@"SearchHits",@"query":q,@"messages":hits}];
}
- (NSArray *)shared:(NSString *)jid {
    NSMutableArray *links=[NSMutableArray array];
    NSRegularExpression *web=[NSRegularExpression regularExpressionWithPattern:@"https?://[^\\s]+"
                                                                     options:NSRegularExpressionCaseInsensitive error:NULL];
    for (MWRow *m in _history[jid].reverseObjectEnumerator) {
        NSString *text=MWText(m);
        for (NSTextCheckingResult *match in [web matchesInString:text options:0 range:NSMakeRange(0,text.length)]) {
            [links addObject:@{@"message":m[@"id"],@"timestamp":m[@"timestamp"],@"url":[text substringWithRange:match.range]}];
        }
    }
    return @[@{@"type":@"ChatShared",@"chat":jid,@"media":@[],@"docs":@[],@"links":links}];
}
- (NSArray *)changeLabel:(MWRow *)command {
    NSString *identifier=command[@"id"] ?: command[@"item"];
    NSUInteger index=[[_labels valueForKey:@"id"] indexOfObject:identifier];
    if (index==NSNotFound) return @[];
    if ([command[@"type"] isEqual:@"UpdateLabel"]) {
        _labels[index]=changed(_labels[index],@{@"name":command[@"name"],@"color_hex":command[@"color_hex"]});
        return @[items(@"Labels",_labels.copy)];
    }
    [_labels removeObjectAtIndex:index];
    NSMutableArray *batch=[NSMutableArray arrayWithObject:items(@"Labels",_labels.copy)];
    for (NSString *chatID in _chats.allKeys) {
        NSMutableArray *remaining=[_chats[chatID][@"labels"] mutableCopy];
        if (![remaining containsObject:identifier]) continue;
        [remaining removeObject:identifier];
        _chats[chatID]=changed(_chats[chatID],@{@"labels":remaining.copy});
        [batch addObject:item(@"ChatUpdated",_chats[chatID])];
    }
    return batch;
}
- (NSArray *)edit:(MWRow *)cmd {
    NSString *jid=cmd[@"chat"], *op=cmd[@"type"], *identifier=cmd[@"id"] ?: cmd[@"message"];
    MWRow *m=[self lookup:identifier in:jid];
    if (!m) return @[];
    MWRow *updated=m;
    if ([op isEqual:@"EditText"]) {
        updated=changed(m,@{@"content":textBody(cmd[@"text"]),@"edited":@YES});
    } else if ([op isEqual:@"React"]) {
        NSMutableArray *reactions=[NSMutableArray array];
        for (MWRow *r in m[@"reactions"]) if (![r[@"from_me"] boolValue]) [reactions addObject:r];
        if ([cmd[@"emoji"] length]) [reactions addObject:reaction(me,cmd[@"emoji"])];
        updated=changed(m,@{@"reactions":reactions});
    } else if ([op isEqual:@"VotePoll"]) {
        MWRow *p=m[@"content"], *state=p[@"state"];
        NSArray *selected=cmd[@"choices"] ?: @[];
        NSMutableArray *counts=[state[@"counts"] mutableCopy];
        for (NSUInteger i=0;i<counts.count;i++) {
            NSInteger n=[counts[i] integerValue] - [state[@"selected"] containsObject:@(i)] + [selected containsObject:@(i)];
            counts[i]=@(MAX(0,n));
        }
        MWRow *result=changed(state,@{@"counts":counts,@"selected":selected});
        updated=changed(m,@{@"content":changed(p,@{@"state":result})});
    } else if ([op isEqual:@"DeleteLocal"] || [op isEqual:@"Revoke"]) {
        [_stars removeObject:identifier];
        if ([_pins[jid][@"id"] isEqual:identifier]) [_pins removeObjectForKey:jid];
        if ([op isEqual:@"DeleteLocal"]) {
            [_history[jid] removeObject:m];
            return @[@{@"type":@"MessageDeleted",@"chat":jid,@"id":identifier},
                     [self updatePreview:jid],[self pins:jid],[self starredList]];
        }
        updated=changed(m,@{@"content":@{@"kind":@"revoked"},@"reactions":@[]});
    }
    NSUInteger index=[_history[jid] indexOfObjectIdenticalTo:m];
    if (index!=NSNotFound) _history[jid][index]=updated;
    return @[item(@"MessageUpdated",updated),[self updatePreview:jid],[self pins:jid],[self starredList]];
}
- (NSArray *)apply:(MWRow *)cmd {
    NSString *op=cmd[@"type"], *jid=cmd[@"chat"], *message=cmd[@"message"];
    MWRow *chat=jid?_chats[jid]:nil;
    BOOL value=[cmd[@"value"] boolValue];
    NSInteger now=(NSInteger)NSDate.date.timeIntervalSince1970;
    if ([op isEqual:@"LoadChat"] || [op isEqual:@"LoadUntil"]) return [self load:cmd];

    if ([op isEqual:@"LoadPins"]) return @[[self pins:jid]];
    if ([op isEqual:@"ListChatShared"]) return [self shared:jid];
    if ([op isEqual:@"RecentStickers"]) return @[@{@"type":@"Stickers",@"packs":@[],@"favorites":@[],@"recent":@[],@"received":@[]}];
    if ([op isEqual:@"LoadStarred"]) return @[[self starredList]];
    if ([op isEqual:@"LoadStatuses"]) return @[items(@"Statuses",_updates)];
    if ([op isEqual:@"MarkStatusViewed"]) {
        NSUInteger index=[[_updates valueForKey:@"id"] indexOfObject:cmd[@"id"]];
        if (index!=NSNotFound) {
            NSMutableArray *copy=_updates.mutableCopy;
            copy[index]=changed(_updates[index],@{@"viewed":@YES});
            _updates=copy.copy;
        }
        return @[];
    }
    if ([op isEqual:@"LoadCallLog"]) return @[@{@"type":@"CallLog",@"entries":_calls,@"session":@1}];
    if ([op isEqual:@"ClearCallLog"]) { _calls=@[]; return @[@{@"type":@"CallLog",@"entries":_calls,@"session":@1}]; }
    if ([op isEqual:@"RefreshCommunities"]) return @[items(@"Communities",_communities)];
    if ([op isEqual:@"SearchMessages"] || [op isEqual:@"SearchChatMessages"]) return [self search:cmd];
    if ([op isEqual:@"SaveDraft"]) { _drafts[jid]=cmd[@"text"]; return @[]; }
    if ([op isEqual:@"SendText"]) return [self append:textBody(cmd[@"text"]) command:cmd];
    if ([op isEqual:@"CreatePoll"]) {
        MWRow *draft=cmd[@"draft"] ?: cmd;
        NSMutableArray *counts=[NSMutableArray array];
        for (__unused NSString *option in draft[@"options"]) [counts addObject:@0];
        MWRow *body=poll(draft[@"question"], draft[@"options"], [draft[@"multiple"] boolValue],counts,@[]);
        return [self append:body command:cmd];
    }
    if ([op isEqual:@"SendContact"]) return [self append:@{@"kind":@"contact",@"display_name":cmd[@"name"]} command:cmd];
    if ([op isEqual:@"SendLocation"]) return [self append:@{@"kind":@"location",@"latitude":cmd[@"latitude"],@"longitude":cmd[@"longitude"]} command:cmd];
    if ([@[@"EditText",@"React",@"VotePoll",@"DeleteLocal",@"Revoke"] containsObject:op]) return [self edit:cmd];
    if ([op isEqual:@"Forward"]) {
        NSMutableArray *result=[NSMutableArray array];
        for (NSString *identifier in cmd[@"messages"]) {
            MWRow *original=[self lookup:identifier in:cmd[@"from_chat"]];
            if (!original) continue;
            for (NSString *to in cmd[@"to_chats"]) {
                [result addObjectsFromArray:[self append:original[@"content"] command:@{@"chat":to,@"forwarded":@YES}]];
            }
        }
        return result;
    }
    if ([op isEqual:@"SetStar"]) {
        if ([cmd[@"starred"] boolValue]) [_stars addObject:message]; else [_stars removeObject:message];
        return @[changed(cmd,@{@"type":@"StarChanged",@"local":@YES}),[self starredList]];
    }
    if ([op isEqual:@"SetMessagePinned"]) {
        MWRow *m=[self lookup:message in:jid];
        if (m && [cmd[@"duration"] isKindOfClass:NSString.class]) {
            _pins[jid]=@{@"id":message,@"pinned_at":@(now),@"text":MWText(m),@"sent_at":m[@"timestamp"]};
        } else [_pins removeObjectForKey:jid];
        return @[[self pins:jid]];
    }
    if ([op isEqual:@"DeleteChat"] || [op isEqual:@"ClearChat"]) {
        [_history[jid] removeAllObjects]; [_pins removeObjectForKey:jid]; [_drafts removeObjectForKey:jid];
        if ([op isEqual:@"DeleteChat"]) {
            [_chats removeObjectForKey:jid];
            return @[@{@"type":@"ChatRemoved",@"chat":jid},[self starredList]];
        }
        return @[@{@"type":@"ChatCleared",@"chat":jid,@"through":@(now)},[self updatePreview:jid],[self starredList]];
    }
    if ([op isEqual:@"NewContact"]) {
        NSString *identifier=[NSString stringWithFormat:@"new-%lu@example.invalid",(unsigned long)++_sequence];
        return @[@{@"type":@"ContactReady",@"request":cmd[@"request"] ?: @0,@"id":identifier,@"name":cmd[@"full_name"] ?: @"New chat"}];
    }
    if ([op isEqual:@"EnsureChat"]) {
        if (jid.length && !_chats[jid]) [self addChat:jid name:cmd[@"name"] ?: @"" unread:@0];
        return @[]; // The live worker also emits no roster event here.
    }
    if ([op isEqual:@"CreateGroup"]) {
        if (!jid) jid=[NSString stringWithFormat:@"new-%lu@g.us",(unsigned long)++_sequence];
        if (!_chats[jid]) [self addChat:jid name:cmd[@"subject"] ?: @"New chat" unread:@0];
        NSArray *members=[@[me] arrayByAddingObjectsFromArray:cmd[@"members"] ?: @[]];
        _chats[jid]=changed(_chats[jid],@{@"participants":members,@"admin":@YES,@"group_settings":@{@"admins":@[me]},@"last_activity":@(now)});
        return @[item(@"ChatUpdated",_chats[jid]),items(@"Contacts",_contacts.copy),@{@"type":@"GroupCreated",@"chat":jid,@"unadded":@[]}];
    }
    if ([op isEqual:@"SetBlocked"] || [op isEqual:@"FetchBlocklist"]) {
        if (jid) { if ([cmd[@"blocked"] boolValue]) [_blocked addObject:jid]; else [_blocked removeObject:jid]; }
        return @[@{@"type":@"Blocklist",@"state":@{@"ids":_blocked.allObjects}}];
    }
    if ([op isEqual:@"SaveContact"]) {
        // Simulate WhatsApp contact sync entirely in memory. The to_phone
        // option never opens Contacts or writes to a system address book.
        NSString *contactID=cmd[@"id"], *name=cmd[@"full_name"];
        if (!contactID.length || !name.length) return @[];
        NSUInteger index=[[_contacts valueForKey:@"id"] indexOfObject:contactID];
        NSMutableDictionary *entry=index==NSNotFound?[NSMutableDictionary dictionary]:_contacts[index].mutableCopy;
        entry[@"id"]=contactID; entry[@"saved"]=@YES;
        entry[@"full_name"]=name; entry[@"first_name"]=cmd[@"first_name"];
        if (index==NSNotFound) [_contacts addObject:entry.copy]; else _contacts[index]=entry.copy;
        NSMutableArray *batch=[NSMutableArray arrayWithObject:items(@"Contacts",_contacts.copy)];
        if (_chats[contactID]) {
            _chats[contactID]=changed(_chats[contactID],@{@"name":name});
            [batch addObject:item(@"ChatUpdated",_chats[contactID])];
        }
        return batch;
    }
    if ([op isEqual:@"CreateLabel"]) {
        [_labels addObject:@{@"id":NSUUID.UUID.UUIDString,@"name":cmd[@"name"],@"color_hex":cmd[@"color_hex"] ?: @"#008767"}];
        return @[items(@"Labels",_labels.copy)];
    }
    if ([op isEqual:@"UpdateLabel"] || [op isEqual:@"DeleteLabel"]) return [self changeLabel:cmd];
    if (chat) {
        NSMutableDictionary *edit=chat.mutableCopy;
        BOOL handled=YES;
        if ([op isEqual:@"MarkRead"]) {
            if (![chat[@"unread"] integerValue] && ![chat[@"marked_unread"] boolValue]) return @[];
            edit[@"unread"]=@0; edit[@"marked_unread"]=@NO;
        } else if ([op isEqual:@"MarkUnread"]) edit[@"marked_unread"]=@YES;
        else if ([op isEqual:@"SetPinned"]) { edit[@"pinned"]=@(value); edit[@"pinned_at"]=value?@(now):@0; }
        else if ([op isEqual:@"SetFavorite"]) edit[@"favorite"]=@(value);
        else if ([op isEqual:@"SetArchived"]) edit[@"archived"]=@(value);
        else if ([op isEqual:@"SetLocked"]) edit[@"locked"]=@(value);
        else if ([op isEqual:@"SetMuted"]) edit[@"muted_until"]=value?(cmd[@"until"] ?: @0):nil;
        else if ([op isEqual:@"SetChatVoiceSpeed"]) edit[@"voice_speed"]=cmd[@"speed"];
        else if ([op isEqual:@"SetChatSound"]) edit[@"notification_sound"]=cmd[@"sound"];
        else if ([op isEqual:@"SetGroupName"]) edit[@"name"]=cmd[@"name"];
        else if ([op isEqual:@"SetGroupDescription"]) edit[@"group_description"]=cmd[@"description"];
        else if ([op isEqual:@"AddGroupMembers"]) {
            NSMutableOrderedSet *members=[NSMutableOrderedSet orderedSetWithArray:chat[@"participants"] ?: @[]];
            [members addObjectsFromArray:cmd[@"members"]];
            edit[@"participants"]=members.array;
        } else if ([op isEqual:@"ChangeGroupMember"] || [op isEqual:@"LeaveGroup"]) {
            BOOL leaving=[op isEqual:@"LeaveGroup"];
            NSMutableArray *members=[chat[@"participants"] mutableCopy];
            NSMutableArray *admins=[(chat[@"group_settings"][@"admins"] ?: @[me]) mutableCopy];
            NSString *member=leaving?me:cmd[@"member"];
            [admins removeObject:member];
            if (leaving || [cmd[@"change"] isEqual:@"Remove"]) [members removeObject:member];
            else if ([cmd[@"change"] isEqual:@"Promote"]) [admins addObject:member];
            edit[@"admin"]=@([admins containsObject:me]);
            edit[@"participants"]=members.copy;
            edit[@"group_settings"]=changed(chat[@"group_settings"],@{@"admins":admins.copy});
            if (![members containsObject:me]) {
                edit[@"left"]=@YES; edit[@"read_only"]=@YES;
                if ([cmd[@"archive"] boolValue]) edit[@"archived"]=@YES;
            }
        } else if ([op isEqual:@"SetGroupPermission"]) {
            NSString *permission=cmd[@"permission"];
            BOOL all=[cmd[@"members"] boolValue];
            if ([permission isEqual:@"EditInfo"]) edit[@"info_locked"]=@(!all);
            if ([permission isEqual:@"SendMessages"]) edit[@"group_settings"]=changed(chat[@"group_settings"],@{@"announce":@(!all)});
            if ([permission isEqual:@"AddMembers"]) edit[@"group_settings"]=changed(chat[@"group_settings"],@{@"members_add":@(all)});
        }
        else if ([op isEqual:@"SetChatLabels"]) edit[@"labels"]=cmd[@"labels"];
        else if ([op isEqual:@"SetDisappearingTimer"]) edit[@"ephemeral_expiration"]=cmd[@"seconds"];
        else handled=NO;
        if (![chat isEqual:edit]) {
            _chats[jid]=edit.copy;
            return @[item(@"ChatUpdated",_chats[jid])];
        }
        if (handled) return @[];
    }
    if ([@[@"Composing",@"FetchAvatar",@"SetOnline",
           @"Resumed",@"FetchLinkPreview",@"RefreshCallDevices",@"MarkPlayed",@"SetChatExportAllowed"] containsObject:op]) return @[];
    if ([op isEqual:@"StartCall"] || [op isEqual:@"JoinCallLink"]) {
        MWRow *failed=@{@"chat":jid ?: @"",@"phase":@"Failed",@"generation":@(++_sequence),
                        @"direction":@"Outgoing",@"video":cmd[@"video"] ?: @NO,@"outcome":@"failed"};
        return @[item(@"Call",failed),item(@"Info",@"Calls require a linked account. This demo stays offline.")];
    }
    if ([op hasPrefix:@"SendStatus"]) return @[@{@"type":@"StatusFailed",@"attempt":cmd[@"attempt"] ?: @0,
        @"error":@"Status updates can only be posted with a linked account."}];
    return @[item(@"Info",@"This action requires a linked account. The demo stays offline.")];
}
@end
