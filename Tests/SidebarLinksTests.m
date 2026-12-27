#import "MWSidebarLinks.h"
#import <assert.h>

static MWRow *Link(NSString *jid, NSString *primary) {
    return @{@"chat":jid,@"primary":primary,@"stamp":[jid isEqual:primary]?@2:@1,@"name":@"Same name"};
}
static MWRow *Chat(NSString *jid,NSDictionary *flags) {
    NSMutableDictionary *row=[@{@"id":jid,@"kind":@"direct",@"name":@"Same name"} mutableCopy];
    [row addEntriesFromDictionary:flags];
    return row.copy;
}

int main(void) { @autoreleasepool {
    NSArray *links=@[Link(@"now",@"now"),Link(@"old",@"now"),Link(@"older",@"now"),Link(@"other",@"other")];
    MWSidebarLinks *projection=[[MWSidebarLinks alloc] initWithDescriptors:links];
    MWRow *primary=Chat(@"now",@{@"pinned":@YES,@"unread":@3});
    MWRow *other=Chat(@"other",@{}), *old=Chat(@"old",@{}), *older=Chat(@"older",@{});
    MWRow *group=Chat(@"group",@{@"kind":@"group"});
    NSArray *rows=@[primary,other,old,group,older];
    NSMutableDictionary *drafts=[NSMutableDictionary dictionary];
    NSArray *out=[projection collapseRows:rows selection:@"now" drafts:drafts];
    assert(([out isEqual:@[primary,other,group]] && out.firstObject==primary));
    assert([projection collapseRows:rows selection:@"other" drafts:drafts]==out);
    assert(rows.count==5 && [primary[@"unread"] isEqual:@3]);
    NSArray *selected=[projection collapseRows:rows selection:@"old" drafts:drafts];
    assert(([selected isEqual:@[primary,other,old,group]] && selected[2]==old));
    drafts[@"old"]=@"First";
    assert([projection collapseRows:rows selection:nil drafts:drafts]==selected);
    drafts[@"old"]=@"Edited";
    assert([projection collapseRows:rows selection:@"other" drafts:drafts]==selected);
    drafts[@"older"]=@"Draft";
    assert([projection collapseRows:rows selection:@"other" drafts:drafts]==rows);
    [drafts removeAllObjects];
    assert([[projection collapseRows:rows selection:nil drafts:drafts] isEqual:out]);

    // Old number alone matched search or filter. Never redirect it.
    NSArray *filter=@[old,older];
    assert([projection collapseRows:filter selection:nil drafts:nil]==filter);
    NSArray *reverse=@[old,primary];
    assert(([[projection collapseRows:reverse selection:nil drafts:nil] isEqual:@[primary]]));
    for (NSDictionary *flag in @[@{@"pinned":@YES},@{@"locked":@YES},@{@"archived":@YES},@{@"unread":@2},
                                @{@"marked_unread":@YES},@{@"kind":@"group"},@{@"ephemeral_expiration":@24}]) {
        NSArray *exception=@[primary,Chat(@"old",flag)];
        assert([projection collapseRows:exception selection:nil drafts:nil]==exception);
    }
    for (NSDictionary *flag in @[@{@"locked":@YES},@{@"archived":@YES},@{@"kind":@"group"}]) {
        NSArray *partition=@[Chat(@"now",flag),old];
        assert([projection collapseRows:partition selection:nil drafts:nil]==partition);
    }
    NSArray *archived=@[Chat(@"now",@{@"archived":@YES}),Chat(@"old",@{@"archived":@YES})];
    assert([projection collapseRows:archived selection:nil drafts:nil].count==1);
    for (NSArray *uncertain in @[@[],@[Link(@"old",@"now")], @[Link(@"old",@"now"),Link(@"now",@"old")],
                               @[Link(@"old",@"now"),Link(@"now",@"other"),Link(@"other",@"other")],
                               @[Link(@"old",@"now"),Link(@"now",@"now"),Link(@"old",@"old")]]) {
        MWSidebarLinks *invalid=[[MWSidebarLinks alloc] initWithDescriptors:uncertain];
        assert([invalid collapseRows:reverse selection:nil drafts:nil]==reverse);
    }
    puts("Sidebar: resolved links, old number search, pins, unread, drafts, partitions and cache identity passed.");
} }
