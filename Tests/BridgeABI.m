#import "mw.h"
#import "MWStore.h"
#import "MWEngine.h"
#include <assert.h>

// This symbol only exists in the generated adapter test library.
extern void *mw_fixture(void);
extern void *mw_phone_fixture(void);
static void testPhoneChannel(void) {
    void *account=mw_phone_fixture();
    NSDictionary *request=@{@"op":@"preview",@"session":@42, @"rows":@[
        @{@"chat":@"1234567@s.whatsapp.net",@"id":@"ios-only",@"fromMe":@YES,@"ts":@1744527810,@"text":@"עברית 💬"}]};
    void *ticket=mw_phone_submit(account,MWCommandJSON(request).UTF8String);
    assert(ticket);
    mw_stop(account);
    char *reply=mw_phone_wait(ticket);
    assert(reply);
    NSData *data=[NSData dataWithBytes:reply length:strlen(reply)];
    mw_free(reply);
    assert([[NSJSONSerialization JSONObjectWithData:data options:0 error:nil] isEqual:request]);
    puts("PASS private import page survived engine shutdown without retaining its handle");
}
extern void mw_fixture_wake(void *source);
static void testWake(void) {
    dispatch_queue_t queue=dispatch_queue_create("org.macWhatsApp.test-wake", DISPATCH_QUEUE_SERIAL);
    dispatch_semaphore_t ready=dispatch_semaphore_create(0);
    dispatch_source_t source=dispatch_source_create(DISPATCH_SOURCE_TYPE_DATA_ADD,0,0,queue);
    __weak dispatch_source_t weakSource=source;
    __block unsigned long total=0;
    dispatch_source_set_event_handler(source, ^{
        total+=dispatch_source_get_data(weakSource);
        if (total==16) dispatch_semaphore_signal(ready);
    });
    dispatch_resume(source);
    mw_fixture_wake((__bridge void *)source);
    assert(dispatch_semaphore_wait(ready,dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC))==0);
    dispatch_source_cancel(source);
    puts("PASS background Rust worker delivered 16 signals through the native event queue");
}
static NSArray *pollBatch(void *handle) {
    char *json=mw_poll(handle);
    assert(json);
    NSData *data=[NSData dataWithBytes:json length:strlen(json)];
    mw_free(json);
    return MWClean([NSJSONSerialization JSONObjectWithData:data options:0 error:NULL]);
}
static NSDictionary *roundTrip(NSDictionary *command) {
    NSString *json=MWCommandJSON(command);
    assert(json);
    return [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
}
static void testControlBooleans(void *handle) {
    for (NSNumber *input in @[@NO,@YES]) {
        BOOL off=!input.boolValue;
        // Include historically misboxed C predicates alongside the new helpers.
        NSArray *commands=@[MWPrefetch(!off,nil), MWPrefetch(!off,@"chat"),
            @{@"type":@"SetHistoryPrefetch",@"on":@(!off)},
            @{@"type":@"SetOnline",@"value":@(!off && YES)},
            @{@"type":@"SetKeepChatsArchived",@"value":@(!off)},
            @{@"type":@"SetChatExportAllowed",@"value":MWBool(!off)},
            @{@"type":@"SetStar",@"starred":@(!off),@"chat":@"chat",@"message":@"id"},
            @{@"type":@"SetBlocked",@"blocked":@(!off),@"chat":@"chat"},
            @{@"type":@"MarkRead",@"receipts":@(!off && YES),@"chat":@"chat"},
            @{@"type":@"CreatePoll",@"question":@"Q",@"options":@[@"A",@"B"],@"multiple":@(!off),@"chat":@"chat"}];
        for (NSDictionary *command in commands) {
            NSDictionary *decoded=roundTrip(command);
            for (NSString *k in @[@"on",@"value",@"starred",@"blocked",@"receipts",@"multiple"]) {
                if (!decoded[k]) continue;
                assert(CFGetTypeID((__bridge CFTypeRef)decoded[k])==CFBooleanGetTypeID());
                assert([decoded[k] boolValue]==input.boolValue);
            }
            mw_send(handle,MWCommandJSON(command).UTF8String);
            assert(!mw_poll(handle));
        }
    }
    NSDictionary *group=roundTrip(@{@"type":@"CreateGroup",@"members":@[@"person"],@"request":@1});
    assert([group[@"members"] isEqual:@[@"person"]] && CFGetTypeID((__bridge CFTypeRef)group[@"request"])==CFNumberGetTypeID());
    NSDictionary *change=roundTrip(@{@"type":@"ChangeGroupMember",@"member":@"person"});
    assert([change[@"member"] isEqual:@"person"]);
    NSDictionary *permission=roundTrip(@{@"type":@"SetGroupPermission",@"members":@0});
    NSDictionary *sticker=roundTrip(@{@"type":@"SetStickerPack",@"member":@1});
    assert(CFGetTypeID((__bridge CFTypeRef)permission[@"members"])==CFBooleanGetTypeID());
    assert(CFGetTypeID((__bridge CFTypeRef)sticker[@"member"])==CFBooleanGetTypeID());
    puts("PASS JSON booleans, history, presence, privacy, chat actions and polls through Rust");
}
int main(void) {
    @autoreleasepool {
        testWake();
        void *h=mw_fixture();
        MWStore *store=[MWStore new];
        NSArray *events=pollBatch(h);
        assert(events.count==2);
        for (NSDictionary *e in events) [store apply:e];
        assert([store.link[@"state"] isEqual:@"Unlinked"]);
        NSData *expected=[NSData dataWithContentsOfFile:@"Tests/QR.json"];
        assert([store.link[@"modules"] isEqual:[NSJSONSerialization JSONObjectWithData:expected options:0 error:NULL]]);
        assert(!store.link[@"qr"] && !store.link[@"pair_code"]);
        assert([events[1][@"item"] isEqual:@"Native 👋"]);
        assert(!mw_poll(h));
        testPhoneChannel();
        assert(!mw_phone_submit(h,"{}") && !mw_phone_wait(NULL));
        testControlBooleans(h);
        mw_send(h,"{}");
        assert([pollBatch(h)[0][@"type"] isEqual:@"Error"]);
        mw_stop(h);
        puts("PASS Objective-C → Rust → Objective-C, linking view model, QR matrix, Unicode, errors and ownership");
    }
    return 0;
}
