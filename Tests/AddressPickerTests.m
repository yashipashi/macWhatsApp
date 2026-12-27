// Generated labels only. Never order a window, start an account or read Contacts.
#import "MWAddressPicker.h"
#include <assert.h>

@interface MWPickerHost : NSWindow
@property MWAddressPicker *picker;
@property (copy) void (^finish)(NSModalResponse);
@end
@implementation MWPickerHost
- (void)beginSheet:(NSWindow *)sheet completionHandler:(void (^)(NSModalResponse))completion {
    _picker=(id)sheet;
    _finish=completion;
}
@end

static NSButton *row(MWAddressPicker *picker, NSInteger index) {
    NSTableView *table=[picker valueForKey:@"table"];
    NSView *cell=[table viewAtColumn:0 row:index makeIfNecessary:YES];
    NSButton *button=[cell valueForKey:@"check"];
    assert(button);
    return button;
}

static NSArray *visible(MWAddressPicker *picker) {
    NSTableView *table=[picker valueForKey:@"table"];
    NSMutableArray *keys=[NSMutableArray array];
    for (NSInteger i=0;i<table.numberOfRows;i++) [keys addObject:[row(picker,i).cell representedObject]];
    return keys;
}

static void filter(MWAddressPicker *picker, NSString *term) {
    NSSearchField *search=(id)picker.initialFirstResponder;
    assert([search isKindOfClass:NSSearchField.class]);
    search.stringValue=term;
    [search.delegate controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification
                                                                        object:search]];
}

static NSButton *button(MWAddressPicker *picker, NSString *key) {
    NSUInteger index=[visible(picker) indexOfObject:key];
    assert(index!=NSNotFound);
    return row(picker,index);
}

static void finish(MWPickerHost *host, BOOL save) {
    for (NSView *view in host.picker.contentView.subviews) {
        if ([view isKindOfClass:NSButton.class] && [[(NSButton *)view title] isEqual:(save ? @"Save" : @"Cancel")]) {
            [(NSButton *)view performClick:nil];
            host.finish(save ? NSModalResponseOK : NSModalResponseCancel);
            host.finish=nil;
            return;
        }
    }
    assert(0);
}

static BOOL offersSetup(MWAddressPicker *picker) {
    for (NSView *view in picker.contentView.subviews)
        if ([view isKindOfClass:NSTextField.class] &&
            [[(NSTextField *)view stringValue] containsString:@"File → Messages History…"]) return YES;
    return NO;
}

static NSTextField *hint(MWAddressPicker *picker, NSString *text) {
    for (NSView *view in picker.contentView.subviews)
        if ([view isKindOfClass:NSTextField.class] && !view.hidden &&
            [[(NSTextField *)view stringValue] isEqual:text]) return (id)view;
    return nil;
}

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        MWPickerHost *host=[[MWPickerHost alloc] initWithContentRect:NSMakeRect(0,0,800,600)
            styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
        __block NSArray *saved=nil;
        void (^record)(NSArray *,NSArray *)=^(NSArray *messages,NSArray *whatsApp) { saved=@[messages,whatsApp]; };
        NSString *shared=@"+12025550123", *work=@"work@example.invalid", *missing=@"+442079460012";
        NSString *manual=@"extra@example.invalid", *other=@"a@example.invalid";
        NSDictionary *messages=@{@"handles":@[work,shared,other,manual,shared],
            @"matched":@[shared,work],@"suggested":@[manual,work],@"noHistory":@[missing,shared],
            @"included":@[shared,missing]};
        NSDictionary *labels=@{@"id1":@"Chris (202) 555-0100",@"id2":@"Chris (202) 555-0100",
            @"id3":@"Zara +44 20 7946 0012",@"id4":@"Ali +1 202 555-0101",@"id5":shared};
        NSDictionary *wa=@{@"labels":labels,@"matched":@[@"id5",@"id1"],
            @"suggested":@[@"id3",@"id4",@"stale"],@"included":@[@"id5",@"stale"]};

        [MWAddressPicker presentIn:host contact:@"Avery Lake" messages:messages whatsApp:wa completion:record];
        MWAddressPicker *picker=host.picker;
        assert(!offersSetup(picker));
        // Both selected services come first. Contact-only information comes
        // before unrelated chats, even if their names sort earlier.
        NSArray *all=visible(picker);
        assert(all.count==10);
        assert(([[all subarrayWithRange:NSMakeRange(0,2)] isEqual:@[shared,@"id5"]]));
        assert([all indexOfObject:@"id1"]<[all indexOfObject:@"id3"]);
        assert([all indexOfObject:missing]<[all indexOfObject:other]);
        assert([all indexOfObject:missing]<[all indexOfObject:@"id2"]);
        assert([button(picker,shared).accessibilityLabel containsString:@"Messages"]);
        assert([button(picker,@"id5").accessibilityLabel containsString:@"WhatsApp"]);
        for (NSString *key in @[shared,@"id5",work,@"id1"]) {
            assert([button(picker,key).accessibilityHelp isEqual:@"Automatic match"]);
            BOOL selected=[key isEqual:shared] || [key isEqual:@"id5"];
            assert(button(picker,key).state==(selected ? NSControlStateValueOn : NSControlStateValueOff));
        }
        for (NSString *key in @[manual,@"id3"]) {
            assert([button(picker,key).accessibilityHelp isEqual:@"Suggested"]);
            assert(button(picker,key).state==NSControlStateValueOff);
        }
        filter(picker,@"00 44 (20) 7946-0012");
        assert(([visible(picker) isEqual:@[@"id3",missing]]));
        assert(!row(picker,1).enabled && [row(picker,1).accessibilityHelp isEqual:@"No Messages history"]);
        [row(picker,0) performClick:nil];
        filter(picker,shared);
        assert([row(picker,0).title isEqual:row(picker,1).title]);
        [row(picker,0) performClick:nil];
        assert(row(picker,0).state==NSControlStateValueOff && row(picker,1).state==NSControlStateValueOn);
        filter(picker,@"messages");
        assert(visible(picker).count==5);
        [button(picker,manual) performClick:nil];
        [button(picker,work) performClick:nil];
        filter(picker,@"WhatsApp");
        assert(visible(picker).count==5);
        [button(picker,@"id5") performClick:nil];
        filter(picker,@"CHRIS");
        assert([row(picker,0).title isEqual:row(picker,1).title]);
        assert(row(picker,0).state==NSControlStateValueOff && row(picker,1).state==NSControlStateValueOff);
        [row(picker,1) performClick:nil];
        filter(picker,@"age");
        assert(!visible(picker).count);
        filter(picker,@"id1");
        assert(!visible(picker).count);
        filter(picker,@"");
        assert([all isEqual:visible(picker)]);
        finish(host,YES);
        assert(([saved isEqual:@[@[manual,work],@[@"id3",@"id2"]]]));
        puts("PASS combined history list, shared numbers, independent overrides, stable ordering, duplicate names and one Save");

        saved=nil;
        [MWAddressPicker presentIn:host contact:@"Avery Lake" messages:nil whatsApp:wa completion:record];
        picker=host.picker;
        assert(offersSetup(picker));
        assert(([visible(picker) isEqual:@[@"id5",@"id1",@"id4",@"id3",@"id2"]]));
        [button(picker,@"id5") performClick:nil];
        finish(host,YES);
        assert(([saved isEqual:@[@[],@[]]]));
        saved=nil;
        [MWAddressPicker presentIn:host contact:@"Avery Lake" messages:messages whatsApp:nil completion:record];
        assert(!offersSetup(host.picker));
        filter(host.picker,@"work");
        assert([visible(host.picker) isEqual:@[work]]);
        [row(host.picker,0) performClick:nil];
        finish(host,NO);
        assert(!saved);
        [MWAddressPicker presentIn:host contact:@"Avery Lake" messages:messages whatsApp:wa completion:record];
        host.picker.canRemainOpen=^BOOL{ return NO; };
        finish(host,YES);
        assert(!saved);
        puts("PASS unavailable Messages hint, individual services, empty selection, cancellation and privacy invalidation");

        // Similar addresses are available for manual review only. They cannot
        // promote a checkbox or mask a stronger contact match for that row.
        NSString *similar=@"z.lake@example.invalid", *status=@"No matching Contacts card was found.";
        NSMutableDictionary *review=messages.mutableCopy;
        review[@"contactsHint"]=status;
        review[@"handles"]=[messages[@"handles"] arrayByAddingObject:similar];
        review[@"related"]=@[similar,similar,manual,work,missing,@"gone@example.invalid"];
        NSMutableDictionary *options=wa.mutableCopy;
        options[@"related"]=@[@"id2"];
        [MWAddressPicker presentIn:host contact:@"Avery Lake" messages:review whatsApp:options completion:record];
        picker=host.picker;
        assert(hint(picker,status));
        assert(!button(picker,@"id2").accessibilityHelp.length);
        assert([button(picker,missing).accessibilityHelp isEqual:@"No Messages history"]);
        filter(picker,@"example.invalid");
        assert(([visible(picker) isEqual:@[work,manual,similar,other]]));
        assert([row(picker,0).accessibilityHelp isEqual:@"Automatic match"]);
        assert([row(picker,1).accessibilityHelp isEqual:@"Suggested"]);
        assert([row(picker,2).accessibilityHelp isEqual:@"Similar address"]);
        assert([[(NSTableCellView *)row(picker,2).superview textField].stringValue isEqual:@"Similar address"]);
        assert(row(picker,2).enabled && row(picker,2).state==NSControlStateValueOff);
        finish(host,YES);
        assert(([saved isEqual:@[@[shared],@[@"id5"]]]));
        review[@"included"]=@[similar];
        [MWAddressPicker presentIn:host contact:@"Avery Lake" messages:review whatsApp:nil completion:record];
        picker=host.picker;
        assert([visible(picker).firstObject isEqual:similar]);
        assert(row(picker,0).state==NSControlStateValueOn);
        [row(picker,0) performClick:nil];
        finish(host,YES);
        assert(([saved isEqual:@[@[],@[]]]));
        puts("PASS related handle priority, visible badge, stronger labels, stale keys and explicit choices");

        // Both setup hints can be needed at the same time. A longer
        // Contacts status wraps above the second hint and the search box.
        NSString *contactsHint=@"Contacts access is unavailable. To match other numbers and email addresses, allow Contacts access in System Settings.";
        NSString *messagesHint=@"Messages is busy. Reopen Link Histories in a moment to include it.";
        options[@"contactsHint"]=contactsHint;
        options[@"messagesHint"]=messagesHint;
        [MWAddressPicker presentIn:host contact:@"Avery Lake" messages:nil whatsApp:options completion:record];
        picker=host.picker;
        NSTextField *contacts=hint(picker,contactsHint), *busy=hint(picker,messagesHint);
        assert(contacts && busy && !offersSetup(picker));
        assert(NSHeight(contacts.frame)>18 && NSMinY(contacts.frame)>NSMaxY(busy.frame));
        assert(NSMinY(busy.frame)>NSMaxY([(NSView *)picker.initialFirstResponder frame]));
        filter(picker,@"Zara");
        assert(hint(picker,contactsHint) && hint(picker,messagesHint));
        finish(host,NO);
        puts("PASS compact Contacts status from either service, stacked with Messages status during search");
    }
    return 0;
}
