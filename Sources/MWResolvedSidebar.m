#import "MWSpotlightSources.h"
#import "MWSidebarLinks.h"
#import <Contacts/Contacts.h>

// Reuse the history picker's eligibility, explicit overrides and Contacts
// matcher. This projection does not open chat.db or enable Spotlight.
@interface MWResolvedSidebar : NSObject
@property MWSidebarLinks *links;
@property NSUInteger revision, count;
@property NSString *owner;
@property (atomic) BOOL cancelled;
@property id observer;
@end
@implementation MWResolvedSidebar
- (void)dealloc {
    if (_observer) [NSNotificationCenter.defaultCenter removeObserver:_observer];
}
@end

@implementation MWApp (ResolvedSidebar)
- (void)resetSidebarLinks {
    _sidebarLinks.cancelled=YES; _sidebarLinks=nil;
}
- (NSArray *)sidebarChats:(NSArray *)chats {
    NSString *account=_store.me[@"id"];
    if (_demo || _locked || !_cover.hidden || !account.length || !_store.chats.count) return chats;
    if (_sidebarLinks && (_sidebarLinks.revision!=_store.nameRevision || _sidebarLinks.count!=_store.chats.count ||
        ![_sidebarLinks.owner isEqual:account])) [self resetSidebarLinks];
    if (!_sidebarLinks) {
        MWResolvedSidebar *state=_sidebarLinks=[MWResolvedSidebar new];
        state.revision=_store.nameRevision; state.count=_store.chats.count; state.owner=account;
        __weak MWApp *weak=self;
        __weak MWResolvedSidebar *expected=state;
        state.observer=[NSNotificationCenter.defaultCenter addObserverForName:CNContactStoreDidChangeNotification
            object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                MWApp *app=weak;
                if (!app || !expected || expected!=app->_sidebarLinks) return;
                [app resetSidebarLinks]; [app refreshList];
            }];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,300*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
            MWApp *app=weak;
            MWResolvedSidebar *ticket=expected;
            if (!app || !ticket || ticket!=app->_sidebarLinks) return;
            MWSpotlightSources *snapshot=[app spotlightSources];
            if (!snapshot) return;
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
                NSArray *rows=[snapshot sidebarDescriptors:^BOOL{ return ticket.cancelled; }];
                if (ticket.cancelled) return;
                MWSidebarLinks *links=[[MWSidebarLinks alloc] initWithDescriptors:rows ?: @[]];
                dispatch_async(dispatch_get_main_queue(),^{
                    MWApp *owner=weak;
                    if (!owner || ticket!=owner->_sidebarLinks || owner->_locked || !owner->_cover.hidden) return;
                    ticket.links=links; [owner refreshList];
                });
            });
        });
    }
    return [_sidebarLinks.links collapseRows:chats selection:_store.selection drafts:_store.drafts] ?: chats;
}
@end
