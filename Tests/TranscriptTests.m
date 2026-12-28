// Build with the transcript sources and AppKit, AVFoundation, AVKit, QuartzCore
// and ImageIO. No account, network, screen capture or pasteboard access.
#import "MWTranscript.h"
#import "MWReelPlayer.h"
#import "MWFormatting.h"
#import "MWFonts.h"
#import <AVKit/AVKit.h>
#import <assert.h>

@interface TranscriptApplication : NSApplication
@end
@implementation TranscriptApplication
- (void)reportException:(NSException *)exception {
    fprintf(stderr, "%s\n%s\n", exception.reason.UTF8String, exception.callStackSymbols.description.UTF8String);
    exit(1);
}
@end

static NSArray<NSDictionary *> *fixture(NSInteger start, NSInteger end) {
    NSMutableArray *messages = [NSMutableArray array];
    NSTimeInterval base = [NSCalendar.currentCalendar startOfDayForDate:NSDate.date].timeIntervalSince1970 + 12*3600;
    for (NSInteger i = start; i < end; ++i) {
        BOOL me = (i % 3 == 1);
        NSDictionary *c = @{@"kind":@"text", @"text":[NSString stringWithFormat:@"Message %ld", i]};
        switch (i) {
            case 0: c = @{@"kind":@"text", @"text":@"I’m planning the *coastal walk* tomorrow. Who’s in?"}; break;
            case 1: c = @{@"kind":@"text", @"text":@"I’d love to join! 🏄🏻‍♀️"}; break;
            case 2: c = @{@"kind":@"text", @"text":@"I’ll bring the _picnic_.\n- Bread and fruit\n- Coffee and tea"}; break;
            case 3: c = @{@"kind":@"poll", @"question":@"What time should we start?", @"options":@[@"8 am", @"9 am", @"After 10 am"], @"state":@{@"can_vote":@YES, @"counts":@[@2,@3,@0], @"voters":@5, @"selected":@[@1], @"selectable":@1}}; break;
            case 4: c = @{@"kind":@"text", @"text":@"I can make any time after nine. Does someone have the map?"}; break;
            case 5: c = @{@"kind":@"document", @"media":@{@"size":@725707}, @"file_name":@"Coastal trail.pdf"}; break;
            case 6: c = @{@"kind":@"text", @"text":@"https://example.com", @"preview":@{@"url":@"https://example.com", @"title":@"Trailhead instructions", @"description":@"Meet at the parking lot by the pier."}}; break;
            case 7: c = @{@"kind":@"text", @"text":@"👍"}; break;
            case 8: c = @{@"kind":@"audio", @"voice_note":@YES, @"seconds":@37, @"media":@{@"path":@"/nonexistent-fixture.ogg"}, @"waveform":@[@8,@24,@90,@20,@90,@30,@67,@20,@90,@15,@5,@7,@24,@19,@83,@31,@24,@50,@67,@80,@12,@18,@32,@17,@39,@78,@92,@25,@63,@40,@70,@92,@15,@30,@67,@14,@10,@12,@35,@76,@80,@42,@15,@22,@14,@17,@46,@33]}; break;
        }
        NSMutableDictionary *m = [@{@"id":@(i).stringValue, @"chat":@"demo@g.us", @"sender":me ? @"you" : @"isa", @"sender_name":@"Isabela", @"timestamp":@(base+60*i), @"content":c, @"from_me":@(me), @"status":me ? @"read" : @"none"} mutableCopy];
        if (i == 1) {
            m[@"quoted"] = @{@"id":@"0", @"sender_name":@"Isabela", @"summary":@"I’m planning the coastal walk tomorrow. Who’s in?"};
            m[@"reactions"] = @[@{@"emoji":@"❤️"}, @{@"emoji":@"❤️"}, @{@"emoji":@"🙌"}];
        }
        if (i == 4) m[@"edited"] = @YES;
        [messages addObject:m];
    }
    return messages;
}

static void snapshot(MWTranscript *view, NSString *destination) {
    [view layoutSubtreeIfNeeded];
    [view displayIfNeeded];
    if (!destination.length) return;
    NSBitmapImageRep *bitmap = [view bitmapImageRepForCachingDisplayInRect:view.bounds];
    [view cacheDisplayInRect:view.bounds toBitmapImageRep:bitmap];
    NSData *png = [bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    assert([png writeToFile:destination atomically:YES]);
}

static void testMessageGroups(MWTranscript *view, NSTableView *table, NSWindow *window) {
    [window setContentSize:NSMakeSize(545,715)];
    NSTimeInterval base=[NSCalendar.currentCalendar startOfDayForDate:NSDate.date].timeIntervalSince1970 + 11*3600;
    NSMutableArray *messages=[NSMutableArray array];
    for (NSInteger i=0;i<5;i++) {
        BOOL me=i!=2;
        [messages addObject:@{@"id":@(i).stringValue,@"timestamp":@(base+(i==4 ? 7200 : i*30)),
            @"from_me":@(me),@"sender":me?@"self":@"friend",@"chat":@"test", @"status":me?@"delivered":@"none",
            @"content":@{@"kind":@"text",@"text":i==0?@"First":@"שלום"}}];
    }
    [view showMessages:messages chat:@"groups"];
    snapshot(view,nil);
    id (^entry)(NSInteger)=^id(NSInteger row){
        return [[table viewAtColumn:0 row:row makeIfNecessary:YES] valueForKey:@"entry"];
    };
    assert(![[entry(0) valueForKey:@"endsGroup"] boolValue]);
    assert([[entry(1) valueForKey:@"endsGroup"] boolValue]);
    assert(NSHeight([[entry(0) valueForKey:@"footerRect"] rectValue])==0);
    assert(NSHeight([[entry(1) valueForKey:@"footerRect"] rectValue])>0);
    assert(NSHeight([[entry(2) valueForKey:@"footerRect"] rectValue])==0);
    assert([[entry(0) valueForKey:@"day"] containsString:[entry(0) valueForKey:@"footer"]]);
    assert(![entry(3) valueForKey:@"day"] && [entry(4) valueForKey:@"day"]);
    id original=entry(1);
    assert([[original valueForKey:@"statusLine"] isEqual:@"Delivered"]);
    NSRect row=[table rectOfRow:1];
    NSMutableDictionary *read=[messages[1] mutableCopy];
    read[@"status"]=@"read";
    read[@"read_at"]=NSNull.null;
    messages[1]=read.copy;
    [view showMessages:messages chat:@"groups"];
    assert(original==entry(1) && [[original valueForKey:@"statusLine"] isEqual:@"Read"]);
    NSDate *stamp=[NSDate dateWithTimeIntervalSince1970:base+1000];
    read[@"read_at"]=@(stamp.timeIntervalSince1970);
    messages[1]=read.copy;
    [view showMessages:messages chat:@"groups"];
    NSString *time=[NSDateFormatter localizedStringFromDate:stamp dateStyle:NSDateFormatterNoStyle timeStyle:NSDateFormatterShortStyle];
    assert([[entry(1) valueForKey:@"statusLine"] containsString:time]);
    assert(NSEqualRects(row,[table rectOfRow:1]) && original==entry(1));
    read[@"read_at"]=@(base-86400);
    messages[1]=read.copy;
    [view showMessages:messages chat:@"groups"];
    assert([[entry(1) valueForKey:@"statusLine"] hasPrefix:@"Read · Yesterday "]);
    [entry(0) setValue:@"stale" forKey:@"day"];
    [entry(1) setValue:@"stale" forKey:@"statusLine"];
    [NSNotificationCenter.defaultCenter postNotificationName:NSCalendarDayChangedNotification object:nil];
    assert([[entry(0) valueForKey:@"day"] hasPrefix:@"Today"]);
    assert([[entry(1) valueForKey:@"statusLine"] hasPrefix:@"Read · Yesterday "]);
    assert(NSEqualRects(row,[table rectOfRow:1]) && original==entry(1));
    [view showMessages:[messages subarrayWithRange:NSMakeRange(0,1)] chat:@"groups"];
    assert([[entry(0) valueForKey:@"endsGroup"] boolValue] && NSHeight([[entry(0) valueForKey:@"footerRect"] rectValue])>0);
    [view showMessages:messages chat:@"groups"];
    assert(![[entry(0) valueForKey:@"endsGroup"] boolValue] && !NSHeight([[entry(0) valueForKey:@"footerRect"] rectValue]));
    puts("PASS grouped tails, centered stamps, explicit delivery labels, missing and late read times and stable receipt geometry");
}

@interface NSTextView (HoverTesting)
- (NSCursor *)textCursorAtPoint:(NSPoint)local;
@end
@interface NSView (BubbleTesting)
- (void)configure:(id)entry;
@end

static NSPoint glyphCenter(NSTextView *body, NSUInteger index) {
    NSLayoutManager *layout=body.layoutManager;
    [layout ensureLayoutForTextContainer:body.textContainer];
    NSUInteger glyph=[layout glyphIndexForCharacterAtIndex:index];
    NSRect rect=[layout boundingRectForGlyphRange:NSMakeRange(glyph,1) inTextContainer:body.textContainer];
    NSPoint origin=body.textContainerOrigin;
    NSPoint point=NSMakePoint(origin.x+NSMidX(rect),origin.y+NSMidY(rect));
    assert(NSPointInRect(point,body.bounds));
    return point;
}

static void testLinkHover(MWTranscript *view, NSTableView *table, NSWindow *window) {
    NSString *url=@"https://example.com/trails/long-coastal-route/meeting-place-and-walking-directions";
    NSString *text=[NSString stringWithFormat:@"קישור %@ here",url];
    NSString *plain=[text stringByReplacingOccurrencesOfString:url withString:
        [@"W" stringByPaddingToLength:url.length withString:@"W" startingAtIndex:0]];
    [window setContentSize:NSMakeSize(385,720)];
    [view showMessages:@[
        @{@"id":@"url",@"chat":@"hover",@"timestamp":@1,@"content":@{@"kind":@"text",@"text":text}},
        @{@"id":@"plain",@"chat":@"hover",@"timestamp":@2,@"content":@{@"kind":@"text",@"text":plain}}
    ] chat:@"hover"];
    snapshot(view,nil);
    NSView *cell=[table viewAtColumn:0 row:0 makeIfNecessary:YES];
    NSView *other=[table viewAtColumn:0 row:1 makeIfNecessary:YES];
    NSTextView *body=[cell valueForKey:@"body"];
    NSRange link=[body.string rangeOfString:url];
    assert(link.location!=NSNotFound);
    assert(body.linkTextAttributes[NSCursorAttributeName]==NSCursor.pointingHandCursor);
    assert([body valueForKey:@"linkTracking"]);
    NSPoint start=glyphCenter(body,link.location+1), end=glyphCenter(body,NSMaxRange(link)-2);
    assert(end.y>start.y);
    assert([body textCursorAtPoint:start]==NSCursor.pointingHandCursor);
    assert([body textCursorAtPoint:end]==NSCursor.pointingHandCursor);
    assert([body textCursorAtPoint:glyphCenter(body,link.location-2)]==NSCursor.IBeamCursor);
    assert([body textCursorAtPoint:glyphCenter(body,NSMaxRange(link)+1)]==NSCursor.IBeamCursor);

    NSCursor *saved=NSCursor.currentCursor;
    NSPoint positions[]={start,end,glyphCenter(body,link.location-2)};
    for (NSUInteger i=0;i<3;i++) {
        NSEvent *event=[NSEvent mouseEventWithType:NSEventTypeMouseMoved
            location:[body convertPoint:positions[i] toView:nil] modifierFlags:0 timestamp:1
            windowNumber:window.windowNumber context:nil eventNumber:1 clickCount:0 pressure:0];
        [body mouseMoved:event];
        assert(NSCursor.currentCursor==(i<2 ? NSCursor.pointingHandCursor : NSCursor.IBeamCursor));
    }
    [saved set];
    puts("PASS native mouseMoved events on two wrapped URL lines and adjacent text update NSCursor");

    // Drive the same cell through reuse so stale link geometry cannot pass.
    id original=[cell valueForKey:@"entry"];
    [cell prepareForReuse];
    [cell configure:[other valueForKey:@"entry"]];
    assert(body==[cell valueForKey:@"body"] && [body.string isEqual:plain]);
    assert(![body valueForKey:@"linkTracking"]);
    assert([body textCursorAtPoint:glyphCenter(body,link.location+1)]==NSCursor.IBeamCursor);
    [cell prepareForReuse];
    [cell configure:original];
    assert([body valueForKey:@"linkTracking"]);
    assert([body textCursorAtPoint:end]==NSCursor.pointingHandCursor);
    puts("PASS wrapped URL hover, adjacent Hebrew and English text, and reused bubble cursors");
}

static void testBilingualSelection(MWTranscript *view, NSTableView *table, NSWindow *window) {
    NSString *text = @"🙂 פגישה בשעה 14:00\nמחר\nMeeting here";
    NSMutableArray *messages = [NSMutableArray array];
    NSArray *states = @[@"sent", @"delivered", @"read", @"played", @"pending", @"failed", @"none"];
    for (NSString *state in states) {
        [messages addObject:@{@"id":@(messages.count).stringValue, @"chat":@"rtl", @"timestamp":@10,
                              @"from_me":@YES, @"status":state,
                              @"content":@{@"kind":@"text", @"text":messages.count ? @"מה שלומך?" : text}}];
    }
    [window setContentSize:NSMakeSize(575, 650)];
    [view showMessages:messages chat:@"rtl"];
    snapshot(view, nil);
    NSTextView *(^bodyAt)(NSInteger) = ^(NSInteger i) {
        return (NSTextView *)[[table viewAtColumn:0 row:i makeIfNecessary:YES] valueForKey:@"body"];
    };
    for (NSUInteger i=0; i<states.count; ++i) {
        NSTextView *body = bodyAt(i);
        id entry = [body.superview valueForKey:@"entry"];
        NSString *receipt = [entry valueForKey:@"receipt"];
        assert(i+1 == states.count ? !receipt : [receipt isEqual:states[i]]);
        NSRect footer = [[entry valueForKey:@"footerRect"] rectValue];
        NSRect bubble = [[entry valueForKey:@"bubble"] rectValue];
        assert(NSMinY(footer)>=NSMaxY(bubble) && !NSIntersectsRect(footer, body.frame));
        if ([states[i] isEqual:@"failed"]) assert(NSHeight(footer)>0);
        else if (i+1<states.count) assert(!NSHeight(footer));
    }
    NSTextView *body = bodyAt(0);
    assert(body.selectable && [body.string isEqual:text] && NSWidth(body.frame)<300);
    NSLayoutManager *layout = body.layoutManager;
    [layout ensureLayoutForTextContainer:body.textContainer];
    NSRange word = [text rangeOfString:@"מחר"];
    NSRect hebrew = [layout lineFragmentUsedRectForGlyphAtIndex:[layout glyphIndexForCharacterAtIndex:word.location] effectiveRange:NULL];
    NSRect english = [layout lineFragmentUsedRectForGlyphAtIndex:layout.numberOfGlyphs-1 effectiveRange:NULL];
    assert(NSMinX(hebrew)>10 && fabs(NSMaxX(hebrew)-NSWidth(body.frame))<1);
    assert(NSMinX(english)<1 && NSMaxY(english)<=NSHeight(body.frame)+1);
    NSRange range = [text rangeOfString:@"14:00\nמחר\nMeeting"];
    assert(range.location != NSNotFound && [window makeFirstResponder:body]);
    body.selectedRange = range;
    void (^checkSelection)(NSInteger) = ^(NSInteger row) {
        snapshot(view, nil);
        NSTextView *current = bodyAt(row);
        assert(window.firstResponder == current && NSEqualRanges(current.selectedRange, range));
        assert([[current.string substringWithRange:current.selectedRange] isEqual:@"14:00\nמחר\nMeeting"]);
        NSMenuItem *copy = [[NSMenuItem alloc] initWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
        assert([current validateMenuItem:copy]);
    };
    checkSelection(0);
    NSMutableDictionary *read = [messages[0] mutableCopy];
    read[@"status"] = @"read";
    messages[0] = read.copy;
    [view showMessages:messages chat:@"rtl"];
    checkSelection(0);
    assert(bodyAt(0)==body && [[body.superview valueForKeyPath:@"entry.receipt"] isEqual:@"read"]);
    [messages addObject:@{@"id":@"next", @"timestamp":@11, @"content":@{@"kind":@"text", @"text":@"Hi"}}];
    [view showMessages:messages chat:@"rtl"];
    checkSelection(0);
    [messages insertObject:@{@"id":@"first", @"timestamp":@9, @"content":@{@"kind":@"text", @"text":@"Earlier"}} atIndex:0];
    [view showMessages:messages chat:@"rtl"];
    checkSelection(1);
    [window setContentSize:NSMakeSize(410, 650)];
    checkSelection(1);
    NSUserDefaults *prefs=NSUserDefaults.standardUserDefaults;
    NSDictionary *previous=[prefs volatileDomainForName:NSArgumentDomain];
    NSMutableDictionary *args=[previous mutableCopy];
    for (NSNumber *points in @[@18, @32, @10]) {
        args[MWFontKey(@"Message")]=@{@"face":@"Menlo-Regular", @"size":points};
        [prefs setVolatileDomain:args forName:NSArgumentDomain];
        [view reloadChatFonts];
        checkSelection(1);
        NSTextView *updated=bodyAt(1);
        NSFont *effective=[updated.textStorage attribute:NSFontAttributeName atIndex:updated.string.length-1 effectiveRange:NULL];
        assert([effective.fontName isEqual:@"Menlo-Regular"] && effective.pointSize==points.doubleValue);
        NSLayoutManager *lm=updated.layoutManager;
        [lm ensureLayoutForTextContainer:updated.textContainer];
        assert(NSMaxY([lm usedRectForTextContainer:updated.textContainer])<=NSHeight(updated.frame)+1);
        NSRect footer=[[updated.superview valueForKeyPath:@"entry.footerRect"] rectValue];
        assert(!NSIntersectsRect(footer,updated.frame));
    }
    [prefs setVolatileDomain:previous forName:NSArgumentDomain];
    [view reloadChatFonts];
    checkSelection(1);
    puts("PASS live font changes at 10, 18 and 32 pt preserve mixed-direction layout, selection and receipt spacing");
    [view showMessages:messages chat:@"different-account/rtl"];
    snapshot(view, nil);
    assert(!bodyAt(1).selectedRange.length);
    puts("PASS bidirectional layout, receipt spacing, multiline Copy and selection after receipt, append, history, resize and account switch");
}

@interface MWTranscript (SelectionTests)
- (void)selectFromRow:(NSUInteger)a offset:(NSUInteger)anchor toRow:(NSUInteger)b offset:(NSUInteger)end;
- (NSString *)textForSelection;
@end

// In-process event source for the offscreen transcript only. It never
// posts an input event, changes focus in another app or touches a clipboard.
@interface MWDragFixture : NSWindow
@property NSMutableArray<NSEvent *> *events;
@end
@implementation MWDragFixture
- (NSEvent *)nextEventMatchingMask:(NSEventMask)mask untilDate:(NSDate *)date inMode:(NSRunLoopMode)mode dequeue:(BOOL)dequeue {
    if (!_events) return [super nextEventMatchingMask:mask untilDate:date inMode:mode dequeue:dequeue];
    NSEvent *event=_events.firstObject;
    if (event && dequeue) [_events removeObjectAtIndex:0];
    return event;
}
@end

static void testLogSelection(void) {
    NSRect frame=NSMakeRect(0,0,620,470);
    MWDragFixture *w=[[MWDragFixture alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    MWTranscript *view=[[MWTranscript alloc] initWithFrame:frame];
    w.contentView=view;
    view.resolveName=^NSString *(NSString *sender,NSString *hint,BOOL own) {
        if (own) return @"Lee";
        return [sender isEqual:@"n"] ? @"Noa" : @"Ada";
    };
    NSCalendar *cal=[[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    cal.timeZone=NSTimeZone.localTimeZone;
    NSTimeInterval base=[cal dateWithEra:1 year:2026 month:8 day:18 hour:9 minute:8 second:0 nanosecond:0].timeIntervalSince1970;
    NSMutableArray *rows=[NSMutableArray array];
    NSArray *bodies=@[@"Before שלום\nsecond line", @"middle", @"Final message"];
    for (NSInteger i=0;i<3;i++) {
        NSDictionary *content=i==1 ? @{@"kind":@"image",@"media":@{},@"caption":@"middle"} : @{@"kind":@"text",@"text":bodies[i]};
        [rows addObject:@{@"id":@(i).stringValue,@"sender":i==0 ? @"n" : i==1 ? @"me" : @"a",
            @"chat":@"f@g.us",@"timestamp":@(base+60*i),@"from_me":i==1 ? @YES : @NO,@"content":content}];
    }
    [view showMessages:rows chat:@"account/f@g.us"];
    snapshot(view,nil);
    NSTableView *t=[view valueForKey:@"table"];
    NSString *expected=@"[9:08, 8/18/2026] Noa: שלום\nsecond line\n[9:09, 8/18/2026] Lee: [photo] middle\n[9:10, 8/18/2026] Ada: Final";
    [view selectFromRow:0 offset:7 toRow:2 offset:5];
    assert([view.textForSelection isEqual:expected] && w.firstResponder==t);
    [view selectFromRow:2 offset:5 toRow:0 offset:7];
    assert([view.textForSelection isEqual:expected]);
    // Exercise mouseDown, hit testing, range painting and release with the
    // pointer on different text views. Read only the generated NSString.
    NSTextView *a=[[t viewAtColumn:0 row:0 makeIfNecessary:YES] valueForKey:@"body"];
    NSTextView *b=[[t viewAtColumn:0 row:2 makeIfNecessary:YES] valueForKey:@"body"];
    NSPoint start=[a convertPoint:NSMakePoint(.3,6) toView:nil];
    NSPoint finish=[b convertPoint:NSMakePoint(NSWidth(b.bounds)-.1,6) toView:nil];
    NSEvent *(^mouse)(NSEventType, NSPoint)=^NSEvent *(NSEventType type,NSPoint p) {
        return [NSEvent mouseEventWithType:type location:p modifierFlags:0 timestamp:1 windowNumber:w.windowNumber
            context:nil eventNumber:0 clickCount:1 pressure:1];
    };
    NSString *full=@"[9:08, 8/18/2026] Noa: Before שלום\nsecond line\n[9:09, 8/18/2026] Lee: [photo] middle\n[9:10, 8/18/2026] Ada: Final message";
    for (int i=0;i<2;i++) {
        NSPoint origin=i ? finish : start, target=i ? start : finish;
        w.events=[@[mouse(NSEventTypeLeftMouseDragged,target),mouse(NSEventTypeLeftMouseUp,target)] mutableCopy];
        [(i ? b : a) mouseDown:mouse(NSEventTypeLeftMouseDown,origin)];
        assert(!w.events.count);
        w.events=nil;
        assert([view.textForSelection isEqual:full]);
    }
    [view selectFromRow:0 offset:7 toRow:2 offset:5];
    NSMutableDictionary *read=[rows[0] mutableCopy]; read[@"status"]=@"read"; rows[0]=read;
    [rows addObject:@{@"id":@"3",@"timestamp":@(base+200),@"content":@{@"kind":@"text",@"text":@"Not selected"}}];
    [view showMessages:rows chat:@"account/f@g.us"]; snapshot(view,nil);
    assert([view.textForSelection isEqual:expected]);
    [w setContentSize:NSMakeSize(360,340)]; snapshot(view,nil);
    assert([view.textForSelection isEqual:expected]);
    [view showMessages:rows chat:@"second/f@g.us"];
    assert(!view.textForSelection.length);
    [view showMessages:fixture(0,400) chat:@"large"];
    [view scrollToBottom];
    NSMutableIndexSet *s=[NSMutableIndexSet indexSetWithIndex:399]; [s addIndex:1];
    [t selectRowIndexes:s byExtendingSelection:NO];
    NSString *log=view.textForSelection;
    assert([log containsString:@"Lee: I’d love to join!"] || [log containsString:@"I’d love to join!"]);
    assert([log hasSuffix:@"Message 399"] && ![log containsString:@"Message 398"]);
    puts("PASS bidirectional cross-bubble drag, multiline transcript, real mouse handler, receipt updates, account switch and offscreen rows");
}

// Draw to off-screen bitmaps. Status glyphs must remain inside the footer
// and match the color and stroke count at 1x and Retina backing scales.
static void verifyDeliveryInk(void) {
    for (NSInteger scale=1;scale<=2;scale++) {
        NSInteger w=20*scale, h=16*scale, previous=0;
        for (NSString *status in @[@"none",@"sent",@"delivered",@"read",@"played",@"pending",@"failed"]) {
            NSBitmapImageRep *bitmap=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                pixelsWide:w pixelsHigh:h bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES
                isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
            [NSGraphicsContext saveGraphicsState];
            NSGraphicsContext.currentContext=[NSGraphicsContext graphicsContextWithBitmapImageRep:bitmap];
            CGContextRef ctx=NSGraphicsContext.currentContext.CGContext;
            CGContextClearRect(ctx,CGRectMake(0,0,w,h));
            CGContextTranslateCTM(ctx,0,h);
            CGContextScaleCTM(ctx,scale,-scale);
            MWDrawDeliveryTicks(NSMakeRect(2,2,16,12),status,NSColor.grayColor);
            [NSGraphicsContext restoreGraphicsState];
            NSInteger ink=0, blue=0, red=0;
            for (NSInteger x=0;x<w;x++) for (NSInteger y=0;y<h;y++) {
                NSUInteger pixel[5]={0};
                [bitmap getPixel:pixel atX:x y:y];
                if (pixel[3]<20) continue;
                assert(x>=2*scale && x<w-2*scale && y>=2*scale && y<h-2*scale);
                ink+=pixel[3];
                if (pixel[2]>pixel[0]+10) blue++;
                if (pixel[0]>pixel[2]+10) red++;
            }
            if ([status isEqual:@"none"]) assert(ink==0);
            else assert(ink>0);
            if ([status isEqual:@"delivered"]) assert(ink>previous*1.3 && blue==0);
            if ([status isEqual:@"read"] || [status isEqual:@"played"]) assert(blue>0 && ink==previous);
            if ([status isEqual:@"failed"]) assert(red>0);
            previous=ink;
        }
    }
    puts("PASS 1x/2x delivery glyphs, bounds, distinct single/double checks and read/failed colors");
}

static void writePreview(NSString *path, NSInteger width, NSInteger height) {
    NSBitmapImageRep *rep=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:width pixelsHigh:height
        bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace
        bytesPerRow:4*width bitsPerPixel:32];
    memset(rep.bitmapData, 0xff, rep.bytesPerRow*height);
    NSData *png=[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    assert([png writeToFile:path atomically:YES]);
}

static NSImage *waitForPhoto(NSTableView *table) {
    NSDate *limit=[NSDate dateWithTimeIntervalSinceNow:6];
    while (limit.timeIntervalSinceNow>0) {
        NSView *cell=[table viewAtColumn:0 row:0 makeIfNecessary:YES];
        for (NSImageView *item in cell.subviews) {
            if ([item isKindOfClass:NSClassFromString(@"MWPhoto")] && item.image) return item.image;
        }
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
    }
    return nil;
}

static void checkVideoSize(NSView *cell, NSView *picture, CGFloat width, CGFloat height) {
    id entry=[cell valueForKey:@"entry"];
    NSRect bubble=[[entry valueForKey:@"bubble"] rectValue];
    NSRect footer=[[entry valueForKey:@"footerRect"] rectValue];
    NSRect frame=picture.frame;
    assert(picture && picture.superview==cell && !picture.hidden);
    if (fabs(NSWidth(frame)-width)>=1 || fabs(NSHeight(frame)-height)>=1) {
        fprintf(stderr,"Expected %.2f × %.2f video, rendered %.2f × %.2f\n",width,height,NSWidth(frame),NSHeight(frame));
        exit(1);
    }
    assert(NSContainsRect(bubble,frame) && NSMaxY(frame)<=NSMinY(footer));
    NSTextView *body=[cell valueForKey:@"body"];
    if (!body.hidden) assert(NSMaxY(frame)<=NSMinY(body.frame));
}

static void testLookahead(void) {
    NSRect area=NSMakeRect(0,0,700,440);
    NSWindow *window=[[NSWindow alloc] initWithContentRect:area styleMask:NSWindowStyleMaskBorderless
                                                    backing:NSBackingStoreBuffered defer:NO];
    MWTranscript *view=[[MWTranscript alloc] initWithFrame:area];
    window.contentView=view;
    NSTableView *table=[view valueForKey:@"table"];
    NSScrollView *scroll=table.enclosingScrollView;
    NSMutableArray *messages=[fixture(0,240) mutableCopy];
    [view showMessages:messages chat:@"A"];
    snapshot(view,nil);
    for (NSNumber *target in @[@120,@150,@125]) {
        NSUInteger index=target.unsignedIntegerValue;
        CGFloat y=NSMinY([table rectOfRow:index])+2;
        [scroll.contentView scrollToPoint:NSMakePoint(0,y)];
        [scroll reflectScrolledClipView:scroll.contentView];
        snapshot(view,nil);
        NSRange visible=[table rowsInRect:table.visibleRect];
        NSArray *ahead=view.nearbyMessages;
        assert(ahead.count==8 && visible.location==index);
        BOOL down=index==150;
        for (NSUInteger j=0;j<8;j++)
            assert([ahead[j] isEqual:messages[down ? NSMaxRange(visible)+j : visible.location-j-1]]);
    }
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.08]];
    NSInteger row=[table rowAtPoint:NSMakePoint(1,NSMinY(table.visibleRect)+.5)];
    CGFloat offset=NSMinY(table.visibleRect)-NSMinY([table rectOfRow:row]);
    NSMutableDictionary *changed=[messages[row-1] mutableCopy];
    changed[@"content"]=@{@"kind":@"image",@"media":@{@"path":@"/synthetic/image.jpg",@"width":@600,@"height":@360}};
    messages[row-1]=changed.copy;
    [view showMessages:messages chat:@"A"];
    snapshot(view,nil);
    assert(fabs(NSMinY(table.visibleRect)-NSMinY([table rectOfRow:row])-offset)<1);
    [view showMessages:@[] chat:@"B"];
    assert(!view.nearbyMessages.count && !view.visibleMessages.count);
    puts("PASS eight-row directional lookahead, reversal, anchored media updates and chat changes");
}

static void testVideoLayout(void) {
    NSRect area=NSMakeRect(0,0,960,700);
    NSWindow *window=[[NSWindow alloc] initWithContentRect:area styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    MWTranscript *view=[[MWTranscript alloc] initWithFrame:area];
    window.contentView=view;
    NSTableView *table=[view valueForKey:@"table"];
    NSBitmapImageRep *bitmap=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:9 pixelsHigh:16
        bitsPerSample:8 samplesPerPixel:3 hasAlpha:NO isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    memset(bitmap.bitmapData,0x80,bitmap.bytesPerRow*16);
    NSData *jpeg=[bitmap representationUsingType:NSBitmapImageFileTypeJPEG properties:@{}];
    assert(jpeg.length);
    // An unplayable local path exercises control creation without audio or network.
    NSString *path=[NSTemporaryDirectory() stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"mp4"]];
    NSView *(^render)(NSInteger,NSInteger,BOOL,BOOL,NSString *)=^NSView *(NSInteger w,NSInteger h,BOOL ready,BOOL note,NSString *caption) {
        NSMutableDictionary *media=[@{@"size":@4300000} mutableCopy];
        if (w && h) { media[@"width"]=@(w); media[@"height"]=@(h); }
        if (ready) media[@"path"]=path;
        NSDictionary *content=@{@"kind":@"video",@"media":media,@"note":@(note),@"caption":caption};
        NSDictionary *message=@{@"id":@"video",@"chat":@"synthetic",@"timestamp":@1,@"content":content,
            @"poster":[jpeg base64EncodedStringWithOptions:0]};
        [view showMessages:@[message] chat:@"synthetic"];
        snapshot(view,nil);
        return [table viewAtColumn:0 row:0 makeIfNecessary:YES];
    };
    NSView *cell=render(1080,1920,NO,NO,@"");
    NSImageView *poster=nil;
    for (NSView *child in cell.subviews) if ([child isKindOfClass:NSImageView.class]) poster=(NSImageView *)child;
    NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:4];
    while (!poster.image && deadline.timeIntervalSinceNow>0)
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
    assert(poster.image);
    checkVideoSize(cell,poster,234,416);
    NSSize reserved=poster.frame.size;
    cell=render(1080,1920,YES,NO,@"");
    assert(![cell valueForKey:@"movie"]);
    checkVideoSize(cell,[cell valueForKey:@"poster"],234,416);
    NSButton *play=[cell valueForKey:@"playButton"];
    assert(play && [NSApp sendAction:play.action to:play.target from:play]);
    AVPlayerView *player=[cell valueForKey:@"movie"];
    assert([player isKindOfClass:AVPlayerView.class] && player.showsFullScreenToggleButton);
    checkVideoSize(cell,player,234,416);
    assert(NSEqualSizes(reserved,player.frame.size));
    // The same row must adapt when it is narrower than ZapFast's 320-point limit.
    [window setContentSize:NSMakeSize(350,700)];
    snapshot(view,nil);
    cell=[table viewAtColumn:0 row:0 makeIfNecessary:YES];
    assert(![cell valueForKey:@"movie"]);
    CGFloat limit=floor((table.tableColumns.firstObject.width-44)*.80);
    assert(limit>180 && limit<320);
    checkVideoSize(cell,[cell valueForKey:@"poster"],limit*1.3*9/16,limit*1.3);
    [window setContentSize:area.size];
    snapshot(view,nil);
    cell=render(1080,1920,YES,NO,@"A caption wider than the video must not stretch the portrait player.");
    assert(![[cell valueForKey:@"body"] isHidden]);
    checkVideoSize(cell,[cell valueForKey:@"poster"],234,416);
    cell=render(1920,1080,YES,NO,@"");
    checkVideoSize(cell,[cell valueForKey:@"poster"],320,180);
    cell=render(0,0,YES,NO,@"");
    checkVideoSize(cell,[cell valueForKey:@"poster"],320,180);
    cell=render(160,120,YES,NO,@"");
    checkVideoSize(cell,[cell valueForKey:@"poster"],160,120);
    cell=render(40,30,YES,NO,@"");
    checkVideoSize(cell,[cell valueForKey:@"poster"],120,90);
    cell=render(720,720,YES,YES,@"");
    checkVideoSize(cell,[cell valueForKey:@"poster"],206,206);
    [view showMessages:@[] chat:@""];
    puts("PASS inline video poster and player, portrait, resize, caption, landscape, missing size, small sources and round notes");
}

// Exercise the same native targets without presenting the system panel in
// the headless test runner or consulting any account directories.
@interface MWTranscript (PreviewTests)
- (NSArray *)previewItemsForRow:(NSUInteger)row;
- (void)quickLookMessage:(NSDictionary *)message;
@end
@interface PreviewTranscript : MWTranscript
@property NSString *opened;
@end
@implementation PreviewTranscript
- (void)quickLookMessage:(NSDictionary *)message { _opened=message[@"id"]; }
@end

static void testPreviewRouting(void) {
    NSRect frame=NSMakeRect(0,0,780,760);
    NSWindow *window=[[NSWindow alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    PreviewTranscript *view=[[PreviewTranscript alloc] initWithFrame:frame];
    window.contentView=view;
    NSTableView *table=[view valueForKey:@"table"];
    NSDictionary *(^row)(NSString *,NSString *,NSString *,BOOL)=^NSDictionary *(NSString *mid,NSString *kind,NSString *path,BOOL once){
        return @{@"id":mid,@"chat":@"local",@"timestamp":@3,@"content":@{@"kind":kind,@"view_once":@(once),
            @"media":@{@"path":path,@"width":@1920,@"height":@1080}}};
    };
    NSArray *entries=@[row(@"photo",@"image",@"/synthetic/picture.jpg",NO),
        row(@"clip",@"video",@"/synthetic/movie.mp4",NO),
        row(@"file",@"document",@"/synthetic/notes.pdf",NO),
        row(@"hidden",@"image",@"/synthetic/hidden.jpg",YES),
        row(@"remote",@"video",@"https://example.invalid/clip.mp4",NO),
        row(@"pending",@"video",@"",NO)];
    [view showMessages:entries chat:@"account/local"];
    snapshot(view,nil);
    NSArray *gallery=[view previewItemsForRow:1];
    assert(([[gallery valueForKey:@"messageID"] isEqual:@[@"photo",@"clip"]]));
    for (id item in gallery) assert([[item valueForKey:@"previewItemURL"] isFileURL]);
    assert(([[[view previewItemsForRow:2] valueForKey:@"messageID"] isEqual:@[@"file"]]));
    for (NSUInteger i=3;i<=entries.count;i++) assert(![view previewItemsForRow:i].count);
    [table selectRowIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(1,3)] byExtendingSelection:NO];
    assert(([[[view previewItemsForRow:1] valueForKey:@"messageID"] isEqual:@[@"clip",@"file"]]));
    [table selectRowIndexes:[NSIndexSet indexSetWithIndex:1] byExtendingSelection:NO];
    NSEvent *space=[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0
        windowNumber:window.windowNumber context:nil characters:@" " charactersIgnoringModifiers:@" " isARepeat:NO keyCode:49];
    [table keyDown:space];
    assert([view.opened isEqual:@"clip"]);
    view.opened=nil;
    NSView *cell=[table viewAtColumn:0 row:1 makeIfNecessary:YES];
    NSMenuItem *menuItem=[[cell valueForKey:@"actions"] itemWithTitle:@"Quick Look"];
    assert(menuItem.action && [NSApp sendAction:menuItem.action to:menuItem.target from:menuItem]);
    assert([view.opened isEqual:@"clip"]);
    view.opened=nil;
    NSButton *open=nil;
    for (NSView *control in cell.subviews)
        if ([control isKindOfClass:NSButton.class] && [control.accessibilityLabel isEqual:@"Quick Look"]) open=(id)control;
    assert(open && ![cell valueForKey:@"movie"] && NSMaxY(open.frame)<NSMaxY([[cell valueForKey:@"poster"] frame]));
    [open performClick:nil];
    assert([view.opened isEqual:@"clip"]);
    [view setValue:gallery forKey:@"previewItems"];
    [view stopPlayback];
    assert(![view valueForKey:@"previewItems"]);
    [view setValue:gallery forKey:@"previewItems"];
    [view showMessages:@[entries[0]] chat:@"account/local"];
    assert(![view valueForKey:@"previewItems"]);
    [view setValue:gallery forKey:@"previewItems"];
    [view showMessages:entries chat:@"other-account/local"];
    assert(![view valueForKey:@"previewItems"]);
    puts("PASS Quick Look button, menu, Space, gallery, selection, private and remote exclusions, lock, deletion and account switch");
}

static void testRetry(void) {
    NSRect frame=NSMakeRect(0,0,540,480);
    NSWindow *window=[[NSWindow alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    MWTranscript *view=[[MWTranscript alloc] initWithFrame:frame];
    window.contentView=view;
    NSTableView *table=[view valueForKey:@"table"];
    NSString *path=[NSTemporaryDirectory() stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"png"]];
    NSMutableDictionary *message=[@{@"id":@"image1", @"chat":@"synthetic", @"timestamp":@10,
        @"content":@{@"kind":@"image", @"media":@{@"size":@300}}} mutableCopy];
    __block NSUInteger requests=0;
    view.action=^(NSString *event,NSDictionary *row,id value) {
        assert([event isEqual:@"download"] && [row[@"id"] isEqual:@"image1"]);
        ++requests;
    };
    [view showMessages:@[message.copy] chat:@"synthetic"];
    snapshot(view,nil);
    NSView *cell=[table viewAtColumn:0 row:0 makeIfNecessary:YES];
    NSButton *button=[cell valueForKey:@"transferButton"];
    assert(button.enabled);
    [view transfer:@"image1" state:@42];
    assert(!button.enabled && [button.title containsString:@"42%"]);
    [view transfer:@"image1" state:@"Download timed out"];
    assert(button.enabled && [button.title containsString:@"Retry"] && [button.toolTip isEqual:@"Download timed out"]);
    [button performClick:nil];
    assert(requests==1);
    [view transfer:@"image1" state:@0];
    assert(!button.enabled);
    writePreview(path,16,8);
    [view transfer:@"image1" state:nil];
    message[@"content"]=@{@"kind":@"image", @"media":@{@"path":path, @"size":@300}};
    [view showMessages:@[message.copy] chat:@"synthetic"];
    snapshot(view,nil);
    NSImage *wide=waitForPhoto(table);
    assert(wide && wide.size.width>wide.size.height);
    cell=[table viewAtColumn:0 row:0 makeIfNecessary:YES];
    NSMenuItem *again=[[cell valueForKey:@"actions"] itemWithTitle:@"Download Again"];
    assert(again.action);
    [NSApp sendAction:again.action to:again.target from:again];
    assert(requests==2);
    writePreview(path,8,16);
    [view transfer:@"image1" state:nil];
    [view showMessages:@[message.copy] chat:@"synthetic"];
    snapshot(view,nil);
    NSImage *tall=waitForPhoto(table);
    assert(tall && tall.size.height>tall.size.width);
    assert([NSFileManager.defaultManager removeItemAtPath:path error:NULL]);
    puts("PASS disabled progress, Retry, Download Again and same-path thumbnail refresh");
}

// Exercise the actual row actions and lifetime without opening Instagram.
@interface OfflinePlayer : MWReelPlayer
@property (nonatomic, strong) NSURL *requested;
@property (nonatomic) BOOL stopped;
@end
@implementation OfflinePlayer
- (void)playURL:(NSURL *)url { _requested=url; }
- (void)stop { _stopped=YES; }
@end
@interface LinkTranscript : MWTranscript
@end
@implementation LinkTranscript
- (MWReelPlayer *)newReelPlayer { return [[OfflinePlayer alloc] initWithFrame:NSZeroRect]; }
@end

static void testReelCards(NSString *folder) {
    NSRect frame=NSMakeRect(0,0,670,730);
    NSWindow *window=[[NSWindow alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless
        backing:NSBackingStoreBuffered defer:NO];
    MWTranscript *view=[[LinkTranscript alloc] initWithFrame:frame];
    window.contentView=view;
    window.appearance=[NSAppearance appearanceNamed:NSAppearanceNameAqua];
    NSTableView *table=[view valueForKey:@"table"];
    NSString *url=@"https://www.instagram.com/reel/Sample-1234/?utm_source=ig_web_copy_link&igsh=tracking";
    NSString *shortURL=@"https://www.instagram.com/reel/Sample-1234/";
    NSBitmapImageRep *pixels=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:80 pixelsHigh:100
        bitsPerSample:8 samplesPerPixel:3 hasAlpha:NO isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace
        bytesPerRow:240 bitsPerPixel:24];
    for (NSUInteger y=0;y<100;y++) for (NSUInteger x=0;x<80;x++) {
        unsigned char *p=pixels.bitmapData+240*y+3*x;
        p[0]=32+x*2; p[1]=95+y; p[2]=192-x;
    }
    NSString *jpeg=[[pixels representationUsingType:NSBitmapImageFileTypeJPEG properties:@{}] base64EncodedStringWithOptions:0];
    NSDictionary *bare=@{@"id":@"bare",@"timestamp":@1,@"chat":@"links",@"from_me":@YES,@"status":@"sent",
        @"content":@{@"kind":@"text",@"text":url}};
    NSDictionary *rich=@{@"id":@"rich",@"timestamp":@2,@"chat":@"links",@"linkedChat":@"old",@"poster":jpeg,
        @"content":@{@"kind":@"text",@"text":[@"הנה " stringByAppendingString:shortURL],
        @"preview":@{@"url":url,@"title":@"The evening walk on Instagram: A trip to the waterfront"}}};
    NSDictionary *regular=@{@"id":@"news",@"timestamp":@3,@"chat":@"links",@"poster":jpeg,
        @"content":@{@"kind":@"text",@"text":@"https://example.com/travel",
        @"preview":@{@"url":@"https://example.com/travel",@"title":@"Travel diary",@"description":@"A train ride"}}};
    NSArray *rows=@[bare,rich,regular];
    [view showMessages:rows chat:@"links"];
    snapshot(view,nil);
    NSView *(^cell)(NSInteger)=^NSView *(NSInteger row){ return [table viewAtColumn:0 row:row makeIfNecessary:YES]; };
    assert(![view valueForKey:@"reelPlayer"] && [cell(0) valueForKey:@"reelButton"] && [cell(1) valueForKey:@"reelButton"]);
    assert(![cell(2) valueForKey:@"reelButton"] && [cell(2) valueForKey:@"linkPoster"]);
    NSImageView *thumb=[cell(1) valueForKey:@"linkPoster"];
    for (int i=0;i<100 && !thumb.image;i++) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
    assert(thumb.image && [[[cell(0) valueForKey:@"body"] string] isEqual:url]);
    snapshot(view,[folder stringByAppendingPathComponent:@"link-cards.png"]);
    CGFloat before=NSHeight([table rectOfRow:0]);
    [[cell(0) valueForKey:@"reelButton"] performClick:nil];
    snapshot(view,nil);
    OfflinePlayer *player=[view valueForKey:@"reelPlayer"];
    assert([player.requested.absoluteString isEqual:shortURL] && player.superview==cell(0));
    assert(NSHeight([table rectOfRow:0])>before+200 && NSContainsRect(cell(0).bounds,player.frame));
    NSMutableDictionary *receipt=bare.mutableCopy;
    receipt[@"status"]=@"delivered";
    [view showMessages:@[receipt.copy,rich,regular] chat:@"links"];
    assert(!player.stopped && [view valueForKey:@"reelPlayer"]==player);
    [window setContentSize:NSMakeSize(420,730)];
    snapshot(view,nil);
    assert(player.superview==cell(0) && NSWidth(player.frame)<=NSWidth(cell(0).bounds));
    player.onClose();
    snapshot(view,nil);
    assert(player.stopped && !player.superview && [cell(0) valueForKey:@"reelButton"]);
    [[cell(1) valueForKey:@"reelButton"] performClick:nil];
    player=[view valueForKey:@"reelPlayer"];
    assert([player.requested.absoluteString isEqual:shortURL]);
    [view stopPlayback];
    assert(player.stopped && !player.superview);
    [[cell(0) valueForKey:@"reelButton"] performClick:nil];
    player=[view valueForKey:@"reelPlayer"];
    [view showMessages:@[rich,regular] chat:@"links"];
    assert(player.stopped && !player.superview);
    [[cell(0) valueForKey:@"reelButton"] performClick:nil];
    player=[view valueForKey:@"reelPlayer"];
    [view showMessages:@[] chat:@"other"];
    assert(player.stopped && !player.superview);
    NSMutableArray *longChat=[NSMutableArray arrayWithObject:bare];
    for (int i=0;i<42;i++) {
        [longChat addObject:@{@"id":[NSString stringWithFormat:@"f%d",i],@"timestamp":@(i+2),@"chat":@"links",
            @"content":@{@"kind":@"text",@"text":@"Another message"}}];
    }
    [view showMessages:longChat chat:@"links"];
    [view jumpToMessage:@"bare"];
    snapshot(view,nil);
    [[cell(0) valueForKey:@"reelButton"] performClick:nil];
    player=[view valueForKey:@"reelPlayer"];
    assert(player.requested && !player.stopped);
    [view scrollToBottom];
    [view layoutSubtreeIfNeeded];
    for (int i=0;i<50 && !player.stopped;i++)
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
    assert(player.stopped && !player.superview && [view atBottom]);
    NSDictionary *site=@{@"id":@"site",@"timestamp":@2,@"chat":@"links",
        @"content":@{@"kind":@"text",@"text":@"https://example.com/#article",
        @"preview":@{@"url":@"https://example.com",@"title":@"Example"}}};
    [view showMessages:@[site] chat:@"links"];
    snapshot(view,nil);
    NSDictionary *metadata=[cell(0) valueForKeyPath:@"entry.linkPreview"];
    assert([metadata[@"title"] isEqual:@"Example"] && [metadata[@"url"] isEqual:@"https://example.com/#article"]);
    for (NSString *text in @[[NSString stringWithFormat:@"`%@`",url],@"https://instagram.com.example.com/reel/Bad/",@"ordinary text"]) {
        NSMutableDictionary *message=rich.mutableCopy;
        message[@"content"]=@{@"kind":@"text",@"text":text,@"preview":rich[@"content"][@"preview"]};
        [view showMessages:@[message.copy] chat:@"safety"];
        snapshot(view,nil);
        assert(![cell(0) valueForKey:@"reelButton"] && ![cell(0) valueForKey:@"linkPoster"]);
    }
    puts("PASS Reel cards, ordinary links, inline play, resize, receipt, close, lock, deletion, scroll, chat switch and spoof rejection");
}

int main(int argc, char **argv) {
    @autoreleasepool {
        [TranscriptApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        testReelCards(argc>1 ? @(argv[1]) : nil);
        testLookahead();
        testVideoLayout();
        testPreviewRouting();
        testRetry();
        verifyDeliveryInk();
        testLogSelection();
        NSColor *accent = NSColor.systemTealColor;
        NSAttributedString *text = MWFormatMessage(@"*one* _two_ ~three~ `*four*`", accent);
        assert([text.string isEqual:@"one two three *four*"]);
        assert([text attribute:NSStrikethroughStyleAttributeName atIndex:8 effectiveRange:nil]);
        text = MWFormatMessage(@"- test\n> hi\nhttps://example.com\n`https://example.com`", accent);
        NSMutableAttributedString *staged=MWFormatForMeasurement(@"- test\n> hi\nhttps://example.com\n`https://example.com`",accent);
        assert(![staged attribute:NSLinkAttributeName atIndex:14 effectiveRange:nil]);
        MWApplyDetectedLinks(staged,accent);
        assert([staged isEqualToAttributedString:text]);
        assert([text.string hasPrefix:@"• test\n▎ hi"]);
        assert([text attribute:NSLinkAttributeName atIndex:14 effectiveRange:nil]);
        assert(![text attribute:NSLinkAttributeName atIndex:text.length - 2 effectiveRange:nil]);
        text = MWFormatMessage(@"*_Two styles_* ~strike~ ```_not italic_```",accent);
        assert([text.string isEqual:@"Two styles strike _not italic_"]);
        assert([MWFormatMessage(@"file:///tmp/private",accent) attribute:NSLinkAttributeName atIndex:2 effectiveRange:nil] == nil);
        assert([MWFormatMessage(@"a_b_c",accent).string isEqual:@"a_b_c"]);
        NSRect frame = NSMakeRect(0, 0, 670, 958);
        NSWindow *window = [[NSWindow alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
        MWTranscript *view = [[MWTranscript alloc] initWithFrame:frame];
        window.contentView = view;
        [view showMessages:fixture(0,9) chat:@"demo@g.us"];
        NSString *folder = argc > 1 ? @(argv[1]) : nil;
        window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
        snapshot(view, [folder stringByAppendingPathComponent:@"transcript-light.png"]);
        NSTableView *table = [view valueForKey:@"table"];
        __block NSString *action;
        __block id payload;
        view.action = ^(NSString *event, NSDictionary *message, id value) {
            action = event;
            payload = value;
        };
        NSView *poll = [table viewAtColumn:0 row:3 makeIfNecessary:YES];
        NSButton *choice = nil;
        for (NSButton *b in poll.subviews) if ([b isKindOfClass:NSButton.class] && b.tag==2) choice=b;
        assert(choice.enabled);
        [choice performClick:nil];
        assert([action isEqual:@"vote"] && [payload isEqual:@[@2]]);
        NSMenu *menu = [poll valueForKey:@"actions"];
        NSMenuItem *star = [menu itemWithTitle:@"Star"];
        assert(star && star.action);
        [NSApp sendAction:star.action to:star.target from:star];
        assert([action isEqual:@"star"] && [payload boolValue]);
        NSMenuItem *heart = [menu itemWithTitle:@"React"].submenu.itemArray[1];
        [NSApp sendAction:heart.action to:heart.target from:heart];
        assert([action isEqual:@"react"] && [payload isEqual:@"❤️"]);
        window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        [window setContentSize:NSMakeSize(348, 1030)];
        snapshot(view, [folder stringByAppendingPathComponent:@"transcript-dark.png"]);
        [window setContentSize:NSMakeSize(645, 480)];
        [view layoutSubtreeIfNeeded];
        assert(table.numberOfRows == 9);
        NSMutableArray *mixed = [NSMutableArray array];
        NSArray *samples = @[@"السلام عليكم", @"明日の予定は？", @"*مرحبا*  བོད་", @"👨‍👨‍👦‍👦 🇵🇱", @"a\nb\nc", @"Увидимся в среду!", @"_an italic sentence_ followed by *bold type*.", [@"L" stringByPaddingToLength:445 withString:@"ong" startingAtIndex:0]];
        for (NSString *sample in samples) {
            [mixed addObject:@{@"id":@(mixed.count).stringValue,@"timestamp":@1,@"chat":@"mixed", @"content":@{@"kind":@"text", @"text":sample}}];
        }
        [view showMessages:mixed chat:@"mixed"];
        [window setContentSize:NSMakeSize(305,1100)];
        snapshot(view, [folder stringByAppendingPathComponent:@"transcript-mixed.png"]);
        assert(table.numberOfRows == samples.count);
        testMessageGroups(view, table, window);
        testLinkHover(view, table, window);
        testBilingualSelection(view, table, window);
        [window setContentSize:NSMakeSize(645,480)];
        [view layoutSubtreeIfNeeded];
        [view showMessages:fixture(0,300) chat:@"demo@g.us"];
        [view scrollToBottom];
        assert(NSMaxY(table.visibleRect) >= NSMaxY([table rectOfRow:299]) - 2);
        [view jumpToMessage:@"136"];
        assert(table.selectedRow == 136);
        assert(NSIntersectsRect([table rectOfRow:136], table.visibleRect));
        CGFloat offset = NSMinY([table rectOfRow:136]) - NSMinY(table.visibleRect);
        [view showMessages:fixture(-100,301) chat:@"demo@g.us"];
        assert(table.selectedRow == 236);
        assert(fabs(NSMinY([table rectOfRow:236]) - NSMinY(table.visibleRect) - offset) < 2);
        [view showMessages:@[] chat:@"another"];
        assert(table.numberOfRows == 0);
        assert(table.selectedRow == -1);
        [view stopPlayback];
        puts("Transcript formatting, layout, selection, navigation and pagination passed");
    }
    return 0;
}
