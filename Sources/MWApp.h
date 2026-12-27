#import "MWEngine.h"
#import "MWStore.h"
#import "MWViews.h"
#import "MWActivity.h"
#import "MWTranscript.h"
#import <UserNotifications/UserNotifications.h>
#import <AVFoundation/AVFoundation.h>
#define Prefs NSUserDefaults.standardUserDefaults

static inline BOOL MWAutoMediaEnabled(NSUserDefaults *defaults, NSString *uid) {
    if (!uid.length) return NO;
    NSString *key=[uid stringByAppendingString:@".AutoMedia"];
    return ![defaults objectForKey:key] || [defaults boolForKey:key];
}

@interface MWAccount : NSObject
@property NSString *uid;
@property MWStore *store;
@property MWEngine *engine;
@property MWActivity *activity;
@property NSMutableSet *imageRequests;
@property (copy) void (^route)(NSArray *events);
@property BOOL receipts;
@property BOOL notifications;
@property BOOL linkPreviewsDisabled;
@property BOOL exporting;
@property NSUInteger chatPinLimit;
@property BOOL demo;
@property NSString *pendingChat;
@property NSString *pendingMessage;
@property NSUInteger contactSequence;
@property NSNumber *pendingContactRequest;
@property NSString *lastLoaded;
@property NSArray *privacy;
@property NSArray *blocked;
- (void)send:(MWRow *)command;
- (NSString *)name;
@end

@class MWAppleHistory, MWYearHistory, MWPinnedGrid, MWMessagesSession, MWMutedGroups;
@interface MWApp : NSObject <NSApplicationDelegate, NSWindowDelegate, NSTableViewDelegate, NSTableViewDataSource, NSSearchFieldDelegate, NSTextViewDelegate, UNUserNotificationCenterDelegate> {
    NSWindow *_window;
    MWPane *_root,*_rail,*_sidebar,*_header,*_editor,*_field,*_empty,*_cover,*_notice;
    MWDropPane *_conversation;
    MWList *_table;
    MWPinnedGrid *_pinnedGrid;
    NSUInteger _pinnedCount;
    MWMutedGroups *_mutedGroups;
    MWRow *_mutedGroupPin;
    NSButton *_backToChats;
    NSTimer *_muteExpiryTimer;
    MWPane *_contactPill;
    NSButton *_appearanceButton;
    NSScrollView *_scroller,*_entry;
    MWInput *_input;
    MWTranscript *_transcript;
    MWAvatar *_avatar;
    NSTextField *_heading,*_subtitle,*_headerName,*_detail,*_placeholder,*_replyLabel,*_noticeText,*_emptyTitle,*_emptyHint;
    NSImageView *_emptyIcon;
    NSSearchField *_search;
    NSButton *_send,*_plus,*_emoji,*_record,*_cancel,*_more,*_video,*_new,*_options;
    NSArray<NSMenuItem *> *_nav,*_chips;
    NSMutableArray<MWAccount *> *_accounts;
    MWAccount *_active;
    MWStore *_store;
    NSArray<MWRow *> *_rows, *_renderedChats;
    NSString *_filter,*_shownChat,*_localSearch,*_waitingForGIF;
    MWRow *_reply,*_editing;
    NSArray<NSURL *> *_files;
    BOOL _sessionProxy,_documents,_once,_locked,_authenticating,_demo,_refreshing,_olderPending,_finding;
    NSTimer *_draftTimer,*_typingTimer,*_searchTimer,*_toastTimer,*_voiceTimer;
    AVAudioRecorder *_recorder;
    NSWindow *_preferences, *_sharedBrowser;
    id _phoneImport;
    MWMessagesSession *_messagesSession;
    MWYearHistory *_yearHistory;
    NSDictionary *_linkedChatCache;
    BOOL _quitAfterPhoneImport;
    NSArray *_forwardIDs;
    NSTextView *_receiptText;
    NSString *_receiptID;
    NSString *_lastNotice;
    NSTimer *_idleTimer,*_updateTimer;
    id _inputMonitor;
    NSTimeInterval _lastInteraction,_retryAfter;
    unsigned _unlockFailures;
    NSUInteger _lockGeneration;
    BOOL _updating,_collapsed;
    CGFloat _zoom;
    NSPanel *_advanced;
    NSButton *_passwordSet,*_passwordRemove;
    NSPopUpButton *_idleChoice;
    NSSound *_soundPreview;
}
@end
@interface MWApp (SharedActions)
- (void)exercise;
- (void)messagesHistory:(id)sender;
- (BOOL)canReviewHistories;
- (void)messagesAddresses:(id)sender;
- (void)resetMessagesSession;
- (MWAppleHistory *)appleHistory;
- (void)resetYearHistory;
- (NSArray<NSString *> *)linkedWhatsAppChats:(NSString *)jid;
- (void)showSharedMessage:(NSString *)mid source:(NSString *)source primary:(NSString *)primary timestamp:(long long)timestamp;
- (NSArray *)timelineWithHistory:(NSArray *)live;
- (void)selectHistoryTime:(long long)timestamp;
- (void)pageYearHistory:(BOOL)older;
- (void)pollMessagesHistory;
- (NSArray *)combinedMessages:(NSArray *)whatsapp;
- (BOOL)pageMessagesHistory;
- (void)offerPhoneImport;
- (void)importPhone:(id)sender;
- (void)cancelPhoneImport;
- (void)navigate:(NSMenuItem *)button;
- (void)updateSidebar;
- (void)applyZoom;
- (void)advancedSettings:(id)sender;
- (BOOL)hasPendingAttachments:(MWAccount *)account;
- (void)parkAttachments;
- (void)restoreAttachments;
- (void)restoreRefusedFiles:(MWRow *)event account:(MWAccount *)account;
- (void)chooseSoundForChat:(NSString *)chat;
- (void)configureDesktop;
- (void)openLockedFolder;
- (void)concealLockedChats;
- (void)authenticateChats:(NSString *)reason completion:(void (^)(void))block;
- (void)refreshLoginState;
- (void)checkForUpdates:(id)sender;
- (void)authenticatePassword:(NSString *)reason completion:(void (^)(void))block;
- (UNNotificationSound *)soundForEvent:(MWRow *)event chat:(MWRow *)chat account:(MWAccount *)account;
- (void)refreshWallpaper;
- (void)scheduleVisibleMedia;
- (BOOL)mediaEvent:(MWRow *)event account:(MWAccount *)account;
- (void)startEngine:(MWAccount *)account;
- (void)messageInformation:(MWRow *)message;
- (void)receipts:(MWRow *)item;
- (void)requestForward:(NSArray *)ids;
- (void)chooseRecipients:(MWRow *)event;
- (void)dismissDetails;
- (BOOL)attachmentAction:(NSString *)action message:(MWRow *)message;
- (void)attachmentEvent:(MWRow *)event;
- (void)uploadEvent:(MWRow *)event account:(MWAccount *)account;
- (void)receivePreview:(MWRow *)event;
- (void)dropPreviewForAccount:(MWAccount *)account;
- (void)removeReadNotifications:(MWRow *)event account:(MWAccount *)account;
- (void)formatSelection:(id)sender;
- (BOOL)resolvingHistoryLinks;
- (void)sharedResults:(MWRow *)event;
- (void)render;
- (void)refreshList;
- (NSMenu *)mutedGroupsMenu;
- (void)backToChats:(id)sender;
- (void)startChat:(NSString *)jid name:(NSString *)name;
- (void)showChat:(NSString *)jid message:(NSString *)message;
- (void)filter:(NSString *)filter;
- (void)send:(MWRow *)command;
- (void)toast:(NSString *)message;
- (void)activate:(MWAccount *)account;
- (void)createAccount;
- (void)receive:(NSArray *)events account:(MWAccount *)a;
- (void)resetComposer;
- (void)cancelComposer:(id)sender;
- (void)clearCompositionForAccount:(MWAccount *)account;
- (void)clearNotificationsForAccount:(MWAccount *)account;
- (void)setComposerText:(NSString *)text;
- (void)saveDraft;
- (void)read;
- (void)escape;
- (void)find:(id)sender;
- (void)notify:(MWRow *)event account:(MWAccount *)account;
- (void)installMenu;
- (void)showAccounts:(id)sender;
- (void)lock:(id)sender;
- (void)authenticate:(NSString *)reason completion:(void (^)(void))block;
- (void)settings:(id)sender;
- (void)updateAppearance;
- (NSString *)chatAppearance;
- (void)setChatAppearance:(NSString *)mode;
- (void)chooseAppearance:(NSMenuItem *)sender;
- (void)toggleDarkMode:(id)sender;
- (void)showAppearanceMenu:(NSButton *)sender;
- (void)refreshAppearanceControls;
- (void)syncAppearancePicker;
- (NSInteger)sidebarRowForChatIndex:(NSInteger)index;
- (void)applyChatFonts;
- (void)updateBadge;
- (void)applyLink;
- (void)submit:(id)sender;
- (void)attach:(NSArray<NSURL *> *)files documents:(BOOL)documents;
- (void)record:(id)sender;
- (void)cancelRecord;
- (void)attachments:(id)sender;
- (void)emoji:(id)sender;
- (void)newChat:(id)sender;
- (void)options:(id)sender;
- (NSMenu *)menuForChat:(MWRow *)chat;
- (void)more:(id)sender;
- (void)action:(NSString *)action message:(MWRow *)m value:(id)value;
- (void)showGIFs:(MWRow *)event;
- (void)composeLayout;
- (void)switchNext:(id)sender;
- (void)openNumber:(NSString *)number;
- (void)showMain:(id)sender;
- (void)accountPrivacy;
@end
