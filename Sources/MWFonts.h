#pragma once
#import <AppKit/AppKit.h>

// Only explicit choices are persisted. Storing the PostScript name preserves
// the selected face (including weight and slant) without archiving NSFont.
#define MWFontMinimumSize 10
#define MWFontMaximumSize 32
static inline NSString *MWFontKey(NSString *role) {
    return [@"ChatFont." stringByAppendingString:role];
}
static inline NSFont *MWCustomFont(NSString *role) {
    NSDictionary *setting=[NSUserDefaults.standardUserDefaults dictionaryForKey:MWFontKey(role)];
    NSString *name=setting[@"face"];
    NSNumber *points=setting[@"size"];
    if (![name isKindOfClass:NSString.class] || !name.length ||
        ![points isKindOfClass:NSNumber.class] || !(points.doubleValue>=MWFontMinimumSize &&
        points.doubleValue<=MWFontMaximumSize)) return nil;
    return [NSFont fontWithName:name size:points.doubleValue];
}
static inline BOOL MWHadCustomFont(NSString *role) { return MWCustomFont(role)!=nil; }
static inline void MWSetFont(NSString *role, NSFont *font) {
    NSString *key=MWFontKey(role);
    if (!font) {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:key];
    } else if (font.fontName.length && isfinite(font.pointSize)) {
        CGFloat size=MAX(MWFontMinimumSize,MIN(MWFontMaximumSize,font.pointSize));
        [NSUserDefaults.standardUserDefaults setObject:@{@"face":font.fontName,@"size":@(size)} forKey:key];
    }
}
static inline NSFont *MWListFont(void) {
    return MWCustomFont(@"List") ?: [NSFont systemFontOfSize:NSFont.systemFontSize];
}
static inline NSFont *MWMessageFont(void) {
    return MWCustomFont(@"Message") ?: [NSFont preferredFontForTextStyle:NSFontTextStyleBody options:@{}];
}
static inline NSFont *MWCodeFont(void) {
    return MWCustomFont(@"Code") ?: [NSFont monospacedSystemFontOfSize:NSFont.systemFontSize weight:NSFontWeightRegular];
}
