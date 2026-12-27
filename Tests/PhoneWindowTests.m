// Exercise manual entry, storage confirmation and lock without any linked
// user, external command, access to a backup or network activity.
#import "MWApp.h"
#import "MWPhoneImport.h"
#import "MWPhoneUSB.h"
@interface NSObject (PhoneTesting)
- (void)review;
- (void)offerMedia;
- (void)usbResult:(NSError *)error;
- (void)confirmBackup:(NSDictionary *)device;
- (void)showUSBScan:(BOOL)media;
- (void)received:(uint64_t)bytes files:(uint64_t)files kept:(uint64_t)kept percent:(NSInteger)percent at:(NSTimeInterval)now;
- (void)updateTransferStatus:(NSTimeInterval)now;
- (void)showImportProgress;
- (void)processed:(NSUInteger)processed total:(NSUInteger)total imported:(NSUInteger)imported
           copied:(NSUInteger)copied finishing:(BOOL)finishing at:(NSTimeInterval)now;
- (void)updateImportTime:(NSTimeInterval)now;
- (void)showError:(NSError *)error;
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
static void verifyScanDisplay(id sheet) {
    NSProgressIndicator *bar=[sheet valueForKey:@"progress"];
    NSTextField *activity=[sheet valueForKey:@"activity"], *status=[sheet valueForKey:@"status"];
    NSTextField *percentage=[sheet valueForKey:@"percentage"], *detail=[sheet valueForKey:@"detail"];
    [sheet showUSBScan:NO]; // Presentation only. Never invoke the real helper.
    NSTimer *timer=[sheet valueForKey:@"transferTimer"];
    assert(timer.valid && !bar.hidden && bar.indeterminate && percentage.hidden);
    assert(NSMinY(detail.frame)>NSMaxY(activity.frame) && NSMinY(activity.frame)>NSMaxY(bar.frame));
    assert([detail.cell cellSizeForBounds:NSMakeRect(0,0,detail.bounds.size.width,999)].height<=detail.bounds.size.height);
    MWPhoneUSB *usb=[sheet valueForKey:@"usb"];
    assert(usb.transferProgress);
    usb.transferProgress(1024,1,0,0);
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
    assert([activity.stringValue containsString:@"1 file"] && percentage.hidden && bar.indeterminate);
    NSTimeInterval now=[[sheet valueForKey:@"started"] doubleValue];
    [sheet received:250000000 files:3000 kept:0 percent:4 at:now+10];
    assert(!bar.indeterminate && bar.doubleValue==4 && [percentage.stringValue isEqual:@"4%"]);
    assert([status.stringValue containsString:@"/s"] && [status.stringValue containsString:@"0 bytes kept"]);
    NSString *prior=activity.stringValue;
    [sheet received:500000000 files:3000 kept:12000000 percent:4 at:now+20];
    assert(![activity.stringValue isEqual:prior] && bar.doubleValue==4);
    assert([status.stringValue containsString:@"0:20 elapsed"] && [status.stringValue containsString:@"kept on Mac"]);
    [sheet updateTransferStatus:now+45];
    assert([status.stringValue containsString:@"No new file data for 0:25"] && ![status.stringValue containsString:@"/s"]);
    [sheet received:82000000000 files:1300000 kept:48000000000 percent:67 at:now+3700];
    assert([status.stringValue containsString:@"1:01:40 elapsed"] && ![status.stringValue containsString:@"No new"]);
    for (NSTextField *field in @[activity,percentage,status]) assert(field.intrinsicContentSize.width<=field.frame.size.width);
    [sheet received:82000000000 files:1300000 kept:48000000000 percent:100 at:now+3701];
    assert(bar.doubleValue==100 && timer.valid && [detail.stringValue containsString:@"confirm the transfer"]);
    [sheet showUSBScan:YES];
    assert(![detail.stringValue containsString:@"confirm the transfer"]);
    assert(!timer.valid && percentage.hidden && bar.indeterminate && bar.doubleValue==0);
    assert(![status.stringValue containsString:@"kept"] && ![activity.stringValue containsString:@"files"]);
    [sheet received:128 files:1 kept:128 percent:2 at:NSProcessInfo.processInfo.systemUptime];
    assert(!bar.indeterminate && bar.doubleValue==2);
    [sheet usbResult:nil];
    assert(![sheet valueForKey:@"transferTimer"] && bar.hidden && activity.hidden && percentage.hidden);
    puts("PASS live USB file counts, fixed phone percentage, idle interval, elapsed time and second pass reset");
}
static void verifyCommitDisplay(id sheet) {
    NSProgressIndicator *bar=[sheet valueForKey:@"progress"];
    NSTextField *activity=[sheet valueForKey:@"activity"], *status=[sheet valueForKey:@"status"];
    NSTextField *percentage=[sheet valueForKey:@"percentage"], *timing=[sheet valueForKey:@"timing"];
    NSTextField *detail=[sheet valueForKey:@"detail"];
    MWPhoneImport *plan=[sheet valueForKey:@"import"];
    [sheet showImportProgress];
    NSTimer *timer=[sheet valueForKey:@"transferTimer"];
    NSTimeInterval start=[[sheet valueForKey:@"started"] doubleValue];
    assert(timer.valid && !bar.indeterminate && !bar.hidden && bar.doubleValue==0 && !timing.hidden);
    assert(NSMinY(detail.frame)>NSMaxY(timing.frame) && NSMinY(timing.frame)>NSMaxY(activity.frame));
    assert([detail.cell cellSizeForBounds:NSMakeRect(0,0,detail.bounds.size.width,999)].height<=detail.bounds.size.height);
    assert(plan.commitProgress);
    plan.commitProgress(0,800000,0,0,NO);
    plan.commitProgress(200000,800000,198760,2410,NO);
    plan.progress(900000,1000000); // A stale inspection must never overwrite the saved counts.
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
    assert(bar.doubleValue==25 && [percentage.stringValue isEqual:@"25%"]);
    assert([activity.stringValue containsString:@"of"] && [status.stringValue containsString:@"Saved"]);
    assert(![timing.stringValue containsString:@"left"]);
    [sheet processed:400000 total:800000 imported:399998 copied:30000 finishing:NO at:start+120];
    assert(bar.doubleValue==50 && [timing.stringValue containsString:@"2:00 elapsed"]);
    assert([timing.stringValue containsString:@"About 2 min left"]);
    assert([status.stringValue containsString:[NSNumberFormatter localizedStringFromNumber:@399998 numberStyle:NSNumberFormatterDecimalStyle]]);
    assert([status.stringValue containsString:[NSNumberFormatter localizedStringFromNumber:@30000 numberStyle:NSNumberFormatterDecimalStyle]]);
    [sheet updateImportTime:start+150];
    assert(![timing.stringValue containsString:@"left"]);
    [sheet processed:799999 total:800000 imported:799990 copied:49999 finishing:NO at:start+170];
    assert([percentage.stringValue isEqual:@"99%"] && bar.doubleValue<100);
    for (NSTextField *field in @[activity,percentage,status,timing]) assert(field.intrinsicContentSize.width<=field.frame.size.width);
    [sheet processed:800000 total:800000 imported:799991 copied:50000 finishing:YES at:start+171];
    assert([percentage.stringValue isEqual:@"100%"] && bar.doubleValue==100);
    assert(![timing.stringValue containsString:@"left"] && [detail.stringValue containsString:@"Updating conversations"]);
    [sheet showError:[NSError errorWithDomain:@"Test" code:1 userInfo:nil]];
    assert(!timer.valid && bar.hidden && activity.hidden && timing.hidden && percentage.hidden);
    puts("PASS import bar and totals, confirmed saves, elapsed time, estimate, finalization and cleanup");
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
    verifyScanDisplay(sheet);
    assert([[[sheet valueForKey:@"headline"] stringValue] isEqual:@"USB test passed"]);
    assert([[[sheet valueForKey:@"primary"] title] isEqual:@"Check iPhone"]);
    [sheet usbResult:[NSError errorWithDomain:@"USB" code:1 userInfo:@{NSLocalizedDescriptionKey:@"Sample USB 14 / -35"}]];
    assert([[[sheet valueForKey:@"detail"] stringValue] containsString:@"14 / -35"]);
    assert(![[sheet valueForKey:@"primary"] keyEquivalent].length);
    [sheet showUSBScan:NO];
    NSTimer *timer=[sheet valueForKey:@"transferTimer"];
    [self cancelPhoneImport]; finishSheet(self);
    assert(!timer.valid);
    [self importPhone:nil]; assert(_phoneImport);
    verifyCommitDisplay(_phoneImport);
    [self cancelPhoneImport]; finishSheet(self);
    _locked=YES; [self importPhone:nil]; assert(!_phoneImport);
    [Prefs removeObjectForKey:key];
    fprintf(stderr,"iPhone import sheet tests passed\n");
    exit(0);
}
@end
