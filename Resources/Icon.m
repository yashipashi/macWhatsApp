#import <AppKit/AppKit.h>
static NSColor *color(CGFloat r, CGFloat g, CGFloat b) { return [NSColor colorWithSRGBRed:r green:g blue:b alpha:1]; }
int main(void) {
    @autoreleasepool {
        for (NSNumber *base in @[@16,@32,@128,@256,@512]) for (int scale=1;scale<=2;scale++) {
            int n=base.intValue*scale;
            NSBitmapImageRep *rep=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:n pixelsHigh:n bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
            NSGraphicsContext.currentContext=[NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
            CGContextScaleCTM(NSGraphicsContext.currentContext.CGContext,n/1024.,n/1024.);
            NSBezierPath *tile=[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(93,93,838,838) xRadius:187 yRadius:187];
            [[[NSGradient alloc] initWithStartingColor:color(.01,.36,.32) endingColor:color(.06,.81,.6)] drawInBezierPath:tile angle:70];
            NSBezierPath *back=[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(337,297,464,361) xRadius:165 yRadius:165];
            [back moveToPoint:NSMakePoint(616,321)]; [back lineToPoint:NSMakePoint(769,235)]; [back lineToPoint:NSMakePoint(734,385)]; [back closePath];
            [color(.59,1,.84) setFill]; [back fill];
            NSBezierPath *bubble=[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(217,391,525,393) xRadius:179 yRadius:179];
            [bubble moveToPoint:NSMakePoint(338,485)]; [bubble lineToPoint:NSMakePoint(263,312)]; [bubble lineToPoint:NSMakePoint(460,422)]; [bubble closePath];
            [NSColor.whiteColor setFill]; [bubble fill];
            [color(.03,.53,.415) setStroke];
            NSBezierPath *tick=[NSBezierPath bezierPath]; tick.lineWidth=55; tick.lineCapStyle=NSLineCapStyleRound; tick.lineJoinStyle=NSLineJoinStyleRound;
            [tick moveToPoint:NSMakePoint(373,580)]; [tick lineToPoint:NSMakePoint(452,509)]; [tick lineToPoint:NSMakePoint(593,660)]; [tick stroke];
            NSString *path=[NSString stringWithFormat:@"build/App.iconset/icon_%@x%@%@.png",base,base,scale==1?@"":@"@2x"];
            NSGraphicsContext.currentContext=nil;
            if (![[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES]) return 1;
        }
    }
    return 0;
}
