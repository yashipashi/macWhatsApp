#import "MWAppleContacts.h"
#import <Contacts/Contacts.h>

static NSString *trim(NSString *value) {
    if (![value isKindOfClass:NSString.class]) return nil;
    return [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

// Keep national numbers distinct from explicitly international ones. Reject
// extensions, service codes, alphanumeric senders and WhatsApp JIDs.
static NSString *number(NSString *raw) {
    NSString *value=trim(raw);
    if (!value.length) return nil;
    if ([value.lowercaseString hasPrefix:@"tel:"]) value=[value substringFromIndex:4];
    static NSCharacterSet *separators, *invalid;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        separators=[NSCharacterSet characterSetWithCharactersInString:@" ()-.\t\u00a0\u2011\u202f\u200e\u200f"];
        invalid=[NSCharacterSet characterSetWithCharactersInString:@"0123456789"].invertedSet;
    });
    NSString *digits=[[value componentsSeparatedByCharactersInSet:separators] componentsJoinedByString:@""];
    NSUInteger prefix=[digits hasPrefix:@"+"] ? 1 : [digits hasPrefix:@"00"] ? 2 : 0;
    digits=[digits substringFromIndex:prefix];
    if (digits.length<6 || digits.length>15 || (prefix && [digits hasPrefix:@"0"]) ||
        [digits rangeOfCharacterFromSet:invalid].location!=NSNotFound) return nil;
    return prefix ? [@"+" stringByAppendingString:digits] : digits;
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
    NSArray<NSSet<NSString *> *> *_addresses;
    MWContactIndex *_owners, *_nationalOwners, *_names, *_fullNames, *_rows;
}

+ (NSString *)normalizedName:(NSString *)name {
    return nameKey(name);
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
    NSMutableArray *addresses=[NSMutableArray arrayWithCapacity:cards.count];
    for (NSDictionary *card in cards) @autoreleasepool {
        NSUInteger row=addresses.count;
        NSMutableSet *keys=[NSMutableSet set];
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
        [addresses addObject:keys.copy];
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
        NSString *handle=_handles[i];
        record(_rows,email(handle) ?: number(handle),i);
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

- (NSDictionary *)matchPhone:(NSString *)phone name:(NSString *)whatsappName {
    NSMutableIndexSet *matched=[NSMutableIndexSet indexSet], *suggested=[NSMutableIndexSet indexSet];
    NSMutableIndexSet *automatic=[NSMutableIndexSet indexSet];
    NSMutableIndexSet *exact=[NSMutableIndexSet indexSet], *possible=[NSMutableIndexSet indexSet];
    NSString *target=number(phone), *label=nameKey(whatsappName);
    NSIndexSet *named=label ? _names[label] : nil;
    if (target.length && ![target hasPrefix:@"0"]) {
        if (![target hasPrefix:@"+"]) target=[@"+" stringByAppendingString:target];
        for (NSString *key in spellings(target)) collect(exact,_owners[key]);
        for (NSString *key in spellings(target)) collect(exact.count>1 ? suggested : matched,_rows[key]);
        for (NSString *key in nationalCandidates(target)) {
            collect(possible,_owners[key]);
            collect(suggested,_rows[key]);
        }
    }
    [possible removeIndexes:exact];
    BOOL trusted=exact.count==1 && !possible.count && (!named.count || [named containsIndex:exact.firstIndex]);
    if (!trusted) collect(possible,named);
    collect(possible,exact);
    // One candidate card only. A number pointing at one person and a name
    // pointing at another must never silently merge their histories.
    NSString *local=nationalAlias(target);
    BOOL byName=named.count==1 && _fullNames[label].count==1 && nameParts(whatsappName).count>=2;
    BOOL byNumber=local && _owners[local].count==1 && !_nationalOwners[local].count;
    BOOL promote=possible.count==1 && (trusted || byNumber || byName);
    // A bare full number on the card can still corroborate this particular
    // national spelling because the caller verified the country code.
    if (trusted && local && (!_nationalOwners[local].count ||
        (_nationalOwners[local].count==1 && [_nationalOwners[local] containsIndex:exact.firstIndex])))
        collect(automatic,_rows[local]);
    // One hop only. A shared family email must never pull another person's
    // phone or any other data from their contact card into this conversation.
    [possible enumerateIndexesUsingBlock:^(NSUInteger row, BOOL * __unused stop) {
        for (NSString *address in self->_addresses[row]) {
            NSMutableIndexSet *owners=[NSMutableIndexSet indexSet];
            for (NSString *key in spellings(address)) collect(owners,self->_owners[key]);
            for (NSString *candidate in nationalCandidates(address)) {
                collect(owners,self->_owners[candidate]);
                collect(suggested,self->_rows[candidate]);
            }
            BOOL certain=trusted && row==exact.firstIndex && owners.count==1 &&
                ([address containsString:@"@"] || [address hasPrefix:@"+"]);
            for (NSString *key in spellings(address)) collect(certain ? matched : suggested,self->_rows[key]);
            if (!promote || owners.count!=1) continue;
            // International and national spellings must both be exclusive.
            // Do not turn a bare local number into a foreign +number.
            NSString *alias=nationalAlias(address);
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
    return @{@"matched":[_handles objectsAtIndexes:matched], @"suggested":[_handles objectsAtIndexes:suggested],
             @"automatic":[_handles objectsAtIndexes:automatic]};
}
@end
