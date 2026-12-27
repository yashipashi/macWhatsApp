#import "MWTimeline.h"

@implementation MWTimeline {
    NSArray *_source, *_result;
    BOOL _complete;
}
- (void)setPage:(NSArray<NSDictionary *> *)rows older:(BOOL)older more:(BOOL)more {
    _more=more && rows.count>0;
    _apple=older ? [rows arrayByAddingObjectsFromArray:_apple ?: @[]] : rows.copy;
    _source=_result=nil;
}
- (BOOL)needsApplePageBefore:(NSDictionary *)oldest complete:(BOOL)complete {
    return _more && (complete || !oldest ||
        [_apple.firstObject[@"timestamp"] compare:oldest[@"timestamp"]] != NSOrderedAscending);
}
- (NSArray<NSDictionary *> *)interleave:(NSArray<NSDictionary *> *)whatsapp complete:(BOOL)complete {
    if (!_apple.count) return whatsapp;
    if (_source==whatsapp && complete==_complete) return _result;
    _source=whatsapp; _complete=complete;
    // Show the interval for which both stores have supplied a page. Scrolling
    // requests the newer boundary first. Avoid a false gap when a very active
    // Messages conversation has hundreds of rows in one WhatsApp day.
    long long since=complete ? 0 : [whatsapp.firstObject[@"timestamp"] longLongValue];
    if (_more) since=MAX(since,[_apple.firstObject[@"timestamp"] longLongValue]);
    return _result=MWExpandTimeline(MWMergeTimeline(whatsapp,_apple,since));
}
@end

NSArray *MWMergeTimeline(NSArray *whatsapp, NSArray *apple, long long since) {
    NSUInteger w=0,a=0;
    NSMutableArray *output=[NSMutableArray arrayWithCapacity:whatsapp.count+apple.count];
    while (w<whatsapp.count || a<apple.count) {
        // Equal seconds use WhatsApp's original archive order, then Apple's
        // subsecond date and rowid order. No row deduplication by timestamp.
        BOOL takeWA=a==apple.count || (w<whatsapp.count &&
            [whatsapp[w][@"timestamp"] compare:apple[a][@"timestamp"]]!=NSOrderedDescending);
        NSDictionary *row=takeWA ? whatsapp[w++] : apple[a++];
        if ([row[@"timestamp"] longLongValue]<since) continue;
        [output addObject:row];
    }
    return output.copy;
}

NSArray *MWExpandTimeline(NSArray *ordered) {
    NSMutableArray *output=[NSMutableArray arrayWithCapacity:ordered.count];
    NSString *prior=nil;
    for (NSDictionary *source in ordered) {
        NSDictionary *row=source;
        BOOL takeWA=![row[@"apple"] boolValue];
        NSString *medium=row[@"medium"] ?: (takeWA ? @"WhatsApp" : @"Messages");
        if (![medium isEqual:prior]) {
            NSMutableDictionary *boundary=row.mutableCopy;
            boundary[@"mediumStart"]=medium;
            row=boundary.copy;
            prior=medium;
        }
        NSArray *parts=takeWA ? nil : row[@"appleParts"];
        if (!parts.count) {
            [output addObject:row];
            continue;
        }
        // Expand *after* the time boundary. A ten-photo message still takes
        // one slot in the source cursor and owns one service label and reaction.
        NSMutableDictionary *common=row.mutableCopy;
        [common removeObjectsForKeys:@[@"appleParts",@"appleUnavailable",@"appleCopyText",@"appleFetch",@"content"]];
        for (NSUInteger i=0;i<parts.count;i++) {
            NSMutableDictionary *bubble=common.mutableCopy;
            [bubble addEntriesFromDictionary:parts[i]];
            if (i) {
                [bubble removeObjectForKey:@"mediumStart"];
                bubble[@"id"]=[row[@"id"] stringByAppendingFormat:@":part:%lu",(unsigned long)i];
                bubble[@"reactions"]=@[];
            }
            [output addObject:bubble.copy];
        }
    }
    return output.copy;
}
