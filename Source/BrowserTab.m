/*
 * Copyright (C) 2026 Joseph Maloney <pkgdemonteam@gmail.com>
 * SPDX-License-Identifier: MIT
 */

#import "BrowserTab.h"
#import "Privacy.h"
#import "ContentBlocking.h"
#import "SponsorSkip.h"
#import "SiteData.h"
#import "TrackingCodes.h"
#import "ConnectionSecurity.h"
#import "BrowserWindowController.h"
#import "BrowserFeatures.h"
#import "ContextMenu.h"
#import "Downloads.h"
#import "BookmarksHistory.h"
#import "WebMIDI.h"
#import "SiteIcons.h"
#import "WebSerial.h"
#import "Localized.h"

@implementation BrowserTab

- (id)initWithController:(BrowserWindowController *)controller
{
    self = [super init];
    if (!self) return nil;

    _controller = controller;
    _title = [LZString(@"New Tab") copy];

    _webView = [[BrowserWebView alloc] initWithFrame:NSMakeRect(0, 0, 1024, 700)
                                 usesPrivateBrowsing:[controller isPrivate]];
    [_webView setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [_webView setFrameLoadDelegate:self];
    [_webView setUIDelegate:self];
    [_webView setDownloadDelegate:self];
    [_webView setPolicyDelegate:self];
    WMEnableWebMIDI(_webView);
    PRPreparePages(_webView);
    CBPrepareView(_webView);
    SSPrepareView(_webView);
    WSEnableWebSerial(_webView);

    _item = [[NSTabViewItem alloc] initWithIdentifier:self];
    [_item setLabel:_title];
    [_item setView:_webView];

    return self;
}

/* ---- WebUIDelegate ----
 * A page asked for a new window (target=_blank, window.open). Give it a new
 * tab; WebKit.framework loads the request into that tab's view. */
- (WebView *)webView:(WebView *)sender createWebViewWithRequest:(NSURLRequest *)request
{
    (void)sender; (void)request;
    return [[_controller newTabReturningTab] webView];
}

/* The page called window.close(), as a sign-in pop-up does once it has
 * handed its result back to the page that opened it. Close this tab, after
 * WebKit has finished telling us: the tab owns the view it is calling from. */
- (void)webViewClose:(WebView *)sender
{
    (void)sender;
    [_controller performSelector:@selector(closeBrowserTab:) withObject:self afterDelay:0];
}

/* nextbsd/apps-browser#8: the tab's window or the tab itself is closing.
 * The WebView isn't necessarily freed with it (something can still hold
 * it), and until it is, its page keeps running: a video's sound played on
 * until the last window closed. End the page now: stop it, replace it with
 * an empty one (which stops its scripts and media), and disconnect it. */
- (void)close
{
    if (_closed) return;
    _closed = YES;
    [self _endHangSheet];
    [_webView setFrameLoadDelegate:nil];
    [_webView setUIDelegate:nil];
    [_webView setPolicyDelegate:nil];
    [_webView stopLoading:nil];
    [_webView loadHTMLString:@"" baseURL:@"about:blank"];
}

- (void)dealloc
{
    [_webView setFrameLoadDelegate:nil];
    [_webView setDownloadDelegate:nil];
    [_webView setPolicyDelegate:nil];
    [_webView release];
    [_item release];
    [_title release];
    [_typedAddress release];
    [_deferredURL release];
    [_pageURL release];
    [_icon release];
    [_scriptlets release];
    [_scriptletCalls release];
    [_httpFallback release];
    [super dealloc];
}

- (WebView *)webView          { return _webView; }
- (NSTabViewItem *)tabViewItem { return _item; }
- (NSString *)title           { return _title; }
- (NSImage *)icon             { return _icon; }
- (BOOL)isPinned              { return _pinned; }
- (void)setPinned:(BOOL)pinned { _pinned = pinned; }
- (double)progress            { return _progress; }
- (BOOL)isLoading             { return _loading; }
- (NSString *)typedAddress    { return _typedAddress; }

- (void)setTypedAddress:(NSString *)s
{
    if (s == _typedAddress) return;
    [_typedAddress release];
    _typedAddress = [s copy];
}

/* After WebKit is done with the failed load: it still commits its own
 * error page for it, which would replace a load started now. */
- (void)_loadHTTPFallback
{
    [self performSelector:@selector(loadURLString:) withObject:[[_httpFallback copy] autorelease]
               afterDelay:0];
    DESTROY(_httpFallback);
}

- (void)loadTypedHostURLString:(NSString *)s
{
    [self loadURLString:s];
    ASSIGN(_httpFallback, [@"http://" stringByAppendingString:[s substringFromIndex:[@"https://" length]]]);
}

- (void)loadURLString:(NSString *)s
{
    DESTROY(_httpFallback);
    [_deferredURL release];
    _deferredURL = nil;
    [_webView setMainFrameURL:s];
}

/* A page that names itself nothing (a PDF, a picture, a text file) is
 * called by its file name, else by its site, as other browsers do. */
static NSString *BrowserTitleForUntitledPage(NSString *address)
{
    NSURL *url = [NSURL URLWithString:address];
    NSString *name = [[[url path] lastPathComponent] stringByRemovingPercentEncoding];

    if (!url || [address hasPrefix:@"about:"]) {
        return nil;
    }
    if ([name length] && ![name isEqualToString:@"/"]) {
        return name;
    }
    return [url host];
}

- (void)_setTitle:(NSString *)t
{
    if (t == _title) return;
    [_title release];
    _title = [([t length] ? t : LZString(@"Untitled")) copy];

    /* Keep tab labels short enough to stay readable. */
    NSString *label = _title;
    if ([label length] > 24)
        label = [[label substringToIndex:22] stringByAppendingString:@"..."];
    [_item setLabel:label];
    [[_item tabView] setNeedsDisplay:YES];   /* a tab behind shows it too */
    [_controller tabDidChangeState:self];
}

- (void)deferLoadOfURLString:(NSString *)url title:(NSString *)title
{
    [_deferredURL release];
    _deferredURL = [url copy];
    [self _setTitle:title];
}

- (void)loadDeferredURL
{
    if (_deferredURL) {
        [self loadURLString:[[_deferredURL retain] autorelease]];
    }
}

- (NSString *)URLString
{
    return _deferredURL ? _deferredURL : [_webView mainFrameURL];
}

/* nextbsd/nextbsd#800: pressing Return in a form's text field takes WebKit's
 * implicit-submission path, and on pages whose submit handler adds a field
 * to the form (GitHub's sign-in) that path aborts the web process: the page
 * freezes and nothing is sent. A mouse click on the same button works. So,
 * when the page hasn't handled Return itself, stop the implicit submission
 * and press the form's default button on the next turn of the event loop,
 * exactly as a click would. Installed once per page. */
static NSString *const BrowserReturnSubmitsLikeClick =
  @"(function(){"
   "if(window.__nextbsdReturnSubmit)return;window.__nextbsdReturnSubmit=1;"
   "var T={text:1,password:1,email:1,search:1,tel:1,url:1,number:1,date:1,"
   "time:1,month:1,week:1,'datetime-local':1};"
   "window.addEventListener('keydown',function(e){"
    "if(e.defaultPrevented||e.isComposing||e.key!=='Enter'||e.shiftKey||"
       "e.altKey||e.ctrlKey||e.metaKey)return;"
    "var t=e.target;"
    "if(!t||t.tagName!=='INPUT'||!T[(t.type||'text').toLowerCase()])return;"
    "var f=t.form;if(!f)return;"
    "var b=null,n=0,i,el;"
    "for(i=0;i<f.elements.length;i++){el=f.elements[i];"
     "if(!b&&(el.type==='submit'||el.type==='image'))b=el;"
     "if(el.tagName==='INPUT'&&T[(el.type||'text').toLowerCase()])n++;}"
    "if(!b&&n>1)return;"
    "e.preventDefault();"
    "setTimeout(function(){"
     "if(b){if(!b.disabled)b.click();}"
     "else if(f.requestSubmit)f.requestSubmit();else f.submit();},0);"
   "},false);"
  "})();";

/* ---- WebFrameLoadDelegate ---- */

/* A link from one site to another often carries codes telling the site
 * who sent the user (TrackingCodes.h). The page opens without them; a
 * site's links to itself keep theirs, as it may rely on its own. */
/* The filter lists' scriptlets for the page about to load: set before it
 * loads, so they run at its start, ahead of the page's own scripts. */
- (void)_prepareScriptletsFor:(NSURL *)url
{
    NSArray *calls = CBScriptletCallsForURL(url);
    WebUserContentController *content = [_webView userContentController];

    if ([calls isEqual:_scriptletCalls]) {
        return;
    }
    if (_scriptlets) {
        [content removeUserScript:_scriptlets];
        [_scriptlets release];
        _scriptlets = nil;
    }
    ASSIGN(_scriptletCalls, calls);
    if ([calls count]) {
        _scriptlets = [[WebUserScript alloc] initWithSource:CBScriptletsSource(calls)
                                              injectionTime:WebUserScriptInjectAtDocumentStart
                                           forMainFrameOnly:NO
                                                  worldName:nil];
        [content addUserScript:_scriptlets];
    }
}

- (void)webView:(WebView *)s decidePolicyForNavigationAction:(NSDictionary *)info
        request:(NSURLRequest *)request frame:(WebFrame *)frame
        decisionListener:(id<WebPolicyDecisionListener>)listener
{
    NSURL *url = [request URL];
    /* The view names the page asked about by now; the one being left is the
       last that was shown. */
    NSString *from = SDSiteForHost([[NSURL URLWithString:_pageURL] host]);
    NSURL *clean;

    (void)s; (void)info; (void)frame;
    if (!PRRemovesTrackingCodes() || (from && [from isEqualToString:SDSiteForHost([url host])])
        || !(clean = TCURLWithoutTrackingCodes(url))) {
        [self _prepareScriptletsFor:url];
        [listener use];
        return;
    }
    [listener ignore];
    [self loadURLString:[clean absoluteString]];
}

- (void)webView:(WebView *)s didStartProvisionalLoadForFrame:(id)f
{
    (void)s; (void)f;
    _loading = YES;
    _progress = 0.0;
    [_controller tabDidChangeState:self];
}

/* As soon as the new page is in place, and again when it has loaded (the
 * script installs itself once): see BrowserReturnSubmitsLikeClick. */
- (void)webView:(WebView *)s didCommitLoadForFrame:(id)f
{
    (void)f;
    /* Loaded: later failures of the tab are shown, not retried. */
    DESTROY(_httpFallback);
    [s evaluateJavaScript:BrowserReturnSubmitsLikeClick completionHandler:nil];
    BFPageDidCommit(self);   /* zoom, right-click menu, find */
    /* Another page, maybe another site: its icon comes when known. */
    [_icon release];
    _icon = nil;
    if (_showingError)
        _showingError = NO;   /* Browser's own error page: not a visit */
    else {
        BHRecordVisit(s);   /* History */
        [self _notePageURL:[s mainFrameURL]];
    }
}

- (void)_notePageURL:(NSString *)url
{
    /* A page's process that ends reports an empty address first. */
    if (![url length]) {
        return;
    }
    if (url != _pageURL) {
        [_pageURL release];
        _pageURL = [url copy];
    }
}

- (NSString *)pageURL
{
    return _pageURL;
}

- (void)webView:(WebView *)s didChangeProgress:(double)p
{
    (void)s;
    _progress = p;
    [_controller tabDidChangeState:self];
}

/* The page changed its address in place (GitHub and other single-page
 * sites navigate this way): show the new one. */
- (void)webView:(WebView *)s didChangeLocationWithinPageForFrame:(id)f
{
    (void)f;
    BHRecordVisit(s);   /* History */
    [self _notePageURL:[s mainFrameURL]];
    [_controller tabDidChangeState:self];
}

- (WebMediaCaptureState)captureState
{
    WebMediaCaptureState camera = [_webView cameraCaptureState];
    WebMediaCaptureState microphone = [_webView microphoneCaptureState];

    if (camera == WebMediaCaptureActive || microphone == WebMediaCaptureActive) {
        return WebMediaCaptureActive;
    }
    if (camera == WebMediaCaptureMuted || microphone == WebMediaCaptureMuted) {
        return WebMediaCaptureMuted;
    }
    return WebMediaCaptureNone;
}

- (void)webViewAudioStateDidChange:(WebView *)s
{
    (void)s;
    [_controller tabDidChangeState:self];
}

- (void)webViewEnterFullScreen:(WebView *)s
{
    (void)s;
    [_controller pageEnteredFullScreenInTab:self];
}

- (void)webViewExitFullScreen:(WebView *)s
{
    (void)s;
    [_controller pageExitedFullScreenInTab:self];
}

- (void)webViewMediaCaptureStateDidChange:(WebView *)s
{
    (void)s;
    [_controller tabDidChangeState:self];
}

- (void)webView:(WebView *)s didReceiveIcon:(NSImage *)image forFrame:(id)f
{
    (void)s; (void)f;
    [_icon release];
    _icon = [image retain];
    /* A private page leaves no trace, its icon on disk included. */
    if (![s usesPrivateBrowsing]) {
        SIStoreIcon(image, _pageURL);
    }
    [_controller tabDidChangeState:self];
}

- (void)webView:(WebView *)s didReceiveTitle:(NSString *)t forFrame:(id)f
{
    (void)s; (void)f;
    [self _setTitle:t];
    BHRecordTitle(s, t);   /* History */
}

- (void)webView:(WebView *)s didFinishLoadForFrame:(id)f
{
    (void)f;
    [s evaluateJavaScript:BrowserReturnSubmitsLikeClick completionHandler:nil];
    BFPageDidFinish(self);   /* zoom, right-click menu, find */
    _loading = NO;
    _progress = 1.0;
    if (![_title length] || [_title isEqualToString:LZString(@"New Tab")]) {
        NSString *t = [s mainFrameTitle];
        if (![t length]) {
            t = BrowserTitleForUntitledPage([s mainFrameURL]);
        }
        if ([t length]) [self _setTitle:t];
    }
    [_controller tabDidChangeState:self];
}

/* The site's certificate could not be trusted: the page was not loaded,
 * and the user decides on the warning whether to go ahead. */
- (void)webView:(WebView *)s didFailLoadWithCertificate:(WebCertificate *)certificate
         errors:(NSUInteger)errors forURL:(NSString *)url
{
    _loading = NO;
    _progress = 0.0;
    [_controller tabDidChangeState:self];
    /* The user typed only a host: no https was asked for, so the host is
       reached over http (a router with a self-made certificate, a server
       without TLS), as the lock then shows, rather than warned about. */
    if (_httpFallback) {
        [self _loadHTTPFallback];
        return;
    }
    CSWarnAboutCertificate(s, certificate, errors, url, [_controller window]);
}

- (void)webView:(WebView *)s didFailLoadWithError:(NSError *)e forFrame:(id)f
{
    (void)f;
    _loading = NO;
    _progress = 0.0;

    /* Nothing failed: the link became a download, or the load was stopped.
     * Keep the page as it is. */
    if (([[e domain] isEqualToString:WebKitErrorDomain]
         && [e code] == WebKitErrorFrameLoadInterruptedByPolicyChange)
        || ([[e domain] isEqualToString:NSURLErrorDomain] && [e code] == NSURLErrorCancelled)) {
        [_controller tabDidChangeState:self];
        return;
    }

    /* A typed host without TLS (a router, a local server): reached over
       http, as other browsers do, rather than an error. The lock shows
       that the connection is not secure. */
    if (_httpFallback) {
        [self _loadHTTPFallback];
        return;
    }

    /* Show the failure in the page itself, the way a real browser does. */
    NSString *html = [NSString stringWithFormat:
        @"<html><head><meta charset='utf-8'><title>%@</title></head>"
         "<body style=\"font:14px sans-serif;margin:3em;color:#333\">"
         "<h2 style='font-weight:600'>%@</h2>"
         "<p style='color:#666'>%@</p></body></html>",
        LZString(@"Failed to load"), LZString(@"Could not open this page"),
        [e localizedDescription]];
    /* An address that doesn't load (a typo, a server that's down) doesn't
       go into History or the address suggestions: the commit of this
       error page isn't recorded as a visit. */
    _showingError = YES;
    [s loadHTMLString:html baseURL:nil];
    [self _setTitle:LZString(@"Failed to load")];
    [_controller tabDidChangeState:self];
}

/* ---- WebDownloadDelegate ----
 * Downloads go to the Downloads folder (WebKit.framework's default); the
 * window's status line shows how each one is going. */

static NSString *downloadName(WebDownload *d)
{
    NSString *name = [[d destinationPath] lastPathComponent];
    if (![name length])
        name = [d suggestedFilename];
    if (![name length])
        name = [[[d URL] path] lastPathComponent];
    return [name length] ? name : LZString(@"file");
}

static NSString *byteCount(long long n)
{
    if (n >= 1000000000LL)
        return [NSString stringWithFormat:LZString(@"%.1f GB"), n / 1e9];
    if (n >= 1000000LL)
        return [NSString stringWithFormat:LZString(@"%.0f MB"), n / 1e6];
    if (n >= 1000LL)
        return [NSString stringWithFormat:LZString(@"%.0f KB"), n / 1e3];
    return [NSString stringWithFormat:LZString(@"%lld bytes"), n];
}

- (void)webView:(WebView *)s downloadDidBegin:(WebDownload *)d
{
    (void)s;
    [[DownloadManager sharedManager] webDownloadDidBegin:d];
    [_controller setDownloadStatus:[NSString stringWithFormat:LZString(@"Downloading %@..."), downloadName(d)]];
}

- (void)webView:(WebView *)s downloadDidChangeProgress:(WebDownload *)d
{
    (void)s;
    [[DownloadManager sharedManager] webDownloadDidChangeProgress:d];
    long long got = (long long)[d receivedLength], total = [d expectedLength];
    NSString *status;
    if (total > 0)
        status = [NSString stringWithFormat:LZString(@"Downloading %@ - %d%% (%@ of %@)"), downloadName(d),
                     (int)(100.0 * got / total), byteCount(got), byteCount(total)];
    else
        status = [NSString stringWithFormat:LZString(@"Downloading %@ - %@"), downloadName(d), byteCount(got)];
    [_controller setDownloadStatus:status];
}

- (void)webView:(WebView *)s downloadDidFinish:(WebDownload *)d
{
    (void)s;
    [[DownloadManager sharedManager] webDownloadDidFinish:d];
    NSString *folder = [[[d destinationPath] stringByDeletingLastPathComponent] lastPathComponent];
    [_controller setDownloadStatus:[NSString stringWithFormat:LZString(@"Downloaded %@ to %@"),
                                       downloadName(d), [folder length] ? folder : LZString(@"Downloads")]];
}

- (void)webView:(WebView *)s download:(WebDownload *)d didFailWithError:(NSError *)e
{
    (void)s;
    BOOL stopped = [[DownloadManager sharedManager] isStopping:d];
    [[DownloadManager sharedManager] webDownload:d didFailWithError:e];
    if (stopped) {
        [_controller setDownloadStatus:[NSString stringWithFormat:LZString(@"Stopped downloading %@"),
                                           downloadName(d)]];
        return;
    }
    [_controller setDownloadStatus:[NSString stringWithFormat:LZString(@"Download of %@ failed: %@"),
                                       downloadName(d), [e localizedDescription]]];
}

@end
