// No CNContactStore, permission requests, Messages database or live account.
#import "MWAppleContacts.h"
#include <assert.h>

static void expect(NSDictionary *result, NSArray *matched, NSArray *suggested) {
    assert([result[@"matched"] isEqual:matched]);
    assert([result[@"suggested"] isEqual:suggested]);
    assert([result[@"automatic"] isKindOfClass:NSArray.class]);
    for (NSString *handle in result[@"automatic"]) assert([suggested containsObject:handle]);
}

static void automatic(NSDictionary *result, NSArray *expected) {
    assert([result[@"automatic"] isEqual:expected]);
    for (NSString *handle in expected) {
        assert([result[@"suggested"] containsObject:handle]);
        assert(![result[@"matched"] containsObject:handle]);
    }
}

static NSDictionary *candidate(NSString *phone, NSString *name) {
    return @{@"phone":phone ?: @"", @"name":name ?: @""};
}

static void whatsapp(NSArray *cards, NSString *phone, NSString *name, NSDictionary *chats,
                     NSArray *matched, NSArray *suggested) {
    MWAppleContacts *index=[[MWAppleContacts alloc] initWithCards:cards handles:@[]];
    NSDictionary *result=[index whatsAppMatchesForPhone:phone name:name savedName:nil chats:chats];
    assert([result[@"matched"] isEqual:matched]);
    assert([result[@"suggested"] isEqual:suggested]);
}

static void whatsAppPairs(void) {
    NSString *main=@"12025550100", *uk=@"442079460012", *il=@"972501234567";
    NSString *alex=@"Alex Cole", *drew=@"Drew Cole";
    NSString *first=@"442079460012@s.whatsapp.net", *second=@"505@lid", *opaque=@"12025550100@lid";
    NSDictionary *card=@{@"name":alex,@"phones":@[@"+1 202-555-0100",@"0044 (0)20 7946 0012",
                                                @"050-123-4567",@"+12025550100"]};
    NSDictionary *family=@{@"name":drew,@"phones":@[@"+12025550101"]};
    NSDictionary *chats=@{first:candidate(uk,alex),second:candidate(il,@"~Álex Cole"),
                          opaque:candidate(nil,alex),@"88@lid":candidate(@"12025550101",drew)};
    // Duplicate labels are expected for one person's different numbers.
    // A mapped LID has a verified phone, an unmapped numeric LID has none.
    whatsapp(@[card,family],main,alex,chats,@[first,second],@[opaque]);
    whatsapp(@[card,family],il,alex,@{first:candidate(uk,nil)},@[first],@[]);
    whatsapp(@[card,family],main,nil,@{opaque:candidate(nil,nil)},@[],@[]);
    whatsapp(@[card],main,nil,@{opaque:candidate(@"12025550100@lid",nil)},@[],@[]);
    whatsapp(@[card],nil,alex,@{first:candidate(uk,alex)},@[],@[first]);
    // No contact access still allows the very same verified phone. Name
    // equality on its own remains a suggestion, including an unknown LID.
    whatsapp(@[],main,alex,@{opaque:candidate(nil,nil),second:candidate(main,nil),first:candidate(uk,alex)},
             @[second],@[first]);
    whatsapp(@[],nil,alex,@{opaque:candidate(nil,alex)},@[],@[opaque]);
    // A saved full name can corroborate one endpoint, in either direction.
    // A remote profile, an unmapped LID or duplicate names cannot prove it.
    NSString *newNumber=@"12025550103";
    MWAppleContacts *index=[[MWAppleContacts alloc] initWithCards:@[card] handles:@[]];
    NSDictionary *known=@{first:candidate(uk,nil)};
    NSDictionary *result=[index whatsAppMatchesForPhone:newNumber name:alex savedName:@"Álex Cole" chats:known];
    assert([result[@"matched"] isEqual:@[first]]);
    whatsapp(@[card],newNumber,alex,known,@[],@[first]);
    NSDictionary *old=@{@"phone":newNumber,@"name":alex,@"savedName":alex};
    whatsapp(@[card],uk,nil,@{second:old},@[second],@[]);
    whatsapp(@[card],uk,nil,@{second:old,opaque:candidate(nil,alex)},@[],@[opaque,second]);
    whatsapp(@[card],uk,nil,@{opaque:@{@"name":alex,@"savedName":alex}},@[],@[opaque]);
    whatsapp(@[card,family],uk,nil,@{second:@{@"phone":@"12025550101",@"name":alex,@"savedName":alex}},@[],@[second]);
    // Different owners of either endpoint, including a national spelling.
    NSDictionary *sharedUK=@{@"name":drew,@"phones":@[@"020 7946 0012"]};
    NSDictionary *sharedMain=@{@"name":drew,@"phones":@[@"202-555-0100"]};
    whatsapp(@[card,sharedUK],main,alex,@{first:candidate(uk,alex),second:candidate(il,alex)},
             @[second],@[first]);
    whatsapp(@[card,sharedMain],main,alex,@{first:candidate(uk,nil),second:candidate(main,nil)},
             @[],@[first,second]);
    whatsapp(@[card,card],main,alex,@{first:candidate(uk,alex)},@[],@[first]);
    // A contact name explicitly pointing elsewhere vetoes either endpoint.
    whatsapp(@[card,family],main,alex,@{first:candidate(uk,drew)},@[],@[first]);
    whatsapp(@[card,family],main,drew,@{first:candidate(uk,alex)},@[],@[first]);
    whatsapp(@[card,family],main,alex,@{second:candidate(@"12025550101",alex)},@[],@[second]);
    // A national-only spelling on a card cannot distinguish two plausible
    // calling codes. An explicit international number on the card still can.
    NSDictionary *local=@{@"name":alex,@"phones":@[main,@"02079460012"]};
    NSDictionary *overlap=@{first:candidate(uk,alex),second:candidate(@"492079460012",alex)};
    whatsapp(@[local],main,alex,overlap,@[],@[first,second]);
    whatsapp(@[card],main,alex,overlap,@[first],@[second]);
    NSDictionary *wrongPrefix=@{@"name":alex,@"phones":@[main,@"02501234567"]};
    whatsapp(@[wrongPrefix],main,alex,@{second:candidate(il,alex)},@[],@[second]);
    puts("PASS WhatsApp numbers on one card, mapped LIDs, names, conflicts, national aliases and no Contacts");
}

int main(void) {
    @autoreleasepool {
        whatsAppPairs();
        NSString *wa=@"12025550123", *direct=@"+1 (202) 555-0123", *second=@"+442079460012";
        NSString *mail=@"A.Lex+home@Example.invalid", *shared=@"home@example.invalid";
        NSString *other=@"another@example.invalid", *local=@"202-555-0123";
        NSDictionary *alex=@{@"name":@"Ålex Cole", @"nickname":@"Lex", @"given":@"Ålex", @"family":@"Cole",
                             @"phones":@[@"0012025550123",direct,@"tel:+44 20 7946 0012"],
                             @"emails":@[@"a.lex+HOME@example.invalid",shared]};
        NSDictionary *sibling=@{@"name":@"Drew Cole", @"phones":@[@"+12025550124"],
                                @"emails":@[other,@"HOME@EXAMPLE.invalid"]};
        NSArray *handles=@[direct,mail,local,mail,shared,other,second,@"alex@example.invalid",
                           @"A.Lex@Example.invalid",@"+12025550124",@"020 7946 0012"];
        // A direct international handle works even when access to Contacts is denied.
        expect([MWAppleContacts matchPhone:wa name:nil handles:handles cards:@[]],@[direct],@[local]);
        expect([MWAppleContacts matchPhone:nil name:@"Ålex Cole" handles:handles cards:@[]],@[],@[]);
        MWAppleContacts *index=[[MWAppleContacts alloc] initWithCards:@[alex,sibling] handles:handles];
        expect([index matchPhone:wa name:@"Alex Cole"],@[direct,mail,second],@[local,shared,@"020 7946 0012"]);
        // Two cards with a shared number in different languages. A saved
        // mailbox identifies the right one, never another person's email.
        NSArray *mails=@[@"tessa@example.invalid",@"tessa@work.invalid",@"tessahart@example.invalid"];
        NSDictionary *full=@{@"name":@"טסה הארט",@"phones":@[direct],@"emails":mails};
        NSDictionary *sparse=@{@"name":@"Tessa",@"phones":@[local]};
        NSArray *allMail=[mails arrayByAddingObject:other];
        MWAppleContacts *duplicates=[[MWAppleContacts alloc] initWithCards:@[sparse,full] handles:allMail];
        NSDictionary *amb=[duplicates matchPhone:wa name:@"טסה הארט"];
        assert([amb[@"cardState"] isEqual:@"ambiguous"]); expect(amb,@[],mails);
        NSDictionary *identified=[duplicates matchPhone:wa name:@"טסה הארט" confirmedHandles:@[mails.firstObject]];
        assert([identified[@"cardState"] isEqual:@"confirmed"]); expect(identified,mails,@[]);
        MWAppleContacts *confirmedConflict=[[MWAppleContacts alloc] initWithCards:@[full,@{@"phones":@[direct],@"emails":@[other]}] handles:allMail];
        expect([confirmedConflict matchPhone:wa name:nil confirmedHandles:@[other,mails.firstObject]],@[],allMail);
        MWAppleContacts *family=[[MWAppleContacts alloc] initWithCards:@[full,@{@"phones":@[direct],@"emails":@[mails.firstObject]}] handles:allMail];
        expect([family matchPhone:wa name:nil confirmedHandles:@[mails.firstObject]],@[],mails);
        expect([duplicates matchPhone:nil name:nil confirmedHandles:@[mails.firstObject]],mails,@[]);
        puts("PASS duplicate international and local contact cards, explicit email disambiguation, shared mailboxes and conflicting overrides");
        // Only direct handles survive when the user disables contact aliases.
        NSArray *variants=@[mail,wa,local,direct,second,wa,@"tel:+1-202-555-0123"];
        NSDictionary *withoutCards=[MWAppleContacts matchPhone:wa name:nil handles:variants cards:@[]];
        NSArray *primary=withoutCards[@"matched"];
        assert(([primary isEqual:@[wa,direct,@"tel:+1-202-555-0123"]]));
        assert([withoutCards[@"primary"] isEqual:primary]);
        for (NSString *label in @[@"Alex Cole",@"Drew Cole"]) {
            NSDictionary *withCards=[MWAppleContacts matchPhone:wa name:label handles:variants cards:@[alex,sibling]];
            assert([withCards[@"primary"] isEqual:primary]);
        }
        assert([[index matchPhone:nil name:@"Alex Cole"][@"primary"] isEqual:@[]]);
        assert([[index matchPhone:@"12025550123@lid" name:@"Alex Cole"][@"primary"] isEqual:@[]]);
        puts("PASS primary Messages handles preserve exact number variants independently of contact aliases");
        // The shared address does not associate the sibling's phone or email.
        expect([index matchPhone:@"+12025550124" name:@"Drew Cole"],@[other,@"+12025550124"],@[shared]);
        // The baseline never includes a name-only match.
        for (NSString *name in @[@"~alex   cole", @"Cole, Lex", @"LEX", @"cole alex 🌊"])
            expect([index matchPhone:nil name:name],@[],@[direct,mail,local,shared,second,@"020 7946 0012"]);
        expect([index matchPhone:nil name:@"Cole"],@[],@[]);
        expect([index matchPhone:@"12025550123@lid" name:nil],@[],@[]);
        expect([index matchPhone:@"12025550123;1234" name:nil],@[],@[]);
        expect([index matchPhone:@"0012025550123" name:nil],@[direct,mail,second],@[local,shared,@"020 7946 0012"]);
        // A different card explicitly matches the WhatsApp name. Keep only the
        // direct number and require review before joining either card's aliases.
        expect([index matchPhone:wa name:@"Drew Cole"],@[direct],@[mail,local,shared,other,second,@"+12025550124",@"020 7946 0012"]);
        NSDictionary *duplicate=@{@"name":@"Alex Cole", @"phones":@[wa], @"emails":@[other]};
        expect([MWAppleContacts matchPhone:wa name:@"Alex Cole" handles:@[direct,mail,other] cards:@[alex,duplicate]],
               @[direct],@[mail,other]);
        NSDictionary *conflict=@{@"name":@"Drew Cole",@"phones":@[wa],@"emails":@[other]};
        NSDictionary *ambiguous=[MWAppleContacts matchPhone:wa name:@"Alex Cole"
                                                    handles:@[direct,mail,other] cards:@[alex,conflict]];
        expect(ambiguous,@[direct],@[mail,other]);
        automatic(ambiguous,@[]);
        // A local spelling alone never changes the baseline.
        NSDictionary *national=@{@"name":@"נועה כהן", @"phones":@[@"050-123-4567"], @"emails":@[other]};
        NSArray *israel=@[@"+972501234567",@"0501234567",other,@"+44501234567",@"+972541234567"];
        expect([MWAppleContacts matchPhone:@"972501234567" name:nil handles:israel cards:@[national]],
               @[@"+972501234567"],@[@"0501234567",other]);
        // National numbers can suggest a supported international spelling
        // without guessing that country for automatic pairing.
        expect([MWAppleContacts matchPhone:@"" name:@"נועה כהן" handles:israel cards:@[national]],
               @[],@[@"+972501234567",@"0501234567",other]);
        expect([MWAppleContacts matchPhone:@"12025550123" name:nil handles:@[@"tel:+1\u00a0202-555-0123",wa,
                    @"12025550123 x4",@"12025550123@lid",@"+442025550123",@"+5550123",@"5550123"] cards:@[]],
               @[@"tel:+1\u00a0202-555-0123",wa],@[]);
        puts("PASS Messages handle matching, email aliases, ambiguous numbers, multilingual names and one-hop isolation");
        assert([[MWAppleContacts normalizedName:@"~ÅLEX   Cole 🌊"] isEqual:@"alex cole"]);
        assert(![MWAppleContacts normalizedName:nil]);
        automatic([MWAppleContacts matchPhone:wa name:nil handles:handles cards:@[]],@[]);
        automatic([index matchPhone:wa name:@"Alex Cole"],@[local,@"020 7946 0012"]);
        for (NSString *name in @[@"~alex   cole", @"Cole, Lex", @"cole alex 🌊", @"Lex Cole"])
            automatic([index matchPhone:nil name:name],@[direct,mail,local,second,@"020 7946 0012"]);
        automatic([index matchPhone:nil name:@"LEX"],@[]);
        automatic([index matchPhone:nil name:@"Alex-Cole"],@[]);
        automatic([index matchPhone:nil name:@"Alex@Cole"],@[]);
        automatic([index matchPhone:wa name:@"Drew Cole"],@[]);
        automatic([MWAppleContacts matchPhone:wa name:nil handles:handles cards:@[duplicate]],@[local]);
        automatic([index matchPhone:nil name:@"Drew Cole"],@[other,@"+12025550124"]);
        automatic([MWAppleContacts matchPhone:wa name:@"Alex Cole" handles:handles cards:@[alex,duplicate]],@[]);
        automatic([MWAppleContacts matchPhone:nil name:@"Alex Cole" handles:handles cards:@[alex,duplicate]],@[]);
        automatic([MWAppleContacts matchPhone:@"972501234567" name:nil handles:israel cards:@[national]],
                  @[@"0501234567",other]);
        automatic([MWAppleContacts matchPhone:nil name:@"כהן, נועה" handles:israel cards:@[national]],
                  @[@"0501234567",other]);
        automatic([MWAppleContacts matchPhone:nil name:@"נועה כהן" handles:israel cards:@[national,sibling]],
                  @[@"0501234567"]); // other is shared
        NSDictionary *wrongPrefix=@{@"name":@"No Match",@"phones":@[@"02501234567"],@"emails":@[other]};
        automatic([MWAppleContacts matchPhone:@"972501234567" name:nil handles:israel cards:@[wrongPrefix]],@[]);
        automatic([MWAppleContacts matchPhone:@"972501234567" name:nil handles:israel cards:@[wrongPrefix,national]],@[]);
        NSDictionary *anotherLocal=@{@"name":@"Another Person",@"phones":@[@"0501234567"],@"emails":@[mail]};
        automatic([MWAppleContacts matchPhone:@"972501234567" name:@"נועה כהן" handles:israel cards:@[national,anotherLocal]],@[]);
        NSDictionary *intl=@{@"name":@"Someone Else",@"phones":@[@"+972501234567"]};
        automatic([MWAppleContacts matchPhone:nil name:@"נועה כהן" handles:israel cards:@[national,intl]],@[other]);
        for (NSString *shortName in @[@"Madonna",@"Jean-Luc",@"hello@example.invalid",@"~Jo 🌊"]) {
            NSDictionary *card=@{@"name":shortName,@"emails":@[mail]};
            automatic([MWAppleContacts matchPhone:nil name:shortName handles:handles cards:@[card]],@[]);
        }
        NSDictionary *nick=@{@"name":@"Best Friend", @"nickname":@"Best Friend",@"emails":@[other]};
        automatic([MWAppleContacts matchPhone:nil name:@"Best Friend" handles:handles cards:@[nick]],@[]);
        puts("PASS automatic full-name and national matches, shared addresses, conflicts, partial number and nickname safeguards");
        // No Messages connection or local handles are required to find an
        // older WhatsApp number on the identified card. Preserve card order.
        NSDictionary *all=@{@"name":@"Avery Lake",
            @"phones":@[direct,@"001 202 555 0123",@"0044 (0)20 7946 0012",@"(050) 123-4567",
                        @"(202) 555-0129",@"tel:+43 664/123-4567",@"12025550113@lid",@"2025550129;ext=2"],
            @"emails":@[@"MailTo:Home@Example.invalid",@"home@example.invalid",@"Work@Example.invalid"]};
        NSArray *numbers=@[@"+12025550123",second,@"0501234567",@"2025550129",@"+436641234567"];
        MWAppleContacts *cards=[[MWAppleContacts alloc] initWithCards:@[all] handles:@[]];
        for (NSDictionary *card in @[[cards matchPhone:wa name:nil],[cards matchPhone:nil name:@"Avery Lake"],
                                     [cards matchPhone:@"00442079460012" name:nil]]) {
            expect(card,@[],@[]);
            automatic(card,@[]);
            assert([card[@"phones"] isEqual:numbers]);
            assert(([card[@"noHistory"] isEqual:[numbers arrayByAddingObjectsFromArray:@[shared,@"work@example.invalid"]]]));
        }
        for (NSString *old in @[wa,@"00442079460012",@"+44 (0)20 7946 0012",@"972501234567",
                                @"+1 202 555-0129",@"436641234567"])
            assert([MWAppleContacts directPhone:old matchesAny:numbers]);
        for (NSString *otherID in @[@"12025550123@lid",@"12025550123@s.whatsapp.net",@"12025550123;ext=2",
                                    @"0501234567",@"+14155550129",@"+442025550129",@"+441234567",
                                    @"+972541234567",@"+436641234566",@"",shared])
            assert(![MWAppleContacts directPhone:otherID matchesAny:numbers]);
        assert(![MWAppleContacts directPhone:nil matchesAny:numbers]);
        assert(![MWAppleContacts directPhone:wa matchesAny:@[]]);
        // Real handles keep their original spelling and manual/automatic
        // policy. Card-only addresses never masquerade as Messages handles.
        NSDictionary *partial=[MWAppleContacts matchPhone:wa name:nil
            handles:@[direct,@"020 7946 0012",@"HOME@Example.invalid",@"+972501234567",other] cards:@[all]];
        expect(partial,@[direct,@"HOME@Example.invalid"],@[@"020 7946 0012",@"+972501234567"]);
        automatic(partial,@[@"020 7946 0012"]);
        assert([partial[@"phones"] isEqual:numbers]);
        assert(([partial[@"noHistory"] isEqual:@[@"2025550129",@"+436641234567",@"work@example.invalid"]]));
        NSDictionary *bare=[MWAppleContacts matchPhone:wa name:nil handles:@[local,@"442079460012"]
            cards:@[@{@"phones":@[wa,@"02079460012"]}]];
        expect(bare,@[],@[local,@"442079460012"]);
        automatic(bare,@[local]);
        assert([bare[@"noHistory"] isEqual:@[]]);
        // Ambiguous ownership, conflicting names and weak nicknames do not
        // expose a self-contained list of additional contact information.
        for (NSDictionary *uncertain in @[ambiguous,[index matchPhone:wa name:@"Drew Cole"],
                  [index matchPhone:nil name:@"LEX"],[index matchPhone:nil name:@"Unknown"],
                  [MWAppleContacts matchPhone:nil name:@"Alex Cole" handles:@[] cards:@[alex,duplicate]]]) {
            assert([uncertain[@"noHistory"] isEqual:@[]]);
            assert([uncertain[@"phones"] isEqual:@[]]);
        }
        puts("PASS all card numbers, formatted WhatsApp suggestions, card-only addresses and conflict isolation");
    }
    return 0;
}
