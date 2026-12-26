#import "MWCopy.h"
#import "MWFormatting.h"
#import <dlfcn.h>

// Transcript copy uses the local Gregorian date and a 24-hour clock with
// unpadded hours, even when the bubble itself uses a 12-hour clock.
static NSString *stamp(NSNumber *timestamp) {
    NSCalendar *calendar = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    calendar.timeZone = NSTimeZone.defaultTimeZone;
    NSDate *date = [NSDate dateWithTimeIntervalSince1970:timestamp.doubleValue];
    NSDateComponents *c = [calendar components:NSCalendarUnitYear|NSCalendarUnitMonth|NSCalendarUnitDay|
                                              NSCalendarUnitHour|NSCalendarUnitMinute fromDate:date];
    return [NSString stringWithFormat:@"%ld:%02ld, %ld/%ld/%ld", c.hour, c.minute, c.month, c.day, c.year];
}

static NSString *nameFor(NSString *sender, NSString *hint, BOOL own, MWCopyResolver resolve) {
    NSString *name = resolve ? resolve(sender ?: @"", hint.length ? hint : nil, own) : nil;
    if (name.length) return name;
    if (own) return @"You";
    if (hint.length) return hint;
    return sender.length ? [sender componentsSeparatedByString:@"@"].firstObject : @"Unknown";
}

// Resolve only mentions in the corresponding message or quote. Replacing
// strings indiscriminately also changes web addresses, code and longer IDs.
static NSString *plain(NSString *source, NSArray *mentions, BOOL rendered, MWCopyResolver resolve) {
    if (!source.length) return @"";
    BOOL rename = resolve && mentions.count && [source containsString:@"@"];
    if (!rename && rendered) return source;
    NSAttributedString *formatted = rendered ? nil : MWFormatMessage(source, NSColor.linkColor);
    NSString *text = formatted.string ?: source;
    if (!rename) return text;
    static NSRegularExpression *tokens;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        tokens = [NSRegularExpression regularExpressionWithPattern:
            @"(?<![\\p{L}\\p{N}/])@([0-9]{5,})" options:0 error:NULL];
    });
    NSMutableDictionary *ids = [NSMutableDictionary dictionary];
    for (NSDictionary *mention in mentions) {
        if ([mention[@"user"] length] && [mention[@"id"] length]) ids[mention[@"user"]] = mention[@"id"];
    }
    NSMutableString *out = [NSMutableString string];
    __block NSUInteger start = 0;
    [tokens enumerateMatchesInString:text options:0 range:NSMakeRange(0, text.length)
                          usingBlock:^(NSTextCheckingResult *match, NSMatchingFlags flags, BOOL *stop) {
        if (!match) return;
        NSRange digits = [match rangeAtIndex:1];
        NSString *person = ids[[text substringWithRange:digits]];
        if (!person || [formatted attribute:NSBackgroundColorAttributeName atIndex:match.range.location effectiveRange:NULL] ||
            [formatted attribute:NSLinkAttributeName atIndex:match.range.location effectiveRange:NULL]) return;
        NSString *name = resolve(person, @"", NO);
        if (!name.length) return;
        [out appendString:[text substringWithRange:NSMakeRange(start, digits.location-start)]];
        [out appendString:name];
        start = NSMaxRange(digits);
    }];
    [out appendString:[text substringFromIndex:start]];
    return out;
}

static NSString *marker(NSDictionary *content) {
    NSString *kind = content[@"kind"];
    if ([kind isEqual:@"image"]) return @"[photo]";
    if ([kind isEqual:@"video"]) return [content[@"gif"] boolValue] ? @"[GIF]" : @"[video]";
    if ([kind isEqual:@"audio"]) {
        if (![content[@"voice_note"] boolValue]) return @"[audio]";
        if (!content[@"seconds"]) return @"[voice message]";
        NSInteger seconds = [content[@"seconds"] integerValue];
        return [NSString stringWithFormat:@"[voice message, %ld:%02ld]", seconds/60, seconds%60];
    }
    if ([kind isEqual:@"sticker"]) return @"[sticker]";
    if ([kind isEqual:@"location"]) return @"[location]";
    if ([kind isEqual:@"livelocation"]) return [content[@"ended"] boolValue] ? @"[live location ended]" : @"[live location]";
    if ([kind isEqual:@"document"]) return [NSString stringWithFormat:@"[document: %@]", content[@"file_name"] ?: @"Document"];
    if ([kind isEqual:@"contact"]) return [NSString stringWithFormat:@"[contact: %@]", content[@"display_name"] ?: @"Contact"];
    if ([kind isEqual:@"sticker_pack"]) return [NSString stringWithFormat:@"[sticker pack: %@]", content[@"name"] ?: @"Stickers"];
    if ([kind isEqual:@"poll"]) return [NSString stringWithFormat:@"[poll: %@]", content[@"question"] ?: @""];
    if ([kind isEqual:@"interactive"]) {
        NSDictionary *card = content[@"card"];
        if (card[@"image"]) return @"[photo]";
        for (NSDictionary *child in card[@"carousel"]) if (child[@"image"]) return @"[photo]";
        NSString *file = card[@"document"][@"file_name"];
        if (file) return [NSString stringWithFormat:@"[document: %@]", file];
    }
    return nil;
}

static NSString *summary(NSDictionary *content) {
    NSString *kind = content[@"kind"];
    if ([kind isEqual:@"revoked"]) return @"This message was deleted";
    if ([kind isEqual:@"unsupported"]) return [NSString stringWithFormat:@"Unsupported message (%@)", content[@"what"] ?: @"unknown"];
    if ([kind isEqual:@"group_invitation"]) {
        NSString *name = [content[@"name"] componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet].firstObject;
        return name.length ? name : @"Invited";
    }
    if ([kind isEqual:@"phoneonly"]) {
        if ([content[@"live_location"] boolValue]) return @"Live location";
        NSString *once = content[@"once"];
        if (once.length) return [@"View once " stringByAppendingString:[once isEqual:@"voice"] ? @"voice message" : once];
        return [content[@"view_once"] boolValue] ? @"View once message" : @"Message on your phone";
    }
    if ([kind isEqual:@"disappearing_timer"]) {
        NSNumber *seconds = content[@"seconds"] ?: @0;
        NSString *value = @{@0:@"Off", @86400:@"24 hours", @604800:@"7 days", @7776000:@"90 days"}[seconds];
        return [@"Disappearing messages: " stringByAppendingString:value ?: [NSString stringWithFormat:@"%@s",seconds]];
    }
    if ([kind isEqual:@"call"]) {
        BOOL video = [content[@"video"] boolValue];
        if ([content[@"status"] isEqual:@"missed"]) return video ? @"Missed video call" : @"Missed voice call";
        NSString *label = video ? @"Video call" : @"Voice call";
        NSInteger seconds = [content[@"duration"] integerValue];
        if (![content[@"status"] isEqual:@"answered"] || seconds<=0) return label;
        NSMutableArray *units = [NSMutableArray array];
        if (seconds>=3600) [units addObject:[NSString stringWithFormat:@"%ld h",seconds/3600]];
        if (seconds/60%60) [units addObject:[NSString stringWithFormat:@"%ld min",seconds/60%60]];
        if (seconds<3600 && seconds%60) [units addObject:[NSString stringWithFormat:@"%ld s",seconds%60]];
        return [NSString stringWithFormat:@"%@ (%@)",label,[units componentsJoinedByString:@" "]];
    }
    return content[@"text"] ?: @"";
}

// Rust's chars().take(48) counts Unicode scalars. A UTF-16 substring of
// length 48 can split a surrogate pair and truncate an emoji too early.
static NSString *quotePreview(NSString *text) {
    NSUInteger i = 0;
    for (NSUInteger n = 0; i<text.length && n<48; n++) {
        if (CFStringIsSurrogateHighCharacter([text characterAtIndex:i++]) &&
            i<text.length && CFStringIsSurrogateLowCharacter([text characterAtIndex:i])) ++i;
    }
    return i==text.length ? text : [[text substringToIndex:i] stringByAppendingString:@"…"];
}

static NSString *wholeText(NSDictionary *message, MWCopyResolver resolve) {
    NSDictionary *c = message[@"content"];
    NSString *kind = c[@"kind"];
    if ([kind isEqual:@"text"] || [kind isEqual:@"interactive"]) return plain(c[@"text"], message[@"mentions"], NO, resolve);
    if ([kind isEqual:@"image"] || [kind isEqual:@"video"] || [kind isEqual:@"document"] || [kind isEqual:@"sticker_pack"])
        return plain(c[@"caption"], message[@"mentions"], NO, resolve);
    return @"";
}

NSString *MWPlainBody(NSDictionary *message, MWCopyResolver resolve) {
    if ([message[@"apple"] boolValue]) {
        if (message[@"appleCopyText"]) return message[@"appleCopyText"];
        NSDictionary *c=message[@"content"];
        NSString *body=MWMessageBody(message);
        if ([c[@"kind"] isEqual:@"location"] && [c[@"url"] length])
            return [body stringByAppendingFormat:@"\n%@",c[@"url"]];
        NSString *label=marker(c);
        if (!label) return body;
        return body.length ? [label stringByAppendingFormat:@" %@",body] : label;
    }
    NSDictionary *content = message[@"content"];
    NSString *kind = content[@"kind"];
    if ([kind isEqual:@"group_invitation"] && [content[@"caption"] length])
        return plain(content[@"caption"], message[@"mentions"], NO, resolve);
    if ([kind isEqual:@"location"] || [kind isEqual:@"livelocation"]) {
        if (content[@"latitude"] && content[@"longitude"])
            return [NSString stringWithFormat:@"%@,%@",content[@"latitude"],content[@"longitude"]];
    }
    if ([kind isEqual:@"contact"] && [content[@"vcard"] length]) return content[@"vcard"];
    NSString *body = wholeText(message, resolve);
    if (body.length) return body;
    if ([kind isEqual:@"poll"]) return content[@"question"] ?: @"";
    return marker(content) ?: summary(content);
}

// Release builds use the pinned formatter, including local time, markup,
// media labels, replies and reactions. An isolated native demo has no dylib.
static NSString *liveCopyLine(NSDictionary *message, NSString *part, MWCopyResolver resolve) {
    static char *(*copyRow)(const char *);
    static void (*releaseRow)(char *);
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        copyRow=dlsym(RTLD_DEFAULT,"mw_copy_line");
        releaseRow=dlsym(RTLD_DEFAULT,"mw_free");
    });
    if (!copyRow || !releaseRow || !resolve) return nil;
    NSMutableDictionary *names=[NSMutableDictionary dictionary], *mentions=[NSMutableDictionary dictionary];
    NSString *sender=message[@"sender"];
    if (!sender.length) return nil;
    NSDictionary *quote=message[@"quoted"];
    if ([quote[@"sender"] length]) names[quote[@"sender"]]=resolve(quote[@"sender"],nil,NO);
    for (NSDictionary *r in message[@"reactions"])
        if ([r[@"sender"] length]) names[r[@"sender"]]=resolve(r[@"sender"],nil,NO);
    for (NSDictionary *owner in @[message,quote ?: @{}])
        for (NSDictionary *ref in owner[@"mentions"])
            if ([ref[@"id"] length]) mentions[ref[@"id"]]=resolve(ref[@"id"],@"",NO);
    if ([message[@"from_me"] boolValue]) mentions[sender]=resolve(sender,nil,YES);
    else names[sender]=resolve(sender,message[@"sender_name"],NO);
    NSMutableDictionary *request=[@{@"message":message,@"names":names,@"mentions":mentions} mutableCopy];
    if (part) request[@"portion"]=plain(part,message[@"mentions"],YES,resolve);
    NSData *bytes=[NSJSONSerialization dataWithJSONObject:request options:0 error:NULL];
    if (!bytes) return nil;
    NSString *json=[[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding];
    char *formatted=copyRow(json.UTF8String);
    if (!formatted) return nil;
    NSString *output=[NSString stringWithUTF8String:formatted];
    releaseRow(formatted);
    return output;
}

NSString *MWCopyLine(NSDictionary *message, NSString *selectedBody, MWCopyResolver resolve) {
    // The WhatsApp formatter removes markup and resolves mentions. Messages
    // text is already display-ready and must never be passed to that worker.
    BOOL apple=[message[@"apple"] boolValue];
    NSString *live=apple ? nil : liveCopyLine(message,selectedBody,resolve);
    if (live.length) return live;
    NSString *sender = nameFor(message[@"sender"], message[@"sender_name"], [message[@"from_me"] boolValue], resolve);
    NSMutableString *line = [NSMutableString stringWithFormat:@"[%@] %@: ", stamp(message[@"timestamp"]), sender];
    NSDictionary *quote = message[@"quoted"];
    if (quote) {
        NSString *name = quote[@"sender_name"] ?: nameFor(quote[@"sender"], nil, NO, resolve);
        NSString *text = plain(quote[@"summary"], quote[@"mentions"], NO, resolve);
        [line appendFormat:@"(replying to %@: \"%@\") ", name, quotePreview(text)];
    }
    NSDictionary *c = message[@"content"];
    NSString *label = apple ? nil : marker(c);
    NSString *body = apple ? (selectedBody ?: MWPlainBody(message,resolve)) :
        selectedBody ? plain(selectedBody, message[@"mentions"], YES, resolve) : wholeText(message, resolve);
    if (!selectedBody && !body.length && !label) body = summary(c);
    if (label) {
        [line appendString:label];
        if (body.length) [line appendString:@" "];
    }
    [line appendString:body];
    NSMutableArray *reactions = [NSMutableArray array];
    for (NSDictionary *reaction in message[@"reactions"]) {
        if (![reaction[@"emoji"] length]) continue;
        NSString *name = nameFor(reaction[@"sender"], nil, apple && [reaction[@"from_me"] boolValue], resolve);
        [reactions addObject:[NSString stringWithFormat:@"%@ %@", reaction[@"emoji"], name]];
    }
    if (reactions.count) [line appendFormat:@" (%@)", [reactions componentsJoinedByString:@", "]];
    return line;
}
