// Exercise manual entry, storage confirmation and lock without any linked
// user, external command, access to a backup or network activity.
#import "MWApp.h"
#import "MWPhoneImport.h"
@interface NSObject (PhoneTesting)
- (void)review;
- (void)offerMedia;
- (void)usbResult:(NSError *)error;
- (void)confirmBackup:(NSDictionary *)device;
@end
@interface TestImportWindow : NSWindow
@end
@implementation TestImportWindow
- (BOOL)isKeyWindow { return YES; }
@end
static void finishSheet(MWApp *app) {
    NSDate *until=[NSDate dateWithTimeIntervalSinceNow:2];
    while ([app valueForKey:@"phoneImport"] && until.timeIntervalSinceNow>0)
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
    assert(![app valueForKey:@"phoneImport"]);
}
@implementation MWApp (PhoneWindowTests)
- (void)exercise {
    [self offerPhoneImport]; assert(!_phoneImport);
    MWAccount *fixture=[MWAccount new]; fixture.uid=NSUUID.UUID.UUIDString;
    fixture.store=[MWStore new];
    [fixture.store apply:@{@"type":@"Me",@"id":@"15551234567@s.whatsapp.net"}];
    [fixture.store apply:@{@"type":@"Link",@"state":@"Connected"}];
    _active=fixture; _store=fixture.store;
    _demo=NO; _locked=NO; _cover.hidden=YES;
    NSString *key=[_active.uid stringByAppendingString:@".PhoneImportOffered"];
    _window=[[TestImportWindow alloc] initWithContentRect:NSMakeRect(0,0,900,640)
        styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    [self offerPhoneImport];
    assert(_phoneImport && [Prefs boolForKey:key]);
    id sheet=_phoneImport;
    NSButton *cancel=[sheet valueForKey:@"cancel"];
    assert([cancel.title isEqual:@"Not Now"]);
    [self importPhone:nil]; assert(_phoneImport==sheet);
    MWPhoneImport *plan=[sheet valueForKey:@"import"];
    [plan setValue:@42 forKey:@"messages"];
    [plan setValue:@3 forKey:@"attachments"];
    [plan setValue:@10000000 forKey:@"estimatedBytes"];
    [sheet confirmBackup:@{@"name":@"Sample phone",@"used":@240000000000,@"free":@62840000000,@"limit":@61700000000}];
    NSButton *primary=[sheet valueForKey:@"primary"];
    NSTextField *detail=[sheet valueForKey:@"detail"];
    assert([detail.stringValue containsString:@"61.7 GB"] && [detail.stringValue containsString:@"62.84 GB"] && ![detail.stringValue containsString:@"240"]);
    assert(!primary.keyEquivalent.length && [primary.title isEqual:@"Scan iPhone"]);
    assert([detail.cell cellSizeForBounds:NSMakeRect(0,0,detail.bounds.size.width,999)].height<=detail.bounds.size.height);
    NSButton *test=[sheet valueForKey:@"alternative"];
    assert(!test.hidden && [test.title isEqual:@"Test USB"]);
    [plan setValue:@[@"testID"] forKey:@"missingFileIDs"];
    [plan setValue:@1000000 forKey:@"missingBytes"];
    [sheet offerMedia];
    NSButton *alternative=[sheet valueForKey:@"alternative"];
    assert([primary.title isEqual:@"Get Attachments"] && !primary.enabled && !primary.keyEquivalent.length);
    assert([detail.stringValue containsString:@"1 MB"] && !alternative.hidden);
    assert([detail.cell cellSizeForBounds:NSMakeRect(0,0,detail.bounds.size.width,999)].height<=detail.bounds.size.height);
    [plan setValue:@0 forKey:@"missingBytes"];
    [sheet offerMedia]; assert([detail.stringValue containsString:@"sizes unavailable"]);
    [plan setValue:@(1LL<<60) forKey:@"missingBytes"];
    [sheet offerMedia]; assert([primary.title isEqual:@"Review Messages"]);
    [alternative setHidden:YES];
    [sheet confirmBackup:@{@"name":@"Sample phone",@"limit":@0,@"free":@1100000000}];
    assert([primary.title isEqual:@"Done"]);
    [sheet review];
    assert([detail.stringValue containsString:@"42 new messages"]);
    assert([detail.stringValue containsString:@"10 MB"]);
    assert(!primary.enabled && !primary.keyEquivalent.length);
    NSButton *verify=[sheet valueForKey:@"verify"];
    assert(!verify.hidden);
    [verify performClick:nil]; assert(primary.enabled);
    [plan setValue:@YES forKey:@"verified"];
    [sheet review]; assert(primary.enabled && verify.hidden);
    [plan setValue:@(1LL<<60) forKey:@"estimatedBytes"];
    [sheet review]; assert(primary.action==@selector(cancel:));
    [self cancelPhoneImport]; finishSheet(self);
    [self offerPhoneImport]; assert(!_phoneImport);
    [self importPhone:nil]; assert(_phoneImport);
    sheet=_phoneImport;
    [sheet usbResult:nil];
    assert([[[sheet valueForKey:@"headline"] stringValue] isEqual:@"USB test passed"]);
    assert([[[sheet valueForKey:@"primary"] title] isEqual:@"Check iPhone"]);
    [sheet usbResult:[NSError errorWithDomain:@"USB" code:1 userInfo:@{NSLocalizedDescriptionKey:@"Sample USB 14 / -35"}]];
    assert([[[sheet valueForKey:@"detail"] stringValue] containsString:@"14 / -35"]);
    assert(![[sheet valueForKey:@"primary"] keyEquivalent].length);
    [self cancelPhoneImport]; finishSheet(self);
    _locked=YES; [self importPhone:nil]; assert(!_phoneImport);
    [Prefs removeObjectForKey:key];
    fprintf(stderr,"iPhone import sheet tests passed\n");
    exit(0);
}
@end
