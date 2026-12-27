#import "MWEmailSuggestions.h"
#include <assert.h>

int main(void) {
    @autoreleasepool {
        NSString *seed=@"tessa@example.invalid", *same=@"TeSsA@other.invalid";
        NSString *joined=@"tessahart@example.invalid", *dotted=@"tessa.hart@another.invalid";
        NSString *tagged=@"tessa+work@example.invalid", *other=@"tessa.green@another.invalid";
        NSArray *handles=@[dotted,@"other@example.invalid",joined,seed,@"MAILTO:TESSA@example.invalid",
                           same,@"tessa@other.invalid",dotted,tagged,@"tessa12@example.invalid"];
        assert(([MWRelatedEmailHandles(handles,@[seed]) isEqual:@[dotted,joined,same]]));
        assert(([MWRelatedEmailHandles(@[seed,other,joined],@[dotted]) isEqual:@[seed,joined]]));
        assert(([MWRelatedEmailHandles(@[dotted,seed,other],@[joined]) isEqual:@[dotted,seed]]));
        // The short suggestion cannot create a second generation of matches.
        assert(([MWRelatedEmailHandles(@[seed,other],@[joined]) isEqual:@[seed]]));
        assert(!MWRelatedEmailHandles(handles,@[]).count);
        assert(!MWRelatedEmailHandles(@[seed,dotted],@[tagged]).count);
        NSArray *weak=@[@"a",@"tom",@"info",@"helpdesk",@"support",@"no-reply",@"contact",
                        @"admin1",@"office",@"12345678",@"user99",@"sales.us"];
        for (NSString *local in weak) {
            NSString *a=[local stringByAppendingString:@"@one.invalid"];
            NSString *b=[local stringByAppendingString:@"@two.invalid"];
            assert(!MWRelatedEmailHandles(@[b],@[a]).count);
        }
        NSArray *noise=@[@"tessah@example.invalid",@"tessaxy@example.invalid",@"tessa1@example.invalid",
            @"tessa12345@example.invalid",@"tessa.mail@example.invalid",@"tessaoffice@example.invalid",
            @"tessa.h@example.invalid",@"nottessa@example.invalid",@"tessa@@example.invalid",
            @"tessa@bad domain.invalid",@"tessa@lid",@"tessa@s.whatsapp.net",@"tessa@g.us",
            @"tessa@example..invalid",@"tessa@",@"+12025550100",@"1234567890@lid"];
        assert(!MWRelatedEmailHandles(noise,@[seed]).count);
        NSString *four=@"Alex@elsewhere.invalid";
        assert(([MWRelatedEmailHandles(@[@"alexander@example.invalid",@"alexis@example.invalid",four],
            @[@"alex@example.invalid"]) isEqual:@[four]]));
        assert(([MWRelatedEmailHandles(@[same,four],@[@"alex@example.invalid",seed]) isEqual:@[same,four]]));
        puts("PASS direct email suggestions, stable spelling and order, conservative name variants, role filtering and no chaining");
    }
    return 0;
}
