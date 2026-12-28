// Offline only. Capture the request before WebKit can send it.
#import "MWReelPlayer.h"
#import <WebKit/WebKit.h>
#import <assert.h>

@interface StubWebView : NSView
@property (weak) id navigationDelegate, UIDelegate;
@property (strong) NSURLRequest *request;
@property BOOL paused, stopped;
@end
@implementation StubWebView
- (id)loadRequest:(NSURLRequest *)request { _request = request; return nil; }
- (void)stopLoading { _stopped = YES; }
- (void)pauseAllMediaPlaybackWithCompletionHandler:(id)handler { _paused = YES; }
- (void)closeAllMediaPresentationsWithCompletionHandler:(id)handler {}
@end

@interface TestNavigation : NSObject
@property (strong) NSURLRequest *request;
@property (strong) NSHTTPURLResponse *response;
@property BOOL shouldPerformDownload;
@property (weak) TestNavigation *targetFrame;
@end
@implementation TestNavigation
- (BOOL)isMainFrame { return YES; }
- (BOOL)isForMainFrame { return YES; }
- (BOOL)canShowMIMEType { return YES; }
- (WKNavigationType)navigationType { return WKNavigationTypeOther; }
@end

@interface TestReelPlayer : MWReelPlayer <WKNavigationDelegate>
@property (strong) StubWebView *fixture;
@end
@implementation TestReelPlayer
- (WKWebView *)newPlayerViewWithConfiguration:(WKWebViewConfiguration *)configuration {
    assert(!configuration.websiteDataStore.isPersistent);
    assert(!configuration.preferences.javaScriptCanOpenWindowsAutomatically);
    assert(configuration.mediaTypesRequiringUserActionForPlayback == WKAudiovisualMediaTypeAll);
    _fixture = [StubWebView new];
    return (id)_fixture;
}
@end

@interface TestReelPlayer (Internals)
- (BOOL)allowsEmbed:(NSURL *)url;
- (void)closePlayer:(id)sender;
@end

int main(void) {
    @autoreleasepool {
        NSURL *url = [NSURL URLWithString:@"https://www.instagram.com/reel/Demo-1_ABcd/"];
        for (NSString *input in @[@"https://instagram.com/reel/Demo-1_ABcd?source=abc#fragment",
                @"https://WWW.instagram.com/reel/Demo-1_ABcd/?q=xyz",
                @"https://m.instagram.com/reels/Demo-1_ABcd/",
                @"https://www.instagram.com/user.name/reel/Demo-1_ABcd/"]) {
            assert([MWInstagramReelURL([NSURL URLWithString:input]) isEqual:url]);
        }
        for (NSString *input in @[@"http://www.instagram.com/reel/ABC", @"https://instagram.com/reel/",
                @"https://instagram.com.example.org/reel/ABC", @"https://user@instagram.com/reel/ABC",
                @"https://instagram.com@invalid.org/reel/ABC", @"https://instagram.com:1234/reel/ABC/",
                @"https://instagram.com/share/reel/ABC", @"https://instagram.com/reels/audio/12345/",
                @"https://instagram.com/reel/abc%2Fembed/", @"https://instagram.com/reel/abc/other",
                @"https://instagram.com/p/ABC", @"https://instagram.com/reel/../", @"file:///reel/ABC"]) {
            assert(!MWInstagramReelURL([NSURL URLWithString:input]));
        }
        assert(!MWInstagramReelURL(nil));
        puts("PASS strict Instagram permalink handling and tracking removal");

        [NSApplication.sharedApplication setActivationPolicy:NSApplicationActivationPolicyProhibited];
        TestReelPlayer *player = [[TestReelPlayer alloc] initWithFrame:NSMakeRect(0,0,330,480)];
        [player playURL:[NSURL URLWithString:@"https://example.com/reel/ABC/"]];
        assert(!player.fixture);
        [player playURL:url];
        StubWebView *first = player.fixture;
        assert([first.request.URL.absoluteString isEqual:@"https://www.instagram.com/reel/Demo-1_ABcd/embed/"]);
        assert([player allowsEmbed:first.request.URL]);
        assert([player allowsEmbed:[NSURL URLWithString:@"https://www.instagram.com/p/Demo-1_ABcd/embed"]]);
        assert(![player allowsEmbed:[NSURL URLWithString:@"https://www.instagram.com/p/OTHER/embed/"]]);
        assert(![player allowsEmbed:[NSURL URLWithString:@"https://www.instagram.com/reel/Demo-1_ABcd/embed/?more=true"]]);
        assert(![player allowsEmbed:url] && ![player allowsEmbed:[NSURL URLWithString:@"https://www.instagram.com/accounts/login/"]]);
        TestNavigation *nav = [TestNavigation new];
        nav.targetFrame = nav;
        nav.request = first.request;
        __block NSInteger decision = -1;
        void (^check)(WKNavigationActionPolicy) = ^(WKNavigationActionPolicy policy){ decision = policy; };
        [player webView:(id)first decidePolicyForNavigationAction:(id)nav decisionHandler:check];
        assert(decision == WKNavigationActionPolicyAllow);
        nav.response = [[NSHTTPURLResponse alloc] initWithURL:first.request.URL statusCode:200
            HTTPVersion:nil headerFields:@{@"Content-Type":@"text/html; charset=utf-8"}];
        decision = -1;
        [player webView:(id)first decidePolicyForNavigationResponse:(id)nav
            decisionHandler:^(WKNavigationResponsePolicy policy){ decision = policy; }];
        assert(decision == WKNavigationResponsePolicyAllow);
        [player webView:(id)first didFinishNavigation:nil];
        assert(!first.hidden);
        nav.targetFrame = nil;
        [player webView:(id)first decidePolicyForNavigationAction:(id)nav decisionHandler:check];
        assert(decision == WKNavigationActionPolicyCancel);
        nav.targetFrame = nav;
        nav.shouldPerformDownload = YES;
        decision = -1;
        [player webView:(id)first decidePolicyForNavigationAction:(id)nav decisionHandler:check];
        assert(decision == WKNavigationActionPolicyCancel && !first.stopped);
        puts("PASS same-post embed navigation, main frame HTML, popup and download policies");
        [player playURL:[NSURL URLWithString:@"https://instagram.com/reel/next/?source=tracking"]];
        StubWebView *second = player.fixture;
        assert(first.stopped && first.paused && !first.superview && !first.navigationDelegate);
        assert([second.request.URL.absoluteString isEqual:@"https://www.instagram.com/reel/next/embed/"]);
        assert(![player allowsEmbed:first.request.URL]);
        [player webViewWebContentProcessDidTerminate:(id)first];
        assert(second.superview == player && !second.stopped);
        [player webViewWebContentProcessDidTerminate:(id)second];
        assert(!second.superview && second.paused && second.stopped);
        assert([[player valueForKey:@"open"] isEnabled] && [[player valueForKey:@"status"] stringValue].length);
        __block BOOL closed = NO;
        player.onClose = ^{ closed = YES; };
        [player closePlayer:nil];
        assert(closed && ![[player valueForKey:@"open"] isEnabled]);
        puts("PASS user-initiated isolated embed, teardown on reuse, stale callback, fallback and close");
    }
}
