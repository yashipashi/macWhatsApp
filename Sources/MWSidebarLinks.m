#import "MWSidebarLinks.h"

static BOOL Eligible(MWRow *row) {
    return [row[@"kind"] isEqual:@"direct"] && ![row[@"locked"] boolValue] &&
        [row[@"ephemeral_expiration"] longLongValue]<=0;
}

@implementation MWSidebarLinks {
    NSDictionary<NSString *,NSString *> *_links;
    NSSet<NSString *> *_primaries;
    NSArray<MWRow *> *_source, *_display;
    NSIndexSet *_candidates, *_shown;
}

- (instancetype)initWithDescriptors:(NSArray<MWRow *> *)descriptors {
    if (!(self=[super init])) return nil;
    NSMutableDictionary *targets=[NSMutableDictionary dictionary];
    NSMutableSet *ambiguous=[NSMutableSet set];
    for (MWRow *d in descriptors) {
        NSString *jid=d[@"chat"], *primary=d[@"primary"];
        if (![jid isKindOfClass:NSString.class] || !jid.length ||
            ![primary isKindOfClass:NSString.class] || !primary.length) continue;
        if (targets[jid] && ![targets[jid] isEqual:primary]) [ambiguous addObject:jid];
        targets[jid]=primary;
    }
    // A directed link only authorizes the resolved primary. Do not invent a
    // destination from a shared name, a partial chain or a cycle.
    NSMutableDictionary *links=[NSMutableDictionary dictionary];
    for (NSString *jid in targets) {
        NSString *primary=targets[jid];
        if (![primary isEqual:jid] && [targets[primary] isEqual:primary] &&
            ![ambiguous containsObject:jid] && ![ambiguous containsObject:primary]) links[jid]=primary;
    }
    _links=links.copy;
    _primaries=[NSSet setWithArray:links.allValues];
    return self;
}

- (NSIndexSet *)candidatesForRows:(NSArray<MWRow *> *)rows {
    NSMutableDictionary *present=[NSMutableDictionary dictionary];
    for (MWRow *row in rows) {
        NSString *jid=row[@"id"];
        if ([_primaries containsObject:jid] && Eligible(row)) present[jid]=row;
    }
    NSMutableIndexSet *result=[NSMutableIndexSet indexSet];
    if (!present.count) return result;
    [rows enumerateObjectsUsingBlock:^(MWRow *row,NSUInteger idx,BOOL *stop) {
        NSString *target=self->_links[row[@"id"]];
        MWRow *primary=target ? present[target] : nil;
        if (!primary || !Eligible(row) || [row[@"archived"] boolValue]!=[primary[@"archived"] boolValue]) return;
        // Keep actionable rows under their own ID. Merging an unread badge
        // into another number would mark or reply to the wrong conversation.
        if ([row[@"pinned"] boolValue] || [row[@"unread"] integerValue]>0 || [row[@"marked_unread"] boolValue]) return;
        [result addIndex:idx];
    }];
    return result;
}

- (NSArray<MWRow *> *)collapseRows:(NSArray<MWRow *> *)rows selection:(NSString *)selection
                            drafts:(NSDictionary<NSString *,NSString *> *)drafts {
    if (!_links.count || !rows.count) return rows;
    if (_source!=rows) {
        _source=rows;
        _candidates=[self candidatesForRows:rows];
        _display=nil;
    }
    if (!_candidates.count) return rows;

    // With an unchanged roster only potential duplicates can change visibility.
    // Build exceptions lazily, reusing the projected array across keystrokes,
    // selection changes elsewhere, receipts and progress events.
    __block NSMutableIndexSet *shown=nil;
    if (selection.length || drafts.count) [_candidates enumerateIndexesUsingBlock:^(NSUInteger idx,BOOL *stop) {
        NSString *jid=rows[idx][@"id"];
        if ([jid isEqual:selection] || drafts[jid].length) {
            if (!shown) shown=[NSMutableIndexSet indexSet];
            [shown addIndex:idx];
        }
    }];
    if (_display && (_shown==shown || [_shown isEqual:shown])) return _display;
    _shown=shown.copy;
    if (shown.count==_candidates.count) return _display=rows;
    NSMutableIndexSet *hidden=_candidates.mutableCopy;
    if (shown) [hidden removeIndexes:shown];
    NSMutableArray *result=rows.mutableCopy;
    [result removeObjectsAtIndexes:hidden];
    return _display=result.copy;
}
@end
