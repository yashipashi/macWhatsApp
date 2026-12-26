#import "MWLocalization.h"
#import "MWFormatting.h"
#import "MWFonts.h"

NSString *MWMessageAuthor(NSDictionary *m) {
    if ([m[@"from_me"] boolValue]) return MWL(@"You");
    if ([m[@"sender_name"] length]) return m[@"sender_name"];
    return [m[@"sender"] componentsSeparatedByString:@"@"].firstObject ?: @"";
}

static NSString *MWInterval(NSInteger secs) {
    if (secs >= 86400) return [NSString stringWithFormat:@"%ld day%@", secs / 86400, secs < 172800 ? @"" : @"s"];
    if (secs >= 3600) return [NSString stringWithFormat:@"%ld hr", secs / 3600];
    if (secs >= 60) return [NSString stringWithFormat:@"%ld min", secs / 60];
    return [NSString stringWithFormat:@"%ld sec", secs];
}

NSString *MWMessageBody(NSDictionary *message) {
    NSDictionary *c = message[@"content"];
    NSString *k = c[@"kind"];
    if ([k isEqual:@"revoked"]) return MWL(@"This message was deleted.");
    if ([k isEqual:@"phoneonly"]) return [c[@"view_once"] boolValue] ? MWL(@"View once · Open on your phone") : MWL(@"Open this message on your phone.");
    if ([k isEqual:@"disappearing_timer"]) {
        NSInteger seconds = [c[@"seconds"] integerValue];
        return seconds > 0 ? [NSString stringWithFormat:@"Messages disappear after %@", MWInterval(seconds)] : MWL(@"Disappearing messages turned off");
    }
    if ([k isEqual:@"call"]) {
        NSString *status = [c[@"status"] stringByReplacingOccurrencesOfString:@"_" withString:@" "];
        NSInteger secs = [c[@"duration"] integerValue];
        return [NSString stringWithFormat:@"%@ call · %@", [c[@"video"] boolValue] ? @"Video" : @"Voice",
                secs > 0 ? MWInterval(secs) : status.capitalizedString ?: @""];
    }
    if ([k isEqual:@"contact"]) return [MWL(@"Contact · ") stringByAppendingString:c[@"display_name"] ?: @""];
    if ([k isEqual:@"location"] || [k isEqual:@"livelocation"]) {
        if ([message[@"apple"] boolValue]) {
            NSMutableArray *lines=[NSMutableArray array];
            for (NSString *key in @[@"name",@"address"]) {
                if ([c[key] length] && ![lines containsObject:c[key]]) [lines addObject:c[key]];
            }
            if (!lines.count && c[@"latitude"] && c[@"longitude"])
                [lines addObject:[NSString stringWithFormat:@"%.6f, %.6f",[c[@"latitude"] doubleValue],[c[@"longitude"] doubleValue]]];
            if (!lines.count) [lines addObject:MWL(@"Shared location")];
            if ([c[@"caption"] length]) [lines addObject:c[@"caption"]];
            return [lines componentsJoinedByString:@"\n"];
        }
        NSString *title = c[@"name"] ?: ([k isEqual:@"location"] ? MWL(@"Location") : MWL(@"Live location"));
        return [NSString stringWithFormat:@"%@%@\nhttps://maps.apple.com/?ll=%.6f,%.6f", title, [c[@"ended"] boolValue] ? @" · Ended" : @"", [c[@"latitude"] doubleValue], [c[@"longitude"] doubleValue]];
    }
    if ([k isEqual:@"group_invitation"]) return [MWL(@"Group invitation · ") stringByAppendingString:c[@"name"] ?: @""];
    if ([k isEqual:@"sticker_pack"]) return [MWL(@"Sticker pack · ") stringByAppendingString:c[@"name"] ?: @""];
    if ([k isEqual:@"interactive"] && [c[@"card"][@"body"] length] && [c[@"card"][@"buttons"] count]) return c[@"card"][@"body"];
    return c[@"text"] ?: c[@"question"] ?: c[@"caption"] ?: c[@"what"] ?: (c[@"media"] ? @"" : MWL(@"Unsupported message"));
}

static BOOL MWOnlyEmoji(NSString *text) {
    if (text.length > 48 || !text.length) return NO;
    static NSCharacterSet *possible;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableCharacterSet *set = [NSMutableCharacterSet characterSetWithRange:NSMakeRange(0x1f000, 0xaff)];
        [set addCharactersInRange:NSMakeRange(0x2600, 0x200)];
        [set addCharactersInString:@"\ufe0f\u20e3"];
        possible = set;
    });
    __block NSUInteger count = 0;
    __block BOOL all = YES;
    [text enumerateSubstringsInRange:NSMakeRange(0, text.length) options:NSStringEnumerationByComposedCharacterSequences usingBlock:^(NSString *s, NSRange range, NSRange enclosing, BOOL *stop) {
        if ([s isEqual:@" "]) return;
        if (++count > 3 || [s rangeOfCharacterFromSet:possible].location == NSNotFound) {
            all = NO;
            *stop = YES;
        }
    }];
    return all && count;
}

// Preserve code spans across layout and link detection. Backticks are gone
// by the time we detect links, but URLs inside code must remain plain text.
static NSString *const MWCodeAttribute = @"MWCode";

// Parse markup on first layout. Each pass removes only its own delimiters,
// preserving previously styled ranges, including nested bold/italic runs.
NSMutableAttributedString *MWFormatForMeasurement(NSString *text, NSColor *accent) {
    return MWFormatWithInk(text, accent, NSColor.labelColor);
}

NSMutableAttributedString *MWLiteralWithInk(NSString *text, NSColor *ink) {
    NSFont *font = MWMessageFont();
    if (MWOnlyEmoji(text)) font = [NSFont systemFontOfSize:MAX(32, 2 * font.pointSize)];
    return [[NSMutableAttributedString alloc] initWithString:text attributes:@{
        NSFontAttributeName:font, NSForegroundColorAttributeName:ink
    }];
}

NSMutableAttributedString *MWFormatWithInk(NSString *text, NSColor *accent, NSColor *ink) {
    static NSArray<NSRegularExpression *> *patterns;
    static NSArray<NSCharacterSet *> *required;
    static NSCharacterSet *markers;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray *compiled = [NSMutableArray array];
        for (NSString *pattern in @[
            @"(?s)```(.+?)```",
            @"(?<!`)`([^`\\n]+)`(?!`)",
            @"(?m)^[*-] ",
            @"(?m)^> ",
            @"(?<![\\p{L}\\p{N}])\\*(?!\\s)([^*\\n]+?)(?<!\\s)\\*(?![\\p{L}\\p{N}])",
            @"(?<![\\p{L}\\p{N}])_(?!\\s)([^_\\n]+?)(?<!\\s)_(?![\\p{L}\\p{N}])",
            @"(?<![\\p{L}\\p{N}])~(?!\\s)([^~\\n]+?)(?<!\\s)~(?![\\p{L}\\p{N}])",
            @"(?<![\\p{L}\\p{N}])@(?:[0-9]{4,20}|everyone|all)\\b"
        ]) [compiled addObject:[NSRegularExpression regularExpressionWithPattern:pattern options:0 error:nil]];
        patterns = compiled;
        // Each pattern requires one of these literal characters. A single
        // bold word shouldn't run seven unrelated regular expressions.
        NSMutableArray *sets=[NSMutableArray new];
        for (NSString *chars in @[@"`", @"`", @"*-", @">", @"*", @"_", @"~", @"@"])
            [sets addObject:[NSCharacterSet characterSetWithCharactersInString:chars]];
        required=sets.copy;
        NSCAssert(required.count==patterns.count,@"Missing formatting marker");
        markers = [NSCharacterSet characterSetWithCharactersInString:@"_~*`>@-"];
    });
    NSMutableAttributedString *result = MWLiteralWithInk(text,ink);
    if ([text rangeOfCharacterFromSet:markers].location != NSNotFound) {
        __block NSFont *codeFont = nil;
        [patterns enumerateObjectsUsingBlock:^(NSRegularExpression *pattern, NSUInteger style, BOOL *stop) {
            if ([text rangeOfCharacterFromSet:required[style]].location==NSNotFound) return;
            NSArray *matches = [pattern matchesInString:result.string options:0 range:NSMakeRange(0, result.length)];
            for (NSTextCheckingResult *match in matches.reverseObjectEnumerator) {
                NSRange entire = match.range;
                if ([result attribute:MWCodeAttribute atIndex:entire.location effectiveRange:nil] ||
                    [result attribute:MWCodeAttribute atIndex:NSMaxRange(entire)-1 effectiveRange:nil]) continue;
                if (style == 2 || style == 3) {
                    [result replaceCharactersInRange:entire withString:style == 2 ? @"• " : @"▎ "];
                    [result addAttribute:NSForegroundColorAttributeName value:accent range:entire];
                    continue;
                }
                if (style == 7) {
                    [result addAttribute:NSForegroundColorAttributeName value:accent range:entire];
                    NSFont *current = [result attribute:NSFontAttributeName atIndex:entire.location effectiveRange:nil];
                    NSFont *mention = [current isEqual:[NSFont systemFontOfSize:current.pointSize]]
                        ? [NSFont systemFontOfSize:current.pointSize weight:NSFontWeightSemibold]
                        : [NSFontManager.sharedFontManager convertFont:current toHaveTrait:NSBoldFontMask];
                    [result addAttribute:NSFontAttributeName value:mention range:entire];
                    continue;
                }
                NSRange inner = [match rangeAtIndex:1];
                [result deleteCharactersInRange:NSMakeRange(NSMaxRange(inner), NSMaxRange(entire)-NSMaxRange(inner))];
                [result deleteCharactersInRange:NSMakeRange(entire.location, inner.location-entire.location)];
                inner.location = entire.location;
                if (style <= 1) {
                    if (!codeFont) codeFont = MWCodeFont();
                    NSColor *shade = [ink isEqual:NSColor.whiteColor] ? [NSColor.blackColor colorWithAlphaComponent:0.14]
                                                                     : [ink colorWithAlphaComponent:0.06];
                    [result addAttributes:@{
                        MWCodeAttribute:@YES, NSFontAttributeName:codeFont, NSBackgroundColorAttributeName:shade
                    } range:inner];
                } else if (style == 6) {
                    [result addAttribute:NSStrikethroughStyleAttributeName value:@(NSUnderlineStyleSingle) range:inner];
                } else {
                    // Message and code faces can now be identical. Keep code boundaries
                    // when applying a surrounding bold or italic trait.
                    [result enumerateAttributesInRange:inner options:0 usingBlock:^(NSDictionary *attributes, NSRange r, BOOL *end) {
                        if (!attributes[MWCodeAttribute]) {
                            NSFont *current = attributes[NSFontAttributeName];
                            NSFont *styled = [NSFontManager.sharedFontManager convertFont:current toHaveTrait:style == 4 ? NSBoldFontMask : NSItalicFontMask];
                            [result addAttribute:NSFontAttributeName value:styled range:r];
                        }
                    }];
                }
            }
        }];
    }
    return result;
}

// NSDataDetector is expensive on long conversations. Its results only
// affect color, underlining and click handling, so defer it until display.
BOOL MWMightContainLinks(NSString *text) {
    static NSCharacterSet *markers;
    static dispatch_once_t markersOnce;
    dispatch_once(&markersOnce, ^{
        markers = [NSCharacterSet characterSetWithCharactersInString:@".:+0123456789"];
    });
    return text.length && [text rangeOfCharacterFromSet:markers].location!=NSNotFound;
}
void MWApplyDetectedLinks(NSMutableAttributedString *result, NSColor *accent) {
    NSRange all = NSMakeRange(0, result.length);
    if (MWMightContainLinks(result.string)) {
        static NSDataDetector *links;
        static dispatch_once_t detectorOnce;
        dispatch_once(&detectorOnce, ^{
            links = [NSDataDetector dataDetectorWithTypes:NSTextCheckingTypeLink | NSTextCheckingTypePhoneNumber error:nil];
        });
        [links enumerateMatchesInString:result.string options:0 range:all usingBlock:^(NSTextCheckingResult *match, NSMatchingFlags flags, BOOL *stop) {
            if (!match || [result attribute:MWCodeAttribute atIndex:match.range.location effectiveRange:nil]) return;
            NSURL *url = match.URL;
            if (match.phoneNumber) {
                NSString *digits = [[match.phoneNumber componentsSeparatedByCharactersInSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet] componentsJoinedByString:@""];
                if (digits.length >= 7 && digits.length <= 15) url = [NSURL URLWithString:[@"tel:" stringByAppendingString:digits]];
            }
            if (url && [@[@"https", @"http", @"mailto", @"tel"] containsObject:url.scheme.lowercaseString]) {
                [result addAttributes:@{NSLinkAttributeName:url, NSForegroundColorAttributeName:accent, NSUnderlineStyleAttributeName:@1} range:match.range];
            }
        }];
    }
    [result removeAttribute:MWCodeAttribute range:all];
}

NSAttributedString *MWFormatMessage(NSString *text, NSColor *accent) {
    NSMutableAttributedString *result = MWFormatForMeasurement(text, accent);
    MWApplyDetectedLinks(result, accent);
    return result;
}

BOOL MWHasDeliveryGlyph(NSString *status) {
    return [status isEqual:@"sent"] || [status isEqual:@"delivered"] ||
           [status isEqual:@"read"] || [status isEqual:@"played"] ||
           [status isEqual:@"pending"] || [status isEqual:@"failed"];
}

static void MWDrawTicks(NSRect rect, NSString *status, NSColor *base, BOOL coloredBubble) {
    if (NSIsEmptyRect(rect) || !MWHasDeliveryGlyph(status)) return;
    BOOL read=[status isEqual:@"read"] || [status isEqual:@"played"];
    BOOL failed=[status isEqual:@"failed"];
    NSColor *ink=base;
    if (read && coloredBubble) ink=NSColor.whiteColor;
    else if (read) {
        BOOL dark=[[NSAppearance.currentDrawingAppearance bestMatchFromAppearancesWithNames:
            @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqual:NSAppearanceNameDarkAqua];
        ink=dark ? [NSColor colorWithSRGBRed:.33 green:.77 blue:.98 alpha:1] :
                   [NSColor colorWithSRGBRed:.045 green:.51 blue:.83 alpha:1];
    } else if (failed) ink=NSColor.systemRedColor;
    CGContextRef ctx=NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;
    CGContextSaveGState(ctx);
    CGContextTranslateCTM(ctx, NSMinX(rect), NSMinY(rect));
    CGContextScaleCTM(ctx, NSWidth(rect)/16., NSHeight(rect)/12.);
    CGContextSetShouldAntialias(ctx, true);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextSetLineJoin(ctx, kCGLineJoinRound);
    [ink setStroke];
    CGContextSetLineWidth(ctx, 1.35);
    if (failed || [status isEqual:@"pending"]) {
        CGContextSetLineWidth(ctx,1.15);
        CGRect circle=CGRectMake(3.2,1.25,9.5,9.5);
        if (failed && coloredBubble) {
            [NSColor.whiteColor setFill];
            CGContextFillEllipseInRect(ctx,circle);
        } else CGContextStrokeEllipseInRect(ctx,circle);
        CGContextMoveToPoint(ctx,8,3.45);
        CGContextAddLineToPoint(ctx,8,6.25);
        if (failed) {
            CGContextMoveToPoint(ctx,8,8.3);
            CGContextAddLineToPoint(ctx,8,8.4);
        } else CGContextAddLineToPoint(ctx,10,7.45);
    } else {
        // The shorter second tail leaves a gap where two full ticks would
        // cross. The same shape works at both backing scales and text directions.
        BOOL pair=read || [status isEqual:@"delivered"];
        CGFloat dx=pair ? 0 : 3;
        CGContextMoveToPoint(ctx,1.15+dx,6.25);
        CGContextAddLineToPoint(ctx,4.1+dx,9.2);
        CGContextAddLineToPoint(ctx,10.25+dx,2.25);
        if (pair) {
            CGContextMoveToPoint(ctx,7.15,7.75);
            CGContextAddLineToPoint(ctx,8.6,9.2);
            CGContextAddLineToPoint(ctx,14.8,2.25);
        }
    }
    CGContextStrokePath(ctx);
    CGContextRestoreGState(ctx);
}

void MWDrawDeliveryTicks(NSRect rect, NSString *status, NSColor *base) {
    MWDrawTicks(rect,status,base,NO);
}

void MWDrawBubbleDeliveryTicks(NSRect rect, NSString *status, NSColor *base) {
    MWDrawTicks(rect,status,base,YES);
}

void MWApplyParagraphLayout(NSMutableAttributedString *value, NSRange editedRange) {
    if (!value.length || NSMaxRange(editedRange)>value.length) return;
    static NSRegularExpression *strong,*stamp;
    static NSParagraphStyle *rtl,*ltr;
    static NSArray *stampDirection;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        strong=[NSRegularExpression regularExpressionWithPattern:@"([\\p{bc=R}\\p{bc=AL}])|\\p{bc=L}" options:0 error:NULL];
        stamp=[NSRegularExpression regularExpressionWithPattern:@"\\[[0-9]{1,2}:[0-9]{2}, [0-9]{1,2}/[0-9]{1,2}/[0-9]{4}\\](?= )" options:0 error:NULL];
        NSMutableParagraphStyle *style=[NSMutableParagraphStyle new];
        style.baseWritingDirection=NSWritingDirectionRightToLeft;
        style.alignment=NSTextAlignmentRight;
        rtl=style.copy;
        style.baseWritingDirection=NSWritingDirectionLeftToRight;
        style.alignment=NSTextAlignmentLeft;
        ltr=style.copy;
        stampDirection=@[@(NSWritingDirectionLeftToRight | NSWritingDirectionEmbedding)];
    });
    NSString *text=value.string;
    NSRange affected=[text paragraphRangeForRange:editedRange];
    if (!affected.length) return;
    [value beginEditing];
    [value removeAttribute:NSWritingDirectionAttributeName range:affected];
    [text enumerateSubstringsInRange:affected options:NSStringEnumerationByParagraphs | NSStringEnumerationSubstringNotRequired
        usingBlock:^(NSString *s, NSRange line, NSRange paragraph, BOOL *stop) {
        NSTextCheckingResult *first=[strong firstMatchInString:text options:0 range:line];
        BOOL right=first && [first rangeAtIndex:1].location!=NSNotFound;
        [value addAttribute:NSParagraphStyleAttributeName value:right?rtl:ltr range:paragraph];
        // In an RTL paragraph the two number groups separated by a comma
        // otherwise swap. Treat ZapFast's entire bracketed prefix as one run.
        if (right && line.length && [text characterAtIndex:line.location]=='[') {
            NSTextCheckingResult *prefix=[stamp firstMatchInString:text options:NSMatchingAnchored range:line];
            if (prefix) [value addAttribute:NSWritingDirectionAttributeName value:stampDirection range:prefix.range];
        }
    }];
    [value endEditing];
}
