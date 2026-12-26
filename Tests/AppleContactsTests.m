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

int main(void) {
    @autoreleasepool {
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
               @[],@[direct,mail,other]);
        // A local spelling alone never changes the baseline.
        NSDictionary *national=@{@"name":@"נועה כהן", @"phones":@[@"050-123-4567"], @"emails":@[other]};
        NSArray *israel=@[@"+972501234567",@"0501234567",other,@"+44501234567",@"+972541234567"];
        expect([MWAppleContacts matchPhone:@"972501234567" name:nil handles:israel cards:@[national]],
               @[@"+972501234567"],@[@"0501234567",other]);
        expect([MWAppleContacts matchPhone:@"" name:@"נועה כהן" handles:israel cards:@[national]],
               @[],@[@"0501234567",other]);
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
    }
    return 0;
}
