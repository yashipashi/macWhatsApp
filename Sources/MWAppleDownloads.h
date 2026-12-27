#import <Foundation/Foundation.h>
@class NSWindow;

NS_ASSUME_NONNULL_BEGIN
// Metadata only. Reading a message, searching or indexing never requests a file.
FOUNDATION_EXPORT NSDictionary * _Nullable MWAppleDownloadDescriptor(NSURL *folder, NSString *filename,
    NSString *transferID, long long bytes);

// Main thread. Only the frontmost window can offer settled, visible items.
// An empty set, a different window or a failed access check cancels queued work.
FOUNDATION_EXPORT void MWAppleVisibleDownloads(NSWindow *window, NSArray<NSDictionary *> *rows,
    BOOL (^stillAuthorized)(void));

// UI-only states. Completion means the expected file was seen on disk.
// The reader still verifies the exact message, file and decoder before display.
typedef NS_ENUM(int, MWAppleFetchStatus) {
    MWFetchArrived = 0, MWFetchNoFile, MWFetchUnsupported, MWFetchWorkerError,
    MWFetchPathUnavailable, MWFetchNoSpace, MWFetchTimedOut, MWFetchFailed,
    MWFetchIdle, MWFetchQueued, MWFetchRequesting, MWFetchPaused
};
// On arrival, userInfo[@"arrivedTransfer"] identifies the visible item to recheck.
FOUNDATION_EXPORT NSNotificationName const MWAppleFetchChanged;
FOUNDATION_EXPORT MWAppleFetchStatus MWAppleFetchState(NSDictionary *descriptor);

// Isolated single-file request. Never opens an app, changes Messages settings,
// accesses account credentials or modifies chat.db.
FOUNDATION_EXPORT int MWAppleDownloadWorker(void);
NS_ASSUME_NONNULL_END
