#import "MWLocalization.h"
#define CHECK(x) do { if (!(x)) { fprintf(stderr,"Localization check failed at %d: %s\n",__LINE__,#x); return 1; } } while (0)
int main(int argc, const char **argv) {
    @autoreleasepool {
        CHECK(argc==2);
        NSURL *resources=[NSURL fileURLWithPath:@(argv[1]) isDirectory:YES];
        CHECK(MWLanguageCodes().count==20 && MWLanguageNames().count==20);
        CHECK(([MWResolveLanguage(nil,@[@"xx",@"iw_IL.UTF-8"]) isEqual:@"he"]));
        CHECK([MWResolveLanguage(nil,@[@"pt"]) isEqual:@"pt-PT"]);
        CHECK([MWResolveLanguage(nil,@[@"pt_BR"]) isEqual:@"pt-BR"]);
        CHECK([MWResolveLanguage(nil,@[@"zh-Hans-HK"]) isEqual:@"zh-Hans"]);
        CHECK([MWResolveLanguage(nil,@[@"zh-TW"]) isEqual:@"zh-Hant"]);
        CHECK([MWResolveLanguage(@"uk",@[@"zh-Hant"]) isEqual:@"uk"]);
        CHECK([MWResolveLanguage(@"bogus",@[@"xx"]) isEqual:@"en"]);
        for (NSString *language in MWLanguageCodes()) {
            CHECK(MWConfigureLanguage(language,@[],resources));
            CHECK([MWLanguage() isEqual:language]);
            CHECK(MWRightToLeft()==([language isEqual:@"ar"] || [language isEqual:@"he"]));
            CHECK([MWL(@"Untranslated fallback") isEqual:@"Untranslated fallback"]);
            CHECK(MWL(@"Settings").length && MWL(@"Search").length);
            if (![language isEqual:@"en"]) {
                NSArray *shortcuts=@[@"Search chats",@"Find in Chat",@"Focus the message input",@"Go to the message list",
                    @"Collapse or expand the chat list",@"Archive or unarchive the open chat",@"Previous / next chat",
                    @"Chats, calls, updates, communities",@"Reply, react, copy, forward",
                    @"Go to the replied message (in the message list)",@"Message menu (in the message list)",
                    @"Zoom in / out",@"Lock macWhatsApp"];
                for (NSString *key in shortcuts) CHECK(![MWL(key) isEqual:key]);
            }
            CHECK([MWLCount(@"{} chat",@"{} chats",11) rangeOfString:@"{"].location==NSNotFound);
        }
        CHECK(MWConfigureLanguage(@"he",@[],resources));
        CHECK([MWL(@"Settings") isEqual:@"הגדרות"]);
        CHECK([MWL(@"Locked chats code…") isEqual:@"קוד לצ׳אטים נעולים…"]);
        CHECK([MWL(@"Use current authentication") isEqual:@"שימוש בשיטת האימות הנוכחית"]);
        CHECK([MWL(@"Advanced") isEqual:@"מתקדם"]);
        CHECK([MWL(@"Accent") isEqual:@"צבע הדגשה"]);
        CHECK([MWL(@"Lock when inactive") isEqual:@"נעילה לאחר חוסר פעילות"]);
        CHECK([MWL(@"Check for updates automatically") isEqual:@"בדיקה אוטומטית של עדכונים"]);
        CHECK(([MWLFill(@"{count} of {limit} selected",@{@"count":@"3",@"limit":@"4"}) isEqual:@"נבחרו 3 מתוך 4"]));
        CHECK(([MWLFill(@"Reply to {name}",@{@"name":@"אורי {name}"}) isEqual:@"בתגובה ל־אורי {name}"]));
        CHECK([MWLC(@"composer field",@"Message") isEqual:@"הודעה"]);
        CHECK([MWLC(@"message status",@"Unread") isEqual:@"לא נקראה"]);
        CHECK([MWL(@"Unread") isEqual:@"לא נקראו"]);
        CHECK(MWConfigureLanguage(@"pl",@[],resources));
        CHECK([MWLCount(@"{} chat",@"{} chats",12) isEqual:@"12 czatów"]);
        CHECK([MWLCount(@"{} chat",@"{} chats",22) isEqual:@"22 czaty"]);
        CHECK(MWConfigureLanguage(@"ar",@[],resources));
        CHECK([MWLCount(@"{} member",@"{} members",2) isEqual:@"عضوان"]);
        CHECK([MWLCount(@"{} member",@"{} members",111) isEqual:@"111 عضوًا"]);
        CHECK(!MWConfigureLanguage(@"nl",@[],[resources URLByAppendingPathComponent:@"missing"]));
        CHECK([MWLanguage() isEqual:@"ar"]);
        CHECK(MWConfigureLanguage(@"en",@[],resources));
        CHECK([MWLCount(@"{} chat",@"{} chats",2) isEqual:@"2 chats"]);
        CHECK(([MWLFill(@"{name} left {group}, {other} {",@{@"name":@"{group}",@"group":@"{name}"}) isEqual:@"{group} left {name}, {other} {"]));
        puts("PASS 20 languages, system and explicit selection, RTL, contextual labels, plural forms and fallback");
    }
    return 0;
}
