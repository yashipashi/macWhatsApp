#import "MWStore.h"
#import "MWLocalization.h"

NSString *MWShortID(NSString *jid) { return [jid componentsSeparatedByString:@"@"].firstObject ?: @""; }
NSString *MWName(MWRow *chat) {
    NSString *jid=chat[@"id"], *name=chat[@"name"];
    if (name.length && ![name isEqual:jid] &&
        ([name rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location!=NSNotFound ||
         ![name isEqual:MWShortID(jid)])) return name;
    if ([chat[@"kind"] isEqual:@"group"] || [jid hasSuffix:@"@g.us"]) return MWL(@"Group");
    if ([chat[@"kind"] isEqual:@"broadcast"] || [jid hasSuffix:@"@broadcast"] || [jid hasSuffix:@"@newsletter"]) return MWL(@"Channel");
    NSString *user=MWShortID(jid);
    if ([jid hasSuffix:@"@s.whatsapp.net"] && [MWPhone(user) isEqual:user]) return [@"+" stringByAppendingString:user];
    // Privacy IDs can look like telephone numbers. Never label them as such.
    if ([jid hasSuffix:@"@lid"] || [jid hasSuffix:@"@bot"] || [jid hasSuffix:@"@s.whatsapp.net"]) return MWL(@"Unknown contact");
    return user;
}

static NSString *MWLastSeen(NSNumber *seconds) {
    NSTimeInterval stamp=seconds.doubleValue;
    if (stamp<=0 || stamp>NSDate.date.timeIntervalSince1970+300) return @"";
    NSDate *when=[NSDate dateWithTimeIntervalSince1970:stamp];
    NSCalendar *cal=NSCalendar.currentCalendar;
    NSDate *day=[cal startOfDayForDate:when], *today=[cal startOfDayForDate:NSDate.date];
    NSInteger days=[cal components:NSCalendarUnitDay fromDate:day toDate:today options:0].day;
    if (![MWLanguage() isEqual:@"en"]) {
        if (days>6) return MWLFill(@"last seen {date}",@{@"date":[NSDateFormatter localizedStringFromDate:when dateStyle:NSDateFormatterMediumStyle timeStyle:NSDateFormatterNoStyle]});
        NSDateFormatter *dayName=[NSDateFormatter new];
        dayName.locale=[NSLocale localeWithLocaleIdentifier:MWLanguage()];
        [dayName setLocalizedDateFormatFromTemplate:@"EEEE"];
        NSString *key=days<=0?@"last seen today at {time}":days==1?@"last seen yesterday at {time}":@"last seen {weekday} at {time}";
        return MWLFill(key,@{@"time":[NSDateFormatter localizedStringFromDate:when dateStyle:NSDateFormatterNoStyle timeStyle:NSDateFormatterShortStyle],@"weekday":[dayName stringFromDate:when]});
    }
    if (days>6) return [@"Last seen " stringByAppendingString:
        [NSDateFormatter localizedStringFromDate:when dateStyle:NSDateFormatterMediumStyle timeStyle:NSDateFormatterNoStyle]];
    NSString *weekday=days<=0 ? @"today" : @"yesterday";
    if (days>1) weekday=cal.weekdaySymbols[[cal component:NSCalendarUnitWeekday fromDate:when]-1];
    NSString *time=[NSDateFormatter localizedStringFromDate:when dateStyle:NSDateFormatterNoStyle timeStyle:NSDateFormatterShortStyle];
    return [NSString stringWithFormat:@"Last seen %@ at %@",weekday,time];
}
BOOL MWMuted(MWRow *chat) {
    NSNumber *end=chat[@"muted_until"];
    return end && (!end.longLongValue || end.doubleValue>NSDate.date.timeIntervalSince1970);
}
NSString *MWPhone(NSString *input) {
    NSString *digits = [[input componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"+() -.\t\n"]] componentsJoinedByString:@""];
    if (digits.length < 6 || digits.length > 15 || [digits hasPrefix:@"0"] ||
        [digits rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"0123456789"].invertedSet].location != NSNotFound) return nil;
    return digits;
}
NSString *MWText(MWRow *m) {
    NSDictionary *c=m[@"content"];
    for (NSString *key in @[@"text",@"caption",@"question",@"file_name",@"display_name",@"what",@"name"])
        if ([c[key] length]) return c[key];
    return [c[@"kind"] capitalizedString] ?: @"Message";
}

@implementation MWStore {
    NSMutableDictionary<NSString *,MWRow *> *_byID;
    NSMutableDictionary<NSString *,NSNumber *> *_arrival;
    NSMutableDictionary<NSString *,NSMutableArray<MWRow *> *> *_typingEvents;
    NSMutableDictionary<NSString *,NSNumber *> *_contactIndexes;
    NSMutableDictionary<NSString *,NSString *> *_linkedIDs;
    NSMutableArray<MWRow *> *_contactRows;
    NSArray<MWRow *> *_contactSnapshot;
    NSInteger _headRank, _tailRank;
    NSMutableSet *_starIDs;
    NSArray<MWRow *> *_ordered;
    NSMutableDictionary<NSString *,MWRow *> *_historyByID;
    NSMutableDictionary<NSString *,NSNumber *> *_messageIndexes;
    NSMutableSet<NSString *> *_changedMessageIDs;
    NSArray *_sortedChats;
    NSString *_lastFilter;
    NSArray *_filteredChats;
    // A search can finish after a deletion. Keep only the exclusions for
    // the query currently on screen, scoped to chat as well as message ID.
    NSMutableDictionary<NSString *,NSMutableSet<NSString *> *> *_searchDeleted;
    NSMutableDictionary<NSString *,NSNumber *> *_searchCleared;
}
- (instancetype)init { if ((self=[super init])) [self clear]; return self; }
- (void)clear {
    _chats=[NSMutableDictionary dictionary];
    _avatars=[NSMutableDictionary dictionary];
    _drafts=[NSMutableDictionary dictionary];
    _activity=[NSMutableDictionary dictionary];
    _presence=[NSMutableDictionary dictionary];
    _typingEvents=[NSMutableDictionary dictionary];
    _contactIndexes=[NSMutableDictionary dictionary];
    _linkedIDs=[NSMutableDictionary dictionary];
    _nameRevision++;
    _contactRows=[NSMutableArray array];
    _contactSnapshot=nil;
    _labels=_communities=_hits=_stars=_pins=@[];
    _me=_stickers=@{};
    _sortedChats=nil; _filteredChats=nil;
    _link=@{@"state":@"Starting"};
    _unlocked=NO; _mayRead=YES;
    self.search=@"";
    [self resetConversation];
}
- (NSArray<MWRow *> *)contacts {
    if (!_contactSnapshot) _contactSnapshot=_contactRows.copy;
    return _contactSnapshot;
}
// Mirror ZapFast display_name_or and mention_name. In outgoing headers
// use the linked profile name, including when a group uses our alternate ID.
// Only the worker can associate a privacy ID with a telephone number. Device
// suffixes, on the other hand, identify endpoints of the same WhatsApp account.
static NSString *MWPersonID(NSString *jid) {
    if (![jid isKindOfClass:NSString.class]) return nil;
    NSRange device=[jid rangeOfString:@":"];
    if (device.location==NSNotFound) return jid;
    NSRange domain=[jid rangeOfString:@"@"];
    if (domain.location==NSNotFound || device.location>=domain.location) return jid;
    return [jid stringByReplacingCharactersInRange:NSMakeRange(device.location,domain.location-device.location) withString:@""];
}
static NSString *MWPersonalLabel(NSString *label,NSString *sender,NSString *alias) {
    if (![label isKindOfClass:NSString.class]) return nil;
    label=[label stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!label.length) return nil;
    NSString *bare=[label hasPrefix:@"~"] ? [label substringFromIndex:1] : label;
    if (!bare.length || [bare isEqual:sender] || [bare isEqual:alias] ||
        [bare isEqual:MWShortID(sender)] || [bare isEqual:MWShortID(alias)] ||
        [bare hasSuffix:@"@lid"] || [bare hasSuffix:@"@s.whatsapp.net"] || [bare hasSuffix:@"@g.us"] ||
        [bare isEqual:@"Unknown"] || [bare isEqual:@"Unknown contact"] || MWPhone(bare)) return nil;
    return label;
}
- (MWRow *)contactForID:(NSString *)jid {
    NSNumber *index=jid ? _contactIndexes[jid] : nil;
    return index ? _contactRows[index.unsignedIntegerValue] : nil;
}
- (NSString *)phoneForDirectChat:(NSString *)jid {
    NSString *person=MWPersonID(jid);
    if (!person.length || ![_chats[jid][@"kind"] isEqual:@"direct"]) return nil;
    NSString *number=[person hasSuffix:@"@lid"] ? _linkedIDs[person] : person;
    return [number hasSuffix:@"@s.whatsapp.net"] ? MWPhone(MWShortID(number)) : nil;
}
- (NSString *)savedNameForDirectChat:(NSString *)jid {
    NSString *person=MWPersonID(jid);
    if (!person.length || ![_chats[jid][@"kind"] isEqual:@"direct"]) return nil;
    NSString *alias=_linkedIDs[person];
    MWRow *contact=[self contactForID:person];
    if (![contact[@"saved"] boolValue]) contact=[self contactForID:alias];
    if (![contact[@"saved"] boolValue]) return nil;
    return MWPersonalLabel(contact[@"full_name"],person,alias);
}
- (NSString *)authorForMessage:(MWRow *)message {
    if ([message[@"from_me"] boolValue]) return MWL(@"You");
    NSString *name=[self copyNameForSender:message[@"sender"] hint:message[@"sender_name"] outgoing:NO];
    if ([name isEqual:@"You"]) return MWL(@"You");
    return [name isEqual:@"Unknown"] ? MWL(@"Unknown contact") : name;
}
- (NSString *)copyNameForSender:(NSString *)sender hint:(NSString *)hint outgoing:(BOOL)outgoing {
    sender=MWPersonID(sender);
    if ([sender isEqual:@"mention-all"]) return @"all";
    NSString *alias=sender ? _linkedIDs[sender] : nil;
    if (outgoing || [sender isEqual:_me[@"id"]] || [sender isEqual:_me[@"lid"]] ||
        [alias isEqual:_me[@"id"]] || [alias isEqual:_me[@"lid"]]) {
        if ((outgoing || [hint isEqual:@""]) && [_me[@"name"] length]) return _me[@"name"];
        return @"You";
    }
    if (!sender.length || [sender hasSuffix:@"@g.us"])
        return MWPersonalLabel(hint,sender,alias) ?: @"Unknown";
    MWRow *contact=[self contactForID:sender], *other=[self contactForID:alias];
    NSString *saved=MWPersonalLabel(contact[@"full_name"],sender,alias) ?: MWPersonalLabel(other[@"full_name"],sender,alias)
        ?: MWPersonalLabel(contact[@"first_name"],sender,alias) ?: MWPersonalLabel(other[@"first_name"],sender,alias);
    if (saved) return saved;
    MWRow *chat=_chats[sender], *alternate=alias ? _chats[alias] : nil;
    NSString *name=MWPersonalLabel(chat[@"name"],sender,alias) ?: MWPersonalLabel(alternate[@"name"],sender,alias);
    if ([sender hasSuffix:@"@bot"] && name.length && ![name hasPrefix:@"~"] && ![name isEqual:@"AI assistant"]) return name;
    NSString *push=MWPersonalLabel(contact[@"push_name"],sender,alias) ?: MWPersonalLabel(other[@"push_name"],sender,alias)
        ?: MWPersonalLabel(hint,sender,alias);
    if (push.length) return [push hasPrefix:@"~"] ? push : [@"~" stringByAppendingString:push];
    if (name.length) return name;
    NSString *phone=[sender hasSuffix:@"@s.whatsapp.net"] ? sender : alias;
    if ([phone hasSuffix:@"@s.whatsapp.net"] && MWPhone(MWShortID(phone))) return MWName(@{@"id":phone});
    return [sender hasSuffix:@"@bot"] ? @"AI assistant" : @"Unknown";
}
- (NSString *)selectedDetail {
    NSString *jid=_selection;
    if (!jid) return @"";
    MWRow *c=_chats[jid];
    if (_activity[jid]) return [_activity[jid] isEqual:@"RecordingAudio"] ? MWL(@"Recording a voice message…") : MWL(@"Typing…");
    NSString *status=@"";
    if ([c[@"kind"] isEqual:@"group"]) {
        NSUInteger count=[c[@"participants"] count];
        if ([c[@"is_default_sub_group"] boolValue]) status=MWL(@"Announcements");
        else status=count ? MWLCount(@"{} member",@"{} members",count) : MWL(@"Group");
    } else if ([c[@"kind"] isEqual:@"broadcast"]) status=MWL(@"Channel");
    else if ([_presence[jid][@"online"] boolValue]) status=MWL(@"Online");
    else if (_presence[jid][@"last_seen"]) status=MWLastSeen(_presence[jid][@"last_seen"]);
    if (!_pins.count) return status;
    return [NSString stringWithFormat:@"%@%@%lu pinned",status,status.length ? @"   ·   " : @"",(unsigned long)_pins.count];
}

// Keep each sender's latest event. A previous timeout must not cancel a
// repeated notification, even when the two activity strings are identical.
- (void)updateTyping:(MWRow *)event chat:(NSString *)chat sender:(NSString *)sender {
    NSMutableArray *entries=_typingEvents[chat];
    BOOL group=[_chats[chat][@"kind"] isEqual:@"group"] || [chat hasSuffix:@"@g.us"];
    for (NSInteger i=(NSInteger)entries.count-1;i>=0;i--) {
        NSString *who=entries[i][@"sender"] ?: @"";
        if (!group || [who isEqual:sender ?: @""]) [entries removeObjectAtIndex:i];
    }
    if (event[@"activity"]) {
        if (!entries) _typingEvents[chat]=entries=[NSMutableArray array];
        [entries addObject:event];
    }
    _activity[chat]=entries.lastObject[@"activity"];
    if (!entries.count) [_typingEvents removeObjectForKey:chat];
}
- (BOOL)expireTyping:(MWRow *)event {
    NSString *chat=event[@"chat"];
    if (!chat || !_typingEvents[chat] || [_typingEvents[chat] indexOfObjectIdenticalTo:event]==NSNotFound) return NO;
    [self updateTyping:nil chat:chat sender:event[@"sender"]];
    return YES;
}
- (void)invalidateMessageOrder {
    _ordered=nil;
    _messageIndexes=nil;
    _changedMessageIDs=nil;
}
- (void)resetConversation {
    _selection=nil;
    _historyByID=nil;
    _byID=[NSMutableDictionary dictionary];
    _arrival=[NSMutableDictionary dictionary];
    _headRank=_tailRank=0;
    _starIDs=[NSMutableSet set];
    [self invalidateMessageOrder];
    _archiveExhausted=NO;
    _pins=@[];
}
- (void)setSelection:(NSString *)jid {
    if ([_selection isEqual:jid]) return;
    [self resetConversation];
    if (jid && [self visible:jid]) _selection=jid.copy;
}
- (void)setSearch:(NSString *)query {
    _search=query.copy ?: @"";
    _hits=@[]; _filteredChats=nil;
    _searchDeleted=nil; _searchCleared=nil;
}
- (void)setUnlocked:(BOOL)unlocked {
    if (_unlocked!=unlocked) _filteredChats=nil;
    _unlocked=unlocked;
    if (_selection && ![self visible:_selection]) [self resetConversation];
}
- (BOOL)visible:(NSString *)jid {
    return jid && _chats[jid] && (_unlocked || ![_chats[jid][@"locked"] boolValue]);
}
- (NSArray<MWRow *> *)list:(NSString *)filter {
    if (_filteredChats && [filter isEqual:_lastFilter]) return _filteredChats;
    if (!_sortedChats) {
        _sortedChats=[_chats.allValues sortedArrayUsingDescriptors:@[
            [NSSortDescriptor sortDescriptorWithKey:@"pinned" ascending:NO],
            [NSSortDescriptor sortDescriptorWithKey:@"pinned_at" ascending:NO],
            [NSSortDescriptor sortDescriptorWithKey:@"last_activity" ascending:NO],
            [NSSortDescriptor sortDescriptorWithKey:@"id" ascending:YES]]];
    }
    NSMutableArray *out=[NSMutableArray array];
    for (MWRow *c in _sortedChats) {
        if (![self visible:c[@"id"]]) continue;
        if ([_search length]) {
            if (![MWName(c) localizedStandardContainsString:_search] && ![MWShortID(c[@"id"]) containsString:_search]) continue;
        } else {
            if ([filter isEqual:@"Locked"] != [c[@"locked"] boolValue]) continue;
            if (![filter isEqual:@"Locked"] && [filter isEqual:@"Archived"] != [c[@"archived"] boolValue]) continue;
            if ([filter isEqual:@"Unread"] && ![c[@"unread"] intValue] && ![c[@"marked_unread"] boolValue]) continue;
            if ([filter isEqual:@"Favorites"] && ![c[@"favorite"] boolValue]) continue;
            if ([filter isEqual:@"Groups"] && ![c[@"kind"] isEqual:@"group"]) continue;
            if ([filter hasPrefix:@"label:"] && ![c[@"labels"] containsObject:[filter substringFromIndex:6]]) continue;
        }
        [out addObject:c];
    }
    _lastFilter=filter.copy;
    return _filteredChats=out.copy;
}
- (MWRow *)displayMessage:(MWRow *)message pinned:(NSSet *)pins {
    BOOL starred=[_starIDs containsObject:message[@"id"]], pinned=[pins containsObject:message[@"id"]];
    if (!starred && !pinned) return message;
    NSMutableDictionary *row=message.mutableCopy;
    row[@"starred"]=@(starred);
    row[@"pinned"]=@(pinned);
    return row;
}
- (NSArray<MWRow *> *)messages {
    if (_ordered && !_changedMessageIDs.count) return _ordered;
    NSSet *pinned=_pins.count ? [NSSet setWithArray:[_pins valueForKey:@"id"]] : nil;
    if (_ordered) {
        // Coalesce repeated receipts and file completions. The transcript
        // retains the previous snapshot while comparing rows for reuse.
        NSMutableArray *display=nil;
        for (NSString *mid in _changedMessageIDs) {
            NSNumber *index=_messageIndexes[mid];
            if (!index) continue; // Stars and pins can be outside the loaded pages.
            if (!display) display=_ordered.mutableCopy;
            display[index.unsignedIntegerValue]=[self displayMessage:_byID[mid] pinned:pinned];
        }
        [_changedMessageIDs removeAllObjects];
        if (display) _ordered=display.copy;
        return _ordered;
    }
    // Match Archive::messages. Equal-second rows with no phone order come
    // last. The worker delivers ties in rowid order, which opaque IDs cannot
    // reconstruct. The first visible ID is also the next pagination cursor.
    NSDictionary *rank=_arrival;
    NSArray *rows=[_byID.allValues sortedArrayUsingComparator:^NSComparisonResult(MWRow *a, MWRow *b) {
        NSComparisonResult time=[a[@"timestamp"] compare:b[@"timestamp"]];
        if (time!=NSOrderedSame) return time;
        NSNumber *left=a[@"history_order"] ?: @(INT64_MAX);
        NSNumber *right=b[@"history_order"] ?: @(INT64_MAX);
        NSComparisonResult order=[left compare:right];
        return order==NSOrderedSame ? [rank[a[@"id"]] compare:rank[b[@"id"]]] : order;
    }];
    _messageIndexes=[NSMutableDictionary dictionaryWithCapacity:rows.count];
    _changedMessageIDs=[NSMutableSet set];
    NSMutableArray *display=[NSMutableArray arrayWithCapacity:rows.count];
    for (NSDictionary *m in rows) {
        _messageIndexes[m[@"id"]]=@(display.count);
        [display addObject:[self displayMessage:m pinned:pinned]];
    }
    return _ordered=[display copy];
}
- (void)installHistoryRows:(NSArray<MWRow *> *)rows {
    NSMutableDictionary *window=rows ? [NSMutableDictionary dictionary] : nil;
    for (MWRow *m in rows) {
        NSString *mid=m[@"id"];
        if (mid && [m[@"chat"] isEqual:_selection] && ![m[@"apple"] boolValue])
            window[mid]=_byID[mid] ?: _historyByID[mid] ?: m;
    }
    _historyByID=window;
    _historyRevision++;
}
- (NSArray *)displayHistoryRows:(NSArray<MWRow *> *)rows {
    NSSet *pins=[NSSet setWithArray:[_pins valueForKey:@"id"]];
    NSMutableArray *result=[NSMutableArray arrayWithCapacity:rows.count];
    for (MWRow *row in rows) {
        if (row[@"linkedChat"]) {
            NSString *number=[self phoneForDirectChat:row[@"linkedChat"]];
            NSMutableDictionary *linked=row.mutableCopy;
            linked[@"medium"]=number ? [@"WhatsApp · +" stringByAppendingString:number] : @"WhatsApp · Linked chat";
            [result addObject:linked.copy];
        }
        else if ([row[@"apple"] boolValue]) [result addObject:row];
        else if (_historyByID[row[@"id"]]) [result addObject:[self displayMessage:_historyByID[row[@"id"]] pinned:pins]];
    }
    return result.copy;
}
- (MWRow *)message:(NSString *)identifier { return identifier ? _byID[identifier] ?: _historyByID[identifier] : nil; }
- (void)updateMessage:(MWRow *)m {
    NSString *mid=m[@"id"];
    if (mid && _historyByID[mid] && [m[@"chat"] isEqual:_selection]) {
        _historyByID[mid]=m;
        _historyRevision++;
        if (!_byID[mid]) return;
    }
    [self merge:m];
}
- (MWRow *)older {
    if (!_selection) return nil;
    MWRow *first=self.messages.firstObject;
    if (!first || _archiveExhausted) return nil;
    return @{@"type":@"LoadChat",@"chat":_selection,@"before":@[first[@"timestamp"],first[@"id"]]};
}
- (void)merge:(MWRow *)m {
    NSString *mid=m[@"id"];
    if (![m[@"chat"] isEqual:_selection] || !mid) return;
    if (_ordered) {
        // Arrival rank is stable for an existing ID. A new row or changed
        // archive sort key requires the full comparator on the next read.
        MWRow *old=_byID[mid];
        NSNumber *rank=old[@"history_order"], *next=m[@"history_order"];
        if ([old[@"timestamp"] isEqual:m[@"timestamp"]] && (rank==next || [rank isEqual:next]))
            [_changedMessageIDs addObject:mid];
        else [self invalidateMessageOrder];
    }
    if (!_arrival[mid]) _arrival[mid]=@(++_tailRank);
    _byID[mid]=m;
}
- (void)forgetMessage:(NSString *)mid {
    [_byID removeObjectForKey:mid];
    [_arrival removeObjectForKey:mid];
    [_starIDs removeObject:mid];
    [self invalidateMessageOrder];
}
- (void)pruneChat:(NSString *)chat message:(NSString *)mid through:(NSNumber *)through {
    // StarredList wraps each message, SearchHits does not. Both span chats.
    BOOL (^keep)(MWRow *)=^BOOL(MWRow *m) {
        if (![m[@"chat"] isEqual:chat]) return YES;
        if (mid) return ![m[@"id"] isEqual:mid];
        return through && [m[@"timestamp"] longLongValue]>through.longLongValue;
    };
    if (_hits.count) _hits=[_hits filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(MWRow *r, NSDictionary *bindings) {
        return keep(r);
    }]];
    if (_stars.count) _stars=[_stars filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(MWRow *r, NSDictionary *bindings) {
        return keep(r[@"message"]);
    }]];
    if (_search.length) {
        if (mid) {
            if (!_searchDeleted) _searchDeleted=[NSMutableDictionary dictionary];
            if (!_searchDeleted[chat]) _searchDeleted[chat]=[NSMutableSet set];
            [_searchDeleted[chat] addObject:mid];
        } else {
            if (!_searchCleared) _searchCleared=[NSMutableDictionary dictionary];
            NSNumber *cutoff=through ?: @(INT64_MAX);
            if (!_searchCleared[chat] || [cutoff compare:_searchCleared[chat]]==NSOrderedDescending)
                _searchCleared[chat]=cutoff;
        }
    }
    if (![_selection isEqual:chat]) return;
    // Pins are chat-local and can be older than the loaded page. sent_at,
    // not the time someone pinned it, determines if a pin survives a clear.
    _pins=[_pins filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(MWRow *pin, NSDictionary *bindings) {
        if (mid) return ![pin[@"id"] isEqual:mid];
        NSNumber *sent=pin[@"sent_at"] ?: self->_byID[pin[@"id"]][@"timestamp"];
        return through && sent.longLongValue>through.longLongValue;
    }]];
    if (mid) { [self forgetMessage:mid]; [_historyByID removeObjectForKey:mid]; }
    else {
        for (NSString *key in _historyByID.allKeys) if (!keep(_historyByID[key])) [_historyByID removeObjectForKey:key];
        for (NSString *key in _byID.allKeys) if (!keep(_byID[key])) [self forgetMessage:key];
        if (!through) [_starIDs removeAllObjects];
        [self invalidateMessageOrder];
    }
}
- (void)apply:(MWRow *)e {
    NSString *type=e[@"type"], *chat=e[@"chat"];
    NSDictionary *item=e[@"item"];
    NSArray *items=e[@"items"] ?: @[];
    BOOL current=[_selection isEqual:chat];
    if ([type isEqual:@"Link"]) {
        if ([e[@"state"] isEqual:@"LoggedOut"] ||
            ([e[@"state"] isEqual:@"Unlinked"] && ![_link[@"state"] isEqual:@"Unlinked"])) [self clear];
        _link=e;
        if (![e[@"state"] isEqual:@"Connected"]) {
            [_presence removeAllObjects]; [_activity removeAllObjects]; [_typingEvents removeAllObjects];
        }
    } else if ([type isEqual:@"Me"]) { _me=e; _nameRevision++; }
    else if ([type isEqual:@"BlocklistMapped"]) {
        NSString *lid=MWPersonID(e[@"from"]), *phone=MWPersonID(e[@"to"]);
        if ([lid hasSuffix:@"@lid"] && [phone hasSuffix:@"@s.whatsapp.net"]) {
            NSString *oldPhone=_linkedIDs[lid], *oldLid=_linkedIDs[phone];
            if (oldPhone) [_linkedIDs removeObjectForKey:oldPhone];
            if (oldLid) [_linkedIDs removeObjectForKey:oldLid];
            _linkedIDs[lid]=phone; _linkedIDs[phone]=lid;
            _nameRevision++;
        }
        if (e[@"chats"]) [self apply:@{@"type":@"Chats",@"items":e[@"chats"]}];
    }
    else if ([type isEqual:@"AccountRemoved"]) [self clear];
    else if ([type isEqual:@"Chats"] || [type isEqual:@"ChatUpdated"]) {
        if (!item || (![item[@"id"] hasSuffix:@"@g.us"] && item[@"id"] &&
            (![(_chats[item[@"id"]][@"name"] ?: @"") isEqual:(item[@"name"] ?: @"")] ||
             [_chats[item[@"id"]][@"locked"] boolValue]!=[item[@"locked"] boolValue]))) _nameRevision++;
        if (item) items=@[item]; else [_chats removeAllObjects];
        for (MWRow *c in items) if (c[@"id"]) _chats[c[@"id"]]=c;
        _sortedChats=nil; _filteredChats=nil;
        if (_selection && ![self visible:_selection]) [self resetConversation];
    } else if ([type isEqual:@"Contacts"]) {
        // The worker emits the full roster once and single-contact updates later.
        _contactSnapshot=nil;
        _nameRevision++;
        for (MWRow *contact in items) {
            NSString *jid=MWPersonID(contact[@"id"]);
            if (!jid.length) continue;
            NSNumber *index=_contactIndexes[jid];
            if (index) _contactRows[index.unsignedIntegerValue]=contact;
            else { _contactIndexes[jid]=@(_contactRows.count); [_contactRows addObject:contact]; }
        }
    }
    else if ([type isEqual:@"Labels"]) _labels=items;
    else if ([type isEqual:@"Communities"]) _communities=items;
    else if ([type isEqual:@"Stickers"]) _stickers=e;
    else if ([type isEqual:@"ReceiptsPrivacy"]) _mayRead=![e[@"disabled"] boolValue];
    else if ([type isEqual:@"Drafts"]) {
        for (NSArray *pair in items) if (pair.count==2 && !_drafts[pair[0]]) _drafts[pair[0]]=pair[1];
    } else if ([type isEqual:@"Avatar"] && e[@"id"]) _avatars[e[@"id"]]=e[@"path"];
    else if ([type isEqual:@"Typing"] && chat) [self updateTyping:e chat:chat sender:e[@"sender"]];
    else if ([type isEqual:@"Presence"] && e[@"id"]) _presence[e[@"id"]]=e;
    else if ([type isEqual:@"ChatRemoved"] && chat) {
        _nameRevision++;
        [self pruneChat:chat message:nil through:nil];
        [_chats removeObjectForKey:chat]; _sortedChats=nil; _filteredChats=nil;
        [_drafts removeObjectForKey:chat];
        [_typingEvents removeObjectForKey:chat]; [_activity removeObjectForKey:chat]; [_presence removeObjectForKey:chat];
        if (current) [self resetConversation];
    } else if ([type isEqual:@"ChatCleared"] && chat) {
        [self pruneChat:chat message:nil through:e[@"through"]];
        [_drafts removeObjectForKey:chat];
    } else if ([type isEqual:@"SearchHits"] && _search.length && [e[@"query"] isEqual:_search]) {
        NSMutableArray *hits=[NSMutableArray array];
        for (MWRow *m in e[@"messages"]) {
            NSString *jid=m[@"chat"];
            if (![self visible:jid] || !m[@"id"] || [_searchDeleted[jid] containsObject:m[@"id"]]) continue;
            NSNumber *cutoff=_searchCleared[jid];
            if (!cutoff || [m[@"timestamp"] longLongValue]>cutoff.longLongValue) [hits addObject:m];
        }
        _hits=hits.copy;
    }
    else if ([type isEqual:@"StarredList"]) _stars=items;
    else if ([type isEqual:@"Stars"] && current) {
        NSMutableSet *next=[NSMutableSet setWithArray:e[@"ids"] ?: @[]];
        if (![_starIDs isEqualToSet:next]) {
            [_changedMessageIDs unionSet:_starIDs];
            [_changedMessageIDs unionSet:next];
            _starIDs=next; _historyRevision++;
        }
    } else if ([type isEqual:@"StarChanged"] && current && e[@"message"]) {
        if ([e[@"starred"] boolValue]) [_starIDs addObject:e[@"message"]]; else [_starIDs removeObject:e[@"message"]];
        [_changedMessageIDs addObject:e[@"message"]]; _historyRevision++;
    } else if ([type isEqual:@"Pins"] && current) {
        if (![_pins isEqual:items]) {
            [_changedMessageIDs addObjectsFromArray:[_pins valueForKey:@"id"]];
            [_changedMessageIDs addObjectsFromArray:[items valueForKey:@"id"]];
            _pins=items; _historyRevision++;
        }
    } else if ([type isEqual:@"Messages"] && current) {
        BOOL older=[e[@"older"] boolValue];
        if (!_byID.count || older) _archiveExhausted=[e[@"complete"] boolValue];
        NSArray *page=e[@"messages"];
        // Reserve a range before existing rows. Overlaps and updates keep
        // their original rank and can never shift the cursor forward.
        if (older) _headRank-=(NSInteger)page.count;
        NSInteger next=_headRank;
        for (MWRow *m in page) {
            NSString *mid=m[@"id"];
            if (older && mid && [m[@"chat"] isEqual:_selection] && !_arrival[mid]) _arrival[mid]=@(next++);
            [self merge:m];
        }
    } else if ([type isEqual:@"OlderFetched"] && current) {
        // Background and late phone replies may only populate the archive.
        // Even more=false may mean a final page was stored locally.
        _archiveExhausted=!_byID.count && ![e[@"silent"] boolValue];
    } else if ([type isEqual:@"MessageUpdated"]) [self updateMessage:item];
    else if ([type isEqual:@"Incoming"] && chat) {
        if (![e[@"message"][@"from_me"] boolValue]) [self updateTyping:nil chat:chat sender:e[@"message"][@"sender"]];
        [self merge:e[@"message"]];
    }
    else if ([type isEqual:@"MessageDeleted"] && chat && e[@"id"]) [self pruneChat:chat message:e[@"id"] through:nil];
    else if ([type isEqual:@"Media"] && current && e[@"path"] && e[@"message"]) {
        NSMutableDictionary *m=[[self message:e[@"message"]] mutableCopy], *c=[m[@"content"] mutableCopy], *media=[c[@"media"] mutableCopy];
        if (media) { media[@"path"]=e[@"path"]; c[@"media"]=media; m[@"content"]=c; [self updateMessage:m]; }
    }
}
@end
