#import "MWLocalization.h"
#import "MWTranscript.h"
#import "MWFormatting.h"
#import "MWFonts.h"
#import "MWAnimated.h"
#import "MWThumbnails.h"
#import "MWReelPlayer.h"
#import "MWAppleAttachment.h"
#import <AVFoundation/AVFoundation.h>
#import <AVKit/AVKit.h>
#import <ImageIO/ImageIO.h>
#import <Quartz/Quartz.h>
#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>
#import "MWYearDial.inc"

#pragma mark - Row measurement

static NSFont *MWFont(CGFloat size, NSFontWeight weight) {
    return [NSFont systemFontOfSize:size weight:weight];
}

static NSString *MWTimeInterval(NSInteger seconds) {
    return [NSString stringWithFormat:@"%ld:%02ld", seconds / 60, seconds % 60];
}

static void MWDraw(NSString *title, NSRect rect, NSFont *font, NSColor *color, NSTextAlignment alignment) {
    if (!title.length || rect.size.width <= 0) return;
    NSMutableParagraphStyle *style = [[NSMutableParagraphStyle alloc] init];
    style.alignment = alignment;
    style.lineBreakMode = NSLineBreakByTruncatingTail;
    [title drawInRect:rect withAttributes:@{NSFontAttributeName:font, NSForegroundColorAttributeName:color, NSParagraphStyleAttributeName:style}];
}

static void MWFill(NSRect rect, NSColor *color, CGFloat radius) {
    [color setFill];
    [[NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius] fill];
}

static BOOL MWDark(NSView *view) {
    return [[view.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameDarkAqua, NSAppearanceNameAqua]] isEqual:NSAppearanceNameDarkAqua];
}

static NSColor *MWSenderColor(NSString *identifier, BOOL dark) {
    // One repeatable hue per participant, independent of contact renames.
    static const unsigned light[] = {0x00795f, 0x8c4574, 0x3167ac, 0x91500e, 0x6953ab, 0x006f80};
    static const unsigned night[] = {0x5de5bd, 0xfaaadb, 0x97c5ff, 0xffce83, 0xc5baff, 0x8adfec};
    NSUInteger index = 0;
    for (NSUInteger i = 0; i < identifier.length; i++) index = index * 31 + [identifier characterAtIndex:i];
    unsigned c = (dark ? night : light)[index % 6];
    return [NSColor colorWithSRGBRed:((c>>16)&255)/255. green:((c>>8)&255)/255. blue:(c&255)/255. alpha:1];
}

static NSString *MWDayString(NSDate *date) {
    static NSDateFormatter *day;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        day = [NSDateFormatter new];
        [day setLocalizedDateFormatFromTemplate:@"EEEE MMM d y"];
    });
    if ([NSCalendar.currentCalendar isDateInToday:date]) return MWL(@"Today");
    if ([NSCalendar.currentCalendar isDateInYesterday:date]) return MWL(@"Yesterday");
    NSCalendar *calendar=NSCalendar.currentCalendar;
    NSInteger days=[calendar components:NSCalendarUnitDay fromDate:[calendar startOfDayForDate:date]
        toDate:[calendar startOfDayForDate:NSDate.date] options:0].day;
    if (days>1 && days<7) {
        static NSDateFormatter *weekday;
        if (!weekday) { weekday=[NSDateFormatter new]; [weekday setLocalizedDateFormatFromTemplate:@"EEEE"]; }
        return [weekday stringFromDate:date];
    }
    return [day stringFromDate:date];
}

static NSString *MWTimestamp(NSDate *date) {
    static NSDateFormatter *clock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        clock = [NSDateFormatter new];
        clock.timeStyle = NSDateFormatterShortStyle;
    });
    return [clock stringFromDate:date];
}

static NSString *MWTimeHeading(NSDictionary *row, NSDate *date) {
    NSString *stamp=[NSString stringWithFormat:@"%@  %@",MWDayString(date),MWTimestamp(date)];
    NSString *source=row[@"mediumStart"];
    return source.length ? [NSString stringWithFormat:@"%@  ·  %@",source,stamp] : stamp;
}

// WhatsApp sometimes supplies a state without a receipt time, especially
// for groups and imported messages. Never substitute the message send time.
static NSString *MWStatusLine(NSDictionary *message) {
    NSString *status=message[@"status"];
    if ([status isEqual:@"pending"]) return MWL(@"Sending…");
    if ([status isEqual:@"failed"]) return MWL(@"Not Delivered");
    if ([status isEqual:@"sent"]) return MWL(@"Sent");
    if ([status isEqual:@"delivered"]) return MWL(@"Delivered");
    if ([status isEqual:@"played"]) return MWL(@"Played");
    if (![status isEqual:@"read"]) return nil;
    id seconds=message[@"read_at"];
    if (![seconds isKindOfClass:NSNumber.class] || !([seconds doubleValue]>0 && [seconds doubleValue]<253402300800.0))
        return MWL(@"Read");
    NSDate *date=[NSDate dateWithTimeIntervalSince1970:[seconds doubleValue]];
    if ([NSCalendar.currentCalendar isDateInToday:date])
        return MWLFill(@"Read at {time}",@{@"time":MWTimestamp(date)});
    if ([NSCalendar.currentCalendar isDateInYesterday:date])
        return [NSString stringWithFormat:@"%@ · %@ %@",MWL(@"Read"),MWL(@"Yesterday"),MWTimestamp(date)];
    return MWLFill(@"Read on {date} at {time}",@{@"date":MWDayString(date),@"time":MWTimestamp(date)});
}

// A tail belongs only to the last message in a consecutive run.
static void MWDrawTail(NSRect bubble, BOOL own, NSColor *color) {
    NSAffineTransform *transform=[NSAffineTransform transform];
    [transform translateXBy:own?NSMaxX(bubble):NSMinX(bubble) yBy:NSMaxY(bubble)];
    [transform scaleXBy:own?1:-1 yBy:1];
    NSBezierPath *path=[NSBezierPath bezierPath];
    [path moveToPoint:NSMakePoint(-13,-4)];
    [path curveToPoint:NSMakePoint(3,4) controlPoint1:NSMakePoint(-8,0) controlPoint2:NSMakePoint(-3,4)];
    [path curveToPoint:NSMakePoint(-.5,-14) controlPoint1:NSMakePoint(-1,0) controlPoint2:NSMakePoint(-.5,-4)];
    [path lineToPoint:NSMakePoint(-13,-12)]; [path closePath];
    [path transformUsingAffineTransform:transform];
    [color setFill]; [path fill];
}

static NSString *MWReactions(NSArray *reactions) {
    NSCountedSet *counts = [[NSCountedSet alloc] init];
    NSMutableArray *order = [NSMutableArray array];
    for (NSDictionary *r in reactions) {
        NSString *emoji = r[@"emoji"];
        if (!emoji.length) continue;
        if (![counts containsObject:emoji]) [order addObject:emoji];
        [counts addObject:emoji];
    }
    NSMutableArray *labels = [NSMutableArray array];
    for (NSString *emoji in order) {
        NSUInteger n = [counts countForObject:emoji];
        [labels addObject:n > 1 ? [NSString stringWithFormat:@"%@ %lu", emoji, n] : emoji];
        if (labels.count >= 4) break;
    }
    if (order.count > 4) [labels addObject:[NSString stringWithFormat:@"+%lu", order.count-4]];
    return [labels componentsJoinedByString:@"  "];
}

static CGFloat MWTextWidth(NSString *s, NSFont *font) {
    return ceil([s sizeWithAttributes:@{NSFontAttributeName:font}].width);
}

static NSAttributedString *MWMessageParagraphs(NSAttributedString *formatted) {
    if ([formatted.string canBeConvertedToEncoding:NSASCIIStringEncoding]) return formatted;
    NSMutableAttributedString *result=formatted.mutableCopy;
    MWApplyParagraphLayout(result,NSMakeRange(0,result.length));
    return result;
}

static BOOL MWLocalVoiceResult(NSDictionary *message) {
    NSDictionary *content=message[@"content"];
    return [message[@"voiceLocal"] boolValue] && ![message[@"apple"] boolValue] &&
        [content[@"kind"] isEqual:@"audio"] && [content[@"voice_note"] boolValue] &&
        ([message[@"voiceTranscript"] length] || [message[@"voiceError"] length]);
}

// NSTextView rounds ascent and descent for each line, including when a
// fallback face supplies Hebrew or emoji. NSString's bounding rectangle can
// undercount that by several points per paragraph. Reuse one TextKit stack
// on the main thread and release the message after measuring it.
static CGFloat MWBodyHeight(NSAttributedString *body, CGFloat width) {
    static NSTextStorage *storage;
    static NSLayoutManager *layout;
    static NSTextContainer *container;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        storage=[NSTextStorage new];
        layout=[NSLayoutManager new];
        layout.backgroundLayoutEnabled=NO;
        container=[[NSTextContainer alloc] initWithSize:NSMakeSize(width,CGFLOAT_MAX)];
        container.lineFragmentPadding=0;
        [layout addTextContainer:container];
        [storage addLayoutManager:layout];
    });
    container.containerSize=NSMakeSize(width,CGFLOAT_MAX);
    [storage setAttributedString:body];
    [layout ensureLayoutForTextContainer:container];
    CGFloat height=NSMaxY([layout usedRectForTextContainer:container]);
    [storage deleteCharactersInRange:NSMakeRange(0,storage.length)];
    return height;
}

// ZapFast conversation::video, frame_size and fit_picture. Use the same
// geometry for the poster and player so loading a clip doesn't move the text.
static NSSize MWVideoSize(NSDictionary *media, CGFloat available) {
    CGFloat w=[media[@"width"] doubleValue], h=[media[@"height"] doubleValue];
    if (!(w>0 && h>0 && isfinite(w) && isfinite(h))) { w=1280; h=720; }
    CGFloat limit=MIN(320,available), heightLimit=MIN(440,limit*1.3);
    CGFloat scale=MIN(1,MIN(limit/w,heightLimit/h));
    if (w*scale<120) scale=MIN(120,limit)/w;
    // Bound extreme aspect ratios from untrusted media metadata. AVKit
    // preserves the original aspect ratio inside the available rectangle.
    return NSMakeSize(w*scale,MAX(90,MIN(heightLimit,h*scale)));
}

// A pin is local until the user explicitly opens Maps. Never follow an
// arbitrary URL from a location card or try to fetch a remote map preview.
static NSURL *MWMapsURL(NSDictionary *content) {
    if (![content[@"kind"] isEqual:@"location"] || ![content[@"url"] isKindOfClass:NSString.class]) return nil;
    NSURL *url=[NSURL URLWithString:content[@"url"]];
    if (![url.scheme.lowercaseString isEqual:@"https"] || ![url.host.lowercaseString isEqual:@"maps.apple.com"] ||
        url.user || url.password || url.port) return nil;
    return url;
}

NSURL *MWMessagesURL(NSDictionary *message) {
    NSString *guid=message[@"appleGUID"];
    if (![message[@"apple"] boolValue] || ![guid isKindOfClass:NSString.class] || guid.length!=36) return nil;
    NSUUID *uuid=[[NSUUID alloc] initWithUUIDString:guid];
    if (!uuid || [guid caseInsensitiveCompare:uuid.UUIDString]!=NSOrderedSame) return nil;
    return [NSURL URLWithString:[@"sms://open?message-guid=" stringByAppendingString:guid]];
}

void MWOpenMessages(NSDictionary *message) {
    if (![message[@"apple"] boolValue]) return;
    NSURL *app=[NSURL fileURLWithPath:@"/System/Applications/Messages.app" isDirectory:YES];
    NSURL *url=MWMessagesURL(message);
    NSWorkspace *workspace=NSWorkspace.sharedWorkspace;
    void (^activate)(void)=^{
        [workspace openApplicationAtURL:app configuration:NSWorkspaceOpenConfiguration.configuration completionHandler:nil];
    };
    // The Messages jump link is best effort. Only Messages can request
    // its own cloud attachments. Older stores can lack a message UUID.
    if (!url) { activate(); return; }
    [workspace openURLs:@[url] withApplicationAtURL:app configuration:NSWorkspaceOpenConfiguration.configuration
        completionHandler:^(NSRunningApplication *opened, NSError *error) {
            if (!opened || error) dispatch_async(dispatch_get_main_queue(),activate);
        }];
}

static void MWAttachmentUnavailable(NSWindow *window, NSDictionary *message) {
    if (!window || window.attachedSheet) return;
    NSAlert *alert=[NSAlert new];
    alert.messageText=MWL(@"Attachment unavailable");
    alert.informativeText=MWL(@"The file changed or is no longer available on this Mac. Check the original in Messages.");
    [alert addButtonWithTitle:MWL(@"OK")];
    [alert addButtonWithTitle:MWL(@"Open Messages")];
    [alert beginSheetModalForWindow:window completionHandler:^(NSModalResponse answer) {
        if (answer==NSAlertSecondButtonReturn) MWOpenMessages(message);
    }];
}

static NSURL *MWWebURL(NSString *string);

static NSURL *MWPreviewIdentity(NSURL *url) {
    if (!url || url.user || url.password) return nil;
    NSURLComponents *parts=[NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    parts.fragment=nil;
    parts.host=parts.host.lowercaseString;
    parts.scheme=parts.scheme.lowercaseString;
    if (!parts.path.length) parts.path=@"/";
    return parts.URL;
}

@interface MWEntry : NSObject
@property (nonatomic, copy) NSDictionary *message;
@property (nonatomic, strong) NSAttributedString *body, *sizingBody;
@property (nonatomic, copy) NSString *day, *author, *footer, *reaction, *receipt;
@property (nonatomic, copy) NSString *senderTitle, *quoteTitle;
@property (nonatomic) BOOL own, colored, grouped, endsGroup, system, linked;
@property (nonatomic, copy) NSString *statusLine, *annotation;
@property (nonatomic, copy) NSDictionary *linkPreview;
@property (nonatomic, copy) NSURL *reelURL;
@property (nonatomic) BOOL hasLinkPoster;
@property (nonatomic) CGFloat reelHeight;
- (void)prepareLinks:(NSColor *)accent;
@property (nonatomic, copy) NSString *extraAction, *extraTitle;
@property (nonatomic) NSRect extraRect;
@property (nonatomic) CGFloat width, height;
@property (nonatomic) NSRect bubble, text, quote, media, options, preview, footerRect, reactionRect;
- (void)measure:(CGFloat)width accent:(NSColor *)accent;
@end

@implementation MWEntry
// Use the first actual web link, never a URL asserted only by the sender's
// metadata. This also excludes URLs in code spans and generated transcripts.
- (void)preparePreview:(NSColor *)accent {
    NSDictionary *c=_message[@"content"];
    _linkPreview=nil;
    _reelURL=nil;
    _hasLinkPoster=NO;
    if (!_body.length || ![c[@"kind"] isEqual:@"text"] || [c[@"view_once"] boolValue] || [_message[@"view_once"] boolValue]) return;
    NSDictionary *provided=[c[@"preview"] isKindOfClass:NSDictionary.class] ? c[@"preview"] : nil;
    BOOL poster=![_message[@"apple"] boolValue] && [_message[@"poster"] length]>0 && [_message[@"poster"] length]<=128*1024;
    if (!provided && !poster && [_body.string rangeOfString:@"instagram.com/" options:NSCaseInsensitiveSearch].location==NSNotFound) return;
    [self prepareLinks:accent];
    __block NSURL *link=nil;
    [_body enumerateAttribute:NSLinkAttributeName inRange:NSMakeRange(0,_body.length) options:0
        usingBlock:^(id value, NSRange range, BOOL *stop) {
            if (![value isKindOfClass:NSURL.class] || !MWWebURL([value absoluteString])) return;
            link=value;
            *stop=YES;
        }];
    if (!link) return;
    _reelURL=MWInstagramReelURL(link);
    NSURL *target=MWWebURL(provided[@"url"]);
    BOOL matches=_reelURL ? [_reelURL isEqual:MWInstagramReelURL(target)] :
        [MWPreviewIdentity(link) isEqual:MWPreviewIdentity(target)];
    if (provided && !matches) poster=NO;
    if (!matches && !_reelURL && !poster) return;
    _hasLinkPoster=poster;
    NSMutableDictionary *preview=matches ? provided.mutableCopy : [NSMutableDictionary new];
    preview[@"url"]=(_reelURL ?: link).absoluteString;
    _linkPreview=preview.copy;
}
- (void)prepareLinks:(NSColor *)accent {
    if (_linked || !_body.length) return;
    NSMutableAttributedString *linked=_body.mutableCopy;
    MWApplyDetectedLinks(linked,_colored ? NSColor.whiteColor : accent);
    _body=linked;
    _linked=YES;
}
- (void)measure:(CGFloat)width accent:(NSColor *)accent {
    if (_width == width && _body) return;
    _width = width;
    NSDictionary *c = _message[@"content"], *media = c[@"media"];
    NSString *kind = c[@"kind"];
    if (!_body) {
        _own = [_message[@"from_me"] boolValue];
        _system = [kind isEqual:@"disappearing_timer"];
        _colored = _own && ![kind isEqual:@"document"] && ![kind isEqual:@"audio"];
        if (!_own && !_grouped && [_message[@"chat"] hasSuffix:@"@g.us"]) _author = _senderTitle;
        // Measuring a union of left- and right-aligned paragraphs makes a
        // short bilingual message appear as wide as the whole column.
        _linked=NO;
        NSColor *ink=_colored ? NSColor.whiteColor : NSColor.labelColor;
        NSString *text=MWMessageBody(_message);
        _sizingBody = [_message[@"apple"] boolValue] ? MWLiteralWithInk(text,ink)
            : MWFormatWithInk(text,_colored ? NSColor.whiteColor : accent,ink);
        // Show generated text as a separate, literal paragraph, never as
        // sender markup or an actionable link. Keep the actual caption intact.
        NSString *transcript=_message[@"voiceTranscript"], *error=_message[@"voiceError"];
        BOOL queued=[_message[@"voiceQueued"] boolValue];
        if ([kind isEqual:@"audio"] && (transcript || error || queued || [_message[@"voicePending"] boolValue])) {
            BOOL local=[_message[@"voiceLocal"] boolValue];
            BOOL whisper=local && [_message[@"voiceWhisper"] boolValue];
            NSString *status=transcript ? MWL(whisper ? @"Auto transcript · Whisper on device" :
                local ? @"Auto transcript · Apple on device" : @"Auto transcript")
                : (error ?: MWL(queued ? @"Retry queued…" : local ? @"Transcribing on this Mac…" : @"Transcribing…"));
            NSString *locale=_message[@"voiceLocale"];
            if (MWLocalVoiceResult(_message) && locale.length) {
                NSString *code=[NSLocale localeWithLocaleIdentifier:locale].languageCode;
                NSLocale *display=[NSLocale localeWithLocaleIdentifier:MWLanguage()];
                NSString *language=code.length ? [display localizedStringForLanguageCode:code] : nil;
                if (language.length) status=transcript ? [NSString stringWithFormat:@"%@ · %@",status,language]
                    : [NSString stringWithFormat:@"%@ · %@\n%@",MWL(whisper ? @"Whisper on device" : @"Apple on device"),language,status];
            }
            NSMutableAttributedString *display=_sizingBody.mutableCopy;
            NSString *label=[NSString stringWithFormat:@"%@%@%@",display.length?@"\n":@"",status,transcript?@"\n":@""];
            [display appendAttributedString:[[NSAttributedString alloc] initWithString:label attributes:@{
                NSFontAttributeName:MWFont(11.5,NSFontWeightMedium), NSForegroundColorAttributeName:NSColor.secondaryLabelColor}]];
            if (transcript) [display appendAttributedString:MWLiteralWithInk(transcript,ink)];
            _sizingBody=display;
            _linked=YES;
        }
        _body = MWMessageParagraphs(_sizingBody);
        _linked=_linked || !MWMightContainLinks(_body.string);
        [self preparePreview:accent];
        _reaction = MWReactions(_message[@"reactions"]);
        if ([_message[@"apple"] boolValue]) {
            if (MWMapsURL(c)) {
                _extraAction=@"openMaps";
                _extraTitle=MWL(@"Open in Maps");
            } else if ([_message[@"appleUnavailable"] boolValue] || [media[@"applePreview"] boolValue]) {
                _extraAction=@"openMessages";
                _extraTitle=MWMessagesURL(_message) ? MWL(@"Open in Messages") : MWL(@"Open Messages");
            }
        } else if (error && [kind isEqual:@"audio"]) {
            _extraAction=@"retryVoice";
            _extraTitle=MWL(@"Retry transcription");
        } else if ([_message[@"backupMissing"] boolValue]) {
            _extraAction=@"checkBackup";
            _extraTitle=MWL(@"Check for Attachment");
        } else if (_message[@"linkedChat"]) {
            // Extra actions may send a command to the selected contact.
            _extraAction=nil;
            _extraTitle=nil;
        } else if ([kind isEqual:@"sticker_pack"]) {
            _extraTitle = [NSString stringWithFormat:@"View pack  ·  %@ stickers", c[@"count"] ?: @0];
            _extraAction = @"viewPack";
        } else if (c[@"motion"] || c[@"audio"]) {
            _extraTitle = c[@"motion"] ? MWL(@"Play motion photo") : MWL(@"Play sticker sound");
            _extraAction = @"motion";
        }
        NSString *status = _message[@"status"];
        NSDate *when = [NSDate dateWithTimeIntervalSince1970:[_message[@"timestamp"] doubleValue]];
        _annotation=[[NSString stringWithFormat:@"%@%@%@", [_message[@"pinned"] boolValue] ? @"📌 " : @"",
            [_message[@"starred"] boolValue] ? @"★  " : @"", [_message[@"edited"] boolValue] ? MWL(@"Edited") : @""]
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if ([media[@"applePreview"] boolValue]) {
            NSString *label=[media[@"appleVideoPoster"] boolValue] ? MWL(@"Video still") : MWL(@"Preview only");
            _annotation=_annotation.length ? [_annotation stringByAppendingFormat:@" · %@",label] : label;
        }
        _footer=MWTimestamp(when);
        if (_own && MWHasDeliveryGlyph(status)) {
            _receipt=status;
            _statusLine=MWStatusLine(_message);
        }
    }
    CGFloat top = _day ? 39 : _grouped ? 1 : 6;
    CGFloat maxWidth = MAX(70, MIN(560, floor((width - 44) * .80)));
    if (_system) {
        _bubble = NSMakeRect(20, top, width - 40, 27);
        _height = top + 31;
        return;
    }
    NSStringDrawingOptions options=NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingUsesFontLeading;
    NSSize extent=[_sizingBody boundingRectWithSize:NSMakeSize(maxWidth, CGFLOAT_MAX) options:options].size;
    CGFloat inner=ceil(extent.width);
    BOOL compact = _body.length && inner+2<maxWidth &&
        [_body.string rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet].location == NSNotFound;
    if (_annotation.length) inner=MAX(inner,MWTextWidth(_annotation,MWFont(11,NSFontWeightMedium)));
    if (_message[@"quoted"] || _linkPreview) inner = MAX(inner, _reelURL ? 326 : _hasLinkPoster ? 285 : 245);
    if (_author.length) inner = MAX(inner, MWTextWidth(_author, MWFont(12, NSFontWeightSemibold)));
    if ([_message[@"forwarded"] boolValue]) inner = MAX(inner, 100);
    if (c[@"options"] || c[@"card"]) inner = MAX(inner, 276);
    CGFloat mediaHeight = 0, videoWidth = 0;
    if (media) {
        if ([kind isEqual:@"video"] && ![c[@"note"] boolValue] &&
            ([media[@"path"] isAbsolutePath] || [_message[@"poster"] length])) {
            NSSize size=MWVideoSize(media,maxWidth);
            mediaHeight=size.height;
            videoWidth=size.width;
            inner=MAX(inner,videoWidth);
        } else if ([kind isEqual:@"document"] || (![media[@"path"] length] &&
                   !([_message[@"poster"] length] && ([kind isEqual:@"image"] || [kind isEqual:@"video"])))) {
            mediaHeight = 42;
            inner = MAX(inner, 234);
        } else if ([kind isEqual:@"audio"]) {
            mediaHeight = 44;
            inner = MAX(inner, 270);
        } else {
            CGFloat w = [media[@"width"] doubleValue], h = [media[@"height"] doubleValue];
            BOOL sticker = [kind isEqual:@"sticker"];
            BOOL round = [c[@"note"] boolValue];
            CGFloat target = MIN(maxWidth, sticker ? 144 : round ? 206 : 305);
            if (!(w>0 && h>0 && isfinite(w) && isfinite(h))) { w = 4; h = 3; }
            CGFloat heightLimit=sticker ? 144 : ([_message[@"apple"] boolValue] ? 416 : 278);
            mediaHeight = round ? target : MIN(heightLimit, MAX(96, roundf(target * h / w)));
            inner = MAX(inner, round ? target : MAX(MIN(target, 146), MIN(target, ceil(mediaHeight * w / h))));
        }
    }
    if (_extraAction) inner = MAX(inner, MWTextWidth(_extraTitle, MWFont(13, NSFontWeightMedium)) + 14);
    inner = ceil(MIN(inner + 2, maxWidth));
    CGFloat bw = inner + 24;
    CGFloat x = _own ? width - bw - 19 : 19;
    CGFloat left = x + 12;
    CGFloat y = top + 7;
    if (_author.length) y += 18;
    if ([_message[@"forwarded"] boolValue]) y += 16;
    if (_message[@"quoted"]) {
        _quote = NSMakeRect(left - 4, y, inner + 8, 44);
        y += 51;
    }
    if (media) {
        _media = NSMakeRect(left, y, inner, mediaHeight);
        if (videoWidth>0) {
            _media.origin.x+=floor((inner-videoWidth)/2);
            _media.size.width=videoWidth;
        } else if ([c[@"note"] boolValue]) {
            _media.origin.x += floor((inner - mediaHeight) / 2);
            _media.size.width = mediaHeight;
        }
        y += mediaHeight + (_body.length ? 7 : 0);
    }
    if (_body.length) {
        CGFloat textWidth = inner;
        // Keep the common short system-font path cheap. Measure custom
        // fonts, wrapping and tab stops at the final text container width.
        CGFloat height=extent.height;
        NSUserDefaults *prefs=NSUserDefaults.standardUserDefaults;
        if (!compact || [prefs objectForKey:MWFontKey(@"Message")] ||
            [prefs objectForKey:MWFontKey(@"Code")] || [_body.string containsString:@"\t"])
            height=MWBodyHeight(_body,textWidth);
        _text = NSMakeRect(left, y, textWidth, ceil(height) + 1);
        y = NSMaxY(_text);
    }
    _preview=NSZeroRect;
    if (_linkPreview) {
        CGFloat h=_reelHeight ?: (_reelURL ? (_hasLinkPoster ? 118 : 74) : _hasLinkPoster ? 78 : 47);
        _preview = NSMakeRect(left - 4, y + 6, inner + 8, h);
        y = NSMaxY(_preview);
    }
    NSUInteger count = MIN(12UL, [c[@"options"] count] ?: [c[@"card"][@"buttons"] count]);
    if (count) {
        _options = NSMakeRect(left, y + 6, inner, 31 * count);
        y += 6 + _options.size.height;
    }
    if (_extraAction) {
        _extraRect = NSMakeRect(left, y+5, inner, 27);
        y += 33;
    }
    if (_annotation.length) y+=16;
    _bubble = NSMakeRect(x, top, bw, MAX(30,y - top + 7));
    _height = ceil(NSMaxY(_bubble)) + (_endsGroup ? 5 : 2);
    if (_reaction.length) {
        CGFloat rw = MIN(bw + 16, MWTextWidth(_reaction, MWFont(12.5, NSFontWeightMedium)) + 17);
        _reactionRect = NSMakeRect(_own ? NSMaxX(_bubble) - rw - 8 : x + 8, _height - 7, rw, 23);
        _height += 19;
    }
    // Reserve a line below the tail, independent of whether a read time
    // is known. In-flight delivery changes then leave the scroll anchor intact.
    BOOL showStatus=_statusLine.length && (_endsGroup || [_receipt isEqual:@"failed"]);
    _footerRect=NSMakeRect(20,_height,MAX(0,width-52),showStatus?18:0);
    if (showStatus) _height+=20;
}
@end

#pragma mark - Inline media

#import "MWAudioPlayback.inc"

// A cheap eligibility check for layout and menus. The Messages file identity
// is checked again when the user requests playback or a Quick Look item.
static NSString *MWPreviewPath(NSDictionary *message) {
    NSDictionary *c=message[@"content"];
    NSString *path=c[@"media"][@"path"], *kind=c[@"kind"];
    if (!path.isAbsolutePath || [message[@"view_once"] boolValue] || [c[@"view_once"] boolValue]) return nil;
    if ([message[@"apple"] boolValue]) {
        if (!c[@"media"][@"appleRoot"] || !c[@"media"][@"appleFile"]) return nil;
        if ([c[@"media"][@"applePreview"] boolValue] && ![kind isEqual:@"image"]) return nil;
        if ([kind isEqual:@"audio"]) return path;
    }
    if ([kind isEqual:@"video"] || [kind isEqual:@"image"] || [kind isEqual:@"document"]) return path;
    return nil;
}

@interface MWPreviewItem : NSObject <QLPreviewItem>
@property (nonatomic,copy) NSString *messageID;
@property (nonatomic,strong) NSString *previewItemTitle;
@property (nonatomic,strong) NSURL *previewItemURL;
@property (nonatomic,copy) NSDictionary *appleContent;
@end
@implementation MWPreviewItem
@end

// Use the actual gesture for speed, even at an edge where the clip doesn't
// move. Adjusting the clip to preserve a page anchor isn't user input.
@interface MWHistoryScroll : NSScrollView
@property(nonatomic,copy) void (^wheel)(NSEvent *event);
@property(nonatomic) BOOL handlingWheel;
@end
@implementation MWHistoryScroll
- (void)scrollWheel:(NSEvent *)event {
    _handlingWheel=YES;
    [super scrollWheel:event];
    _handlingWheel=NO;
    if (_wheel && event.scrollingDeltaY!=0) _wheel(event);
}
@end

@class MWBubbleCell;
@interface MWTranscript () <NSTableViewDelegate, NSTableViewDataSource, QLPreviewPanelDataSource, QLPreviewPanelDelegate>
@property (nonatomic, strong) MWReelPlayer *reelPlayer;
@property (nonatomic, strong) MWEntry *reelEntry;
- (void)playReel:(MWEntry *)entry;
- (void)closeReel;
- (void)checkReelVisibility;
@property (nonatomic, strong) NSTableView *table;
@property (nonatomic, strong) MWThumbnails *thumbnails;
@property (nonatomic) BOOL scrollingDown, preparedDown, hasPreparedWindow, hasMedia;
@property (nonatomic) NSInteger preparedThrough, lastLeading;
@property (nonatomic) CGFloat preparedWidth;
@property (nonatomic) CGFloat lastScrollY;
@property (nonatomic) BOOL preparingRows;
@property (nonatomic,strong) NSOperationQueue *linkQueue;
@property (nonatomic, copy) NSArray<NSDictionary *> *snapshot, *pendingPage;
@property (nonatomic) NSUInteger pageTicket;
- (void)detectLinks:(NSArray<MWEntry *> *)entries;
- (void)scheduleWarmup;
@property (nonatomic, strong) NSMutableDictionary<NSString *,id> *transfers;
@property (nonatomic, strong) MWHistoryScroll *scroll;
@property (nonatomic, strong) MWYearDial *yearDial;
@property (nonatomic, strong) NSButton *latest;
@property (nonatomic) long long historyFirst, historyLast;
- (void)userScrolledOlder:(BOOL)older;
@property (nonatomic, copy) NSString *chatID;
@property (nonatomic, copy) NSString *displayLanguage;
@property (nonatomic) NSUInteger displayedNameRevision;
@property (nonatomic, copy) NSArray<MWEntry *> *entries;
@property (nonatomic, copy) NSDictionary<NSString *, NSNumber *> *indices;
@property (nonatomic, strong) AVAudioPlayer *audio;
@property (nonatomic) NSUInteger audioTicket;
@property (nonatomic, copy) NSString *audioMessage;
@property (nonatomic, copy) NSDictionary *appleAudio;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic) CGFloat columnWidth;
@property (nonatomic) BOOL applying, bottomPending, spanning, selectingSpan;
@property (nonatomic, copy) NSDictionary<NSString *, NSValue *> *clips;
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *clipText;
- (BOOL)trackSelectionFrom:(NSTextView *)body event:(NSEvent *)event;
- (void)showRangesInCell:(MWBubbleCell *)cell;
- (void)clearRanges;
- (void)clearNativeSelection;
- (NSString *)textForSelection;
@property (nonatomic) NSTimeInterval lastPageRequest;
@property (nonatomic, strong) NSButton *older;
@property (nonatomic, strong) NSPanel *viewer;
@property (nonatomic, weak) QLPreviewPanel *previewPanel;
@property (nonatomic) NSInteger previewIndex;
@property (nonatomic, copy) NSArray<MWPreviewItem *> *previewItems;
- (void)quickLookMessage:(NSDictionary *)message;
- (void)closeQuickLook;
- (void)toggleAudio:(MWEntry *)entry;
- (void)requestLocalPage;
- (void)previewImage:(NSImage *)image path:(NSString *)path;
- (void)notify:(NSString *)action message:(NSDictionary *)m value:(id)value;
- (void)selectWithModifiers:(NSEvent *)event row:(NSUInteger)row;
@end

@interface MWAudioBar : NSView
@property (nonatomic, weak) MWTranscript *owner;
@property (nonatomic, strong) MWEntry *entry;
@property (nonatomic, strong) NSButton *play, *speed;
@property (nonatomic) NSRect track;
- (void)update;
@end

@implementation MWAudioBar
- (BOOL)isFlipped { return YES; }
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _play = [NSButton buttonWithTitle:@"" target:self action:@selector(toggle:)];
        _play.bordered = NO;
        _play.frame = NSMakeRect(0, 4, 34, 34);
        [self addSubview:_play];
        _speed = [NSButton buttonWithTitle:@"1×" target:self action:@selector(speed:)];
        _speed.bordered = NO;
        _speed.toolTip = MWL(@"Playback speed");
        _speed.frame = NSMakeRect(frame.size.width - 37, 8, 39, 27);
        _speed.font = MWFont(12, NSFontWeightSemibold);
        [self addSubview:_speed];
        _track = NSMakeRect(42, 2, frame.size.width - 85, 24);
    }
    return self;
}
- (AVAudioPlayer *)player {
    return [_owner.audioMessage isEqual:_entry.message[@"id"]] ? _owner.audio : nil;
}
- (void)update {
    BOOL playing = self.player.playing;
    NSString *title = playing ? MWL(@"Pause") : MWL(@"Play audio");
    _play.image = [[NSImage imageWithSystemSymbolName:playing ? @"pause.circle.fill" : @"play.circle.fill" accessibilityDescription:title] imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:29 weight:NSFontWeightRegular]];
    _play.contentTintColor = _entry.colored ? NSColor.whiteColor : _owner.accent;
    _speed.contentTintColor = _entry.colored ? NSColor.whiteColor : NSColor.labelColor;
    _play.toolTip = title;
    AVAudioPlayer *player = self.player;
    _speed.title = [NSString stringWithFormat:@"%g×", player ? (player.enableRate ? player.rate : 1) : _owner.voiceSpeed];
    _speed.enabled = player.enableRate;
    self.needsDisplay = YES;
}
- (void)toggle:(id)sender { [_owner toggleAudio:_entry]; }
- (void)speed:(id)sender {
    AVAudioPlayer *p = self.player;
    if (!p.enableRate) return;
    _owner.voiceSpeed = p.rate < 1.5 ? 1.5 : p.rate < 2 ? 2 : 1;
    [_owner notify:@"voiceSpeed" message:_entry.message value:nil];
    [self update];
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    AVAudioPlayer *p = self.player;
    if (p && NSPointInRect(point, _track)) {
        p.currentTime = p.duration * (point.x - _track.origin.x) / _track.size.width;
        self.needsDisplay = YES;
    }
}
- (void)mouseDragged:(NSEvent *)event { [self mouseDown:event]; }
- (void)drawRect:(NSRect)dirty {
    AVAudioPlayer *p = self.player;
    NSArray *samples = _entry.message[@"content"][@"waveform"];
    NSInteger seconds = p ? p.duration : [_entry.message[@"content"][@"seconds"] integerValue];
    CGFloat progress = p.duration > 0 ? p.currentTime / p.duration : 0;
    NSInteger bars = (NSInteger)floor(_track.size.width/4);
    NSColor *played=_entry.colored ? NSColor.whiteColor : _owner.accent;
    NSColor *remaining=_entry.colored ? [NSColor.whiteColor colorWithAlphaComponent:.45] :
                                    [NSColor.labelColor colorWithAlphaComponent:.26];
    for (NSInteger i = 0; i < bars; ++i) {
        CGFloat amp = samples.count ? [samples[i*samples.count/bars] doubleValue] : 8;
        CGFloat h = 3 + MIN(19, amp * 0.24);
        NSRect bar = NSMakeRect(_track.origin.x + 4*i, NSMidY(_track) - h/2, 2.5, h);
        MWFill(bar, (CGFloat)i / bars < progress ? played : remaining, 1);
    }
    NSString *label = p ? [NSString stringWithFormat:@"%@ / %@", MWTimeInterval(p.currentTime), MWTimeInterval(seconds)] : MWTimeInterval(seconds);
    if (!p && !seconds && [_entry.message[@"apple"] boolValue])
        label=_entry.message[@"content"][@"name"] ?: MWL(@"Audio message");
    MWDraw(label, NSMakeRect(_track.origin.x, 28, _track.size.width, 16), MWFont(11, NSFontWeightMedium), _entry.colored ? NSColor.whiteColor : NSColor.secondaryLabelColor, NSTextAlignmentLeft);
}
@end

// Only photos intercept table clicks. Video controls and transfer buttons
// above a plain poster retain their own hit testing.
@interface MWPhoto : NSImageView
@property (nonatomic, weak) MWTranscript *owner;
@property (nonatomic, copy) NSString *path;
@property (nonatomic, copy) NSDictionary *previewMessage;
@end

@implementation MWPhoto
- (void)mouseDown:(NSEvent *)event {
    if (event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagShift)) {
        [self.superview mouseDown:event];
    } else if (_previewMessage) [_owner quickLookMessage:_previewMessage];
    else if (self.image) [_owner previewImage:self.image path:self.path];
}
@end

#pragma mark - Selectable cells

@class MWLinkPoster;
@interface MWBubbleCell : NSTableCellView
@property (nonatomic, strong) MWLinkPoster *linkPoster;
@property (nonatomic,weak) NSButton *transferButton;
- (void)updateTransfer;
@property (nonatomic, weak) MWTranscript *owner;
@property (nonatomic, strong) MWEntry *entry;
@property (nonatomic, strong) NSTextView *body;
@property (nonatomic, strong) NSButton *more;
@property (nonatomic, strong) MWAudioBar *audioBar;
@property (nonatomic, strong) AVPlayerView *movie;
@property (nonatomic, weak) NSImageView *poster;
@property (nonatomic, weak) NSButton *playButton;
- (void)updateStatus;
- (void)playVideo:(id)sender;
- (void)stopVideo;
@property (nonatomic, strong) AVPlayerLooper *looper;
@property (nonatomic, strong) NSTrackingArea *hover;
@property (nonatomic) BOOL selected, rangeHighlighted;
- (void)configure:(MWEntry *)entry;
- (NSMenu *)actions;
@end

// The upper part of the poster opens Quick Look. Leave the native AVKit
// transport strip uncovered so scrubbing, play and fullscreen still work.
@interface MWVideoPreviewButton : NSButton
@end
@implementation MWVideoPreviewButton
- (void)mouseDown:(NSEvent *)event {
    if (event.modifierFlags & (NSEventModifierFlagCommand|NSEventModifierFlagShift))
        [self.superview mouseDown:event];
    else [super mouseDown:event];
}
- (NSMenu *)menuForEvent:(NSEvent *)event { return [self.superview menuForEvent:event]; }
- (void)drawRect:(NSRect)dirty {
    NSRect badge=NSMakeRect(NSWidth(self.bounds)-36,self.isFlipped?8:NSHeight(self.bounds)-36,28,28);
    [[NSColor colorWithWhite:0 alpha:self.highlighted?.75:.48] setFill];
    [[NSBezierPath bezierPathWithOvalInRect:badge] fill];
    NSImage *eye=[[NSImage imageWithSystemSymbolName:@"eye" accessibilityDescription:nil]
        imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithHierarchicalColor:NSColor.whiteColor]];
    [eye drawInRect:NSInsetRect(badge,5,7) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver
           fraction:1 respectFlipped:YES hints:nil];
}
@end

@interface MWBodyView : NSTextView
@property (nonatomic, strong) NSTrackingArea *linkTracking;
- (void)trackLinksInText:(NSAttributedString *)text;
- (NSCursor *)textCursorAtPoint:(NSPoint)point;
@end

@implementation MWBodyView
- (void)trackLinksInText:(NSAttributedString *)text {
    __block BOOL hasLinks=NO;
    [text enumerateAttribute:NSLinkAttributeName inRange:NSMakeRange(0,text.length) options:NSAttributedStringEnumerationLongestEffectiveRangeNotRequired
        usingBlock:^(id url, NSRange range, BOOL *stop) { if (url) hasLinks=*stop=YES; }];
    if (hasLinks && !_linkTracking) {
        _linkTracking=[[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseMoved |
            NSTrackingCursorUpdate | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:self userInfo:nil];
        [self addTrackingArea:_linkTracking];
    } else if (!hasLinks && _linkTracking) {
        [self removeTrackingArea:_linkTracking];
        _linkTracking=nil;
    }
}
- (NSCursor *)textCursorAtPoint:(NSPoint)point {
    if (!self.string.length || !NSPointInRect(point,self.bounds)) return NSCursor.IBeamCursor;
    NSPoint origin=self.textContainerOrigin;
    NSPoint local=NSMakePoint(point.x-origin.x,point.y-origin.y);
    NSLayoutManager *layout=self.layoutManager;
    NSTextContainer *container=self.textContainer;
    NSUInteger glyph=[layout glyphIndexForPoint:local inTextContainer:container];
    // TextKit returns the nearest glyph even in the blank space at the
    // end of a wrapped line. Only the actual link glyph gets a hand.
    if (glyph>=layout.numberOfGlyphs) return NSCursor.IBeamCursor;
    NSUInteger index=[layout characterIndexForGlyphAtIndex:glyph];
    if (index<self.string.length && [self.textStorage attribute:NSLinkAttributeName atIndex:index effectiveRange:NULL] &&
        NSPointInRect(local,[layout boundingRectForGlyphRange:NSMakeRange(glyph,1) inTextContainer:container]))
        return NSCursor.pointingHandCursor;
    return NSCursor.IBeamCursor;
}
- (void)cursorUpdate:(NSEvent *)event {
    if (!_linkTracking) { [super cursorUpdate:event]; return; }
    [[self textCursorAtPoint:[self convertPoint:event.locationInWindow fromView:nil]] set];
}
- (void)mouseMoved:(NSEvent *)event {
    [super mouseMoved:event];
    if (_linkTracking) [self cursorUpdate:event];
}
- (NSMenu *)menuForEvent:(NSEvent *)event {
    if (self.selectedRange.length) return [super menuForEvent:event];
    return [(MWBubbleCell *)self.superview actions];
}
- (void)mouseDown:(NSEvent *)event {
    MWBubbleCell *cell = (MWBubbleCell *)self.superview;
    BOOL extendText = self.window.firstResponder == self && !cell.owner.table.numberOfSelectedRows;
    if ((event.modifierFlags & NSEventModifierFlagCommand) || (!extendText && (event.modifierFlags & NSEventModifierFlagShift))) {
        NSInteger row = [cell.owner.table rowForView:cell];
        if (row >= 0) [cell.owner selectWithModifiers:event row:row];
    } else {
        [cell.owner clearRanges];
        [cell.owner.table deselectAll:nil];
        if (![cell.owner trackSelectionFrom:self event:event]) [super mouseDown:event];
    }
}
- (void)copy:(id)sender {
    MWTranscript *owner=[(MWBubbleCell *)self.superview owner];
    if (owner.table.numberOfSelectedRows>1 || !self.selectedRange.length) [owner copy:sender];
    else [super copy:sender];
}
@end

@interface MWTranscriptRow : NSTableRowView
@end

@implementation MWTranscriptRow
- (void)setSelected:(BOOL)selected {
    [super setSelected:selected];
    if (!self.numberOfColumns) return;
    MWBubbleCell *cell = [self viewAtColumn:0];
    cell.selected = selected;
    cell.needsDisplay = YES;
}
- (void)drawSelectionInRect:(NSRect)dirty {}
@end

@interface MWChoice : NSButton
@property (nonatomic, strong) NSDictionary *item;
@end
@implementation MWChoice
@end

static void MWCopyText(NSString *string) {
    if (!string.length) return;
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard setString:string forType:NSPasteboardTypeString];
}

static NSURL *MWWebURL(NSString *string) {
    if (![string isKindOfClass:NSString.class] || !string.length) return nil;
    NSURL *url = [NSURL URLWithString:string];
    return url.host.length && [@[@"http", @"https"] containsObject:url.scheme.lowercaseString] ? url : nil;
}
static void MWOpenWeb(NSString *string) {
    NSURL *url=MWWebURL(string);
    if (url) [NSWorkspace.sharedWorkspace openURL:url];
}

static NSMenuItem *MWMenuAction(NSMenu *menu, NSString *title, NSString *symbol, NSString *action, id value, MWBubbleCell *target) {
    NSMenuItem *item = [menu addItemWithTitle:title action:@selector(choose:) keyEquivalent:@""];
    item.target = target;
    item.representedObject = @{@"action":action, @"value":value ?: NSNull.null, @"message":[target entry].message};
    if (symbol) item.image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:title];
    return item;
}

// ImageIO fills this view asynchronously. Keep the Play glyph visible if
// WhatsApp supplied no picture or the JPEG could not be decoded.
@interface MWLinkPoster : NSImageView
@property BOOL reel;
@end
@implementation MWLinkPoster
- (NSView *)hitTest:(NSPoint)point { return nil; }
- (void)drawRect:(NSRect)dirty {
    NSRect r=self.bounds;
    [NSGraphicsContext saveGraphicsState];
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:6 yRadius:6] addClip];
    NSSize size=self.image.size;
    if (size.width>0 && size.height>0) {
        CGFloat scale=MAX(NSWidth(r)/size.width,NSHeight(r)/size.height);
        CGFloat w=size.width*scale,h=size.height*scale;
        [self.image drawInRect:NSMakeRect(NSMidX(r)-w/2,NSMidY(r)-h/2,w,h) fromRect:NSZeroRect
            operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
    } else if (_reel) {
        NSGradient *gradient=[[NSGradient alloc] initWithColors:@[
            [NSColor colorWithSRGBRed:1 green:.57 blue:.20 alpha:1],
            [NSColor colorWithSRGBRed:.84 green:.13 blue:.40 alpha:1],
            [NSColor colorWithSRGBRed:.38 green:.18 blue:.78 alpha:1]]];
        [gradient drawInRect:r angle:55];
    }
    if (_reel) {
        CGFloat x=NSMidX(r),y=NSMidY(r);
        [[NSColor colorWithWhite:0 alpha:.48] setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x-18,y-18,36,36)] fill];
        NSBezierPath *triangle=[NSBezierPath bezierPath];
        [triangle moveToPoint:NSMakePoint(x-5,y-8)];
        [triangle lineToPoint:NSMakePoint(x+8,y)];
        [triangle lineToPoint:NSMakePoint(x-5,y+8)];
        [triangle closePath];
        [NSColor.whiteColor setFill];
        [triangle fill];
    }
    [NSGraphicsContext restoreGraphicsState];
}
@end

@implementation MWBubbleCell {
    // These views and backing layers are expensive to create during a
    // fling. Allocate each at most once per recycled cell. Only _poster,
    // _playButton and _transferButton refer to the currently bound media.
    MWPhoto *_photoView;
    NSImageView *_posterView;
    NSButton *_videoButton, *_fileButton;
    MWVideoPreviewButton *_quickLookButton;
    NSButton *_reelButton;
    BOOL _hasPlaybackOverlay;
}
- (BOOL)isFlipped { return YES; }
- (void)resetCursorRects {
    [super resetCursorRects];
    if (NSIsEmptyRect(_entry.preview) || _entry.reelHeight || !MWWebURL(_entry.linkPreview[@"url"])) return;
    NSRect rect=NSIntersectionRect(_entry.preview,self.visibleRect);
    if (!NSIsEmptyRect(rect)) [self addCursorRect:rect cursor:NSCursor.pointingHandCursor];
}
- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    // Repaint the bubble and its dynamic text colors without replacing the
    // text view, disturbing selection, or restarting inline media.
    self.needsDisplay=YES;
    _body.needsDisplay=YES;
}
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _body = [[MWBodyView alloc] initWithFrame:NSZeroRect];
        _body.editable = NO;
        _body.selectable = YES;
        _body.drawsBackground = NO;
        _body.textContainerInset = NSZeroSize;
        _body.textContainer.lineFragmentPadding = 0;
        _body.textContainer.widthTracksTextView = YES;
        _body.horizontallyResizable = NO;
        _body.verticallyResizable = NO;
        // Recycled views discard text as soon as a row leaves the screen.
        // Let drawing and hit testing lay out the part they actually use.
        _body.layoutManager.backgroundLayoutEnabled = NO;
        _body.usesFontPanel = NO;
        _body.usesRuler = NO;
        _body.automaticLinkDetectionEnabled = NO;
        _body.allowsUndo = NO;
        _body.selectedTextAttributes=@{NSForegroundColorAttributeName:NSColor.selectedTextColor,
            NSBackgroundColorAttributeName:NSColor.selectedTextBackgroundColor};
        [self addSubview:_body];
        _more = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"ellipsis.circle" accessibilityDescription:MWL(@"Message actions")] target:self action:@selector(more:)];
        _more.bordered = NO;
        _more.toolTip = MWL(@"Message actions");
        _more.contentTintColor = NSColor.secondaryLabelColor;
        _more.hidden = YES;
        [self addSubview:_more];
    }
    return self;
}
- (void)releaseMovie {
    [_looper disableLooping];
    _looper = nil;
    _movie.player = nil;
    [_movie removeFromSuperview];
    _movie = nil;
    _playButton.hidden=NO;
}
- (void)stopVideo {
    [_movie.player pause];
    // Release the URL on lock and when the row disappears. A later Play
    // must validate the original again, even in a reused transcript.
    if (_movie && [_entry.message[@"apple"] boolValue]) [self releaseMovie];
}
- (void)resetMedia {
    if (!_entry) return;
    if (_linkPoster) {
        [_owner.thumbnails detach:_linkPoster];
        [_linkPoster removeFromSuperview];
        _linkPoster=nil;
    }
    [_reelButton removeFromSuperview];
    _reelButton=nil;
    if (_owner.reelPlayer.superview==self) {
        [_owner.reelPlayer removeFromSuperview];
        [_owner checkReelVisibility];
    }
    if (_movie) {
        [_movie.player pause];
        [self releaseMovie];
    }
    if (_poster) {
        [_owner.thumbnails detach:_poster];
        // Drop sticker decoders, GIF hover callbacks and any item-specific
        // state before a poster can be rebound to another message.
        if (_hasPlaybackOverlay) {
            MWAnimatedFollowHover(_poster,nil);
            _hasPlaybackOverlay=NO;
        }
        _poster.hidden=YES;
        _poster.image=nil;
        _poster.toolTip=nil;
        if (_poster==_photoView) {
            _photoView.path=nil;
            _photoView.previewMessage=nil;
        }
    }
    if (_playButton) {
        _playButton.hidden=YES;
        _quickLookButton.hidden=YES;
    }
    if (_fileButton && !_fileButton.hidden) {
        _fileButton.hidden=YES;
        _fileButton.title=@"";
        _fileButton.toolTip=nil;
        _fileButton.accessibilityHelp=nil;
    }
    _playButton=nil;
    _poster=nil;
    _transferButton=nil;
    [_audioBar removeFromSuperview];
    _audioBar = nil;
    if (_entry.options.size.height || _entry.extraAction) {
        for (NSView *v in self.subviews.copy) {
            if (v!=_body && v!=_more && v!=_photoView && v!=_posterView &&
                v!=_videoButton && v!=_quickLookButton && v!=_fileButton) [v removeFromSuperview];
        }
    }
}
- (void)prepareForReuse {
    [super prepareForReuse];
    [self resetMedia];
    _more.hidden = YES;
    _entry = nil;
}
- (void)updateTrackingAreas {
    if (_hover) { [super updateTrackingAreas]; return; }
    _hover = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:self userInfo:nil];
    [self addTrackingArea:_hover];
    [super updateTrackingAreas];
}
- (void)mouseEntered:(NSEvent *)event { _more.hidden = _entry.system; }
- (void)mouseExited:(NSEvent *)event { _more.hidden = YES; }
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    if (event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagShift)) {
        NSInteger row = [_owner.table rowForView:self];
        if (row >= 0) [_owner selectWithModifiers:event row:row];
    } else if (NSPointInRect(p, _entry.quote)) {
        NSDictionary *q = _entry.message[@"quoted"];
        if (_entry.message[@"linkedChat"]) {
            if (!q[@"chat"] || [q[@"chat"] isEqual:_entry.message[@"chat"]]) {
                NSString *mid=[NSString stringWithFormat:@"linked:%@:%@",_entry.message[@"linkedChat"],q[@"id"]];
                if (_owner.indices[mid]) [_owner jumpToMessage:mid];
            }
            return;
        }
        if ((!q[@"chat"] || [q[@"chat"] isEqual:_entry.message[@"chat"]]) && _owner.indices[q[@"id"] ?: @""]) [_owner jumpToMessage:q[@"id"]];
        else [_owner notify:@"quote" message:_entry.message value:q];
    } else if (NSPointInRect(p, _entry.preview)) {
        if (_entry.reelURL) [self playReel:nil];
        else MWOpenWeb(_entry.linkPreview[@"url"]);
    }
    else if (NSPointInRect(p, _entry.reactionRect)) [self more:nil];
    else [super mouseDown:event];
}
- (NSMenu *)menuForEvent:(NSEvent *)event { return [self actions]; }
- (void)more:(id)sender {
    [[self actions] popUpMenuPositioningItem:nil atLocation:NSMakePoint(NSMinX(_more.frame), NSMaxY(_more.frame)) inView:self];
}
- (NSMenu *)actions {
    NSDictionary *m = _entry.message, *c = m[@"content"];
    BOOL local = m[@"linkedChat"] || [m[@"apple"] boolValue] || [m[@"id"] hasPrefix:@"zapfast-call-"] || _entry.system;
    BOOL sent = ![m[@"status"] isEqual:@"failed"] && ![m[@"status"] isEqual:@"pending"];
    BOOL normal = !local && sent && ![c[@"kind"] isEqual:@"revoked"];
    NSMenu *menu = [NSMenu new];
    if (normal) {
        MWMenuAction(menu, MWL(@"Reply"), @"arrowshape.turn.up.left", @"reply", nil, self);
        NSMenuItem *react = MWMenuAction(menu, MWL(@"React"), @"face.smiling", @"react", nil, self);
        NSMenu *choices = [[NSMenu alloc] initWithTitle:MWL(@"Reactions")];
        NSString *mine;
        for (NSDictionary *r in m[@"reactions"]) if ([r[@"from_me"] boolValue]) mine = r[@"emoji"];
        for (NSString *emoji in @[@"👍", @"❤️", @"😂", @"😮", @"😢", @"🙏", @"🔥", @"🎉", @"👀", @"✅"]) {
            NSMenuItem *item = MWMenuAction(choices, emoji, nil, @"react", [mine isEqual:emoji] ? @"" : emoji, self);
            if ([mine isEqual:emoji]) item.state = NSControlStateValueOn;
        }
        MWMenuAction(choices, MWL(@"Other Emoji…"), @"face.smiling", @"customEmoji", nil, self);
        if (mine.length) MWMenuAction(choices, MWL(@"Remove Reaction"), @"minus.circle", @"react", @"", self);
        react.submenu = choices;
        NSMutableArray *forward=[NSMutableArray array];
        if (_selected && _owner.table.numberOfSelectedRows>1) {
            [_owner.table.selectedRowIndexes enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) {
                if (i>=self.owner.entries.count) return;
                MWEntry *entry=self.owner.entries[i];
                NSDictionary *message=entry.message;
                if (!message[@"linkedChat"] && ![message[@"apple"] boolValue] && !entry.system && ![message[@"content"][@"kind"] isEqual:@"revoked"] &&
                    ![message[@"status"] isEqual:@"failed"] && ![message[@"status"] isEqual:@"pending"] &&
                    ![message[@"id"] hasPrefix:@"zapfast-call-"] && message[@"id"]) [forward addObject:message[@"id"]];
            }];
        }
        NSString *forwardTitle=forward.count>1?[NSString stringWithFormat:@"Forward %lu Messages…",(unsigned long)forward.count]:MWL(@"Forward…");
        MWMenuAction(menu,forwardTitle,@"arrowshape.turn.up.right",@"forward",forward.count>1?[forward copy]:nil,self);
        if (_entry.own && [c[@"kind"] isEqual:@"text"]) MWMenuAction(menu, MWL(@"Edit"), @"pencil", @"edit", nil, self);
        [menu addItem:NSMenuItem.separatorItem];
    }
    if (_owner.table.numberOfSelectedRows > 1 && _selected) {
        MWMenuAction(menu, MWL(@"Copy Selected Messages"), @"doc.on.doc", @"copySelection", nil, self);
        MWMenuAction(menu, MWL(@"Copy This Message"), @"doc.on.doc", @"copy", nil, self);
    } else MWMenuAction(menu, MWL(@"Copy"), @"doc.on.doc", @"copy", nil, self);
    if (MWLocalVoiceResult(m)) {
        if (![m[@"voiceWhisper"] boolValue])
            MWMenuAction(menu, MWL(@"Transcribe with Whisper"), @"waveform", @"voiceEngine", @YES, self);
        else if (@available(macOS 26.0,*))
            MWMenuAction(menu, MWL(@"Transcribe with Apple"), @"waveform", @"voiceEngine", @NO, self);
        MWMenuAction(menu, MWL(@"Transcribe in Another Language…"), @"globe", @"voiceLanguage", nil, self);
    }
    if (m[@"linkedChat"] || [m[@"apple"] boolValue]) {
        if (MWPreviewPath(m)) MWMenuAction(menu, MWL(@"Quick Look"), @"eye", @"quickLook", nil, self);
        if (_entry.extraAction && (!m[@"linkedChat"] || [_entry.extraAction isEqual:@"checkBackup"]))
            MWMenuAction(menu, _entry.extraTitle, nil, _entry.extraAction, nil, self);
        return menu;
    }
    if (c[@"media"]) {
        BOOL available = [c[@"media"][@"path"] length] > 0;
        if (MWPreviewPath(m)) MWMenuAction(menu, MWL(@"Quick Look"), @"eye", @"quickLook", nil, self);
        MWMenuAction(menu, available ? MWL(@"Save As…") : MWL(@"Download"), @"square.and.arrow.down", available ? @"save" : @"download", nil, self);
        if (!available) MWMenuAction(menu, MWL(@"Download and Save As…"), @"square.and.arrow.down", @"save", nil, self);
        if (available) MWMenuAction(menu, MWL(@"Download Again"), @"arrow.clockwise", @"download", nil, self);
        if (available) MWMenuAction(menu, MWL(@"Show in Finder"), @"folder", @"finder", nil, self);
        if ([c[@"kind"] isEqual:@"sticker"] && ![[[c[@"media"][@"path"] pathExtension] lowercaseString] isEqual:@"was"]) MWMenuAction(menu, MWL(@"Save Sticker"), @"plus.square", @"sticker", nil, self);
    }
    if (_entry.extraAction && ![c[@"state"][@"refreshing"] boolValue])
        MWMenuAction(menu, _entry.extraTitle, nil, _entry.extraAction, nil, self);
    if (normal) {
        BOOL star = [m[@"starred"] boolValue], pinned = [m[@"pinned"] boolValue];
        MWMenuAction(menu, star ? MWL(@"Unstar") : MWL(@"Star"), star ? @"star.slash" : @"star", @"star", star ? @NO : @YES, self);
        MWMenuAction(menu, pinned ? MWL(@"Unpin") : MWL(@"Pin"), pinned ? @"pin.slash" : @"pin", @"pin", pinned ? @NO : @YES, self);
    }
    MWMenuAction(menu, MWL(@"Message Info"), @"info.circle", @"info", nil, self);
    if (!local) {
        [menu addItem:NSMenuItem.separatorItem];
        MWMenuAction(menu, MWL(@"Delete for Me…"), @"trash", @"delete", nil, self);
        if (_entry.own && normal) MWMenuAction(menu, MWL(@"Delete for Everyone…"), @"trash.slash", @"revoke", nil, self);
    }
    return menu;
}
- (void)choose:(NSMenuItem *)sender {
    NSDictionary *choice = sender.representedObject;
    NSString *action = choice[@"action"];
    id value = choice[@"value"];
    NSDictionary *original = choice[@"message"];
    if (![_entry.message[@"id"] isEqual:original[@"id"]] || ![_entry.message[@"chat"] isEqual:original[@"chat"]]) return;
    if ([action isEqual:@"customEmoji"]) {
        NSAlert *alert = [NSAlert new];
        alert.messageText = MWL(@"React with an emoji");
        alert.informativeText = MWL(@"Type a single emoji or press Control–Command–Space to open the emoji picker.");
        NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0,0,260,36)];
        field.alignment = NSTextAlignmentCenter;
        field.font = [NSFont systemFontOfSize:22];
        alert.accessoryView = field;
        alert.window.initialFirstResponder = field;
        [alert addButtonWithTitle:MWL(@"React")];
        [alert addButtonWithTitle:MWL(@"Cancel")];
        if (alert.runModal != NSAlertFirstButtonReturn) return;
        NSString *symbol = [field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (symbol.length && symbol.length <= 32 && [symbol rangeOfComposedCharacterSequenceAtIndex:0].length == symbol.length)
            [_owner notify:@"react" message:original value:symbol];
        else NSBeep();
    }
    else if ([action isEqual:@"copySelection"]) [_owner copy:nil];
    else if ([action isEqual:@"copy"]) MWCopyText(MWPlainBody(_entry.message,_owner.resolveName));
    else if ([action isEqual:_entry.extraAction]) [self extraAction:nil];
    else if ([action isEqual:@"finder"]) [self reveal:nil];
    else if ([action isEqual:@"quickLook"]) [self quickLook:nil];
    else [_owner notify:action message:_entry.message value:value == NSNull.null ? nil : value];
}
- (void)quickLook:(id)sender { [_owner quickLookMessage:_entry.message]; }
- (void)reveal:(id)sender {
    NSString *path = _entry.message[@"content"][@"media"][@"path"];
    if (path.isAbsolutePath) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:path]]];
}
- (void)extraAction:(id)sender {
    if ([_entry.message[@"apple"] boolValue]) {
        NSURL *url=MWMapsURL(_entry.message[@"content"]);
        if (url && [_entry.extraAction isEqual:@"openMaps"]) [NSWorkspace.sharedWorkspace openURL:url];
        else if ([_entry.extraAction isEqual:@"openMessages"]) MWOpenMessages(_entry.message);
        return;
    }
    [_owner notify:_entry.extraAction message:_entry.message value:nil];
}
- (void)download:(id)sender { [_owner notify:@"download" message:_entry.message value:nil]; }

- (void)updateTransfer {
    NSButton *button=self.transferButton;
    if (!button) return;
    id state=_owner.transfers[_entry.message[@"id"]];
    if ([state isKindOfClass:NSNumber.class]) {
        NSInteger percent=MAX(0,MIN(100,[state integerValue]));
        button.title=percent ? [NSString stringWithFormat:@"%@  ·  %ld%%",MWL(@"Downloading"),percent] : MWL(@"Downloading…");
        button.image=[NSImage imageWithSystemSymbolName:@"arrow.down.circle.dotted" accessibilityDescription:nil];
        button.enabled=NO;
        button.toolTip=button.title;
    } else if ([state isKindOfClass:NSString.class]) {
        button.enabled=YES;
        button.title=[NSString stringWithFormat:@"%@  ·  %@", MWL(@"Retry"), MWL([_entry.message[@"content"][@"kind"] capitalizedString])];
        button.toolTip=state;
        button.accessibilityHelp=state;
        button.image=[NSImage imageWithSystemSymbolName:@"arrow.clockwise" accessibilityDescription:MWL(@"Retry")];
    }
}
- (void)addPoster:(NSRect)frame round:(BOOL)round {
    if (!_posterView) {
        _posterView=[[NSImageView alloc] initWithFrame:frame];
        _posterView.imageScaling=NSImageScaleProportionallyUpOrDown;
        _posterView.wantsLayer=YES;
        _posterView.layer.backgroundColor=[NSColor colorWithWhite:.25 alpha:.32].CGColor;
        _posterView.layer.masksToBounds=YES;
        // A recycled file button can already be in the view hierarchy.
        [self addSubview:_posterView positioned:NSWindowBelow relativeTo:nil];
    }
    _posterView.frame=frame;
    _posterView.layer.cornerRadius=round ? NSHeight(frame)/2 : 7;
    _posterView.hidden=NO;
    _poster=_posterView;
    [_owner.thumbnails load:_entry.message into:_posterView];
}
// A row can cross the screen in milliseconds. AVKit and the playback
// pipeline are only needed after Play or a looping GIF hover.
- (void)playVideo:(id)sender {
    NSDictionary *c=_entry.message[@"content"];
    NSString *path=c[@"media"][@"path"];
    if (!path.isAbsolutePath || ![c[@"kind"] isEqual:@"video"] || !_poster) return;
    if ([_entry.message[@"apple"] boolValue] && !MWAppleAttachmentIsCurrent(c)) {
        MWAttachmentUnavailable(self.window,_entry.message);
        return;
    }
    if (![c[@"gif"] boolValue]) [_owner closeReel];
    if (_movie) { [_movie.player play]; return; }
    BOOL round=[c[@"note"] boolValue];
    _movie=[[AVPlayerView alloc] initWithFrame:_entry.media];
    _movie.videoGravity=AVLayerVideoGravityResizeAspect;
    _movie.wantsLayer=YES;
    _movie.layer.cornerRadius=round ? NSHeight(_entry.media)/2 : 7;
    _movie.layer.masksToBounds=YES;
    _movie.controlsStyle=round ? AVPlayerViewControlsStyleMinimal : AVPlayerViewControlsStyleInline;
    _movie.showsFullScreenToggleButton=!round;
    AVURLAsset *asset=[AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:path]
        options:@{AVURLAssetReferenceRestrictionsKey:@(AVAssetReferenceRestrictionForbidAll),
                  AVURLAssetShouldSupportAliasDataReferencesKey:@NO}];
    AVPlayerItem *item=[AVPlayerItem playerItemWithAsset:asset];
    if ([c[@"gif"] boolValue]) {
        AVQueuePlayer *player=[AVQueuePlayer new];
        player.muted=YES;
        _looper=[AVPlayerLooper playerLooperWithPlayer:player templateItem:item];
        _movie.player=player;
    } else _movie.player=[AVPlayer playerWithPlayerItem:item];
    // Leave the Quick Look overlay above AVKit's picture and its native
    // transport strip unobstructed. Keep the hover tracker on the poster.
    [self addSubview:_movie positioned:NSWindowAbove relativeTo:_poster];
    _playButton.hidden=YES;
    [_movie.player play];
}
- (void)installMedia:(NSDictionary *)c {
    NSString *kind = c[@"kind"], *path = c[@"media"][@"path"];
    NSRect frame = _entry.media;
    BOOL apple=[_entry.message[@"apple"] boolValue];
    if (apple && !MWPreviewPath(_entry.message)) return;
    if (!path.isAbsolutePath || [kind isEqual:@"document"]) {
        NSString *name = c[@"file_name"] ?: c[@"name"] ?: ([c[@"voice_note"] boolValue] ? MWL(@"Voice message") : MWL([kind capitalizedString]));
        NSString *label=name;
        if (!path.isAbsolutePath) {
            NSString *size=[NSByteCountFormatter stringFromByteCount:[c[@"media"][@"size"] longLongValue] countStyle:NSByteCountFormatterCountStyleFile];
            label=[NSString stringWithFormat:@"%@ %@  ·  %@", MWL(@"Download"), name, size];
        }
        if (!_fileButton) {
            _fileButton=[NSButton buttonWithTitle:@"" target:self action:@selector(download:)];
            _fileButton.bezelStyle=NSBezelStyleFlexiblePush;
            _fileButton.imagePosition=NSImageLeft;
            _fileButton.cell.wraps=NO;
            _fileButton.lineBreakMode=NSLineBreakByTruncatingMiddle;
            [self addSubview:_fileButton];
        }
        NSButton *button=_fileButton;
        button.enabled=YES;
        button.title=label;
        button.image=[NSImage imageWithSystemSymbolName:path.isAbsolutePath ? @"doc" : @"arrow.down.circle" accessibilityDescription:nil];
        button.action=path.isAbsolutePath ? @selector(reveal:) : @selector(download:);
        if (MWPreviewPath(_entry.message)) button.action=@selector(quickLook:);
        if (!path.isAbsolutePath && frame.size.height>60 && [_entry.message[@"poster"] length]) {
            [self addPoster:frame round:[c[@"note"] boolValue]];
            frame.origin.y=NSMaxY(frame)-36; frame.size.height=36;
        }
        button.frame = frame;
        button.toolTip = path.isAbsolutePath ? MWL(@"Quick Look") : label;
        if (!path.isAbsolutePath) {
            self.transferButton=button;
            [self updateTransfer];
        }
        button.hidden=NO;
    } else if ([kind isEqual:@"audio"]) {
        _audioBar = [[MWAudioBar alloc] initWithFrame:frame];
        _audioBar.owner = _owner;
        _audioBar.entry = _entry;
        [_audioBar update];
        [self addSubview:_audioBar];
    } else if ([kind isEqual:@"video"]) {
        BOOL round=[c[@"note"] boolValue];
        [self addPoster:frame round:round];
        if (!_videoButton) {
            _videoButton=[NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"play.circle.fill"
                accessibilityDescription:MWL(@"Play")] target:self action:@selector(playVideo:)];
            _videoButton.bordered=NO;
            _videoButton.imageScaling=NSImageScaleProportionallyUpOrDown;
            _videoButton.contentTintColor=NSColor.whiteColor;
            _videoButton.wantsLayer=YES;
            _videoButton.layer.backgroundColor=[NSColor colorWithWhite:0 alpha:.52].CGColor;
            _videoButton.layer.cornerRadius=18;
            [self addSubview:_videoButton];
        }
        NSButton *play=_videoButton;
        play.frame=round ? NSMakeRect(NSMidX(frame)-18,NSMidY(frame)-18,36,36) :
            NSMakeRect(NSMinX(frame)+7,NSMaxY(frame)-42,36,36);
        play.toolTip=play.accessibilityLabel=MWL(@"Play");
        _playButton=play;
        play.hidden=NO;
        if ([c[@"gif"] boolValue]) {
            __weak MWBubbleCell *weakCell=self;
            __weak NSImageView *original=_poster;
            _hasPlaybackOverlay=YES;
            MWAnimatedFollowHover(_poster, ^(BOOL playing) {
                MWBubbleCell *cell=weakCell;
                if (!original || cell.poster!=original) return;
                if (playing) [cell playVideo:nil];
                else { [cell.movie.player pause]; [cell.movie.player seekToTime:kCMTimeZero]; }
            });
        }
        if (!round && MWPreviewPath(_entry.message)) {
            NSRect target=frame;
            target.size.height-=MIN(52,floor(NSHeight(frame)*.5));
            if (!_quickLookButton) {
                _quickLookButton=[[MWVideoPreviewButton alloc] initWithFrame:target];
                _quickLookButton.bordered=NO; _quickLookButton.title=@"";
                _quickLookButton.target=self; _quickLookButton.action=@selector(quickLook:);
                [self addSubview:_quickLookButton];
            }
            _quickLookButton.frame=target;
            _quickLookButton.toolTip=_quickLookButton.accessibilityLabel=MWL(@"Quick Look");
            _quickLookButton.hidden=NO;
        }
    } else {
        if (!_photoView) {
            _photoView=[[MWPhoto alloc] initWithFrame:frame];
            _photoView.imageScaling=NSImageScaleProportionallyUpOrDown;
            _photoView.wantsLayer=YES;
            _photoView.layer.cornerRadius=7;
            _photoView.layer.masksToBounds=YES;
            [self addSubview:_photoView];
        }
        MWPhoto *picture=_photoView;
        picture.frame=frame;
        picture.animates = !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
        picture.owner = _owner;
        picture.previewMessage=MWPreviewPath(_entry.message) ? _entry.message : nil;
        BOOL preview=[c[@"media"][@"applePreview"] boolValue];
        picture.path=preview ? nil : path;
        _poster=picture;
        BOOL still=preview && [c[@"media"][@"appleVideoPoster"] boolValue];
        picture.toolTip=still ? MWL(@"Original video unavailable on this Mac. Click to enlarge the still.") :
            preview ? MWL(@"Full-size photo unavailable on this Mac. Click to enlarge the preview.") : MWL(@"Click for a larger preview");
        picture.accessibilityLabel=still ? MWL(@"Video still") : preview ? MWL(@"Photo preview") : [kind capitalizedString];
        picture.hidden=NO;
        _hasPlaybackOverlay=!apple && MWAnimatedAttach(picture,path,NO);
        if (!_hasPlaybackOverlay) [_owner.thumbnails load:_entry.message into:picture];
    }
}
- (void)installChoices:(NSDictionary *)c {
    NSArray *options = c[@"options"] ?: c[@"card"][@"buttons"];
    NSDictionary *state = c[@"state"];
    NSArray *votes = state[@"counts"];
    for (NSUInteger i = 0; i < MIN(12UL, options.count); ++i) {
        MWChoice *button = [[MWChoice alloc] initWithFrame:NSMakeRect(_entry.options.origin.x, _entry.options.origin.y + 31*i, _entry.options.size.width, 29)];
        button.tag = i;
        button.target = self;
        button.bordered = NO;
        button.font = MWFont(13.5, NSFontWeightMedium);
        button.lineBreakMode = NSLineBreakByTruncatingTail;
        button.contentTintColor = _entry.colored ? NSColor.whiteColor : _owner.accent;
        if (c[@"options"]) {
            BOOL chosen = [state[@"selected"] containsObject:@(i)];
            NSInteger count = i < votes.count ? [votes[i] integerValue] : 0;
            button.title = [NSString stringWithFormat:@"  %@    ·    %ld", options[i], count];
            button.image = [NSImage imageWithSystemSymbolName:chosen ? @"checkmark.circle.fill" : @"circle" accessibilityDescription:chosen ? MWL(@"Selected") : MWL(@"Not selected")];
            button.imagePosition = NSImageLeft;
            button.alignment = NSTextAlignmentLeft;
            button.toolTip = options[i];
            button.enabled = [state[@"can_vote"] boolValue];
            button.action = @selector(vote:);
        } else {
            NSDictionary *item = options[i];
            button.item = item;
            button.title = item[@"label"] ?: MWL(@"Option");
            button.toolTip = item[@"url"] ?: button.title;
            button.enabled = item[@"url"] || (item[@"action"] && ![item[@"action"] isEqual:@"Unavailable"]);
            button.action = @selector(interact:);
        }
        [self addSubview:button];
    }
}
- (void)vote:(MWChoice *)sender {
    NSDictionary *state = _entry.message[@"content"][@"state"];
    NSMutableArray *selection = [state[@"selected"] mutableCopy] ?: [NSMutableArray array];
    NSNumber *vote = @(sender.tag);
    if ([selection containsObject:vote]) [selection removeObject:vote];
    else {
        if ([state[@"selectable"] integerValue] == 1) [selection removeAllObjects];
        [selection addObject:vote];
    }
    [_owner notify:@"vote" message:_entry.message value:selection];
}
- (void)interact:(MWChoice *)sender {
    id action = sender.item[@"action"];
    if (sender.item[@"url"]) MWOpenWeb(sender.item[@"url"]);
    else if ([action isEqual:@"Reply"]) [_owner notify:@"interactive" message:_entry.message value:@{@"button":@(sender.tag)}];
    else if ([action isKindOfClass:NSDictionary.class]) {
        if (action[@"Copy"]) MWCopyText(action[@"Copy"]);
        else if (action[@"Select"]) {
            NSMenu *menu = [NSMenu new];
            NSUInteger index = 0;
            for (NSDictionary *option in action[@"Select"]) {
                MWMenuAction(menu, option[@"title"] ?: MWL(@"Choice"), nil, @"interactive", @{@"button":@(sender.tag), @"choice":@(index++)}, self);
            }
            [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSMaxY(sender.bounds)) inView:sender];
        }
    }
}
- (void)playReel:(id)sender {
    if (_entry.reelURL && !_entry.reelHeight) [_owner playReel:_entry];
}
- (void)installLinkPreview {
    NSRect r=_entry.preview;
    if (_entry.reelHeight && _entry==_owner.reelEntry) {
        _owner.reelPlayer.frame=r;
        [self addSubview:_owner.reelPlayer];
        return;
    }
    if (!_entry.hasLinkPoster && !_entry.reelURL) return;
    CGFloat w=MIN(88,MIN(NSHeight(r)-8,floor(NSWidth(r)*.38)));
    _linkPoster=[[MWLinkPoster alloc] initWithFrame:NSMakeRect(NSMinX(r)+4,NSMinY(r)+4,w,NSHeight(r)-8)];
    _linkPoster.reel=(_entry.reelURL!=nil);
    _linkPoster.accessibilityElement=NO;
    [self addSubview:_linkPoster];
    if (_entry.hasLinkPoster) [_owner.thumbnails load:_entry.message into:_linkPoster];
    if (_entry.reelURL) {
        _reelButton=[NSButton buttonWithTitle:@"" target:self action:@selector(playReel:)];
        _reelButton.bordered=NO;
        _reelButton.frame=r;
        _reelButton.accessibilityLabel=MWL(@"Play Instagram Reel");
        _reelButton.toolTip=MWL(@"Load and play this Reel from Instagram");
        [self addSubview:_reelButton];
    }
}
- (void)configure:(MWEntry *)entry {
    [self resetMedia];
    BOOL previewChanged=!NSIsEmptyRect(_entry.preview) || !NSIsEmptyRect(entry.preview);
    _entry = entry;
    if (previewChanged) [self.window invalidateCursorRectsForView:self];
    NSDictionary *m = entry.message, *c = m[@"content"];
    BOOL hasText = entry.body.length && !entry.system;
    _body.hidden = !hasText;
    if (!hasText) [(MWBodyView *)_body trackLinksInText:nil];
    if (hasText) {
        [entry prepareLinks:_owner.accent];
        _body.frame = entry.text;
        NSColor *link=entry.colored ? NSColor.whiteColor : _owner.accent;
        // Replacing AppKit's link styling also replaces its default cursor.
        if (![_body.linkTextAttributes[NSForegroundColorAttributeName] isEqual:link] ||
            _body.linkTextAttributes[NSCursorAttributeName]!=NSCursor.pointingHandCursor)
            _body.linkTextAttributes = @{NSForegroundColorAttributeName:link, NSUnderlineStyleAttributeName:@1,
                                         NSCursorAttributeName:NSCursor.pointingHandCursor};
        [_body.textStorage setAttributedString:entry.body];
        [(MWBodyView *)_body trackLinksInText:entry.body];
        _body.selectedRange = NSMakeRange(0,0);
    }
    _more.frame = NSMakeRect(entry.own ? NSMinX(entry.bubble)-28 : NSMaxX(entry.bubble)+2, NSMinY(entry.bubble)+4, 26, 26);
    if (c[@"media"]) [self installMedia:c];
    if (entry.linkPreview) [self installLinkPreview];
    if (entry.options.size.height) [self installChoices:c];
    if (entry.extraAction) {
        NSButton *extra = [NSButton buttonWithTitle:entry.extraTitle target:self action:@selector(extraAction:)];
        extra.font = MWFont(13, NSFontWeightMedium);
        extra.bordered = NO;
        extra.frame = entry.extraRect;
        extra.contentTintColor = _entry.colored ? NSColor.whiteColor : _owner.accent;
        extra.enabled = ![c[@"state"][@"refreshing"] boolValue];
        [self addSubview:extra];
    }
    [self updateStatus];
}
- (void)updateStatus {
    MWEntry *entry=_entry;
    NSDictionary *m=entry.message, *c=m[@"content"];
    NSString *description = [NSString stringWithFormat:@"%@, %@, %@, %@, %@", entry.senderTitle,
        entry.body.length ? entry.body.string : c[@"kind"], entry.footer, entry.annotation ?: @"", entry.statusLine ?: @""];
    NSString *tip = [m[@"status"] isEqual:@"failed"] ? MWL(@"This message could not be sent.") :
        entry.statusLine.length ? [NSString stringWithFormat:@"%@ · %@",entry.footer,entry.statusLine] : entry.footer;
    // A grouped row might be reached directly by VoiceOver, far below the
    // service heading. Reset the text view label as well when reusing cells.
    NSString *medium=[m[@"apple"] boolValue] ? (m[@"medium"] ?: MWL(@"Messages")) : nil;
    _body.accessibilityLabel=medium;
    self.accessibilityLabel=medium ? [NSString stringWithFormat:@"%@, %@",medium,description] : description;
    self.toolTip=medium ? [NSString stringWithFormat:@"%@ · %@",medium,tip] : tip;
    self.needsDisplay = YES;
}
- (void)drawRect:(NSRect)dirty {
    MWEntry *e = _entry;
    NSDictionary *m = e.message;
    BOOL dark = MWDark(self);
    NSColor *text = e.colored ? NSColor.whiteColor : NSColor.labelColor;
    NSColor *muted = [text colorWithAlphaComponent:e.colored ? .86 : dark ? .78 : .69];
    NSColor *incoming = dark ? [NSColor colorWithWhite:.235 alpha:1] :
        [NSColor colorWithSRGBRed:.905 green:.906 blue:.925 alpha:1];
    NSColor *accent = e.colored ? NSColor.whiteColor : _owner.accent;
    NSColor *tint = [accent colorWithAlphaComponent:e.colored ? .16 : .09];
    NSFont *caption = MWFont(11.5, NSFontWeightMedium);
    if (e.day) {
        NSRect stamp=NSMakeRect(12,12,e.width-24,19);
        if (_owner.wallpaper) {
            CGFloat w=MIN(NSWidth(stamp),MWTextWidth(e.day,caption)+20);
            MWFill(NSMakeRect(round((e.width-w)/2),8,w,23),[incoming colorWithAlphaComponent:.95],11);
        }
        MWDraw(e.day,stamp,MWFont(13,NSFontWeightMedium),NSColor.secondaryLabelColor,NSTextAlignmentCenter);
    }
    if (e.system) {
        MWDraw(e.body.string, NSOffsetRect(e.bubble, 0, 4), caption, NSColor.secondaryLabelColor, NSTextAlignmentCenter);
        return;
    }
    NSRect b = e.bubble;
    NSColor *fill=incoming;
    if (e.colored) {
        // Preserve the selected hue while keeping white text legible on
        // light system accents (especially yellow and orange).
        NSColor *rgb=[_owner.accent colorUsingColorSpace:NSColorSpace.sRGBColorSpace] ?: NSColor.systemBlueColor;
        CGFloat r=rgb.redComponent,g=rgb.greenComponent,blue=rgb.blueComponent;
        CGFloat scale=MIN(1,.455/MAX(.001,sqrt(.2126*r*r+.7152*g*g+.0722*blue*blue)));
        fill=[NSColor colorWithSRGBRed:r*scale green:g*scale blue:blue*scale alpha:1];
    }
    CGFloat radius=MIN(18,NSHeight(b)/2);
    MWFill(b,fill,radius);
    if (e.endsGroup) MWDrawTail(b,e.own,fill);
    if (_selected && (!_owner.spanning || _body.hidden)) {
        NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, -.5, -.5) xRadius:radius yRadius:radius];
        [(e.own ? NSColor.labelColor : accent) setStroke];
        path.lineWidth = 2;
        [path stroke];
    }
    CGFloat y = b.origin.y + 7;
    if (e.author.length) {
        MWDraw(e.author, NSMakeRect(b.origin.x+12, y, b.size.width-24, 17), MWFont(12, NSFontWeightSemibold), MWSenderColor(m[@"sender"] ?: e.author, dark), NSTextAlignmentNatural);
        y += 18;
    }
    if ([m[@"forwarded"] boolValue]) MWDraw(@"↪  Forwarded", NSMakeRect(b.origin.x+12, y, b.size.width-24, 17), caption, muted, NSTextAlignmentLeft);
    for (NSUInteger i = 0; i < 2; ++i) {
        NSRect r = i == 0 ? e.quote : e.preview;
        if (!r.size.height) continue;
        NSDictionary *quote = m[@"quoted"];
        if (i && e.reelHeight) continue;
        NSDictionary *preview = e.linkPreview;
        NSString *title = i == 0 ? e.quoteTitle : preview[@"title"] ?: [NSURL URLWithString:preview[@"url"] ?: @""].host;
        NSString *subtitle = i == 0 ? quote[@"summary"] : preview[@"description"] ?: preview[@"url"];
        MWFill(r, tint, 6);
        if (i && _linkPoster) {
            CGFloat left=NSMaxX(_linkPoster.frame)+10;
            CGFloat width=NSMaxX(r)-left-7;
            BOOL reel=e.reelURL!=nil;
            if (reel && ![preview[@"title"] length]) title=MWL(@"Instagram Reel");
            if (reel) subtitle=[preview[@"title"] length] ? MWL(@"Instagram · Play in chat") : MWL(@"Play in chat");
            else if (![preview[@"description"] length]) subtitle=MWWebURL(preview[@"url"]).host;
            NSFont *font=MWFont(13,NSFontWeightSemibold);
            CGFloat titleHeight=MWTextWidth(title,font)>width ? 34 : 18;
            CGFloat y=NSMidY(r)-titleHeight/2-10;
            if (width>0 && title.length)
                [title drawWithRect:NSMakeRect(left,y,width,titleHeight)
                    options:NSStringDrawingUsesLineFragmentOrigin|NSStringDrawingTruncatesLastVisibleLine
                    attributes:@{NSFontAttributeName:font, NSForegroundColorAttributeName:text}];
            MWDraw(subtitle,NSMakeRect(left,y+titleHeight+3,width,17),MWFont(12,NSFontWeightRegular),muted,NSTextAlignmentNatural);
            continue;
        }
        MWFill(NSMakeRect(r.origin.x, r.origin.y+1, 3, r.size.height-2), accent, 1.5);
        MWDraw(title.length ? title : MWL(@"Message"), NSMakeRect(r.origin.x+10, r.origin.y+5, r.size.width-17, 16), MWFont(12, NSFontWeightSemibold), accent, NSTextAlignmentNatural);
        MWDraw(subtitle, NSMakeRect(r.origin.x+10, r.origin.y+21, r.size.width-17, 17), MWFont(12.5, NSFontWeightRegular), muted, NSTextAlignmentNatural);
    }
    NSDictionary *state = m[@"content"][@"state"];
    NSArray *counts = state[@"counts"];
    CGFloat total = [state[@"voters"] doubleValue];
    if (total <= 0) for (NSNumber *count in counts) total += count.doubleValue;
    for (NSUInteger i = 0; i < (NSUInteger)(e.options.size.height / 31); ++i) {
        NSRect band = NSMakeRect(e.options.origin.x, e.options.origin.y + 31*i + 26, e.options.size.width, 2);
        MWFill(band, [text colorWithAlphaComponent:.065], 1);
        if (i < counts.count && [counts[i] integerValue] > 0) {
            band.size.width *= MIN(1, [counts[i] doubleValue] / MAX(1, total));
            MWFill(band, [accent colorWithAlphaComponent:.66], 1);
        }
    }
    if (e.annotation.length)
        MWDraw(e.annotation,NSMakeRect(NSMinX(b)+12,NSMaxY(b)-21,NSWidth(b)-24,16),
            MWFont(11,NSFontWeightMedium),muted,NSTextAlignmentRight);
    if (NSHeight(e.footerRect)>0) {
        NSFont *font=MWFont(12.5,NSFontWeightMedium);
        NSColor *statusInk=[e.receipt isEqual:@"failed"] ? NSColor.systemRedColor : NSColor.secondaryLabelColor;
        if (_owner.wallpaper) {
            CGFloat w=MIN(NSWidth(e.footerRect),MWTextWidth(e.statusLine,font));
            MWFill(NSMakeRect(NSMaxX(e.footerRect)-w-6,NSMinY(e.footerRect)-2,w+12,19),
                [incoming colorWithAlphaComponent:.95],9);
        }
        MWDraw(e.statusLine,e.footerRect,font,statusInk,NSTextAlignmentRight);
    }
    if (e.reaction.length) {
        MWFill(NSOffsetRect(e.reactionRect, 0, 1), [NSColor.blackColor colorWithAlphaComponent:.08], 12);
        MWFill(e.reactionRect, incoming, 12);
        MWDraw(e.reaction, NSOffsetRect(e.reactionRect, 0, 3), MWFont(12.5, NSFontWeightMedium), NSColor.labelColor, NSTextAlignmentCenter);
    }
}
@end

#pragma mark - Table and scroll position

@interface MWTextSelection : NSObject
@property (nonatomic, copy) NSString *messageID, *text;
@property (nonatomic) NSRange range;
@end
@implementation MWTextSelection
@end

@interface MWMessageTable : NSTableView
@property (nonatomic, weak) MWTranscript *owner;
@end

@implementation MWMessageTable
- (void)mouseDown:(NSEvent *)event {
    NSPoint point=[self convertPoint:event.locationInWindow fromView:nil];
    NSInteger row=[self rowAtPoint:point];
    if (row>=0) {
        MWBubbleCell *cell=[self viewAtColumn:0 row:row makeIfNecessary:NO];
        // NSTableView normally handles clicks on non-editable NSImageViews
        // as row selection. Let photos handle their own preview and modifiers.
        if (cell && NSPointInRect([cell convertPoint:event.locationInWindow fromView:nil],cell.entry.media)) {
            for (NSView *child in cell.subviews) {
                if (child.hidden || ![child isKindOfClass:MWPhoto.class]) continue;
                [child mouseDown:event];
                return;
            }
        }
        if (cell && !cell.body.hidden && NSPointInRect([cell.body convertPoint:event.locationInWindow fromView:nil],cell.body.bounds)) {
            [cell.body mouseDown:event];
            return;
        }
    }
    [super mouseDown:event];
}
- (void)copy:(id)sender { [_owner copy:sender]; }
- (void)scrollWheel:(NSEvent *)event {
    if (event.scrollingDeltaY > 0 && self.visibleRect.origin.y <= 2) [_owner requestLocalPage];
    [super scrollWheel:event];
}
- (void)keyDown:(NSEvent *)event {
    NSInteger row = self.selectedRow;
    NSString *key = event.charactersIgnoringModifiers.lowercaseString;
    NSEventModifierFlags mod=event.modifierFlags & (NSEventModifierFlagShift|NSEventModifierFlagCommand|NSEventModifierFlagControl|NSEventModifierFlagOption);
    if (row>=0 && (NSUInteger)row<_owner.entries.count && (mod==0 || mod==NSEventModifierFlagShift)) {
        MWBubbleCell *cell=[self viewAtColumn:0 row:row makeIfNecessary:YES];
        if (!mod && [key isEqual:@" "] && MWPreviewPath(cell.entry.message)) {
            if (!event.isARepeat) [_owner quickLookMessage:cell.entry.message];
            return;
        }
        if (mod==NSEventModifierFlagShift && event.keyCode==109) { [cell more:nil]; return; }
        BOOL deletion=event.keyCode==51 || event.keyCode==117;
        NSString *action=deletion ? (mod?@"revoke":@"delete") : mod ? nil :
            @{@"r":@"reply",@"\r":@"reply",@"e":@"react",@"f":@"forward",@"c":@"copy"}[key ?: @""];
        if (!mod && [key isEqual:@"g"] && cell.entry.message[@"quoted"]) {
            [_owner notify:@"quote" message:cell.entry.message value:cell.entry.message[@"quoted"]]; return;
        }
        if (action) {
            if (event.isARepeat || self.numberOfSelectedRows!=1) return;
            for (NSMenuItem *item in cell.actions.itemArray) {
                if (![item.representedObject[@"action"] isEqual:action]) continue;
                if (item.submenu) [item.submenu popUpMenuPositioningItem:nil atLocation:NSMakePoint(NSMinX(cell.entry.bubble),NSMaxY(cell.entry.bubble)) inView:cell];
                else [cell choose:item];
                return;
            }
            return;
        }
    }
    if (event.keyCode==119 || event.keyCode==115 || event.keyCode==116 || event.keyCode==121) [_owner historyKey:event.keyCode];
    else [super keyDown:event];
}
@end

@implementation MWTranscript
- (MWReelPlayer *)newReelPlayer { return [[MWReelPlayer alloc] initWithFrame:NSZeroRect]; }

- (void)resizeReel:(MWEntry *)entry height:(CGFloat)height {
    NSNumber *index=_indices[entry.message[@"id"]];
    entry.reelHeight=height;
    entry.width=-1;
    if (!index || _entries[index.unsignedIntegerValue]!=entry) return;
    NSInteger row=index.integerValue;
    NSRect previous=[_table rectOfRow:row];
    CGFloat top=NSMinY(_table.visibleRect);
    BOOL applying=_applying;
    _applying=YES;
    [entry measure:_columnWidth accent:_accent];
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
        context.duration=0;
        [self.table noteHeightOfRowsWithIndexesChanged:[NSIndexSet indexSetWithIndex:row]];
    } completionHandler:nil];
    if (height>0) {
        NSRect target=NSOffsetRect(entry.preview,0,NSMinY([_table rectOfRow:row]));
        [_table scrollRectToVisible:NSInsetRect(target,0,-6)];
    } else if (NSMaxY(previous)<=top) {
        // Collapsing an offscreen player must not move the current messages.
        [self scrollToY:top+NSHeight([_table rectOfRow:row])-NSHeight(previous)];
    }
    MWBubbleCell *cell=[_table viewAtColumn:0 row:row makeIfNecessary:height>0];
    if (cell.entry==entry) [cell configure:entry];
    _applying=applying;
}
- (void)closeReel {
    MWEntry *entry=_reelEntry;
    if (!entry) return;
    _reelEntry=nil;
    _reelPlayer.onClose=nil;
    [_reelPlayer stop];
    [_reelPlayer removeFromSuperview];
    _reelPlayer=nil;
    [self resizeReel:entry height:0];
}
- (void)playReel:(MWEntry *)entry {
    if (!entry.reelURL || _reelEntry==entry) return;
    NSNumber *row=_indices[entry.message[@"id"]];
    if (!row || _entries[row.unsignedIntegerValue]!=entry) return;
    [self stopPlayback];
    _reelEntry=entry;
    _reelPlayer=[self newReelPlayer];
    __weak MWTranscript *owner=self;
    _reelPlayer.onClose=^{ [owner closeReel]; };
    [self resizeReel:entry height:MAX(360,MIN(560,NSHeight(_table.visibleRect)-28))];
    if (_reelPlayer.superview) [_reelPlayer playURL:entry.reelURL];
    else [self closeReel];
}
// Row views are temporarily detached during resize, pagination and reload.
// Wait for AppKit to finish binding them before deciding playback left view.
- (void)checkReelVisibility {
    if (!_reelPlayer) return;
    __weak MWReelPlayer *player=_reelPlayer;
    __weak MWTranscript *owner=self;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (player && owner.reelPlayer==player && (!player.superview || NSIsEmptyRect(player.visibleRect)))
            [owner closeReel];
    });
}
- (void)viewWillMoveToWindow:(NSWindow *)window {
    if (!window) [self closeReel];
    [super viewWillMoveToWindow:window];
}
- (void)calendarDayChanged:(NSNotification *)notification {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self calendarDayChanged:notification]; });
        return;
    }
    // Relative labels change at midnight even if the message snapshot is identical.
    // Keep the existing cells, playback, selection and measured heights.
    [_entries enumerateObjectsUsingBlock:^(MWEntry *entry, NSUInteger row, BOOL *stop) {
        BOOL read=entry.own && [entry.receipt isEqual:@"read"];
        if (!entry.day && !read) return;
        if (entry.day) {
            NSDate *date=[NSDate dateWithTimeIntervalSince1970:[entry.message[@"timestamp"] doubleValue]];
            entry.day=MWTimeHeading(entry.message,date);
        }
        if (read) entry.statusLine=MWStatusLine(entry.message);
        MWBubbleCell *cell=[self.table viewAtColumn:0 row:row makeIfNecessary:NO];
        if (cell.entry==entry) [cell updateStatus];
    }];
}
- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    self.needsDisplay=YES; // The canvas and wallpaper opacity depend on appearance.
}
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _accent = NSColor.controlAccentColor;
        _canvasColor = NSColor.textBackgroundColor;
        self.clipsToBounds = YES;
        _thumbnails = [MWThumbnails new];
        _linkQueue=[NSOperationQueue new];
        _linkQueue.name=@"org.macWhatsApp.links";
        _linkQueue.maxConcurrentOperationCount=1;
        _linkQueue.qualityOfService=NSQualityOfServiceUserInitiated;
        _voiceSpeed = 1;
        _entries = @[];
        _indices = @{};
        _scroll = [[MWHistoryScroll alloc] initWithFrame:self.bounds];
        __weak typeof(self) owner=self;
        _scroll.wheel=^(NSEvent *event){
            [owner.yearDial noteScrollEvent:event];
            [owner userScrolledOlder:event.scrollingDeltaY>0];
        };
        _scroll.drawsBackground = NO;
        _scroll.hasVerticalScroller = YES;
        _scroll.autohidesScrollers = YES;
        _scroll.borderType = NSNoBorder;
        _scroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        _columnWidth = MAX(_scroll.contentSize.width, 160);
        MWMessageTable *table = [[MWMessageTable alloc] initWithFrame:NSMakeRect(0, 0, _columnWidth, 0)];
        table.owner = self;
        table.headerView = nil;
        table.intercellSpacing = NSZeroSize;
        table.style = NSTableViewStylePlain;
        table.backgroundColor = NSColor.clearColor;
        table.columnAutoresizingStyle = NSTableViewNoColumnAutoresizing;
        table.allowsMultipleSelection = YES;
        table.allowsEmptySelection = YES;
        table.allowsColumnSelection = NO;
        table.usesAutomaticRowHeights = NO;
        table.selectionHighlightStyle = NSTableViewSelectionHighlightStyleRegular;
        table.focusRingType = NSFocusRingTypeNone;
        table.floatsGroupRows = NO;
        [table setAccessibilityLabel:MWL(@"Messages")];
        NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:@"messages"];
        column.width = _columnWidth;
        column.minWidth = 0;
        column.maxWidth = CGFLOAT_MAX;
        column.resizingMask = NSTableColumnNoResizing;
        [table addTableColumn:column];
        _table = table;
        table.delegate = self;
        table.dataSource = self;
        _scroll.documentView = table;
        [self addSubview:_scroll];
        _scroll.contentView.postsBoundsChangedNotifications = YES;
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(didScroll:) name:NSViewBoundsDidChangeNotification object:_scroll.contentView];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(calendarDayChanged:) name:NSCalendarDayChangedNotification object:nil];
        _older = [NSButton buttonWithTitle:MWL(@"Import History from iPhone…") target:self action:@selector(openHistoryImport:)];
        _older.font = MWFont(12, NSFontWeightMedium);
        _older.bordered = NO;
        _older.contentTintColor = _accent;
        _older.hidden = YES;
        [self addSubview:_older];
        _latest=[NSButton buttonWithTitle:MWL(@"Latest") target:self action:@selector(returnToLatest:)];
        _latest.image=[NSImage imageWithSystemSymbolName:@"arrow.down" accessibilityDescription:nil];
        _latest.imagePosition=NSImageLeading;
        _latest.bezelStyle=NSBezelStylePush;
        _latest.hidden=YES;
        _latest.toolTip=MWL(@"Return to the latest messages");
        [self addSubview:_latest];
        _yearDial=[MWYearDial new];
        _yearDial.scrollView=_scroll;
        _yearDial.onSelect=^(long long timestamp){
            MWTranscript *view=owner;
            if (view.yearSelection && view.hasHistoryRange) view.yearSelection(timestamp);
        };
        [self addSubview:_yearDial];
    }
    return self;
}
- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [_reelPlayer stop];
    [_linkQueue cancelAllOperations];
    [_timer invalidate];
    [_audio stop];
}
// NSTableView can replace the focused text view on receipts, history loads
// and width changes. A row index alone can identify a different message after
// pagination. Save only the active text selection and never cross chat changes.
- (MWTextSelection *)captureTextSelection {
    MWBodyView *body = (id)self.window.firstResponder;
    if (![body isKindOfClass:MWBodyView.class] || !body.selectedRange.length || body.hidden) return nil;
    MWBubbleCell *cell = (id)body.superview;
    if (cell.owner != self || !cell.entry.message[@"id"]) return nil;
    MWTextSelection *saved = [MWTextSelection new];
    saved.messageID = cell.entry.message[@"id"];
    saved.text = body.string;
    saved.range = body.selectedRange;
    return saved;
}
- (void)restoreTextSelection:(MWTextSelection *)saved {
    if (!saved) return;
    NSNumber *index = _indices[saved.messageID];
    if (!index || !NSIntersectsRect([_table rectOfRow:index.integerValue], _table.visibleRect)) return;
    MWBubbleCell *cell = [_table viewAtColumn:0 row:index.integerValue makeIfNecessary:YES];
    NSTextView *body = cell.body;
    if (!body || body.hidden || ![body.string isEqual:saved.text] || NSMaxRange(saved.range)>body.string.length) return;
    if (self.window.firstResponder != body && ![self.window makeFirstResponder:body]) return;
    if (!NSEqualRanges(body.selectedRange, saved.range)) body.selectedRange = saved.range;
}
- (void)setCanvasColor:(NSColor *)color {
    _canvasColor = color;
    self.needsDisplay = YES;
}
- (void)setAccent:(NSColor *)color {
    if ([_accent isEqual:color]) return;
    _accent = color;
    _older.contentTintColor = color;
    [self reloadChatFonts];
}
- (void)reloadChatFonts {
    if (_pendingPage) [self showMessages:_pendingPage chat:_chatID];
    if (!_entries.count) return;
    [_linkQueue cancelAllOperations];
    _hasPreparedWindow=NO;
    MWTextSelection *saved=[self captureTextSelection];
    BOOL stick=[self atBottom];
    CGFloat y=NSMinY(_table.visibleRect);
    NSInteger first=[_table rowAtPoint:NSMakePoint(1,y+.5)];
    CGFloat offset=first>=0 ? y-NSMinY([_table rectOfRow:first]) : 0;
    for (MWEntry *entry in _entries) {
        entry.body=nil;
        entry.sizingBody=nil;
        entry.linked=NO;
    }
    NSIndexSet *selected = _table.selectedRowIndexes;
    _applying = YES;
    [_table reloadData];
    if (selected.count) [_table selectRowIndexes:selected byExtendingSelection:NO];
    if (stick) [self scrollToBottom];
    else if (first>=0) {
        NSRect row=[_table rectOfRow:first];
        [self scrollToY:NSMinY(row)+MIN(offset,NSHeight(row)-1)];
    }
    _applying=NO;
    if (_spanning) [self refreshRanges];
    [self restoreTextSelection:saved];
    [self scheduleWarmup];
}
- (void)setWallpaper:(NSImage *)image { _wallpaper=image; self.needsDisplay=YES; }
- (void)drawRect:(NSRect)dirty {
    [_canvasColor setFill]; NSRectFill(self.bounds);
    NSSize size=_wallpaper.size;
    if (size.width<=0 || size.height<=0) return;
    if (_tiledWallpaper) {
        for (CGFloat x=0; x<NSWidth(self.bounds); x+=size.width)
            for (CGFloat y=0; y<NSHeight(self.bounds); y+=size.height) {
                NSRect dest=NSMakeRect(x,y,size.width,size.height);
                if (NSIntersectsRect(dest,dirty))
                    [_wallpaper drawInRect:dest fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:MWDark(self)?.12:.08];
            }
    } else {
        CGFloat scale=MAX(NSWidth(self.bounds)/size.width,NSHeight(self.bounds)/size.height);
        CGFloat w=size.width*scale,h=size.height*scale;
        [_wallpaper drawInRect:NSMakeRect(NSMidX(self.bounds)-w/2,NSMidY(self.bounds)-h/2,w,h)
                    fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1];
    }
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView { return _entries.count; }
- (CGFloat)tableView:(NSTableView *)tableView heightOfRow:(NSInteger)row {
    if (row < 0 || (NSUInteger)row >= _entries.count) return 1;
    MWEntry *entry = _entries[row];
    [entry measure:_columnWidth accent:_accent];
    return entry.height + ((NSUInteger)row + 1 == _entries.count ? 13 : 0);
}
- (NSTableRowView *)tableView:(NSTableView *)tableView rowViewForRow:(NSInteger)row {
    MWTranscriptRow *view = [tableView makeViewWithIdentifier:@"line" owner:nil];
    if (!view) {
        view = [[MWTranscriptRow alloc] initWithFrame:NSZeroRect];
        view.identifier = @"line";
    }
    return view;
}
- (NSView *)tableView:(NSTableView *)tableView viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    MWBubbleCell *cell = [tableView makeViewWithIdentifier:@"bubble" owner:nil];
    if (!cell) {
        cell = [[MWBubbleCell alloc] initWithFrame:NSZeroRect];
        cell.identifier = @"bubble";
        cell.owner = self;
    }
    MWEntry *entry = _entries[row];
    [entry measure:_columnWidth accent:_accent];
    cell.selected = [tableView isRowSelected:row];
    [cell configure:entry];
    [self showRangesInCell:cell];
    return cell;
}
- (void)tableView:(NSTableView *)tableView didRemoveRowView:(NSTableRowView *)rowView forRow:(NSInteger)row {
    if (!rowView.numberOfColumns) return;
    MWBubbleCell *cell = [rowView viewAtColumn:0];
    [cell stopVideo];
    if (_reelPlayer && _reelEntry==cell.entry) [self checkReelVisibility];
    if (cell.linkPoster) [_thumbnails detach:cell.linkPoster];
    if (cell.poster) [_thumbnails detach:cell.poster];
}
- (BOOL)atBottom {
    if (!_entries.count) return YES;
    return NSMaxY([_table rectOfRow:_entries.count - 1]) - NSMaxY(_table.visibleRect) < 12;
}
- (void)layout {
    [super layout];
    CGFloat width = MAX(160, floor(_scroll.contentSize.width));
    [_yearDial layoutInBounds:self.bounds];
    _latest.frame=NSMakeRect(round((NSWidth(self.bounds)-108)/2),6,108,34);
    CGFloat buttonWidth=MIN(width,280);
    NSRect importFrame=NSMakeRect((width-buttonWidth)/2, self.bounds.size.height/2 - 12, buttonWidth, 24);
    if (!NSEqualRects(_older.frame,importFrame)) _older.frame=importFrame;
    if (fabs(width - _columnWidth) >= 1 && !_applying) {
        MWTextSelection *saved = [self captureTextSelection];
        BOOL stick = [self atBottom];
        NSInteger first = [_table rowAtPoint:NSMakePoint(1, _table.visibleRect.origin.y + .5)];
        NSIndexSet *selected = _table.selectedRowIndexes;
        _applying = YES;
        _columnWidth = width;
        _table.tableColumns.firstObject.width = width;
        [_table setFrameSize:NSMakeSize(width, _table.frame.size.height)];
        [_table reloadData];
        if (selected.count) [_table selectRowIndexes:selected byExtendingSelection:NO];
        if (_spanning) [self refreshRanges];
        if (stick) [self scrollToBottom];
        else if (first >= 0) [self scrollToY:NSMinY([_table rectOfRow:first])];
        [self restoreTextSelection:saved];
        _applying = NO;
    }
    if (_bottomPending && _scroll.contentSize.height > 0) [self scrollToBottom];
}
- (void)scrollToY:(CGFloat)position {
    CGFloat maximum = MAX(0, _table.bounds.size.height - _scroll.contentSize.height);
    [_scroll.contentView scrollToPoint:NSMakePoint(0, MAX(0, MIN(maximum, position)))];
    [_scroll reflectScrolledClipView:_scroll.contentView];
}
- (void)scrollToBottom {
    _bottomPending = _scroll.contentSize.height <= 0;
    if (_bottomPending || !_entries.count) return;
    [_table scrollRowToVisible:_entries.count - 1];
    [self scrollToY:NSMaxY([_table rectOfRow:_entries.count-1])];
}
- (void)focusMessages {
    if (!_entries.count) return;
    [self.window makeFirstResponder:_table];
    if (_table.selectedRow<0) {
        NSRange visible=[_table rowsInRect:_table.visibleRect];
        NSUInteger row=visible.length?NSMaxRange(visible)-1:_entries.count-1;
        [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
    }
    [_table scrollRowToVisible:_table.selectedRow];
}
- (BOOL)canYieldToComposer:(NSEvent *)event {
    NSResponder *focus=self.window.firstResponder;
    if (focus==self || focus==_scroll || [focus isKindOfClass:MWBodyView.class]) return YES;
    if (focus!=_table) return NO;
    // Preserve the explicit message selection shortcuts and Space for Quick Look.
    if (_table.selectedRow>=0 && !(event.modifierFlags & (NSEventModifierFlagOption|NSEventModifierFlagShift))) {
        NSString *key=event.charactersIgnoringModifiers.lowercaseString;
        if ([@[@"r",@"e",@"f",@"c",@"g",@" "] containsObject:key]) return NO;
    }
    return YES;
}
- (BOOL)hasHistoryRange { return _historyFirst>0 && _historyLast>=_historyFirst; }
- (void)setHistoryFirst:(long long)first last:(long long)last {
    if (first==_historyFirst && last==_historyLast) return;
    _historyFirst=first;
    _historyLast=last;
    [_yearDial setFirstTimestamp:first lastTimestamp:last];
    [_yearDial layoutInBounds:self.bounds];
}
- (void)setBrowsingHistory:(BOOL)browsing {
    _browsingHistory=browsing;
    _latest.hidden=!browsing;
}
- (void)returnToLatest:(id)sender {
    if (_yearSelection && self.hasHistoryRange) _yearSelection(0);
    else [self scrollToBottom];
}
- (void)trackVisibleYear {
    NSInteger row=[_table rowAtPoint:NSMakePoint(1,MAX(0,NSMinY(_table.visibleRect)+.5))];
    if (row>=0 && (NSUInteger)row<_entries.count)
        [_yearDial highlightTimestamp:[_entries[row].message[@"timestamp"] longLongValue]];
}
- (void)showYearDial {
    if (!self.hasHistoryRange) return;
    [self trackVisibleYear];
    [_yearDial focusDial];
}
- (void)positionHistoryAt:(NSString *)identifier {
    if (_pendingPage) [self showMessages:_pendingPage chat:_chatID];
    NSNumber *index=_indices[identifier];
    if (!index) return;
    _applying=YES;
    _bottomPending=NO;
    [self scrollToY:NSMinY([_table rectOfRow:index.integerValue])];
    _applying=NO;
    [self trackVisibleYear];
    [self scheduleWarmup];
    if (_visibleMessagesChanged) _visibleMessagesChanged();
}
- (void)userScrolledOlder:(BOOL)older {
    if (_applying || !_entries.count) return;
    if (!_yearDial.hidden) [self trackVisibleYear];
    if (_pendingPage) return;
    CGFloat y=NSMinY(_table.visibleRect), threshold=MAX(36,3*NSHeight(_table.visibleRect));
    if (_browsingHistory || _linkedHistory) {
        CGFloat remaining=NSMaxY([_table rectOfRow:_entries.count-1])-NSMaxY(_table.visibleRect);
        if (_pageHistory && (older ? y : remaining)<=threshold) _pageHistory(older);
    } else if (older && y<=threshold) {
        if (y<=36) [self requestLocalPage];
        else [self notify:@"nearTop" message:_entries.firstObject.message value:nil];
    }
}
- (void)historyKey:(NSInteger)key {
    if (key==119) [self returnToLatest:nil];
    if (key==115) {
        if (self.hasHistoryRange && _yearSelection) _yearSelection(1);
        else { [self scrollToY:0]; [self requestLocalPage]; }
    }
    if (key==116 || key==121) {
        [self scrollToY:NSMinY(_table.visibleRect)+(key==116?-1:1)*.92*NSHeight(_table.visibleRect)];
        [self userScrolledOlder:key==116];
    }
}
- (void)jumpToMessage:(NSString *)messageID {
    if (_pendingPage) [self showMessages:_pendingPage chat:_chatID];
    NSNumber *index = _indices[messageID];
    if (!index) return;
    _applying = YES;
    _bottomPending = NO;
    [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:index.unsignedIntegerValue] byExtendingSelection:NO];
    NSRect row = [_table rectOfRow:index.integerValue];
    [self scrollToY:NSMidY(row)-_scroll.contentSize.height*.5];
    _applying = NO;
}
- (void)transfer:(NSString *)messageID state:(id)state {
    NSNumber *index=messageID ? _indices[messageID] : nil;
    if (!index) return;
    if (!_transfers) _transfers=[NSMutableDictionary dictionary];
    _transfers[messageID]=state;
    MWBubbleCell *cell=[_table viewAtColumn:0 row:index.integerValue makeIfNecessary:NO];
    if ([cell.entry.message[@"id"] isEqual:messageID]) [cell updateTransfer];
    // The first download changes the underlying DTO and showMessages:
    // redraws it. Replacing a cached file at its old URL needs a refresh
    // even when all message fields compare equal.
    if (!state && index.unsignedIntegerValue<_entries.count) {
        NSString *path=_entries[index.unsignedIntegerValue].message[@"content"][@"media"][@"path"];
        if (!path.isAbsolutePath) return;
        [_thumbnails invalidatePath:path];
        if (![cell.entry.message[@"id"] isEqual:messageID]) return;
        MWTextSelection *saved=[self captureTextSelection];
        [_table reloadDataForRowIndexes:[NSIndexSet indexSetWithIndex:index.unsignedIntegerValue]
                          columnIndexes:[NSIndexSet indexSetWithIndex:0]];
        [self restoreTextSelection:saved];
    }
}
// Receipts have a fixed line. Update the label without replacing a
// selected text view, disturbing a video or invalidating the height cache.
- (BOOL)updateReceipts:(NSArray<NSDictionary *> *)messages {
    NSMutableIndexSet *changed=nil;
    for (NSUInteger i=0;i<messages.count;i++) {
        NSDictionary *old=_entries[i].message, *next=messages[i];
        if (old==next || [old isEqual:next]) continue;
        if (!MWHasDeliveryGlyph(old[@"status"]) || !MWHasDeliveryGlyph(next[@"status"])) return NO;
        if (!_entries[i].endsGroup && ([old[@"status"] isEqual:@"failed"] != [next[@"status"] isEqual:@"failed"])) return NO;
        NSMutableDictionary *test=old.mutableCopy;
        for (NSString *key in @[@"status",@"delivered_at",@"read_at",@"played_at"]) test[key]=next[key];
        if (![test isEqual:next]) return NO;
        if (!changed) changed=[NSMutableIndexSet indexSet];
        [changed addIndex:i];
    }
    [changed enumerateIndexesUsingBlock:^(NSUInteger row, BOOL *stop) {
        MWEntry *entry=self.entries[row];
        entry.message=messages[row];
        if (entry.own) {
            entry.receipt=entry.message[@"status"];
            entry.statusLine=MWStatusLine(entry.message);
        }
        MWBubbleCell *cell=[self.table viewAtColumn:0 row:row makeIfNecessary:NO];
        if (cell.entry==entry) [cell updateStatus];
    }];
    return YES;
}
static BOOL MWGrouped(NSDictionary *message, NSDictionary *previous, NSCalendar *calendar, BOOL *day) {
    NSDate *date=[NSDate dateWithTimeIntervalSince1970:[message[@"timestamp"] doubleValue]];
    NSDate *before=previous ? [NSDate dateWithTimeIntervalSince1970:[previous[@"timestamp"] doubleValue]] : nil;
    NSTimeInterval gap=before?[date timeIntervalSinceDate:before]:0;
    *day=!before || message[@"mediumStart"] || gap>=3600 || ![calendar isDate:date inSameDayAsDate:before];
    BOOL own=[message[@"from_me"] boolValue];
    return !*day && gap>=0 && gap<=300 && own==[previous[@"from_me"] boolValue] &&
        (own || [message[@"sender"] isEqual:previous[@"sender"]]) &&
        ![message[@"content"][@"kind"] isEqual:@"disappearing_timer"] &&
        ![previous[@"content"][@"kind"] isEqual:@"disappearing_timer"];
}

// AppKit synchronously asks for the heights of an entire inserted page.
// Keep the old viewport live while preparing only new rows in short slices.
// Never defer a removal, a changed chat, an edit or a search jump.
- (void)showTimeline:(NSArray<NSDictionary *> *)messages chat:(NSString *)chatID {
    NSUInteger old=_entries.count;
    BOOL same=[_chatID isEqual:chatID] && [_displayLanguage isEqual:MWLanguage()] &&
        _displayedNameRevision==_nameRevision;
    if (same && _pendingPage && messages==_pendingPage) return;
    if (!same || !old || messages.count<old+8 ||
        ![messages[messages.count-old][@"id"] isEqual:_entries.firstObject.message[@"id"]]) {
        [self showMessages:messages chat:chatID];
        return;
    }
    NSUInteger added=messages.count-old;
    for (NSUInteger i=0;i<old;i++) {
        NSDictionary *a=_entries[i].message,*b=messages[i+added];
        if (a==b || [a isEqual:b]) continue;
        // The previous first message can lose its service heading.
        if (!i && a[@"mediumStart"] && !b[@"mediumStart"]) {
            NSMutableDictionary *withoutHeading=a.mutableCopy;
            [withoutHeading removeObjectForKey:@"mediumStart"];
            if ([withoutHeading isEqual:b]) continue;
        }
        // A delivery or read report may race the page. Apply it to the
        // current viewport without forcing a whole page of layout now.
        NSMutableArray *tail=[[messages subarrayWithRange:NSMakeRange(added,old)] mutableCopy];
        NSString *heading=_entries.firstObject.message[@"mediumStart"];
        if (heading && !tail.firstObject[@"mediumStart"]) {
            NSMutableDictionary *first=[tail.firstObject mutableCopy];
            first[@"mediumStart"]=heading;
            tail[0]=first.copy;
        }
        if (![self updateReceipts:tail]) {
            [self showMessages:messages chat:chatID];
            return;
        }
        _snapshot=tail.copy;
        break;
    }
    if (_pendingPage && _pendingPage.count==messages.count) {
        // Only the staged prefix and its grouping neighbour affect the
        // work in progress. Reuse it when a refresh replaces the array.
        NSUInteger n=0;
        while (n<=added && [_pendingPage[n] isEqual:messages[n]]) n++;
        if (n>added) { _pendingPage=messages.copy; return; }
    }
    _pendingPage=messages.copy;
    [self preparePage:[NSMutableArray arrayWithCapacity:added] count:added ticket:++_pageTicket];
}
- (void)preparePage:(NSMutableArray<MWEntry *> *)page count:(NSUInteger)count ticket:(NSUInteger)ticket {
    if (ticket!=_pageTicket || !_pendingPage) return;
    NSArray *messages=_pendingPage;
    if (_displayedNameRevision!=_nameRevision || ![_displayLanguage isEqual:MWLanguage()]) {
        [self showMessages:messages chat:_chatID];
        return;
    }
    NSCalendar *calendar=NSCalendar.currentCalendar;
    NSTimeInterval stop=NSProcessInfo.processInfo.systemUptime+.001;
    while (page.count<count) {
        NSUInteger i=page.count;
        NSDictionary *message=messages[i],*quote=message[@"quoted"];
        MWEntry *entry=[MWEntry new];
        entry.message=message;
        entry.senderTitle=_displayAuthor ? _displayAuthor(message) : MWMessageAuthor(message);
        if (quote) entry.quoteTitle=_displayAuthor ? _displayAuthor(quote) : MWMessageAuthor(quote);
        BOOL day;
        entry.grouped=MWGrouped(message,i ? messages[i-1] : nil,calendar,&day);
        if (day) entry.day=MWTimeHeading(message,[NSDate dateWithTimeIntervalSince1970:[message[@"timestamp"] doubleValue]]);
        entry.endsGroup=!MWGrouped(messages[i+1],message,calendar,&day);
        [entry measure:_columnWidth accent:_accent];
        [page addObject:entry];
        // During insertion AppKit binds rows near the old scroll position.
        // After restoring the anchor the end of this page is next to appear.
        // Prepare links at both edges while the remaining rows are measured.
        if (page.count%8==0 || page.count==count) {
            NSUInteger start=(i/8)*8;
            if (start<32 || count-page.count<16) {
                NSMutableArray *links=nil;
                for (NSUInteger j=start;j<page.count;j++) {
                    MWEntry *candidate=page[j];
                    if (candidate.linked || !candidate.body.length) continue;
                    if (!links) links=[NSMutableArray arrayWithCapacity:8];
                    [links addObject:candidate];
                }
                if (links.count) [self detectLinks:links];
            }
        }
        if (NSProcessInfo.processInfo.systemUptime>=stop) {
            __weak MWTranscript *weak=self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
                [weak preparePage:page count:count ticket:ticket];
            });
            return;
        }
    }
    // Capture the anchor at commit time, after any ongoing trackpad movement.
    [self applyMessages:messages chat:_chatID prepared:page];
    if (_visibleMessagesChanged) _visibleMessagesChanged();
}
- (void)showMessages:(NSArray<NSDictionary *> *)messages chat:(NSString *)chatID {
    [self applyMessages:messages chat:chatID prepared:nil];
}
- (void)applyMessages:(NSArray<NSDictionary *> *)messages chat:(NSString *)chatID prepared:(NSArray<MWEntry *> *)prepared {
    _pendingPage=nil;
    _pageTicket++;
    BOOL changedChat = ![_chatID isEqualToString:chatID];
    BOOL languageChanged = ![_displayLanguage isEqual:MWLanguage()];
    BOOL namesChanged=_displayedNameRevision!=_nameRevision;
    if (!languageChanged && !changedChat && !namesChanged && _snapshot==messages) return;
    _displayedNameRevision=_nameRevision;
    _snapshot=messages.copy;
    if (languageChanged) {
        _displayLanguage=MWLanguage();
        _older.title=MWL(@"Import History from iPhone…");
        [_table setAccessibilityLabel:MWL(@"Messages")];
    }
    if (changedChat) {
        [_yearDial dismiss];
        [_linkQueue cancelAllOperations];
        [_thumbnails reset];
        _scrollingDown=NO;
        [_transfers removeAllObjects];
        [self clearRanges];
        [self clearNativeSelection];
        [self stopPlayback];
        _lastPageRequest = 0;
    }
    _chatID = [chatID copy];
    _older.hidden = !_importHistory || messages.count != 0 || !chatID.length;
    if (!languageChanged && !changedChat && !namesChanged && messages.count==_entries.count && [self updateReceipts:messages]) return;
    MWTextSelection *saved = changedChat ? nil : [self captureTextSelection];
    _applying = YES;
    BOOL stick = changedChat || [self atBottom];
    NSInteger first = [_table rowAtPoint:NSMakePoint(1, _table.visibleRect.origin.y + .5)];
    NSString *anchor = first >= 0 && (NSUInteger)first < _entries.count ? _entries[first].message[@"id"] : nil;
    CGFloat offset = anchor ? _table.visibleRect.origin.y - NSMinY([_table rectOfRow:first]) : 0;
    NSMutableSet *selected = [NSMutableSet set];
    if (!changedChat) {
        [_table.selectedRowIndexes enumerateIndexesUsingBlock:^(NSUInteger row, BOOL *stop) {
            if (row < self.entries.count) [selected addObject:self.entries[row].message[@"id"]];
        }];
    }
    NSMutableArray *entries = [NSMutableArray arrayWithCapacity:messages.count];
    NSMutableDictionary *indices = [NSMutableDictionary dictionaryWithCapacity:messages.count];
    NSMutableIndexSet *changed = [NSMutableIndexSet indexSet];
    NSMutableIndexSet *selection = [NSMutableIndexSet indexSet];
    NSDictionary *previous;
    NSCalendar *calendar = NSCalendar.currentCalendar;
    BOOL sameOrder = !changedChat && _entries.count == messages.count;
    NSUInteger oldCount=_entries.count;
    NSUInteger added=messages.count>oldCount ? messages.count-oldCount : 0;
    BOOL prefix=added && oldCount && !changedChat && !languageChanged;
    BOOL suffix=prefix;
    for (NSDictionary *message in messages) {
        NSString *mid = message[@"id"];
        if (!mid || indices[mid]) { prefix=suffix=NO; continue; }
        NSNumber *oldIndex = changedChat ? nil : _indices[mid];
        NSUInteger i=entries.count, j=oldIndex.unsignedIntegerValue;
        if (!oldIndex || j!=i) sameOrder=NO;
        if (i<added ? oldIndex!=nil : (!oldIndex || j!=i-added)) prefix=NO;
        if (i<oldCount ? (!oldIndex || j!=i) : oldIndex!=nil) suffix=NO;
        MWEntry *entry = oldIndex ? _entries[j] : nil;
        if (!entry && i<prepared.count && [prepared[i].message isEqual:message]) {
            indices[mid]=@(i);
            [entries addObject:prepared[i]];
            previous=message;
            continue;
        }
        // Only the boundary of a new page needs to regroup. Preserve the
        // original day's label and measured text for unchanged neighbours.
        NSDictionary *prior=oldIndex && j ? _entries[j-1].message : nil;
        // Keep the raw event for copying and receipt comparisons. A delayed
        // contact update only invalidates rows whose visible labels changed.
        NSString *senderTitle=entry.senderTitle, *quoteTitle=entry.quoteTitle;
        BOOL renamed=NO;
        if (!entry || namesChanged || languageChanged || message!=entry.message) {
            senderTitle=_displayAuthor ? _displayAuthor(message) : MWMessageAuthor(message);
            NSDictionary *quote=message[@"quoted"];
            quoteTitle=quote ? (_displayAuthor ? _displayAuthor(quote) : MWMessageAuthor(quote)) : nil;
            renamed=![senderTitle isEqual:entry.senderTitle] ||
                (quoteTitle!=entry.quoteTitle && ![quoteTitle isEqual:entry.quoteTitle]);
        }
        if (languageChanged || renamed || !entry || previous!=prior || message!=entry.message) {
            BOOL day;
            BOOL grouped=MWGrouped(message,previous,calendar,&day);
            if (renamed || languageChanged || !entry || grouped!=entry.grouped || day!=(entry.day!=nil) ||
                ![entry.message isEqual:message]) {
                [changed addIndex:i];
                entry=[MWEntry new];
                entry.message=message;
                entry.senderTitle=senderTitle;
                entry.quoteTitle=quoteTitle;
                if (day) entry.day=MWTimeHeading(message,[NSDate dateWithTimeIntervalSince1970:[message[@"timestamp"] doubleValue]]);
                entry.grouped=grouped;
            }
        }
        if ([selected containsObject:mid]) [selection addIndex:entries.count];
        indices[mid] = @(entries.count);
        [entries addObject:entry];
        previous = message;
    }
    BOOL hasMedia=NO;
    for (NSUInteger i=0;i<entries.count;i++) {
        MWEntry *entry=entries[i];
        if (!hasMedia && (entry.message[@"content"][@"media"] || entry.message[@"poster"])) hasMedia=YES;
        BOOL ends=i+1==entries.count || ![(MWEntry *)entries[i+1] grouped];
        if (entry.endsGroup!=ends) {
            entry.endsGroup=ends;
            entry.width=-1;
            [changed addIndex:i];
        }
    }
    _indices = indices.copy;
    _entries = entries.copy;
    if (_reelEntry) {
        NSNumber *row=_indices[_reelEntry.message[@"id"]];
        if (!row || _entries[row.unsignedIntegerValue]!=_reelEntry) [self closeReel];
    }
    if (_hasMedia && !hasMedia && !changedChat) [_thumbnails reset];
    _hasMedia=hasMedia;
    _hasPreparedWindow=NO;
    if (_appleAudio) {
        NSNumber *row=_indices[_audioMessage];
        if (!row || ![_appleAudio isEqual:_entries[row.unsignedIntegerValue].message[@"content"]])
            [self stopPlayback];
    }
    // An edit, deletion or cache eviction can invalidate a preview even
    // while the chat stays open. Receipt changes alone leave it in place.
    if ([_viewer isKindOfClass:MWPhotoPreviewPanel.class]) {
        NSDictionary *message=((MWPhotoPreviewPanel *)_viewer).message;
        NSNumber *row=message ? _indices[message[@"id"]] : nil;
        if (!row || ![message[@"content"] isEqual:_entries[row.unsignedIntegerValue].message[@"content"]]) {
            [_viewer close];
            _viewer=nil;
        }
    }
    for (MWPreviewItem *item in _previewItems) {
        NSNumber *row=_indices[item.messageID];
        NSDictionary *current=row ? _entries[row.unsignedIntegerValue].message : nil;
        if (![MWPreviewPath(current) isEqual:item.previewItemURL.path] ||
            (item.appleContent && ![item.appleContent isEqual:current[@"content"]])) {
            [self closeQuickLook];
            break;
        }
    }
    if (_spanning) {
        BOOL invalid=selection.count!=selected.count;
        for (NSString *mid in _clipText) {
            NSNumber *index=_indices[mid];
            if (!index) { invalid=YES; break; }
            MWEntry *e=_entries[index.unsignedIntegerValue];
            [e measure:_columnWidth accent:_accent];
            if (![_clipText[mid] isEqual:e.body.string]) { invalid=YES; break; }
        }
        if (invalid) { [self clearRanges]; [selection removeAllIndexes]; [_table deselectAll:nil]; }
    }
    if ((sameOrder || prefix || suffix) && _entries.count==messages.count) {
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
            context.duration=0;
            if (prefix || suffix) {
                NSIndexSet *inserted=[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(prefix ? 0 : oldCount,added)];
                [changed removeIndexes:inserted];
                [self.table insertRowsAtIndexes:inserted withAnimation:NSTableViewAnimationEffectNone];
                if (suffix) [changed addIndex:oldCount-1]; // move the bottom inset
            }
            if (changed.count) {
                [self.table noteHeightOfRowsWithIndexesChanged:changed];
                [self.table reloadDataForRowIndexes:changed columnIndexes:[NSIndexSet indexSetWithIndex:0]];
            }
        } completionHandler:nil];
        if (![_table.selectedRowIndexes isEqual:selection]) [_table selectRowIndexes:selection byExtendingSelection:NO];
    } else {
        [_table reloadData];
        [_table selectRowIndexes:selection byExtendingSelection:NO];
    }
    BOOL prepended = !changedChat && anchor && _indices[anchor] && [_indices[anchor] integerValue] > first;
    if (stick && !prepended && !(_browsingHistory && anchor && _indices[anchor])) [self scrollToBottom];
    else if (anchor && _indices[anchor]) [self scrollToY:NSMinY([_table rectOfRow:[_indices[anchor] integerValue]]) + offset];
    [self restoreTextSelection:saved];
    if (_spanning) [self refreshRanges];
    _applying = NO;
    [self scheduleWarmup];
}
- (void)notify:(NSString *)action message:(NSDictionary *)message value:(id)value {
    BOOL localVoice=[action isEqual:@"voiceLanguage"] || [action isEqual:@"voiceEngine"];
    if (localVoice && !MWLocalVoiceResult(message)) return;
    if (message[@"linkedChat"] && ![action isEqual:@"retryVoice"] && !localVoice &&
        !([action isEqual:@"checkBackup"] && [message[@"backupMissing"] boolValue])) return;
    if ([message[@"apple"] boolValue] && ![action isEqual:@"nearTop"]) return;
    if (_action) _action(action, message, value);
}
- (NSArray<NSDictionary *> *)visibleMessages {
    NSRange rows = [_table rowsInRect:_table.visibleRect];
    if (rows.location==NSNotFound || rows.location>=_entries.count) return @[];
    NSUInteger end=MIN(NSMaxRange(rows),_entries.count);
    NSMutableArray *out=[NSMutableArray arrayWithCapacity:end-rows.location];
    for (NSUInteger i=rows.location;i<end;i++) [out addObject:_entries[i].message];
    return out;
}
// Include visible rows on both sides, independent of scroll direction.
- (NSArray<NSDictionary *> *)messagesAround:(NSDictionary *)message radius:(NSUInteger)radius {
    NSNumber *index=message[@"id"] ? _indices[message[@"id"]] : nil;
    NSUInteger center=index.unsignedIntegerValue;
    if (!index || center>=_entries.count || _entries[center].message!=message) return @[];
    NSUInteger first=center-MIN(radius,center);
    NSUInteger end=center+1+MIN(radius,_entries.count-center-1);
    NSMutableArray *result=[NSMutableArray arrayWithCapacity:end-first];
    for (NSUInteger i=first;i<end;i++) [result addObject:_entries[i].message];
    return result;
}
- (NSArray<NSDictionary *> *)nearbyMessages {
    return [self messagesAheadOf:[_table rowsInRect:_table.visibleRect] limit:8];
}
- (NSArray<NSDictionary *> *)messagesAheadOf:(NSRange)rows limit:(NSUInteger)limit {
    if (!rows.length || rows.location>=_entries.count) return @[];
    NSMutableArray *result=[NSMutableArray arrayWithCapacity:limit];
    NSInteger index=_scrollingDown ? (NSInteger)NSMaxRange(rows) : (NSInteger)rows.location-1;
    while (index>=0 && index<(NSInteger)_entries.count && result.count<limit) {
        [result addObject:_entries[index].message];
        index+=_scrollingDown ? 1 : -1;
    }
    return result;
}
// Work on copies. Only publish if the same body is still waiting for
// detection. A visible cell can finish first or an accent change can
// replace the attributed string while this worker is running.
- (void)detectLinks:(NSArray<MWEntry *> *)entries {
    // A scroll step may uncover several links. Schedule one worker and
    // one publication per batch instead of waking the main queue per row.
    NSMutableArray<NSAttributedString *> *originals=[NSMutableArray arrayWithCapacity:entries.count];
    NSMutableArray<NSColor *> *colors=[NSMutableArray arrayWithCapacity:entries.count];
    for (MWEntry *entry in entries) {
        [originals addObject:entry.body];
        [colors addObject:entry.colored ? NSColor.whiteColor : _accent];
    }
    [_linkQueue addOperationWithBlock:^{
        NSMutableArray *linked=[NSMutableArray arrayWithCapacity:entries.count];
        for (NSUInteger i=0;i<entries.count;i++) {
            NSMutableAttributedString *body=originals[i].mutableCopy;
            MWApplyDetectedLinks(body,colors[i]);
            [linked addObject:body];
        }
        dispatch_async(dispatch_get_main_queue(),^{
            for (NSUInteger i=0;i<entries.count;i++) {
                MWEntry *row=entries[i];
                if (row.body==originals[i] && !row.linked) { row.body=linked[i]; row.linked=YES; }
            }
        });
    }];
}
// NSView posts bounds changes even when only one pixel has moved. Keep
// the next unmeasured index across slices. A turn, resize or new snapshot
// invalidates the old direction, not the measurements stored on the rows.
- (void)warmVisibleRange {
    if (!self.window || self.hiddenOrHasHiddenAncestor || !_entries.count) return;
    NSRange rows=[_table rowsInRect:_table.visibleRect];
    if (!rows.length || rows.location>=_entries.count) return;
    NSInteger step=_scrollingDown ? 1 : -1;
    NSInteger lead=_scrollingDown ? (NSInteger)NSMaxRange(rows) : (NSInteger)rows.location-1;
    BOOL reset=!_hasPreparedWindow || _preparedDown!=_scrollingDown || _preparedWidth!=_columnWidth ||
        (lead-_lastLeading)*step<0;
    BOOL moved=reset || lead!=_lastLeading;
    if (reset || (_preparedThrough-lead)*step<0) _preparedThrough=lead;
    _lastLeading=lead;
    _hasPreparedWindow=YES;
    _preparedDown=_scrollingDown;
    _preparedWidth=_columnWidth;
    // Only local thumbnails get a longer runway. WhatsApp's separate
    // transfer queue still inspects at most eight rows for one download.
    if (moved && _hasMedia && _chatID.length) [_thumbnails warm:[self messagesAheadOf:rows limit:20]];
    // A pending page already has its own main-loop budget. Resume
    // speculative measurements after committing the new rows.
    if (_pendingPage) return;
    // AppKit asks for heights in batches of roughly 100. Keep one batch
    // and a margin ready without sizing hundreds of rows on every turn.
    NSInteger end=_scrollingDown ? MIN(lead+144,(NSInteger)_entries.count) : MAX(lead-144,-1);
    if (!moved && _preparedThrough==end) return;
    NSTimeInterval deadline=0;
    while (_preparedThrough>=0 && _preparedThrough<(NSInteger)_entries.count && _preparedThrough!=end) {
        MWEntry *entry=_entries[_preparedThrough];
        _preparedThrough+=step;
        if (entry.body && entry.width==_columnWidth) continue;
        if (!deadline) deadline=NSProcessInfo.processInfo.systemUptime+.00075;
        [entry measure:_columnWidth accent:_accent];
        if (NSProcessInfo.processInfo.systemUptime>=deadline) {
            [self scheduleWarmup];
            break;
        }
    }
    if (!_linkQueue.operationCount) {
        NSMutableArray *links=nil;
        for (NSInteger i=lead; i>=0 && i<(NSInteger)_entries.count && (i-lead)*step<18; i+=step) {
            MWEntry *entry=_entries[i];
            if (!entry.linked && entry.body.length) {
                if (!links) links=[NSMutableArray new];
                [links addObject:entry];
            }
        }
        if (links.count) [self detectLinks:links];
    }
}
- (void)scheduleWarmup {
    if (_preparingRows || !_entries.count) return;
    _preparingRows=YES;
    __weak MWTranscript *weakSelf=self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        MWTranscript *view=weakSelf;
        view.preparingRows=NO;
        [view warmVisibleRange];
    });
}
- (void)didScroll:(NSNotification *)note {
    if (_reelPlayer && !_applying) [self checkReelVisibility];
    CGFloat y=NSMinY(_scroll.contentView.bounds);
    if (!_applying && fabs(y-_lastScrollY)>.5) _scrollingDown=y>_lastScrollY;
    _lastScrollY=y;
    [self scheduleWarmup];
    if (!_applying && _visibleMessagesChanged) _visibleMessagesChanged();
    // AppKit can route a live gesture directly through the clip view.
    NSEvent *event=NSApp.currentEvent;
    if (!_applying && self.hasHistoryRange && event.type==NSEventTypeLeftMouseDragged)
        [self userScrolledOlder:!_scrollingDown];
    else if (!_applying && !_scroll.handlingWheel && event.type==NSEventTypeScrollWheel && event.scrollingDeltaY!=0)
        [self userScrolledOlder:event.scrollingDeltaY>0];
}
- (void)requestLocalPage {
    if (_applying || _pendingPage || !_entries.count || NSProcessInfo.processInfo.systemUptime - _lastPageRequest < 1.3) return;
    _lastPageRequest = NSProcessInfo.processInfo.systemUptime;
    if (_linkedHistory && _pageHistory) { _pageHistory(YES); return; }
    [self notify:@"nearTop" message:_entries.firstObject.message value:nil];
}
- (void)openHistoryImport:(id)sender {
    if (!_applying && !_pendingPage && _chatID.length && !_entries.count && _importHistory)
        _importHistory();
}
- (void)selectWithModifiers:(NSEvent *)event row:(NSUInteger)row {
    [self clearNativeSelection];
    [self clearRanges];
    [_table.window makeFirstResponder:_table];
    if ((event.modifierFlags & NSEventModifierFlagShift) && _table.selectedRow >= 0) {
        NSUInteger start = MIN((NSUInteger)_table.selectedRow, row);
        NSUInteger end = MAX((NSUInteger)_table.selectedRow, row);
        [_table selectRowIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(start,end-start+1)] byExtendingSelection:NO];
    } else if ([_table isRowSelected:row]) [_table deselectRow:row];
    else [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:YES];
}
// A drag may span independently recycled NSTextViews. Keep the boundary
// ranges by message ID. Interior rows come from the store, even offscreen.
- (void)showRangesInCell:(MWBubbleCell *)cell {
    NSTextView *view=cell.body;
    if (!cell.rangeHighlighted && (!_spanning || !cell.selected)) return;
    NSRange all=NSMakeRange(0,view.string.length);
    if (cell.rangeHighlighted) {
        if (all.length) [view.layoutManager removeTemporaryAttribute:NSBackgroundColorAttributeName forCharacterRange:all];
        cell.rangeHighlighted=NO;
    }
    if (!all.length || view.hidden) return;
    if (!_spanning || !cell.selected) return;
    NSValue *clip=_clips[cell.entry.message[@"id"]];
    NSRange range=clip ? NSIntersectionRange(all,clip.rangeValue) : all;
    cell.rangeHighlighted=range.length>0;
    if (range.length) [view.layoutManager addTemporaryAttribute:NSBackgroundColorAttributeName
        value:[NSColor.selectedTextBackgroundColor colorWithAlphaComponent:.80] forCharacterRange:range];
}
- (void)refreshRanges {
    [_table enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *row, NSInteger index) {
        if (!row.numberOfColumns) return;
        MWBubbleCell *cell=[row viewAtColumn:0];
        cell.selected=[self.table isRowSelected:index];
        [self showRangesInCell:cell];
        cell.needsDisplay=YES;
    }];
}
- (void)clearRanges {
    if (!_spanning) return;
    _spanning=NO; _clips=nil; _clipText=nil;
    [self refreshRanges];
}
- (void)tableViewSelectionDidChange:(NSNotification *)notification {
    if (!_applying && !_selectingSpan) [self clearRanges];
}
- (void)selectFromRow:(NSUInteger)a offset:(NSUInteger)anchor toRow:(NSUInteger)b offset:(NSUInteger)end {
    if (a>=_entries.count || b>=_entries.count) return;
    if (a>b) { [self selectFromRow:b offset:end toRow:a offset:anchor]; return; }
    MWEntry *first=_entries[a], *last=_entries[b];
    [first measure:_columnWidth accent:_accent];
    [last measure:_columnWidth accent:_accent];
    NSString *startText=first.body.string ?: @"", *endText=last.body.string ?: @"";
    anchor=MIN(anchor,startText.length);
    end=MIN(end,endText.length);
    if (a==b) {
        [self clearRanges];
        [_table deselectAll:nil];
        MWBubbleCell *cell=[_table viewAtColumn:0 row:a makeIfNecessary:YES];
        if (cell.body.hidden) return;
        [self.window makeFirstResponder:cell.body];
        NSRange range=NSMakeRange(MIN(anchor,end),MAX(anchor,end)-MIN(anchor,end));
        cell.body.selectedRange=range.length ? [startText rangeOfComposedCharacterSequencesForRange:range] : range;
        return;
    }
    // A boundary at the very end/start contributes no text from that row.
    NSUInteger lo=a+(startText.length && anchor==startText.length);
    NSUInteger hi=b-(endText.length && !end);
    [self clearNativeSelection];
    [self.window makeFirstResponder:_table];
    if (lo>hi) { [self clearRanges]; [_table deselectAll:nil]; return; }
    NSMutableDictionary *clips=[NSMutableDictionary dictionary], *originals=[NSMutableDictionary dictionary];
    if (lo==a && anchor && anchor<startText.length) {
        NSRange range=[startText rangeOfComposedCharacterSequencesForRange:NSMakeRange(anchor,startText.length-anchor)];
        clips[first.message[@"id"]]=[NSValue valueWithRange:range];
        originals[first.message[@"id"]]=startText;
    }
    if (hi==b && end && end<endText.length) {
        NSRange range=[endText rangeOfComposedCharacterSequencesForRange:NSMakeRange(0,end)];
        clips[last.message[@"id"]]=[NSValue valueWithRange:range];
        originals[last.message[@"id"]]=endText;
    }
    _spanning=YES; _clips=clips; _clipText=originals;
    _selectingSpan=YES;
    [_table selectRowIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(lo,hi-lo+1)] byExtendingSelection:NO];
    _selectingSpan=NO;
    [self refreshRanges];
}
- (void)clearNativeSelection {
    MWBodyView *body=(id)self.window.firstResponder;
    if ([body isKindOfClass:MWBodyView.class] && [body isDescendantOf:_table])
        body.selectedRange=NSMakeRange(0,0);
}
- (void)extendDragFrom:(NSString *)identifier offset:(NSUInteger)start windowPoint:(NSPoint)point {
    NSNumber *from=_indices[identifier];
    if (!from || !_entries.count) return;
    NSPoint p=[_table convertPoint:point fromView:nil];
    NSRect bounds=_table.visibleRect;
    CGFloat delta=p.y<NSMinY(bounds)+8 ? -MIN(26,NSMinY(bounds)+8-p.y) :
                  p.y>NSMaxY(bounds)-8 ? MIN(26,p.y-NSMaxY(bounds)+8) : 0;
    if (delta) {
        [self scrollToY:NSMinY(bounds)+delta];
        p=[_table convertPoint:point fromView:nil];
    }
    NSInteger row=[_table rowAtPoint:NSMakePoint(1,MAX(0,p.y))];
    if (row<0) row=p.y<=0 ? 0 : (NSInteger)_entries.count-1;
    if ((NSUInteger)row>=_entries.count) return;
    MWBubbleCell *target=[_table viewAtColumn:0 row:row makeIfNecessary:YES];
    NSTextView *text=target.body;
    NSPoint local=[text convertPoint:point fromView:nil];
    NSUInteger offset;
    if (text.hidden || local.y<0) offset=0;
    else if (local.y>=NSHeight(text.bounds)) offset=text.string.length;
    else if (row!=from.integerValue && (local.x<0 || local.x>NSWidth(text.bounds)))
        offset=row>from.integerValue ? text.string.length : 0;
    else offset=[text characterIndexForInsertionAtPoint:local];
    [self selectFromRow:from.unsignedIntegerValue offset:start toRow:row offset:offset];
}
- (BOOL)trackSelectionFrom:(NSTextView *)body event:(NSEvent *)down {
    if (down.clickCount!=1 || (down.modifierFlags & (NSEventModifierFlagShift|NSEventModifierFlagOption|NSEventModifierFlagControl))) return NO;
    MWBubbleCell *cell=(id)body.superview;
    NSString *identifier=cell.entry.message[@"id"], *chat=_chatID;
    NSWindow *window=body.window;
    if (!window || !identifier) return NO;
    NSEventMask mask=NSEventMaskLeftMouseDragged|NSEventMaskLeftMouseUp;
    // Leave clicks, link activation, double-click words and triple-click
    // paragraphs to NSTextView. Only consume the stream after a real drag.
    NSEvent *first=[window nextEventMatchingMask:mask untilDate:NSDate.distantFuture inMode:NSEventTrackingRunLoopMode dequeue:NO];
    if (first.type!=NSEventTypeLeftMouseDragged) return NO;
    NSUInteger anchor=[body characterIndexForInsertionAtPoint:[body convertPoint:down.locationInWindow fromView:nil]];
    NSPoint point=down.locationInWindow;
    while (window==self.window && [_chatID isEqual:chat] && _indices[identifier]) @autoreleasepool {
        NSEvent *event=[window nextEventMatchingMask:mask untilDate:[NSDate dateWithTimeIntervalSinceNow:1./60.]
                                            inMode:NSEventTrackingRunLoopMode dequeue:YES];
        if (event) point=event.locationInWindow;
        else if (!(NSEvent.pressedMouseButtons & 1)) break;
        [self extendDragFrom:identifier offset:anchor windowPoint:point];
        if (event.type==NSEventTypeLeftMouseUp) break;
    }
    return YES;
}
- (NSString *)textForSelection {
    if (!_table.numberOfSelectedRows || self.window.attachedSheet || self.isHiddenOrHasHiddenAncestor) return @"";
    NSMutableArray *lines=[NSMutableArray array];
    BOOL log=_table.numberOfSelectedRows>1;
    [_table.selectedRowIndexes enumerateIndexesUsingBlock:^(NSUInteger row, BOOL *stop) {
        if (row>=self.entries.count) return;
        MWEntry *e=self.entries[row];
        NSString *mid=e.message[@"id"];
        NSValue *range=self.clips[mid];
        NSString *portion=nil;
        if (range) {
            NSString *text=self.clipText[mid];
            if (!text || ![e.body.string isEqual:text] || NSMaxRange(range.rangeValue)>text.length) return;
            portion=[text substringWithRange:range.rangeValue];
        }
        NSString *line=log ? MWCopyLine(e.message,portion,self.resolveName) :
            (portion ?: MWPlainBody(e.message,self.resolveName));
        if (line.length) [lines addObject:line];
    }];
    return [lines componentsJoinedByString:@"\n"];
}
- (void)copy:(id)sender { MWCopyText(self.textForSelection); }
#pragma mark - Native attachment preview

// Shared eligibility keeps the same ordering across the native file gallery
// and the in-memory panel. Only an explicit selection can mix in documents.
- (NSString *)galleryPathForRow:(NSUInteger)row target:(NSUInteger)target selection:(NSIndexSet *)selection {
    if (selection && ![selection containsIndex:row]) return nil;
    NSDictionary *message=_entries[row].message, *start=_entries[target].message;
    if (![message[@"chat"] isEqual:start[@"chat"]]) return nil;
    if (!selection && row!=target) {
        NSString *kind=message[@"content"][@"kind"], *targetKind=start[@"content"][@"kind"];
        if ([kind isEqual:@"document"] || [kind isEqual:@"audio"] ||
            [targetKind isEqual:@"document"] || [targetKind isEqual:@"audio"]) return nil;
    }
    return MWPreviewPath(message);
}

// A native panel only knows about original URLs. Intercept an arrow when it
// crosses into a cached preview, or when returning from one to a local file.
- (BOOL)stepAcrossPreview:(NSString *)messageID direction:(NSInteger)direction {
    NSNumber *row=_indices[messageID];
    if (!row || !direction) return NO;
    BOOL preview=[_entries[row.unsignedIntegerValue].message[@"content"][@"media"][@"applePreview"] boolValue];
    NSIndexSet *selection=_table.selectedRowIndexes;
    if (selection.count<2 || ![selection containsIndex:row.unsignedIntegerValue]) selection=nil;
    for (NSInteger i=row.integerValue+direction;i>=0 && i<(NSInteger)_entries.count;i+=direction) {
        if (![self galleryPathForRow:i target:row.unsignedIntegerValue selection:selection]) continue;
        NSDictionary *next=_entries[i].message;
        if (!preview && ![next[@"content"][@"media"][@"applePreview"] boolValue]) return NO;
        if ([next[@"apple"] boolValue] && !MWAppleAttachmentIsCurrent(next[@"content"])) continue;
        [self quickLookMessage:next];
        return YES;
    }
    return preview;
}

- (NSArray<MWPreviewItem *> *)previewItemsForRow:(NSUInteger)target {
    if (target>=_entries.count || !MWPreviewPath(_entries[target].message) ||
        [_entries[target].message[@"content"][@"media"][@"applePreview"] boolValue]) return @[];
    NSIndexSet *selection=_table.selectedRowIndexes;
    if (selection.count<2 || ![selection containsIndex:target]) selection=nil;
    NSMutableArray *items=[NSMutableArray array];
    for (NSUInteger i=0;i<_entries.count;i++) {
        NSDictionary *message=_entries[i].message, *content=message[@"content"];
        NSString *path=[self galleryPathForRow:i target:target selection:selection];
        if (!path || [content[@"media"][@"applePreview"] boolValue]) continue;
        MWPreviewItem *item=[MWPreviewItem new];
        item.messageID=message[@"id"];
        if ([message[@"apple"] boolValue]) item.appleContent=content;
        item.previewItemURL=[NSURL fileURLWithPath:path isDirectory:NO];
        item.previewItemTitle=content[@"file_name"] ?: content[@"name"] ?: MWL([content[@"kind"] capitalizedString]);
        [items addObject:item];
    }
    return items;
}
- (void)quickLookMessage:(NSDictionary *)message {
    NSNumber *row=_indices[message[@"id"]];
    if (!row || !_chatID.length || self.hiddenOrHasHiddenAncestor || !self.window.visible) return;
    NSDictionary *current=_entries[row.unsignedIntegerValue].message;
    NSString *path=MWPreviewPath(current);
    if (![current[@"chat"] isEqual:message[@"chat"]] || ![path isEqual:MWPreviewPath(message)]) return;
    if ([current[@"apple"] boolValue] && !MWAppleAttachmentIsCurrent(current[@"content"])) {
        MWAttachmentUnavailable(self.window,current);
        return;
    }
    if ([current[@"content"][@"media"][@"applePreview"] boolValue]) {
        [self stopPlayback];
        if (![self.window makeFirstResponder:_table]) return;
        if (![_table isRowSelected:row.integerValue])
            [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:row.unsignedIntegerValue] byExtendingSelection:NO];
        MWPhotoPreviewPanel *panel=[[MWPhotoPreviewPanel alloc] initWithMessage:current loader:_thumbnails screen:self.window.screen];
        __weak typeof(self) weak=self;
        NSString *mid=current[@"id"];
        panel.step=^(NSInteger direction){ [weak stepAcrossPreview:mid direction:direction]; };
        _viewer=panel;
        [_viewer makeKeyAndOrderFront:nil];
        return;
    }
    NSNumber *regular=nil;
    NSURL *url=[NSURL fileURLWithPath:path isDirectory:NO];
    if (![url getResourceValue:&regular forKey:NSURLIsRegularFileKey error:NULL] || !regular.boolValue) {
        NSBeep();
        return;
    }
    NSArray<MWPreviewItem *> *items=[self previewItemsForRow:row.unsignedIntegerValue];
    NSUInteger start=[items indexOfObjectPassingTest:^BOOL(MWPreviewItem *item,NSUInteger i,BOOL *stop) {
        return [item.messageID isEqual:current[@"id"]];
    }];
    if (start==NSNotFound) return;
    [self stopPlayback];
    if (![self.window makeFirstResponder:_table]) return;
    if (![_table isRowSelected:row.integerValue])
        [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:row.unsignedIntegerValue] byExtendingSelection:NO];
    _previewItems=items;
    _previewIndex=start;
    // A hidden panel may have no controller until ordering it on screen.
    // Supply the data and starting index in beginPreviewPanelControl:.
    QLPreviewPanel *panel=QLPreviewPanel.sharedPreviewPanel;
    if (panel.currentController==self) {
        [panel reloadData];
        panel.currentPreviewItemIndex=start;
    } else [panel updateController];
    [panel makeKeyAndOrderFront:nil];
}
- (BOOL)acceptsPreviewPanelControl:(QLPreviewPanel *)panel {
    return _previewItems.count>0 && self.window.visible && !self.hiddenOrHasHiddenAncestor;
}
- (void)beginPreviewPanelControl:(QLPreviewPanel *)panel {
    _previewPanel=panel;
    panel.delegate=self;
    panel.dataSource=self;
    [panel reloadData];
    panel.currentPreviewItemIndex=_previewIndex;
}
- (void)endPreviewPanelControl:(QLPreviewPanel *)panel {
    if (panel.dataSource==self) panel.dataSource=nil;
    if (panel.delegate==self) panel.delegate=nil;
    _previewPanel=nil;
    _previewItems=nil;
}
- (void)closeQuickLook {
    QLPreviewPanel *panel=_previewPanel;
    if (panel && panel.currentController==self) {
        if (panel.inFullScreenMode) [panel exitFullScreenModeWithOptions:nil];
        [panel orderOut:nil];
        _previewItems=nil;
        [panel updateController];
    }
    _previewItems=nil;
}
- (NSInteger)numberOfPreviewItemsInPreviewPanel:(QLPreviewPanel *)panel {
    return _previewItems.count;
}
- (id<QLPreviewItem>)previewPanel:(QLPreviewPanel *)panel previewItemAtIndex:(NSInteger)i {
    if (i<0 || (NSUInteger)i>=_previewItems.count) return nil;
    MWPreviewItem *item=_previewItems[i];
    // Quick Look may request a different gallery item long after opening.
    if (item.appleContent && !MWAppleAttachmentIsCurrent(item.appleContent)) return nil;
    return item;
}
- (NSRect)previewPanel:(QLPreviewPanel *)panel sourceFrameOnScreenForPreviewItem:(id<QLPreviewItem>)item {
    if (![item isKindOfClass:MWPreviewItem.class]) return NSZeroRect;
    NSNumber *index=_indices[((MWPreviewItem *)item).messageID];
    if (!index) return NSZeroRect;
    MWBubbleCell *cell=[_table viewAtColumn:0 row:index.integerValue makeIfNecessary:NO];
    if (!cell || NSIsEmptyRect(NSIntersectionRect(cell.visibleRect,cell.entry.media))) return NSZeroRect;
    return [self.window convertRectToScreen:[cell convertRect:cell.entry.media toView:nil]];
}
- (BOOL)previewPanel:(QLPreviewPanel *)panel handleEvent:(NSEvent *)event {
    if (event.type!=NSEventTypeKeyDown ||
        (event.modifierFlags & (NSEventModifierFlagControl|NSEventModifierFlagCommand|NSEventModifierFlagOption))) return NO;
    if (event.keyCode==53 || event.keyCode==49) {
        if (!event.isARepeat) [self closeQuickLook];
        return YES;
    }
    if (event.keyCode==123 || event.keyCode==124) {
        NSInteger index=panel.currentPreviewItemIndex, direction=event.keyCode==123 ? -1 : 1;
        if (index>=0 && (NSUInteger)index<_previewItems.count &&
            [self stepAcrossPreview:_previewItems[index].messageID direction:direction]) return YES;
        if (_previewItems.count<2) return NO;
        NSInteger next=index+direction;
        if (next>=0 && (NSUInteger)next<_previewItems.count) panel.currentPreviewItemIndex=next;
        return YES;
    }
    return NO;
}

- (void)previewImage:(NSImage *)image path:(NSString *)path {
    [self closeQuickLook];
    [_viewer close];
    NSRect screen = self.window.screen.visibleFrame;
    CGFloat scale = MIN(1, MIN(screen.size.width*.8/MAX(1,image.size.width), screen.size.height*.8/MAX(1,image.size.height)));
    NSRect rect = NSMakeRect(0,0,MAX(275, image.size.width*scale), MAX(245, image.size.height*scale));
    _viewer = [[NSPanel alloc] initWithContentRect:rect styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:NO];
    _viewer.releasedWhenClosed = NO;
    _viewer.title = MWL(@"Image");
    NSImageView *photo = [NSImageView imageViewWithImage:image];
    photo.imageScaling = NSImageScaleProportionallyUpOrDown;
    _viewer.contentView = photo;
    MWAnimatedAttach(photo, path, YES);
    [_viewer center];
    [_viewer makeKeyAndOrderFront:nil];
}
- (void)setVoiceSpeed:(float)speed {
    float clamped = isfinite(speed) ? MIN(2,MAX(1,roundf(speed * 4) / 4)) : 1;
    if (_voiceSpeed == clamped) return;
    _voiceSpeed = clamped;
    if (_audio.enableRate) _audio.rate = clamped;
    [self refreshAudio];
}
- (void)closeMotion:(NSNotification *)note {
    AVPlayerView *view = (AVPlayerView *)[note.object contentView];
    [view.player pause];
    view.player = nil;
    [NSNotificationCenter.defaultCenter removeObserver:self name:NSWindowWillCloseNotification object:note.object];
}
- (void)playCompanion:(NSString *)path messageID:(NSString *)messageID {
    NSNumber *index = _indices[messageID];
    if (!index || !path.isAbsolutePath) return;
    MWEntry *entry = _entries[index.unsignedIntegerValue];
    NSDictionary *content = entry.message[@"content"];
    if (content[@"audio"]) {
        MWEntry *sound = [MWEntry new];
        sound.message = @{@"id":messageID,@"content":@{@"media":@{@"path":path}}};
        sound.own = YES; // A sticker sound is not a voice-note read receipt.
        [self toggleAudio:sound];
    } else if (content[@"motion"]) {
        [self stopPlayback];
        NSRect bounds = NSMakeRect(0,0,560,390);
        _viewer = [[NSPanel alloc] initWithContentRect:bounds styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:NO];
        _viewer.title = MWL(@"Motion photo");
        _viewer.releasedWhenClosed = NO;
        AVPlayerView *movie = [[AVPlayerView alloc] initWithFrame:bounds];
        AVURLAsset *asset = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:path] options:@{AVURLAssetReferenceRestrictionsKey:@(AVAssetReferenceRestrictionForbidAll)}];
        movie.player = [AVPlayer playerWithPlayerItem:[AVPlayerItem playerItemWithAsset:asset]];
        _viewer.contentView = movie;
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(closeMotion:) name:NSWindowWillCloseNotification object:_viewer];
        [_viewer center];
        [_viewer makeKeyAndOrderFront:nil];
        [movie.player play];
    }
}
- (void)stopPlayback {
    [self closeReel];
    _audioTicket++;
    [self closeQuickLook];
    [_viewer close];
    _viewer = nil;
    [_audio stop];
    _audio = nil;
    MWAnimatedRestart(nil);
    _audioMessage = nil;
    _appleAudio = nil;
    [_timer invalidate];
    _timer = nil;
    [_table enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *rowView, NSInteger row) {
        if (!rowView.numberOfColumns) return;
        MWBubbleCell *cell = [rowView viewAtColumn:0];
        [cell stopVideo];
        [cell.audioBar update];
    }];
}
- (void)refreshAudio {
    if (!_audio.playing) MWAnimatedRestart(nil);
    else if (!_timer && _audioMessage && _indices[_audioMessage]) {
        MWEntry *entry = _entries[[_indices[_audioMessage] unsignedIntegerValue]];
        if (entry.message[@"content"][@"audio"]) MWAnimatedRestart(entry.message[@"content"][@"media"][@"path"]);
    }
    [_table enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *rowView, NSInteger row) {
        if (!rowView.numberOfColumns) return;
        MWBubbleCell *cell = [rowView viewAtColumn:0];
        [cell.audioBar update];
    }];
    if (!_audio.playing) {
        [_timer invalidate];
        _timer = nil;
    } else if (!_timer) {
        __weak MWTranscript *weakSelf = self;
        _timer = [NSTimer scheduledTimerWithTimeInterval:.125 repeats:YES block:^(NSTimer *timer) { [weakSelf refreshAudio]; }];
    }
}
- (void)toggleAudio:(MWEntry *)entry {
    NSString *mid = entry.message[@"id"];
    NSDictionary *apple=[entry.message[@"apple"] boolValue] ? entry.message[@"content"] : nil;
    BOOL resuming = [_audioMessage isEqual:mid];
    NSTimeInterval position = 0;
    if (resuming) {
        if (!_audio) return; // Already decoding this clip.
        if (_audio.playing) {
            [_audio pause];
            [self refreshAudio];
            return;
        }
        if (apple && !MWAppleAttachmentIsCurrent(apple)) {
            [self stopPlayback];
            MWAttachmentUnavailable(self.window,entry.message);
            return;
        }
        position = _audio.currentTime;
        if ([_audio play]) {
            [self refreshAudio];
            return;
        }
        // The old output graph failed to resume. Reopen at the same position
        // without rate processing, and don't send another played receipt.
    }
    [self stopPlayback];
    NSUInteger ticket = _audioTicket;
    _audioMessage = mid;
    _appleAudio = apple;
    NSString *path = entry.message[@"content"][@"media"][@"path"];
    NSString *chat = _chatID;
    __weak MWTranscript *weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL stale=apple && !MWAppleAttachmentIsCurrent(apple);
        BOOL unreadable = NO;
        AVAudioPlayer *player = stale ? nil : MWOpenAudio(path, &unreadable);
        dispatch_async(dispatch_get_main_queue(), ^{
            MWTranscript *owner = weakSelf;
            if (owner.audioTicket != ticket || ![owner.chatID isEqual:chat] || ![owner.audioMessage isEqual:mid]) return;
            NSNumber *index = owner.indices[mid];
            NSDictionary *current = index ? owner.entries[index.unsignedIntegerValue].message : nil;
            BOOL recording = [entry.message[@"content"][@"kind"] isEqual:@"audio"];
            if (!current || (recording && ![current[@"content"][@"media"][@"path"] isEqual:path])) {
                [owner stopPlayback];
                return;
            }
            if (stale || (apple && (!MWAppleAttachmentIsCurrent(apple) || unreadable))) {
                [owner stopPlayback];
                MWAttachmentUnavailable(owner.window,entry.message);
                return;
            }
            float rate = apple || [entry.message[@"content"][@"voice_note"] boolValue] ? owner.voiceSpeed : 1;
            AVAudioPlayer *(^retry)(void) = nil;
            if (!resuming) retry = ^{ return MWFreshAudio(player); };
            owner.audio = MWStartAudio(player, rate, position, retry);
            if (owner.audio) {
                [owner refreshAudio];
                if (!resuming && !entry.own && !apple) [owner notify:@"played" message:entry.message value:nil];
                return;
            }
            [owner stopPlayback];
            if (!owner.window || owner.window.attachedSheet) return;
            NSAlert *alert = [NSAlert new];
            BOOL download = unreadable && recording && !apple && !current[@"linkedChat"] &&
                [current[@"chat"] length] && ![current[@"backupMissing"] boolValue] &&
                ![current[@"view_once"] boolValue] && ![current[@"content"][@"view_once"] boolValue];
            if (unreadable) {
                alert.messageText = MWL(@"This recording is missing, empty or unreadable.");
            } else if (!player) {
                alert.messageText = MWL(@"This recording could not be decoded.");
                if (apple) alert.informativeText = MWL(@"Try Quick Look from the message menu or open the recording in Messages.");
            } else {
                alert.messageText = MWL(@"Audio playback could not start.");
                alert.informativeText = MWL(@"Check the sound output in System Settings and try again.");
            }
            if (download) [alert addButtonWithTitle:MWL(@"Download Again")];
            [alert addButtonWithTitle:download ? MWL(@"Cancel") : MWL(@"OK")];
            NSUInteger alertTicket = owner.audioTicket;
            [alert beginSheetModalForWindow:owner.window completionHandler:^(NSModalResponse result) {
                MWTranscript *view = weakSelf;
                if (download && result == NSAlertFirstButtonReturn && view.audioTicket == alertTicket &&
                    [view.chatID isEqual:chat] && view.indices[mid]) [view notify:@"download" message:current value:nil];
            }];
        });
    });
}
@end
