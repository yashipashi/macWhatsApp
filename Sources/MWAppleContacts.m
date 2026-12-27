#import "MWAppleContacts.h"
#import <Contacts/Contacts.h>

static NSString *trim(NSString *value) {
    if (![value isKindOfClass:NSString.class]) return nil;
    return [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

static NSString *nationalAlias(NSString *international);

// Keep national numbers distinct from explicitly international ones. Reject
// extensions, service codes, alphanumeric senders and WhatsApp JIDs.
static NSString *number(NSString *raw) {
    NSString *value=trim(raw);
    if (!value.length) return nil;
    if ([value.lowercaseString hasPrefix:@"tel:"]) value=[value substringFromIndex:4];
    static NSCharacterSet *separators, *invalid;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        separators=[NSCharacterSet characterSetWithCharactersInString:@" ()-./\t\u00a0\u2010\u2011\u2013\u202f\u200e\u200f"];
        invalid=[NSCharacterSet characterSetWithCharactersInString:@"0123456789"].invertedSet;
    });
    NSString *digits=[[value componentsSeparatedByCharactersInSet:separators] componentsJoinedByString:@""];
    NSUInteger prefix=[digits hasPrefix:@"+"] ? 1 : [digits hasPrefix:@"00"] ? 2 : 0;
    digits=[digits substringFromIndex:prefix];
    // Some cards display an optional national trunk, e.g. +44 (0)20 … .
    // Drop it only for an explicit international number and known format.
    NSRange marker=[value rangeOfString:@"(0)"];
    if (prefix && marker.location!=NSNotFound) {
        NSString *before=[value substringToIndex:marker.location];
        NSUInteger index=[[before componentsSeparatedByCharactersInSet:separators] componentsJoinedByString:@""].length-prefix;
        if (index==2 || index==3) {
            NSString *candidate=[digits stringByReplacingCharactersInRange:NSMakeRange(index,1) withString:@""];
            NSString *local=nationalAlias([@"+" stringByAppendingString:candidate]);
            if ([local isEqual:[digits substringFromIndex:index]]) digits=candidate;
        }
    }
    if (digits.length<6 || digits.length>15 || (prefix && [digits hasPrefix:@"0"]) ||
        [digits rangeOfCharacterFromSet:invalid].location!=NSNotFound) return nil;
    return prefix ? [@"+" stringByAppendingString:digits] : digits;
}

static NSString *directNumber(NSString *phone) {
    NSString *key=number(phone);
    if (!key || [key hasPrefix:@"0"]) return nil;
    return [key hasPrefix:@"+"] ? key : [@"+" stringByAppendingString:key];
}

static NSString *email(NSString *raw) {
    NSString *address=trim(raw).lowercaseString;
    if ([address hasPrefix:@"mailto:"]) address=[address substringFromIndex:7];
    NSArray *parts=[address componentsSeparatedByString:@"@"];
    if (parts.count!=2 || ![parts.firstObject length] || ![parts.lastObject length] ||
        [address rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location!=NSNotFound)
        return nil;
    // Don't invent aliases by removing dots, tags or changing domains.
    return address.precomposedStringWithCanonicalMapping;
}

static NSString *nameKey(NSString *value) {
    value=trim(value);
    if (!value.length || [value rangeOfCharacterFromSet:NSCharacterSet.letterCharacterSet].location==NSNotFound)
        return nil;
    NSString *folded=[value stringByFoldingWithOptions:NSCaseInsensitiveSearch|NSDiacriticInsensitiveSearch|NSWidthInsensitiveSearch
                                               locale:[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"]];
    NSMutableArray *words=[NSMutableArray array];
    for (NSString *word in [folded componentsSeparatedByCharactersInSet:NSCharacterSet.alphanumericCharacterSet.invertedSet])
        if (word.length) [words addObject:word];
    NSString *key=[words componentsJoinedByString:@" "];
    if (key.length<2 || [key isEqual:@"unknown"] || [key isEqual:@"unknown contact"]) return nil;
    return key;
}

// These tentative trunk spellings are for the manual review list. For
// automatic linking require a single corroborating card and a known format.
static NSArray<NSString *> *nationalCandidates(NSString *international) {
    if (![international hasPrefix:@"+"]) return @[];
    NSString *digits=[international substringFromIndex:1];
    if ([digits hasPrefix:@"1"]) return digits.length==11 ? @[[digits substringFromIndex:1]] : @[];
    NSMutableArray *candidates=[NSMutableArray array];
    for (NSUInteger prefix=2; prefix<=3 && digits.length>=prefix+8; prefix++) {
        NSString *subscriber=[digits substringFromIndex:prefix];
        if (![subscriber hasPrefix:@"0"]) [candidates addObject:[@"0" stringByAppendingString:subscriber]];
    }
    return candidates;
}

static NSString *nationalAlias(NSString *international) {
    if (![international hasPrefix:@"+"]) return nil;
    NSString *digits=[international substringFromIndex:1];
    if ([digits hasPrefix:@"1"] && digits.length==11) return [digits substringFromIndex:1];
    // Only use a trunk zero where the calling code and subscriber length
    // support it. In particular, never infer by the last N digits alone.
    NSUInteger prefix=0;
    if ([digits hasPrefix:@"972"] && (digits.length==11 || digits.length==12)) prefix=3;
    else if (([digits hasPrefix:@"44"] || [digits hasPrefix:@"91"]) && digits.length==12) prefix=2;
    else if (([digits hasPrefix:@"33"] || [digits hasPrefix:@"41"] || [digits hasPrefix:@"31"] ||
              [digits hasPrefix:@"61"]) && digits.length==11) prefix=2;
    else if (([digits hasPrefix:@"43"] || [digits hasPrefix:@"49"]) && digits.length>=10 && digits.length<=13) prefix=2;
    if (!prefix || [digits characterAtIndex:prefix]=='0') return nil;
    return [@"0" stringByAppendingString:[digits substringFromIndex:prefix]];
}

// A bare number may already include the country code. Only consider that
// possibility for manual suggestions, never for proving ownership.
static NSString *possibleNationalAlias(NSString *key) {
    if (!key.length || [key hasPrefix:@"0"] || [key containsString:@"@"]) return nil;
    return nationalAlias([key hasPrefix:@"+"] ? key : [@"+" stringByAppendingString:key]);
}

typedef NSMutableDictionary<NSString *, NSMutableIndexSet *> MWContactIndex;
static void record(MWContactIndex *index, NSString *key, NSUInteger row) {
    if (!key) return;
    if (!index[key]) index[key]=[NSMutableIndexSet indexSet];
    [index[key] addIndex:row];
}

// Require two actual name components. Punctuation inside a nickname, an
// email address or a hyphenated mononym does not qualify as a full name.
static NSArray<NSString *> *nameParts(NSString *value) {
    if ([value containsString:@"@"]) return nil;
    NSMutableArray *parts=[NSMutableArray array];
    NSString *display=[value stringByReplacingOccurrencesOfString:@"," withString:@" "];
    for (NSString *part in [display componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet])
        if ([part rangeOfCharacterFromSet:NSCharacterSet.letterCharacterSet].location!=NSNotFound) [parts addObject:part];
    return parts;
}

static void recordFullName(MWContactIndex *names, MWContactIndex *full, NSString *value, NSUInteger row) {
    NSString *key=nameKey(value);
    if (!key) return;
    record(names,key,row);
    NSArray *parts=nameParts(value);
    if (parts.count<2) return;
    record(full,key,row);
    if (parts.count==2) {
        NSString *reversed=nameKey([NSString stringWithFormat:@"%@ %@",parts[1],parts[0]]);
        record(names,reversed,row);
        record(full,reversed,row);
    }
}

@implementation MWAppleContacts {
    NSArray<NSString *> *_handles;
    NSArray<NSArray<NSString *> *> *_addresses;
    MWContactIndex *_owners, *_nationalOwners, *_names, *_fullNames, *_rows, *_nationalRows;
}

+ (NSString *)normalizedName:(NSString *)name {
    return nameKey(name);
}

+ (BOOL)directPhone:(NSString *)phone matchesAny:(NSArray<NSString *> *)phones {
    if (!phones.count) return NO;
    NSString *target=directNumber(phone);
    if (!target) return NO;
    if ([phones containsObject:target] || [phones containsObject:[target substringFromIndex:1]]) return YES;
    NSString *local=nationalAlias(target);
    return local && [phones containsObject:local];
}

+ (NSArray<NSDictionary *> *)loadCards:(NSError **)error {
    // The macOS Contacts SDK exposes full access. Limited access is iOS-only.
    if ([CNContactStore authorizationStatusForEntityType:CNEntityTypeContacts]!=CNAuthorizationStatusAuthorized) {
        if (error) *error=[NSError errorWithDomain:CNErrorDomain code:CNErrorCodeAuthorizationDenied userInfo:nil];
        return nil;
    }
    CNContactStore *store=[CNContactStore new];
    CNContactFetchRequest *request=[[CNContactFetchRequest alloc] initWithKeysToFetch:@[
        [CNContactFormatter descriptorForRequiredKeysForStyle:CNContactFormatterStyleFullName],
        CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey,
        CNContactPhoneNumbersKey, CNContactEmailAddressesKey]];
    request.unifyResults=YES;
    NSMutableArray *cards=[NSMutableArray array];
    BOOL ok=[store enumerateContactsWithFetchRequest:request error:error usingBlock:^(CNContact *card, BOOL * __unused stop) {
        @autoreleasepool {
            NSMutableArray *phones=[NSMutableArray array], *emails=[NSMutableArray array];
            for (CNLabeledValue<CNPhoneNumber *> *item in card.phoneNumbers)
                if (item.value.stringValue.length) [phones addObject:item.value.stringValue];
            for (CNLabeledValue<NSString *> *item in card.emailAddresses)
                if (item.value.length) [emails addObject:item.value];
            if (!phones.count && !emails.count) return;
            NSString *name=[CNContactFormatter stringFromContact:card style:CNContactFormatterStyleFullName];
            [cards addObject:@{@"name":name ?: @"", @"given":card.givenName ?: @"", @"family":card.familyName ?: @"",
                               @"nickname":card.nickname ?: @"", @"phones":phones.copy, @"emails":emails.copy}];
        }
    }];
    return ok ? cards.copy : nil;
}

+ (NSDictionary *)matchPhone:(NSString *)phone name:(NSString *)whatsappName
                     handles:(NSArray<NSString *> *)handles cards:(NSArray<NSDictionary *> *)cards {
    return [[[self alloc] initWithCards:cards handles:handles] matchPhone:phone name:whatsappName];
}

- (instancetype)initWithCards:(NSArray<NSDictionary *> *)cards handles:(NSArray<NSString *> *)handles {
    if (!(self=[super init])) return nil;
    _handles=[NSOrderedSet orderedSetWithArray:handles].array;
    _owners=[NSMutableDictionary dictionary];
    _nationalOwners=[NSMutableDictionary dictionary];
    _names=[NSMutableDictionary dictionary];
    _fullNames=[NSMutableDictionary dictionary];
    _rows=[NSMutableDictionary dictionary];
    _nationalRows=[NSMutableDictionary dictionary];
    NSMutableArray *addresses=[NSMutableArray arrayWithCapacity:cards.count];
    for (NSDictionary *card in cards) @autoreleasepool {
        NSUInteger row=addresses.count;
        NSMutableOrderedSet *keys=[NSMutableOrderedSet orderedSet];
        for (NSString *phone in card[@"phones"]) {
            NSString *key=number(phone);
            if (key) [keys addObject:key];
        }
        for (NSString *address in card[@"emails"]) {
            NSString *key=email(address);
            if (key) [keys addObject:key];
        }
        for (NSString *key in keys) {
            record(_owners,key,row);
            record(_nationalOwners,nationalAlias(key),row);
        }
        [addresses addObject:keys.array.copy];
        NSString *nickname=nameKey(card[@"nickname"]);
        record(_names,nickname,row);
        if (![nickname isEqual:nameKey(card[@"name"])]) recordFullName(_names,_fullNames,card[@"name"],row);
        NSString *family=trim(card[@"family"]);
        if (family.length) for (NSString *field in @[@"given",@"nickname"]) {
            NSString *first=trim(card[field]);
            if (!first.length) continue;
            recordFullName(_names,_fullNames,[NSString stringWithFormat:@"%@ %@",first,family],row);
            if ([first containsString:@" "] || [family containsString:@" "])
                recordFullName(_names,_fullNames,[NSString stringWithFormat:@"%@ %@",family,first],row);
        }
    }
    _addresses=addresses.copy;
    for (NSUInteger i=0; i<_handles.count; i++) @autoreleasepool {
        NSString *handle=_handles[i], *key=email(handle) ?: number(handle);
        record(_rows,key,i);
        record(_nationalRows,possibleNationalAlias(key),i);
    }
    return self;
}

static void collect(NSMutableIndexSet *into, NSIndexSet *rows) {
    if (rows.count) [into addIndexes:rows];
}

// The same complete number may be stored with or without the leading '+'.
static NSArray<NSString *> *spellings(NSString *key) {
    if ([key hasPrefix:@"+"]) return @[key,[key substringFromIndex:1]];
    if (![key containsString:@"@"] && ![key hasPrefix:@"0"]) return @[key,[@"+" stringByAppendingString:key]];
    return @[key];
}

static BOOL overlap(NSIndexSet *a, NSIndexSet *b) {
    if (!a.count || !b.count) return NO;
    for (NSUInteger i=a.firstIndex;i!=NSNotFound;i=[a indexGreaterThanIndex:i])
        if ([b containsIndex:i]) return YES;
    return NO;
}

// A local spelling is ambiguous if two distinct verified numbers in the
// roster could use it. Two chat identifiers for the same phone are fine.
static void registerAlias(NSMutableDictionary *aliases, NSString *verified) {
    NSString *local=nationalAlias(verified);
    if (!local) return;
    if (!aliases[local]) aliases[local]=verified;
    else if (![aliases[local] isEqual:verified]) aliases[local]=@"";
}

// Return potential owners for suggestions, plus the sole corroborated owner
// when available. Speculative trunk spellings can veto but never prove a link.
- (NSIndexSet *)ownersOfNumber:(NSString *)verified aliases:(NSDictionary *)aliases
                         named:(NSIndexSet *)named confirmed:(NSUInteger *)confirmed {
    *confirmed=NSNotFound;
    if (!verified) return nil;
    NSMutableIndexSet *cards=[NSMutableIndexSet indexSet];
    for (NSString *key in spellings(verified)) collect(cards,_owners[key]);
    BOOL exact=cards.count>0;
    NSString *local=nationalAlias(verified);
    BOOL national=local && _owners[local].count && [aliases[local] isEqual:verified];
    for (NSString *candidate in nationalCandidates(verified)) collect(cards,_owners[candidate]);
    if (local && _owners[local].count) collect(cards,_nationalOwners[local]);
    if ((exact || national) && cards.count==1 && (!named.count || [named containsIndex:cards.firstIndex]))
        *confirmed=cards.firstIndex;
    return cards;
}

- (BOOL)uniqueFullName:(NSString *)name key:(NSString *)label {
    return label && _names[label].count==1 && _fullNames[label].count==1 && nameParts(name).count>=2;
}

// With a primary, return matches and suggestions for the picker. For a
// whole account, use the same pair test but only visit peers sharing a
// verified phone or candidate card. No suggestions become automatic links.
- (NSDictionary *)whatsAppLinksInRoster:(NSDictionary *)chats primary:(NSString *)primary {
    NSMutableDictionary *aliases=[NSMutableDictionary dictionary], *verified=[NSMutableDictionary dictionary];
    NSCountedSet *labels=[NSCountedSet set];
    NSMutableDictionary *names=[NSMutableDictionary dictionary];
    for (NSString *jid in chats) @autoreleasepool {
        NSString *key=nameKey(chats[jid][@"name"]);
        if (key) { names[jid]=key; [labels addObject:key]; }
        // Never derive a number from the opaque JID, including numeric LIDs.
        NSString *phone=directNumber(chats[jid][@"phone"]);
        if (phone) { verified[jid]=phone; registerAlias(aliases,phone); }
    }
    NSMutableDictionary *owners=[NSMutableDictionary dictionary], *namedOwners=[NSMutableDictionary dictionary];
    NSMutableDictionary *cards=[NSMutableDictionary dictionary], *buckets=[NSMutableDictionary dictionary];
    for (NSString *jid in verified) @autoreleasepool {
        NSString *phone=verified[jid], *label=names[jid], *saved=chats[jid][@"savedName"];
        NSIndexSet *named=label ? _names[label] : nil;
        NSUInteger owner;
        NSIndexSet *possible=[self ownersOfNumber:phone aliases:aliases named:named confirmed:&owner];
        cards[jid]=possible;
        if (owner!=NSNotFound) owners[jid]=@(owner);
        // Only a saved unique full name can corroborate an unlisted
        // number. Its peer must still have a verified card owner.
        if (!possible.count && label && [labels countForObject:label]==1 &&
            [label isEqual:nameKey(saved)] && [self uniqueFullName:saved key:label])
            namedOwners[jid]=@(named.firstIndex);
        if (!primary) for (id key in @[phone,owners[jid] ?: namedOwners[jid] ?: NSNull.null]) {
            if (key==NSNull.null) continue;
            if (!buckets[key]) buckets[key]=[NSMutableSet set];
            [buckets[key] addObject:jid];
        }
    }
    NSMutableDictionary *results=[NSMutableDictionary dictionary];
    for (NSString *jid in primary ? @[primary] : verified.allKeys) @autoreleasepool {
        NSString *phone=verified[jid], *label=names[jid];
        NSIndexSet *named=label ? _names[label] : nil;
        NSNumber *owner=owners[jid], *card=owner ?: namedOwners[jid];
        NSMutableSet *peers=primary ? nil : [buckets[phone] mutableCopy];
        if (card) [peers unionSet:buckets[card]];
        NSMutableArray *matched=[NSMutableArray array], *suggested=[NSMutableArray array];
        for (NSString *other in primary ? (id)chats : (id)peers) {
            if ([other isEqual:jid]) continue;
            NSString *otherLabel=names[other];
            NSIndexSet *otherNames=otherLabel ? _names[otherLabel] : nil;
            BOOL sameNumber=[phone isEqual:verified[other]];
            BOOL sameCard=[owner isEqual:owners[other]] || [owner isEqual:namedOwners[other]] ||
                          [namedOwners[jid] isEqual:owners[other]];
            // An explicit phone-to-LID mapping works without Contacts. A shared
            // number or conflicting card evidence still requires manual review.
            if (sameCard || (sameNumber && ![cards[jid] count] &&
                             (!named.count || !otherNames.count || overlap(named,otherNames)))) {
                [matched addObject:other];
            } else if (primary && (sameNumber || [label isEqual:otherLabel] || overlap(cards[jid],cards[other]) ||
                       overlap(named,cards[other]) || overlap(cards[jid],otherNames) || overlap(named,otherNames))) {
                [suggested addObject:other];
            }
        }
        NSArray *links=[matched sortedArrayUsingSelector:@selector(compare:)];
        if (primary) return @{@"matched":links,@"suggested":[suggested sortedArrayUsingSelector:@selector(compare:)]};
        if (links.count) results[jid]=links;
    }
    return results.copy;
}

- (NSDictionary *)whatsAppMatchesForPhone:(NSString *)phone name:(NSString *)name
                                savedName:(NSString *)savedName
                                    chats:(NSDictionary<NSString *,NSDictionary *> *)chats {
    // The empty string is never a valid WhatsApp address.
    NSMutableDictionary *roster=chats.mutableCopy;
    roster[@""]=@{@"phone":phone ?: @"", @"name":name ?: @"", @"savedName":savedName ?: @""};
    return [self whatsAppLinksInRoster:roster primary:@""];
}

- (NSDictionary *)automaticWhatsAppLinks:(NSDictionary *)chats {
    return [self whatsAppLinksInRoster:chats primary:nil];
}

- (NSDictionary *)matchPhone:(NSString *)phone name:(NSString *)whatsappName {
    return [self matchPhone:phone name:whatsappName confirmedHandles:@[]];
}
- (NSDictionary *)matchPhone:(NSString *)phone name:(NSString *)whatsappName confirmedHandles:(NSArray *)confirmed {
    NSMutableIndexSet *matched=[NSMutableIndexSet indexSet], *suggested=[NSMutableIndexSet indexSet];
    NSMutableIndexSet *automatic=[NSMutableIndexSet indexSet];
    NSMutableIndexSet *exact=[NSMutableIndexSet indexSet], *possible=[NSMutableIndexSet indexSet];
    NSString *target=directNumber(phone), *label=nameKey(whatsappName);
    NSIndexSet *named=label ? _names[label] : nil;
    if (target) {
        for (NSString *key in spellings(target)) collect(exact,_owners[key]);
        // The verified number identifies the same conversation even when
        // several cards list it. Only the additional addresses are ambiguous.
        for (NSString *key in spellings(target)) collect(matched,_rows[key]);
        for (NSString *key in nationalCandidates(target)) {
            collect(possible,_owners[key]);
            collect(suggested,_rows[key]);
        }
    }
    // Snapshot direct handles before any card adds alternate numbers or mail.
    NSArray *primary=[_handles objectsAtIndexes:matched];
    [possible removeIndexes:exact];
    BOOL trusted=exact.count==1 && !possible.count && (!named.count || [named containsIndex:exact.firstIndex]);
    if (!trusted) collect(possible,named);
    collect(possible,exact);
    // Resolve a duplicate phone with a positively selected address. Only a
    // unique owner of the exact address is evidence. Never use a suggestion
    // as a second seed, or expand a shared mailbox to the whole family.
    NSMutableIndexSet *anchors=[NSMutableIndexSet indexSet];
    for (NSString *handle in confirmed) {
        NSString *key=email(handle) ?: number(handle);
        if (!key || !_rows[key].count) continue;
        NSMutableIndexSet *owners=[NSMutableIndexSet indexSet];
        for (NSString *spelling in spellings(key)) collect(owners,_owners[spelling]);
        for (NSString *candidate in nationalCandidates(key)) collect(owners,_owners[candidate]);
        collect(owners,_nationalOwners[key]);
        if (owners.count==1) collect(anchors,owners);
    }
    NSUInteger anchor=anchors.firstIndex;
    BOOL confirmedCard=anchors.count==1 && (!exact.count || [exact containsIndex:anchor]) &&
        (!named.count || [named containsIndex:anchor]) && (!possible.count || [possible containsIndex:anchor]);
    if (confirmedCard) {
        possible=anchors.mutableCopy;
        trusted=YES;
    } else if (anchors.count) {
        collect(possible,anchors);
        trusted=NO;
    }
    NSUInteger trustedRow=confirmedCard ? anchor : exact.firstIndex;
    // One candidate card only. A number pointing at one person and a name
    // pointing at another must never silently merge their histories.
    NSString *local=nationalAlias(target);
    BOOL byName=[self uniqueFullName:whatsappName key:label];
    BOOL byNumber=local && _owners[local].count==1 && !_nationalOwners[local].count;
    BOOL promote=possible.count==1 && (trusted || byNumber || byName);
    NSMutableArray *phones=[NSMutableArray array], *noHistory=[NSMutableArray array];
    // A bare full number on the card can still corroborate this particular
    // national spelling because the caller verified the country code.
    if (trusted && local && exact.count==1 && (!_nationalOwners[local].count ||
        (_nationalOwners[local].count==1 && [_nationalOwners[local] containsIndex:trustedRow])))
        collect(automatic,_rows[local]);
    // One hop only. A shared family email must never pull another person's
    // phone or any other data from their contact card into this conversation.
    [possible enumerateIndexesUsingBlock:^(NSUInteger row, BOOL * __unused stop) {
        for (NSString *address in self->_addresses[row]) {
            NSMutableIndexSet *owners=[NSMutableIndexSet indexSet];
            NSArray *keys=spellings(address);
            for (NSString *key in keys) collect(owners,self->_owners[key]);
            for (NSString *candidate in nationalCandidates(address)) {
                collect(owners,self->_owners[candidate]);
                collect(suggested,self->_rows[candidate]);
            }
            BOOL certain=trusted && row==trustedRow && owners.count==1 &&
                ([address containsString:@"@"] || [address hasPrefix:@"+"]);
            NSString *alias=nationalAlias(address);
            BOOL hasHistory=NO;
            for (NSString *key in keys) {
                if (self->_rows[key].count) hasHistory=YES;
                collect(certain ? matched : suggested,self->_rows[key]);
            }
            if (promote) {
                // A national number can appear on an international Messages
                // thread. The card doesn't prove the country, so only suggest.
                NSString *national=alias ?: possibleNationalAlias(address);
                NSIndexSet *international=self->_nationalRows[address];
                if (national && self->_rows[national].count) {
                    hasHistory=YES;
                    collect(suggested,self->_rows[national]);
                }
                collect(suggested,international);
                if (![address containsString:@"@"]) [phones addObject:address];
                if (!hasHistory && !international.count) [noHistory addObject:address];
            }
            if (!promote || owners.count!=1) continue;
            // International and national spellings must both be exclusive.
            // Do not turn a bare local number into a foreign +number.
            collect(owners,self->_nationalOwners[address]);
            if (alias) collect(owners,self->_nationalOwners[alias]);
            if (owners.count!=1) continue;
            collect(automatic,self->_rows[address]);
            if ([address hasPrefix:@"+"]) collect(automatic,self->_rows[[address substringFromIndex:1]]);
            if (alias) collect(automatic,self->_rows[alias]);
        }
    }];
    [suggested removeIndexes:matched];
    [automatic removeIndexes:matched];
    NSString *state=!_addresses.count ? @"empty" : confirmedCard ? @"confirmed" :
        possible.count>1 ? @"ambiguous" : !possible.count ? @"missing" : promote ? @"found" : @"uncertain";
    return @{@"cardState":state, @"primary":primary, @"matched":[_handles objectsAtIndexes:matched], @"suggested":[_handles objectsAtIndexes:suggested],
             @"automatic":[_handles objectsAtIndexes:automatic], @"phones":phones.copy, @"noHistory":noHistory.copy};
}
@end
