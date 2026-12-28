#import "MWReelPlayer.h"
#import "MWLocalization.h"
#import <WebKit/WebKit.h>

NSURL *MWInstagramReelURL(NSURL *url) {
    if (![url isKindOfClass:NSURL.class] || url.baseURL || url.absoluteString.length > 8192) return nil;
    // Use the raw path. Decoding an escaped slash, dot or delimiter before
    // matching could change which post a link points to. Never use the input
    // authority, username, query or fragment as part of the outgoing request.
    static NSRegularExpression *pattern;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        pattern = [NSRegularExpression regularExpressionWithPattern:
            @"\\A(?i:https://(?:www\\.|m\\.)?instagram\\.com)/"
            @"(?:(?!share/)[A-Za-z0-9_][A-Za-z0-9_.]{0,29}/)?reels?/([A-Za-z0-9_-]{1,64})/?(?:[?#].*)?\\z"
            options:0 error:NULL];
    });
    NSString *s = url.absoluteString;
    NSTextCheckingResult *match = [pattern firstMatchInString:s options:0 range:NSMakeRange(0,s.length)];
    if (!match) return nil;
    NSString *code = [s substringWithRange:[match rangeAtIndex:1]];
    return [NSURL URLWithString:[NSString stringWithFormat:@"https://www.instagram.com/reel/%@/",code]];
}

@interface MWReelPlayer () <WKNavigationDelegate, WKUIDelegate>
@end

@implementation MWReelPlayer {
    NSURL *_permalink, *_embed;
    WKWebView *_web;
    NSButton *_open, *_close;
    NSTextField *_status;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.wantsLayer = YES;
        self.layer.cornerRadius = 10;
        self.layer.masksToBounds = YES;
        _open = [NSButton buttonWithTitle:MWL(@"Open in Instagram")
            image:[NSImage imageWithSystemSymbolName:@"arrow.up.right.square" accessibilityDescription:nil]
            target:self action:@selector(openOriginal:)];
        _open.bordered = NO;
        _open.imagePosition = NSImageRight;
        _open.contentTintColor = NSColor.linkColor;
        _open.enabled = NO;
        _close = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"xmark.circle.fill"
            accessibilityDescription:MWL(@"Close")] target:self action:@selector(closePlayer:)];
        _close.bordered = NO;
        _close.toolTip = MWL(@"Close");
        _close.accessibilityLabel = MWL(@"Close");
        _status = [NSTextField wrappingLabelWithString:@""];
        _status.textColor = NSColor.secondaryLabelColor;
        _status.alignment = NSTextAlignmentCenter;
        [self addSubview:_status];
        [self addSubview:_open];
        [self addSubview:_close];
    }
    return self;
}

- (BOOL)wantsUpdateLayer { return YES; }
- (void)updateLayer { self.layer.backgroundColor = NSColor.controlBackgroundColor.CGColor; }
- (NSRect)contentRect {
    return NSMakeRect(0, 34, NSWidth(self.bounds), MAX(0,NSHeight(self.bounds)-34));
}
- (void)layout {
    [super layout];
    NSRect content = self.contentRect;
    _web.frame = content;
    _close.frame = NSMakeRect(NSMaxX(content)-32, 3, 28, 28);
    _open.frame = NSMakeRect(8, 3, MIN(_open.intrinsicContentSize.width+6, MAX(0,NSWidth(content)-44)), 28);
    _status.frame = NSMakeRect(12, NSMidY(content)-20, MAX(0,NSWidth(content)-24), 40);
}

- (void)openOriginal:(id)sender {
    if (_permalink) [NSWorkspace.sharedWorkspace openURL:_permalink];
}
- (void)closePlayer:(id)sender {
    [self stop];
    if (_onClose) _onClose();
}

- (WKWebView *)newPlayerViewWithConfiguration:(WKWebViewConfiguration *)configuration {
    return [[WKWebView alloc] initWithFrame:self.contentRect configuration:configuration];
}

- (void)playURL:(NSURL *)url {
    [self stop];
    _permalink = MWInstagramReelURL(url);
    if (!_permalink) return;
    _embed = [_permalink URLByAppendingPathComponent:@"embed" isDirectory:YES];
    _open.enabled = YES;
    _status.stringValue = MWL(@"Loading Instagram…");
    WKWebViewConfiguration *config = [WKWebViewConfiguration new];
    config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
    config.preferences.javaScriptCanOpenWindowsAutomatically = NO;
    config.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeAll;
    _web = [self newPlayerViewWithConfiguration:config];
    _web.navigationDelegate = self;
    _web.UIDelegate = self;
    _web.hidden = YES;
    [self addSubview:_web];
    [_web loadRequest:[NSURLRequest requestWithURL:_embed cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                   timeoutInterval:20]];
    // NSURLRequest's timeout does not bound an entire page with slow subresources.
    // A recycled cell must never lose the next player's content to this timeout.
    __weak WKWebView *pending = _web;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 25*NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        WKWebView *view = pending;
        if (view.hidden) [weakSelf unavailable:view];
    });
}

- (void)discardWebView {
    _web.navigationDelegate = nil;
    _web.UIDelegate = nil;
    [_web stopLoading];
    [_web pauseAllMediaPlaybackWithCompletionHandler:nil];
    [_web closeAllMediaPresentationsWithCompletionHandler:nil];
    [_web removeFromSuperview];
    _web = nil;
}
- (void)stop {
    [self discardWebView];
    _permalink = _embed = nil;
    _open.enabled = NO;
    _status.stringValue = @"";
}

- (void)unavailable:(WKWebView *)web {
    if (web != _web) return;
    [self discardWebView];
    _status.stringValue = MWL(@"This reel couldn’t load here.");
}

// This view contains one provider-controlled player. Links, redirects to
// sign-in, downloads, new windows and subframe navigations stay out of chat.
- (BOOL)allowsEmbed:(NSURL *)url {
    if (!_embed) return NO;
    NSString *expected = _embed.absoluteString, *actual = url.absoluteString;
    if (![actual hasSuffix:@"/"]) actual = [actual stringByAppendingString:@"/"];
    // A reel can also be addressed by its post shortcode. Accept only
    // that exact embed, never the general /p/ pages or another post.
    return [actual isEqual:expected] || [actual isEqual:
        [expected stringByReplacingOccurrencesOfString:@"/reel/" withString:@"/p/"]];
}
- (void)webView:(WKWebView *)web decidePolicyForNavigationAction:(WKNavigationAction *)action
        decisionHandler:(void (^)(WKNavigationActionPolicy))decide {
    BOOL allow = web == _web && action.targetFrame.isMainFrame && !action.shouldPerformDownload &&
        action.navigationType == WKNavigationTypeOther && [action.request.HTTPMethod isEqual:@"GET"] &&
        [self allowsEmbed:action.request.URL];
    decide(allow ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
    if (!allow && web.hidden && action.targetFrame.isMainFrame) [self unavailable:web];
}
- (void)webView:(WKWebView *)web decidePolicyForNavigationResponse:(WKNavigationResponse *)response
        decisionHandler:(void (^)(WKNavigationResponsePolicy))decide {
    NSHTTPURLResponse *http = (NSHTTPURLResponse *)response.response;
    BOOL allow = web == _web && response.isForMainFrame && response.canShowMIMEType &&
        [http isKindOfClass:NSHTTPURLResponse.class] && http.statusCode == 200 &&
        [http.MIMEType isEqual:@"text/html"] && [self allowsEmbed:http.URL];
    decide(allow ? WKNavigationResponsePolicyAllow : WKNavigationResponsePolicyCancel);
    if (!allow && response.isForMainFrame) [self unavailable:web];
}
- (void)webView:(WKWebView *)web didFinishNavigation:(WKNavigation *)navigation {
    if (web != _web) return;
    _status.stringValue = @"";
    web.hidden = NO;
}
- (void)webView:(WKWebView *)web didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    [self unavailable:web];
}
- (void)webView:(WKWebView *)web didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    [self unavailable:web];
}
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)web { [self unavailable:web]; }

- (void)webView:(WKWebView *)web requestMediaCapturePermissionForOrigin:(WKSecurityOrigin *)origin
        initiatedByFrame:(WKFrameInfo *)frame type:(WKMediaCaptureType)type
        decisionHandler:(void (^)(WKPermissionDecision))decide { decide(WKPermissionDecisionDeny); }
- (void)webView:(WKWebView *)web runOpenPanelWithParameters:(WKOpenPanelParameters *)parameters
        initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(NSArray<NSURL *> *))done { done(nil); }
@end
