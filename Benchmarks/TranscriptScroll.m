// Measure the real transcript view on synthetic data in a hidden AppKit window.
// No network, playback, user files, compositor frame pacing or live input.
#import "MWTranscript.h"
#import <CoreText/CoreText.h>
#if __has_include("MWAppleAttachment.h")
#import "MWAppleAttachment.h"
#endif
#include <time.h>

enum { Rows=480, Steps=128, Warm=12, Stride=3 };
static NSString *const chat=@"fixture@g.us";
static NSString *directory, *poster;
static BOOL paced, mixed, paging, forceLayout;
@interface MWTranscript (PageBenchmark)
- (void)showTimeline:(NSArray *)rows chat:(NSString *)chat;
@end
static void check(BOOL condition, const char *message) {
    if (!condition) { fprintf(stderr, "Transcript benchmark: %s\n",message); exit(1); }
}

static NSDictionary *message(int i, BOOL media) {
    NSString *mid=@(i).stringValue;
    BOOL own=(i%3)==1;
    NSString *body=[NSString stringWithFormat:@"*Walk %d* · Thursday\nנפגש ליד התחנה בשעה 14:00.\n"
        "Please bring a spare jacket if it rains, and leave enough time for the train back. "
        "Map and timetable at https://example.invalid/trail/%d 🥾",i,i];
    NSMutableDictionary *m=[@{@"id":mid, @"chat":chat, @"timestamp":@(1742462400+45*i),
        @"from_me":@(own), @"sender":own ? @"me" : @"friend", @"sender_name":@"נועה",
        @"status":own ? @"delivered" : @"none", @"content":@{@"kind":@"text",@"text":body}} mutableCopy];
    if (i%11==0) m[@"reactions"]=@[@{@"emoji":@"👍"}];
    if (i%13==0) m[@"quoted"]=@{@"id":@(i-1).stringValue,@"sender_name":@"Sam",@"summary":@"See you there."};
    if (media && (i%10==0 || i%10==3 || i%10==6)) {
        BOOL video=i%10==6;
        NSMutableDictionary *asset=[@{@"width":@1280,@"height":@720,@"size":@73000} mutableCopy];
        if (i%10!=3) {
            NSString *file=video ? @"movie.mp4" : @"image.jpg";
            NSString *path=[directory stringByAppendingPathComponent:[mid stringByAppendingString:file]];
            check([NSFileManager.defaultManager linkItemAtPath:[directory stringByAppendingPathComponent:file]
                                                       toPath:path error:nil],"fixture file creation failed");
            asset[@"path"]=path;
        }
        m[@"poster"]=poster;
        m[@"content"]=@{@"kind":video ? @"video" : @"image", @"media":asset.copy, @"caption":@"המסלול היום"};
    }
#if __has_include("MWAppleAttachment.h")
    if (mixed && media && i%10<4) {
        m[@"apple"]=@YES; m[@"medium"]=@"iMessage";
        if (i%10==0) {
            m[@"mediumStart"]=@"iMessage";
            NSURL *root=[NSURL fileURLWithPath:directory];
            NSString *name=[NSString stringWithFormat:@"Attachments/fixture-%d.jpg",i];
            check([NSFileManager.defaultManager copyItemAtURL:[root URLByAppendingPathComponent:@"image.jpg"]
                    toURL:[root URLByAppendingPathComponent:name] error:nil],"mixed fixture");
            NSDictionary *photo=MWAppleAttachment(root,name,nil,@"image/jpeg",nil);
            check(photo!=nil,"resolve local image");
            m[@"content"]=photo;
            [m removeObjectForKey:@"poster"];
        } else {
            m[@"content"]=@{@"kind":@"text",@"text":body};
            [m removeObjectForKey:@"poster"];
        }
    } else if (mixed && media && i%10==4) m[@"mediumStart"]=@"WhatsApp";
#endif
    return m.copy;
}

typedef struct { uint64_t cpu, wall; } Stamp;
typedef struct { double cpu[Steps], wall[Steps]; unsigned count; } Series;
static Stamp now(void) {
    return (Stamp){clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID),clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)};
}
static void record(Series *s,Stamp start) {
    Stamp end=now();
    s->cpu[s->count]=(end.cpu-start.cpu)/1e6;
    s->wall[s->count++]=(end.wall-start.wall)/1e6;
}
static int compare(const void *a, const void *b) {
    double x=*(const double *)a, y=*(const double *)b;
    return (x>y)-(x<y);
}
static void report(const char *name,Series s) {
    if (getenv("MW_SCROLL_SAMPLES")) {
        for (unsigned i=0;i<s.count;++i)
            printf("sample,%s,%u,%.6f,%.6f\n",name,i,s.cpu[i],s.wall[i]);
    }
    qsort(s.cpu,s.count,sizeof(double),compare);
    qsort(s.wall,s.count,sizeof(double),compare);
    unsigned mid=s.count/2, p95=(s.count*95+99)/100-1, p99=(s.count*99+99)/100-1;
    printf("%-20s %3u %9.3f %9.3f %9.3f %9.3f %9.3f %9.3f\n",name,s.count,
        (s.cpu[mid-1]+s.cpu[mid])/2,s.cpu[p95],s.cpu[p99],(s.wall[mid-1]+s.wall[mid])/2,s.wall[p95],s.wall[p99]);
    fflush(stdout);
}

// Make AppKit supply all visible cells synchronously, even offscreen.
static NSRange bindVisibleRows(MWTranscript *view,NSTableView *table) {
    [view layoutSubtreeIfNeeded];
    NSRange rows=[table rowsInRect:table.visibleRect];
    for (NSUInteger j=rows.location;j<NSMaxRange(rows);j++) {
        NSView *cell=[table viewAtColumn:0 row:j makeIfNecessary:YES];
        if (forceLayout) {
            // Even a hidden window must finish shaping the visible text.
            NSTextView *body=[cell valueForKey:@"body"];
            if (!body.hidden) [body.layoutManager ensureLayoutForTextContainer:body.textContainer];
        }
    }
    return rows;
}
static void verify(NSTableView *table, NSRange rows, NSArray *data, NSUInteger first) {
    check(rows.location==first && rows.length>0 && NSMaxRange(rows)<=data.count,"unexpected viewport");
    for (NSUInteger i=rows.location;i<NSMaxRange(rows);i++) {
        NSView *cell=[table viewAtColumn:0 row:i makeIfNecessary:NO];
        NSDictionary *bound=[cell valueForKeyPath:@"entry.message"];
        check([bound isEqual:data[i]],"deferred or stale message binding");
    }
    // Let queued thumbnail callbacks make progress between samples.
    CFRunLoopRunInMode(kCFRunLoopDefaultMode,0.0005,true);
}
static void run(BOOL media) {
    NSRect rect=NSMakeRect(0,0,820,720);
    NSWindow *window=[[NSWindow alloc] initWithContentRect:rect styleMask:NSWindowStyleMaskBorderless
                                                   backing:NSBackingStoreBuffered defer:NO];
    window.releasedWhenClosed=NO;
    MWTranscript *view=[[MWTranscript alloc] initWithFrame:rect];
    window.contentView=view;
    NSTableView *table=[view valueForKey:@"table"];
    NSScrollView *scroll=table.enclosingScrollView;
    NSMutableArray *data=[NSMutableArray array];
    for (int i=0;i<Rows;i++) [data addObject:message(i,media)];
    [view showMessages:data.copy chat:chat];
    [view layoutSubtreeIfNeeded];
    for (int pass=0;pass<2;pass++) {
        Series s={0};
        for (int i=0;i<Steps+Warm;i++) @autoreleasepool {
            NSUInteger first=Rows-20-Stride*(pass ? Steps+Warm-1-i : i);
            Stamp start=now();
            CGFloat y=NSMinY([table rectOfRow:first])+1;
            [scroll.contentView scrollToPoint:NSMakePoint(0,y)];
            [scroll reflectScrolledClipView:scroll.contentView];
            NSRange rows=bindVisibleRows(view,table);
            if (!paced && i>=Warm) record(&s,start);
            verify(table,rows,data,first);
            if (paced) {
                // Include verification and main-thread callbacks between
                // inputs. Thread CPU excludes time waiting for the next one.
                double remaining=1./120.-(now().wall-start.wall)/1e9;
                if (remaining>0) CFRunLoopRunInMode(kCFRunLoopDefaultMode,remaining,false);
                if (i>=Warm) record(&s,start);
            }
        }
        report(media ? (pass?"Media reverse":"Media older") : (pass?"Text reverse":"Text older"),s);
    }
    if (!media) {
        Series receipts={0}, pages={0};
        NSUInteger first=Rows-20;
        check([data[first][@"from_me"] boolValue],"receipt target is not outgoing");
        for (int i=0;i<64;i++) @autoreleasepool {
            NSMutableDictionary *updated=[data[first] mutableCopy];
            updated[@"status"]=i%2 ? @"delivered" : @"read";
            data[first]=updated.copy;
            NSArray *snapshot=data.copy;
            Stamp start=now();
            [view showMessages:snapshot chat:chat];
            NSRange rows=bindVisibleRows(view,table);
            record(&receipts,start);
            verify(table,rows,data,first);
        }
        report("Visible receipt",receipts);
        int pageSize=paging ? 120 : 12;
        Series totals={0};
        for (int i=0;i<(paging ? 8 : 24);i++) @autoreleasepool {
            if (paging) {
                // Request every page from near the leading edge, as in
                // the app. The trip there isn't part of insertion latency.
                first=10;
                [scroll.contentView scrollToPoint:NSMakePoint(0,NSMinY([table rectOfRow:first])+1)];
                [scroll reflectScrolledClipView:scroll.contentView];
                verify(table,bindVisibleRows(view,table),data,first);
            }
            for (int j=1;j<=pageSize;j++) [data insertObject:message(-pageSize*i-j,NO) atIndex:0];
            first+=pageSize;
            NSArray *snapshot=data.copy;
            Stamp start=now();
            // Count every slice, including the final insertion. Keep the
            // end-to-end latency separate from the longest uninterrupted work.
            if (paging && [view respondsToSelector:@selector(showTimeline:chat:)])
                [view showTimeline:snapshot chat:chat];
            else [view showMessages:snapshot chat:chat];
            Stamp slice=start;
            double peak=0, peakWall=0;
            while ((NSUInteger)table.numberOfRows<data.count) {
                Stamp boundary=now();
                check(paging && boundary.wall-start.wall<5e9,"page did not commit");
                peak=MAX(peak,(boundary.cpu-slice.cpu)/1e6);
                peakWall=MAX(peakWall,(boundary.wall-slice.wall)/1e6);
                slice=now();
                CFRunLoopRunInMode(kCFRunLoopDefaultMode,.0008,true);
            }
            NSRange rows=bindVisibleRows(view,table);
            if (paging) {
                Stamp end=now();
                record(&totals,start);
                pages.cpu[pages.count]=MAX(peak,(end.cpu-slice.cpu)/1e6);
                pages.wall[pages.count++]=MAX(peakWall,(end.wall-slice.wall)/1e6);
            } else record(&pages,start);
            verify(table,rows,data,first);
        }
        if (paging) {
            report("Page peak slice",pages);
            report("Page totals 120",totals);
        } else report("Prepend 12",pages);
    }
    window.contentView=nil;
    [window close];
}

int main(int argc,char **argv) { @autoreleasepool {
    [NSApplication.sharedApplication setActivationPolicy:NSApplicationActivationPolicyProhibited];
    check(argc==2,"run via Benchmarks/scroll-transcript.sh");
    directory=[NSString stringWithUTF8String:argv[1]];
    poster=[[NSData dataWithContentsOfFile:[directory stringByAppendingPathComponent:@"poster.jpg"]] base64EncodedStringWithOptions:0];
    check(poster.length>0,"missing synthetic JPEG");
    mixed=getenv("MW_SCROLL_MIXED")!=NULL;
    forceLayout=getenv("MW_SCROLL_LAYOUT")!=NULL;
    if (forceLayout) puts("Forcing TextKit layout on every visible row.");
    paging=getenv("MW_SCROLL_PAGING")!=NULL;
    if (paging) puts("Page peak slice is the longest main-thread slice per 120-row insertion. Wall includes run-loop waits and scheduling.");
#if !__has_include("MWAppleAttachment.h")
    check(!mixed,"source tree does not support mixed media");
#endif
    if (mixed) check([NSFileManager.defaultManager createDirectoryAtPath:[directory stringByAppendingPathComponent:@"Attachments"]
                     withIntermediateDirectories:YES attributes:nil error:NULL],"mixed folder");
    if (getenv("MW_SCROLL_MENLO18") || getenv("MW_SCROLL_CASCADIA18")) {
        NSUserDefaults *prefs=NSUserDefaults.standardUserDefaults;
        NSMutableDictionary *overrides=[[prefs volatileDomainForName:NSArgumentDomain] mutableCopy];
        NSString *face=getenv("MW_SCROLL_CASCADIA18") ? @"CascadiaMono-Regular" : @"Menlo-Regular";
        if (getenv("MW_SCROLL_CASCADIA18") && ![NSFont fontWithName:face size:18]) {
            NSURL *fontFile=[NSURL fileURLWithPath:[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Fonts/CascadiaMono.ttf"]];
            CTFontManagerRegisterFontsForURL((__bridge CFURLRef)fontFile,kCTFontManagerScopeProcess,NULL);
        }
        check([NSFont fontWithName:face size:18]!=nil,"requested font unavailable");
        NSDictionary *font=@{@"face":face,@"size":@18};
        overrides[@"ChatFont.Message"]=overrides[@"ChatFont.Code"]=font;
        [prefs setVolatileDomain:overrides forName:NSArgumentDomain];
        printf("Using %s 18, mixed history %s\n",face.UTF8String,mixed?"on":"off");
    }
    paced=getenv("MW_SCROLL_PACED")!=NULL;
    puts(paced ? "Scroll CPU includes callbacks and validation. Scroll wall includes deliberate waits to 8.33 ms. Page totals include any yields." :
        "Milliseconds per synchronous operation, excluding setup and asynchronous work");
    puts("Task                   N   CPU p50   CPU p95   CPU p99  Wall p50  Wall p95  Wall p99");
    @autoreleasepool { run(NO); }
    @autoreleasepool { run(YES); }
    return 0;
}}
