#import <Cocoa/Cocoa.h>
#import "MWCopy.h"
#import <assert.h>

static NSDictionary *row(NSDictionary *content) {
    return @{@"timestamp":@65, @"sender":@"sender@lid", @"sender_name":@"Hint", @"content":content};
}

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        // Process-local timezone for fixed, locale-independent expectations.
        NSTimeZone.defaultTimeZone = [NSTimeZone timeZoneForSecondsFromGMT:2*3600];
        MWCopyResolver resolve = ^NSString *(NSString *sender, NSString *hint, BOOL own) {
            if (own) return @"Leah";
            if ([sender isEqual:@"me@lid"]) return [hint isEqual:@""] ? @"Leah" : @"You";
            if ([sender isEqual:@"sender@lid"]) return @"Noa";
            if ([sender isEqual:@"friend@lid"]) return @"דנה";
            return hint;
        };
        NSArray *mentions = @[@{@"user":@"123456", @"id":@"friend@lid"}, @{@"user":@"54321", @"id":@"me@lid"}];
        NSMutableDictionary *message = [row(@{@"kind":@"text", @"text":@"*שלום* @123456 🌈\n_Second line_ @54321"}) mutableCopy];
        message[@"mentions"] = mentions;
        assert([MWPlainBody(message, resolve) isEqual:@"שלום @דנה 🌈\nSecond line @Leah"]);
        assert([MWCopyLine(message, nil, resolve) isEqual:@"[2:01, 1/1/1970] Noa: שלום @דנה 🌈\nSecond line @Leah"]);
        message[@"quoted"] = @{@"sender":@"friend@lid", @"summary":@"*Hi* @54321", @"mentions":mentions};
        message[@"reactions"] = @[@{@"sender":@"me@lid", @"from_me":@YES, @"emoji":@"❤️"},
                                  @{@"sender":@"friend@lid", @"emoji":@"👋🏽"}];
        message[@"from_me"] = @YES;
        assert([MWCopyLine(message, @"🌈\nSecond", resolve) isEqual:@"[2:01, 1/1/1970] Leah: (replying to דנה: \"Hi @Leah\") 🌈\nSecond (❤️ You, 👋🏽 דנה)"]);
        message[@"content"] = @{@"kind":@"image", @"caption":@"_Hello_ @123456", @"media":@{@"path":@"/unused/test.png"}};
        assert([MWCopyLine(message, nil, resolve) isEqual:@"[2:01, 1/1/1970] Leah: (replying to דנה: \"Hi @Leah\") [photo] Hello @דנה (❤️ You, 👋🏽 דנה)"]);
        assert([MWPlainBody(message, resolve) isEqual:@"Hello @דנה"]);
        assert([MWCopyLine(message, @"", resolve) isEqual:@"[2:01, 1/1/1970] Leah: (replying to דנה: \"Hi @Leah\") [photo] (❤️ You, 👋🏽 דנה)"]);
        message[@"content"] = @{@"kind":@"text", @"text":@"@123456! @1234567 ab@123456.com `@123456` https://example.org/@123456 @all"};
        assert([MWPlainBody(message, resolve) isEqual:@"@דנה! @1234567 ab@123456.com @123456 https://example.org/@123456 @all"]);
        message = [row(@{@"kind":@"text", @"text":@"OK"}) mutableCopy];
        NSString *prefix = [@"x" stringByPaddingToLength:47 withString:@"x" startingAtIndex:0];
        message[@"quoted"] = @{@"sender_name":@"Rin", @"sender":@"friend@lid", @"summary":[prefix stringByAppendingString:@"🌈!"]};
        NSString *expected = [NSString stringWithFormat:@"[2:01, 1/1/1970] Noa: (replying to Rin: \"%@🌈…\") OK",prefix];
        assert([MWCopyLine(message, nil, resolve) isEqual:expected]);
        message[@"quoted"] = @{@"sender_name":@"Rin", @"summary":[prefix stringByAppendingString:@"🌈"]};
        assert([MWCopyLine(message,nil,resolve) isEqual:[expected stringByReplacingOccurrencesOfString:@"…" withString:@""]]);
        NSArray *cases = @[
            @[@{@"kind":@"audio", @"voice_note":@YES, @"seconds":@125}, @"[voice message, 2:05]"],
            @[@{@"kind":@"audio", @"voice_note":@YES}, @"[voice message]"],
            @[@{@"kind":@"audio"}, @"[audio]"],
            @[@{@"kind":@"video", @"gif":@YES}, @"[GIF]"],
            @[@{@"kind":@"video", @"caption":@"*Day* two"}, @"[video] Day two"],
            @[@{@"kind":@"document", @"file_name":@"book.pdf"}, @"[document: book.pdf]"],
            @[@{@"kind":@"contact", @"display_name":@"Nia", @"vcard":@"unused"}, @"[contact: Nia]"],
            @[@{@"kind":@"location", @"latitude":@5, @"longitude":@10}, @"[location]"],
            @[@{@"kind":@"livelocation"}, @"[live location]"],
            @[@{@"kind":@"livelocation", @"ended":@YES}, @"[live location ended]"],
            @[@{@"kind":@"sticker"}, @"[sticker]"],
            @[@{@"kind":@"sticker_pack", @"name":@"Sun", @"caption":@"🙂"}, @"[sticker pack: Sun] 🙂"],
            @[@{@"kind":@"poll", @"question":@"כן?"}, @"[poll: כן?]"],
            @[@{@"kind":@"interactive", @"card":@{@"carousel":@[@{@"image":@{}}]}, @"text":@"Options"}, @"[photo] Options"],
            @[@{@"kind":@"interactive", @"card":@{@"document":@{@"file_name":@"sheet.pdf"}}}, @"[document: sheet.pdf]"],
            @[@{@"kind":@"phoneonly", @"once":@"voice"}, @"View once voice message"],
            @[@{@"kind":@"revoked"}, @"This message was deleted"],
            @[@{@"kind":@"call", @"status":@"answered", @"duration":@65}, @"Voice call (1 min 5 s)"],
            @[@{@"kind":@"disappearing_timer", @"seconds":@86400}, @"Disappearing messages: 24 hours"],
        ];
        for (NSArray *pair in cases)
            assert([MWCopyLine(row(pair[0]), nil, resolve) isEqual:[@"[2:01, 1/1/1970] Noa: " stringByAppendingString:pair[1]]]);
        puts("PASS transcript copy, local time, partial text, quotes, reactions, emoji, Hebrew, mentions and media markers");
    }
    return 0;
}
