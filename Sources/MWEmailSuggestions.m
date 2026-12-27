#import "MWEmailSuggestions.h"

static BOOL generic(NSString *word) {
    static NSSet *roles;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        roles=[NSSet setWithArray:[@"account accounts admin administrator alerts apple billing booking business "
            "company community contact contacts contactus customer customerservice delivery donotreply email events "
            "example family friends gmail group hello help helpdesk home icloud info jobs mail mailer marketing "
            "media messages mobile news newsletter noreply notification notifications office online orders payments "
            "personal postmaster press privacy reception reply robot sales school security service services support "
            "system team test testing unknown updates user webmaster work" componentsSeparatedByString:@" "]];
    });
    return [roles containsObject:word];
}

static NSArray<NSString *> *words(NSString *local) {
    return [local componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"._-"]];
}

// Keep the full normalized address for excluding seeds. Punctuation and tags
// are significant here, regardless of how a particular provider handles them.
static NSString *addressKey(NSString *raw, NSString **local) {
    if (![raw isKindOfClass:NSString.class] || raw.length>320) return nil;
    NSString *key=[raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    key=key.lowercaseString.precomposedStringWithCanonicalMapping;
    if ([key hasPrefix:@"mailto:"]) key=[key substringFromIndex:7];
    NSArray *parts=[key componentsSeparatedByString:@"@"];
    if (parts.count!=2) return nil;
    NSString *user=parts.firstObject, *domain=parts.lastObject;
    if (user.length<4 || user.length>64 || ![domain containsString:@"."] ||
        [domain hasSuffix:@".whatsapp.net"] || [domain isEqual:@"g.us"]) return nil;
    static NSCharacterSet *badDomain, *badUser;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableCharacterSet *allowed=NSCharacterSet.alphanumericCharacterSet.mutableCopy;
        [allowed addCharactersInString:@"-"];
        badDomain=allowed.invertedSet;
        [allowed addCharactersInString:@"._+"];
        badUser=allowed.invertedSet;
    });
    for (NSString *label in [domain componentsSeparatedByString:@"."])
        if (!label.length || [label hasPrefix:@"-"] || [label hasSuffix:@"-"] ||
            [label rangeOfCharacterFromSet:badDomain].location!=NSNotFound) return nil;
    if ([user rangeOfCharacterFromSet:badUser].location!=NSNotFound || [user hasSuffix:@"+"]) return nil;
    NSArray *tokens=words([user componentsSeparatedByString:@"+"].firstObject);
    NSMutableString *letters=[NSMutableString string];
    for (NSString *token in tokens) {
        NSString *word=[[token componentsSeparatedByCharactersInSet:NSCharacterSet.decimalDigitCharacterSet] componentsJoinedByString:@""];
        if (!token.length || generic(word)) return nil;
        [letters appendString:word];
    }
    if (letters.length<4 || generic(letters)) return nil;
    *local=user;
    return key;
}

// Require a distinct first name plus one plausible surname. For joined
// spellings require longer components to avoid pairing Alex with Alexander.
static BOOL nameVariant(NSString *left, NSString *right) {
    NSCharacterSet *nonLetters=NSCharacterSet.letterCharacterSet.invertedSet;
    NSArray *a=words(left), *b=words(right);
    if (a.count>2 || b.count>2) return NO;
    NSString *x=[a componentsJoinedByString:@""], *y=[b componentsJoinedByString:@""];
    if ([x rangeOfCharacterFromSet:nonLetters].location!=NSNotFound ||
        [y rangeOfCharacterFromSet:nonLetters].location!=NSNotFound) return NO;
    if ([x isEqual:y]) return x.length>=7;
    NSString *first=x.length<y.length ? left : right;
    NSArray *full=x.length<y.length ? b : a;
    if (first.length<4 || [first rangeOfCharacterFromSet:nonLetters].location!=NSNotFound) return NO;
    if (full.count==2) return [full.firstObject isEqual:first] && [full.lastObject length]>=3;
    NSString *joined=full.firstObject;
    return first.length>=5 && joined.length>=first.length+4 && [joined hasPrefix:first] &&
        !generic([joined substringFromIndex:first.length]);
}

NSArray<NSString *> *MWRelatedEmailHandles(NSArray<NSString *> *handles, NSArray<NSString *> *seeds) {
    NSMutableSet *seen=[NSMutableSet set], *locals=[NSMutableSet set];
    for (NSString *seed in seeds) {
        NSString *local=nil, *key=addressKey(seed,&local);
        if (key) { [seen addObject:key]; [locals addObject:local]; }
    }
    if (!locals.count) return @[];
    NSMutableArray *results=[NSMutableArray array];
    for (NSString *handle in handles) @autoreleasepool {
        NSString *local=nil, *key=addressKey(handle,&local);
        if (!key || [seen containsObject:key]) continue;
        [seen addObject:key];
        // Compare only with the original seeds. A suggested address cannot
        // contribute additional names to the search.
        for (NSString *seed in locals) {
            if ([local isEqual:seed] || nameVariant(local,seed)) {
                [results addObject:handle];
                break;
            }
        }
    }
    return results.copy;
}
