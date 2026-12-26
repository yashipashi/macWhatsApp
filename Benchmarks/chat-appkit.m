#import <Cocoa/Cocoa.h>
#include <stdint.h>
extern uint64_t thread_cpu_ns(void);


enum { Rows=10000, Visible=11, Warm=48, Samples=300 };

@interface ChatCell : NSTableCellView
@property NSTextField *name, *preview;
@end
@implementation ChatCell
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self=[super initWithFrame:frame])) {
        _name=[NSTextField labelWithString:@""];
        _preview=[NSTextField labelWithString:@""];
        _name.font=[NSFont systemFontOfSize:14]; _preview.font=[NSFont systemFontOfSize:13];
        _name.frame=NSMakeRect(10,30,300,20); _preview.frame=NSMakeRect(10,10,300,20);
        [self addSubview:_name]; [self addSubview:_preview];
        self.identifier=@"chat";
    }
    return self;
}
@end

@interface RowsSource : NSObject <NSTableViewDataSource,NSTableViewDelegate>
@property NSArray *rows;
@end
@implementation RowsSource
- (NSInteger)numberOfRowsInTableView:(NSTableView *)table { return self.rows.count; }
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)col row:(NSInteger)row {
    ChatCell *cell=[table makeViewWithIdentifier:@"chat" owner:nil] ?: [[ChatCell alloc] initWithFrame:NSMakeRect(0,0,310,60)];
    cell.name.stringValue=self.rows[row][0];
    cell.preview.stringValue=self.rows[row][1];
    return cell;
}
@end

static void measure(RowsSource *source,int step) {
    NSRect viewport=NSMakeRect(0,0,340,660);
    NSWindow *window=[[NSWindow alloc] initWithContentRect:viewport styleMask:NSWindowStyleMaskBorderless
                                                   backing:NSBackingStoreBuffered defer:NO];
    NSTableView *table=[[NSTableView alloc] initWithFrame:viewport];
    table.style=NSTableViewStylePlain; table.headerView=nil;
    table.rowHeight=60; table.intercellSpacing=NSZeroSize;
    NSTableColumn *col=[[NSTableColumn alloc] initWithIdentifier:@"chat"]; col.width=310;
    [table addTableColumn:col]; table.delegate=source; table.dataSource=source;
    NSScrollView *scroll=[[NSScrollView alloc] initWithFrame:viewport];
    scroll.documentView=table; window.contentView=scroll;
    [table reloadData]; [scroll layoutSubtreeIfNeeded];
    uint64_t elapsed[Samples];
    for (int i=0; i<Warm+Samples; i++) @autoreleasepool {
        int start=i*step;
        CGFloat width=0;
        uint64_t now=thread_cpu_ns();
        [scroll.contentView scrollToPoint:NSMakePoint(0,start*60)];
        [scroll reflectScrolledClipView:scroll.contentView];
        [scroll layoutSubtreeIfNeeded];
        NSRange range=[table rowsInRect:table.visibleRect];
        for (NSInteger row=range.location; row<NSMaxRange(range); row++) {
            ChatCell *cell=[table viewAtColumn:0 row:row makeIfNecessary:YES];
            width+=cell.name.intrinsicContentSize.width+cell.preview.intrinsicContentSize.width;
        }
        uint64_t ns=thread_cpu_ns()-now;
        if (!(width>0 && range.location==start && range.length==Visible)) {
            fprintf(stderr,"Unexpected viewport at row %d. Cancelled timing.\n",start);
            exit(1);
        }
        ChatCell *first=[table viewAtColumn:0 row:start makeIfNecessary:NO];
        if (![first.name.stringValue isEqual:source.rows[start][0]]) {
            fprintf(stderr,"AppKit deferred visible row %d. Cancelled timing.\n",start);
            exit(1);
        }
        if (i>=Warm) elapsed[i-Warm]=ns;
    }
    for (int i=0;i<Samples;i++) printf("AppKit %d %llu\n",step,(unsigned long long)elapsed[i]);
    window.contentView=nil;
}

int main(void) {
    @autoreleasepool {
        [NSApplication.sharedApplication setActivationPolicy:NSApplicationActivationPolicyProhibited];
        NSMutableArray *rows=[NSMutableArray array];
        for (int n=0;n<Rows;n++)
            [rows addObject:@[[NSString stringWithFormat:@"Thread %d",n],[NSString stringWithFormat:@"Message %d about the weekend",n]]];
        RowsSource *source=[RowsSource new]; source.rows=rows;
        measure(source,1); measure(source,Visible);
    }
    return 0;
}
