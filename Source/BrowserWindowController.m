/*
 * Copyright (C) 2026 Joseph Maloney <pkgdemonteam@gmail.com>
 * SPDX-License-Identifier: MIT
 */

#import "BrowserWindowController.h"
#import "AddressFieldCell.h"
#import "StatusBar.h"
#import "BrowserTab.h"
#import "WebApp.h"
#import "BrowserFeatures.h"
#import "BookmarksHistory.h"
#import "Glyphs.h"
#import <GNUstepGUI/GSTheme.h>
#import "ConnectionSecurity.h"
#import "AppearanceMetrics.h"
#import "SearchEngines.h"
#import "Session.h"
#import "SiteData.h"
#import "Localized.h"

#define STATUS_HEIGHT ([BrowserStatusBar preferredHeight])

static NSMutableArray *sWindows = nil;

/* Browser's windows: Zoom In's key equivalent is "+", which on most
   keyboards needs Shift. Plain Command-= zooms in too, as in other
   browsers. */
@interface BrowserWindow : NSWindow
@end

@implementation BrowserWindow
- (BOOL)performKeyEquivalent:(NSEvent *)e
{
    NSUInteger m = [e modifierFlags] & (NSCommandKeyMask | NSShiftKeyMask
                                        | NSAlternateKeyMask | NSControlKeyMask);
    if (m == NSCommandKeyMask
        && [[e charactersIgnoringModifiers] isEqualToString:@"="]
        && [NSApp sendAction:@selector(browserZoomIn:) to:nil from:self])
        return YES;
    return [super performKeyEquivalent:e];
}

/* Chrome's F11 and F12, next to the menu items' own shortcuts. Caught here:
   a function key without modifiers goes straight to the first responder,
   and the address field would take it as typing. */
- (void)sendEvent:(NSEvent *)e
{
    if ([e type] == NSKeyDown
        && ([e modifierFlags] & (NSCommandKeyMask | NSShiftKeyMask
                                 | NSAlternateKeyMask | NSControlKeyMask)) == 0
        && [[e charactersIgnoringModifiers] length] == 1) {
        unichar c = [[e charactersIgnoringModifiers] characterAtIndex:0];
        SEL action = c == NSF11FunctionKey ? @selector(toggleFullScreen:)
                   : c == NSF12FunctionKey ? @selector(showDeveloperTools:) : NULL;
        if (action && [NSApp sendAction:action to:nil from:self]) {
            return;
        }
        /* Esc first takes a page out of full screen, then stops a page
           that is loading, as in Chrome, whichever view has the focus;
           otherwise it is the focused control's. */
        if (c == 0x1b && [(BrowserWindowController *)[self delegate] exitPageFullScreen]) {
            return;
        }
        if (c == 0x1b && [(BrowserWindowController *)[self delegate] stopLoadingIfLoading]) {
            return;
        }
    }
    [super sendEvent:e];
}
@end

@implementation BrowserWindowController

+ (BrowserWindowController *)openNewWindowWithURL:(NSString *)url
{
    BrowserWindowController *c = [[self alloc] init];
    if (!sWindows) sWindows = [[NSMutableArray alloc] init];
    [sWindows addObject:c];
    [[c window] makeKeyAndOrderFront:nil];
    if ([url length])
        [c loadURLString:url];
    return c;
}

+ (BrowserWindowController *)openNewPrivateWindow
{
    BrowserWindowController *c = [[self alloc] initPrivate:YES];
    if (!sWindows) sWindows = [[NSMutableArray alloc] init];
    [sWindows addObject:c];
    [[c window] makeKeyAndOrderFront:nil];
    return c;
}

+ (NSArray *)windowControllers
{
    return sWindows;
}

- (id)init
{
    return [self initPrivate:NO];
}

- (BOOL)isPrivate
{
    return _private;
}

/* The window's name with what it shows: private windows say so, as every
   tab in them is private. */
- (NSString *)_windowTitle:(NSString *)title
{
    NSString *t = [title length] ? title : (WAIsWebApp() ? WAName() : LZString(@"Browser"));
    return _private ? [t stringByAppendingString:LZString(@" (Private)")] : t;
}

/* A fixed 1100x800 is taller than a 1280x800 screen once the menu bar and the
   Dock are taken off, and a window squeezed by the window manager loses its
   title bar text and cannot be dragged when it has a toolbar. So the first
   size is cut to 90% of the usable screen, measured on the finished window
   because the toolbar adds its own height to the frame. The top left stays
   where it was cascaded to. */
- (void)_fitWindowToScreen
{
    NSRect visible = [[NSScreen mainScreen] visibleFrame];
    NSRect frame = [_window frame];
    CGFloat w = MIN(NSWidth(frame), NSWidth(visible) * 0.9);
    CGFloat h = MIN(NSHeight(frame), NSHeight(visible) * 0.9);

    if (w < NSWidth(frame) || h < NSHeight(frame)) {
        frame.origin.y += NSHeight(frame) - h;
        frame.size = NSMakeSize(w, h);
        [_window setFrame:frame display:NO];
    }
}

- (id)initPrivate:(BOOL)private
{
    self = [super init];
    if (!self) return nil;
    /* Before the first tab: its view is made private or not. */
    _private = private && !WAIsWebApp();

    _tabs = [[NSMutableArray alloc] init];

    NSRect content = NSMakeRect(0, 0, 1100, 800);
    _window = [[BrowserWindow alloc]
        initWithContentRect:content
                  styleMask:NSTitledWindowMask | NSClosableWindowMask
                          | NSMiniaturizableWindowMask | NSResizableWindowMask
                    backing:NSBackingStoreBuffered
                      defer:NO];
    [_window setTitle:[self _windowTitle:nil]];
    [_window setDelegate:(id)self];
    [_window setAcceptsMouseMovedEvents:YES];

    /* The first window opens centred in the usable part of the screen,
       each next one down and to the right of the one before, rather than
       all in the corner under the NeXT menu. */
    {
        static NSPoint next;
        static BOOL started = NO;
        if (!started) {
            NSRect f;
            [_window center];
            f = [_window frame];
            next = NSMakePoint(NSMinX(f), NSMaxY(f));
            started = YES;
        }
        next = [_window cascadeTopLeftFromPoint:next];
    }

    NSView *cv = [_window contentView];
    NSRect b = [cv bounds];

    /* A web app (WebApp.h): the site alone, no bar, tabs or status line. */
    if (WAIsWebApp()) {
        _tabView = [[NSTabView alloc] initWithFrame:b];
        [_tabView setTabViewType:NSNoTabsNoBorder];
        [_tabView setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
        [_tabView setDelegate:(id)self];
        [cv addSubview:_tabView];
        [self _fitWindowToScreen];
        [self newTabReturningTab];
        return self;
    }

    /* --- the toolbar (BrowserToolbar.m) --- */
    [self _buildToolbarViews];

    /* --- status line along the bottom --- */
    _status = [[BrowserStatusBar alloc] initWithFrame:
        NSMakeRect(0, 0, NSWidth(b), STATUS_HEIGHT)];
    [_status setAutoresizingMask:NSViewWidthSizable | NSViewMaxYMargin];
    [cv addSubview:_status];

    /* --- the tabs (TabStrip.h), then the pages fill the rest --- */
    CGFloat stripH = [TabStrip height];
    _tabView = [[NSTabView alloc] initWithFrame:
        NSMakeRect(0, STATUS_HEIGHT,
                   NSWidth(b), NSHeight(b) - STATUS_HEIGHT - stripH)];
    [_tabView setTabViewType:NSNoTabsNoBorder];
    [_tabView setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [_tabView setDelegate:(id)self];
    [cv addSubview:_tabView];
    _tabStrip = [[TabStrip alloc] initWithFrame:
        NSMakeRect(0, NSMaxY(b) - stripH, NSWidth(b), stripH)
                                        tabView:_tabView controller:self];
    [_tabStrip setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
    [cv addSubview:_tabStrip];

    /* The star and the address suggestions. */
    BHInstallInWindow(self, _addressView, _urlField, _tabView);
    /* Last: the toolbar takes its height from the content area. */
    [_window setToolbar:[self _makeToolbar]];
    [self _fitWindowToScreen];
    /* Switching Light and Dark activates the theme again. The toolbar
       glyphs are images drawn in the theme's text color, so draw them
       again in the new one. */
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(_themeDidActivate:)
                                                 name:GSThemeDidActivateNotification
                                               object:nil];

    /* Create the first tab empty: the caller loads the start URL into it.
     * Going through -newTab: would load the home page first and that load
     * would then be cancelled, which WebKit reports as an interrupted load. */
    [self newTabReturningTab];
    return self;
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_tabStrip release];
    [_tabs release];
    [_window release];
    [_downloadStatus release];
    [_hoverLink release];
    [super dealloc];
}

- (NSWindow *)window { return _window; }
- (NSArray *)tabs { return _tabs; }

- (BrowserTab *)_currentTab
{
    NSTabViewItem *item = [_tabView selectedTabViewItem];
    return item ? (BrowserTab *)[item identifier] : nil;
}

- (WebView *)_currentWebView
{
    return [[self _currentTab] webView];
}

/* ---- actions ---- */

- (BrowserTab *)newTabReturningTab
{
    /* A web app has no tabs: a page it opens (window.open, a sign-in
       pop-up) gets a window of its own. */
    if (WAIsWebApp() && [_tabs count] > 0) {
        BrowserWindowController *c = [BrowserWindowController openNewWindowWithURL:nil];
        return [c _currentTab];
    }
    BrowserTab *tab = [[BrowserTab alloc] initWithController:self];
    [_tabs addObject:tab];
    [_tabView addTabViewItem:[tab tabViewItem]];
    [_tabView selectTabViewItem:[tab tabViewItem]];
    [tab release];
    [self focusURLField:nil];
    [self tabDidChangeState:nil];
    return tab;
}

- (void)newTab:(id)sender
{
    (void)sender;
    BrowserTab *tab = [self newTabReturningTab];
    NSString *home = [[NSUserDefaults standardUserDefaults] stringForKey:@"Homepage"];

    if ([home length])
        [tab loadURLString:home];
}

- (void)closeTab:(id)sender
{
    (void)sender;
    [self closeBrowserTab:[self _currentTab]];
}

- (void)moveBrowserTab:(BrowserTab *)tab toIndex:(NSInteger)index
{
    NSTabViewItem *item = [tab tabViewItem];

    NSInteger pinned = (NSInteger)[self pinnedTabCount];

    if (![_tabs containsObject:tab] || index < 0 || index >= (NSInteger)[_tabs count]) {
        return;
    }
    /* Pinned tabs and the others each keep to their own part of the strip. */
    if ([tab isPinned]) {
        index = MIN(index, pinned - 1);
    } else {
        index = MAX(index, pinned);
    }
    [[tab retain] autorelease];
    [[item retain] autorelease];
    [_tabs removeObject:tab];
    [_tabs insertObject:tab atIndex:(NSUInteger)index];
    [_tabView removeTabViewItem:item];
    [_tabView insertTabViewItem:item atIndex:index];
    [_tabView selectTabViewItem:item];
    /* The session keeps the tabs' order. */
    [self tabDidChangeState:nil];
}

- (NSUInteger)pinnedTabCount
{
    NSUInteger n = 0;

    for (BrowserTab *t in _tabs) {
        if ([t isPinned]) {
            n++;
        }
    }
    return n;
}

- (void)setBrowserTab:(BrowserTab *)tab pinned:(BOOL)pinned
{
    if ([tab isPinned] == pinned) {
        return;
    }
    /* Pinning: last of the pinned; unpinning: first of the others. */
    [tab setPinned:pinned];
    [self moveBrowserTab:tab toIndex:pinned ? (NSInteger)[self pinnedTabCount] - 1
                                            : (NSInteger)[self pinnedTabCount]];
}

- (void)closeBrowserTab:(BrowserTab *)tab
{
    if (!tab || ![_tabs containsObject:tab]) return;
    if ([_tabs count] == 1) {
        [_window performClose:nil];
        return;
    }
    BHTabWillClose([tab webView], [tab title]);   /* Recently Closed */
    [self tabWillClose:tab];
    [tab close];
    [_tabView removeTabViewItem:[tab tabViewItem]];
    [_tabs removeObject:tab];
    [self tabDidChangeState:nil];
}

- (BOOL)stopLoadingIfLoading
{
    WebView *w = [self _currentWebView];

    if (![w isLoading]) {
        return NO;
    }
    [w stopLoading:nil];
    return YES;
}

- (void)goBack:(id)sender    { (void)sender; [[self _currentWebView] goBack:nil]; }
- (void)goForward:(id)sender { (void)sender; [[self _currentWebView] goForward:nil]; }

- (BOOL)openURLString:(NSString *)url forClick:(NSEvent *)e
{
    NSUInteger m = [e modifierFlags];
    BOOL middle = ([e type] == NSOtherMouseDown || [e type] == NSOtherMouseUp)
                  && [e buttonNumber] == 2;
    BrowserTab *current = [self _currentTab], *tab;

    if (![url length]) {
        return NO;
    }
    if (m & NSAlternateKeyMask) {
        BrowserWindowController *c = _private ? [BrowserWindowController openNewPrivateWindow]
                                              : [BrowserWindowController openNewWindowWithURL:nil];
        [c loadURLString:url];
        return YES;
    }
    if (!(m & NSCommandKeyMask) && !middle) {
        return NO;
    }
    tab = [self newTabReturningTab];
    [tab loadURLString:url];
    if (!(m & NSShiftKeyMask) && current) {
        [_tabView selectTabViewItem:[current tabViewItem]];
    }
    return YES;
}

- (void)reloadOrStop:(id)sender
{
    (void)sender;
    WebView *w = [self _currentWebView];
    if (!w) return;
    /* Command-Reload: the page again, in a new tab. */
    if (![w isLoading] && [self openURLString:[w mainFrameURL] forClick:[NSApp currentEvent]]) {
        return;
    }
    if ([w isLoading]) [w stopLoading:nil];
    else               [w reload:nil];
}

- (void)focusURLField:(id)sender
{
    (void)sender;
    [_window makeFirstResponder:_urlField];
}

/* Turn whatever the user typed into something loadable. */
- (NSString *)_normalizeInput:(NSString *)s
{
    s = [s stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![s length]) return nil;

    NSRange scheme = [s rangeOfString:@"://"];
    if (scheme.location != NSNotFound)
        return s;
    if ([s hasPrefix:@"about:"] || [s hasPrefix:@"data:"] || [s hasPrefix:@"file:"])
        return s;

    /* A token with a dot and no spaces is probably a hostname. */
    BOOL hasSpace = ([s rangeOfString:@" "].location != NSNotFound);
    BOOL hasDot   = ([s rangeOfString:@"."].location != NSNotFound);
    if (!hasSpace && hasDot)
        return [@"https://" stringByAppendingString:s];

    /* Otherwise treat it as a search. */
    return SEURLForTerms(s);
}

- (void)urlEntered:(id)sender
{
    (void)sender;
    NSString *typed = [_urlField stringValue];
    NSString *u = [self _normalizeInput:typed];
    [[self _currentTab] setTypedAddress:nil];
    if (u) {
        if ([u hasPrefix:@"https://"] && [typed rangeOfString:@"://"].location == NSNotFound
            && [u hasSuffix:[typed stringByTrimmingCharactersInSet:
                                [NSCharacterSet whitespaceAndNewlineCharacterSet]]]) {
            BrowserTab *tab = [self _currentTab];
            if (tab) {
                [_urlField setStringValue:u];
                [tab loadTypedHostURLString:u];
            }
        } else {
            [self loadURLString:u];
        }
        /* The page takes the keyboard, as in other browsers, and the
           address field shows where the tab really is from now on (an
           address that turned into a download leaves the page as it was). */
        [_window makeFirstResponder:[[self _currentTab] webView]];
        [self tabDidChangeState:nil];
    }
}

- (void)loadURLString:(NSString *)s
{
    BrowserTab *tab = [self _currentTab];
    if (!tab) return;
    [_urlField setStringValue:s];
    [tab loadURLString:s];
}

/* File → Add to Dock…: this page as a web app (WebApp.h). */
- (void)addToDock:(id)sender
{
    (void)sender;
    WebView *w = [self _currentWebView];
    if (w)
        WAAddToDock(w, [[self _currentTab] title], _window);
}

/* A web app's "Open in Browser": the page it shows, in Browser. */
- (void)openInBrowser:(id)sender
{
    (void)sender;
    WAOpenInBrowser([[self _currentWebView] mainFrameURL]);
}

/* ---- state sync ---- */

- (void)_themeDidActivate:(NSNotification *)note
{
    [_navControl setImage:BGGlyphImage(BGBack, METRICS_BEVEL_ICON_SIDE) forSegment:0];
    [_navControl setImage:BGGlyphImage(BGForward, METRICS_BEVEL_ICON_SIDE) forSegment:1];
    [_navControl setNeedsDisplay:YES];
    /* Reload or stop, the padlock and the tab strip: the same update a
       page change makes. */
    [self tabDidChangeState:nil];
}

- (void)tabDidChangeState:(BrowserTab *)tab
{
    BrowserTab *cur = [self _currentTab];

    [_tabStrip setNeedsDisplay:YES];
    BSSessionDidChange();
    SDOpenSitesDidChange();
    /* The front tab's icon, whichever tab told: it may be the one whose
       icon just arrived. */
    if ([(AddressFieldCell *)[_urlField cell] icon] != [cur icon]) {
        [(AddressFieldCell *)[_urlField cell] setIcon:[cur icon]];
        [_urlField setNeedsDisplay:YES];
    }
    if (tab && tab != cur)
        return;  /* background tab: only its label needed updating */

    WebView *w = [cur webView];
    if (!w) return;

    CSUpdateLock(_lockButton, w);
    [_navControl setEnabled:[w canGoBack] forSegment:0];
    [_navControl setEnabled:[w canGoForward] forSegment:1];
    [_reloadButton setImage:BGGlyphImage([w isLoading] ? BGStop : BGReload, METRICS_BEVEL_ICON_SIDE)];
    [_reloadButton setToolTip:[w isLoading] ? LZString(@"Stop loading this page") : LZString(@"Reload this page")];

    NSString *u = [w mainFrameURL];
    /* An empty page is there before the bar could show anything, so a
     * bar would only flash and glide out. */
    if ([u isEqualToString:@"about:blank"]) {
        [_progress reset];
    } else if ([w isLoading]) {
        [_progress setFraction:[w estimatedProgress]];
    } else {
        [_progress finish];
    }
    [self _updateStatus];

    if ([u length] && ![_urlField currentEditor])
        [_urlField setStringValue:u];

    NSString *t = [cur title];
    [_window setTitle:[self _windowTitle:t]];
    BHWindowDidChangeState(self, u, t);   /* the star */
}

- (void)setDownloadStatus:(NSString *)status
{
    if (status == _downloadStatus)
        return;
    [_downloadStatus release];
    _downloadStatus = [status copy];
    [self _updateStatus];
}

/* The link under the pointer comes first, as in other browsers: it says
   where a click would go. Then that the page loads, then a download. */
- (void)_updateStatus
{
    if ([_hoverLink length]) {
        [_status setText:_hoverLink];
    } else if ([[self _currentWebView] isLoading]) {
        [_status setText:LZString(@"Loading...")];
    } else {
        [_status setText:_downloadStatus ? _downloadStatus : @""];
    }
}

- (void)showHoveredLink:(NSString *)url
{
    if (url == _hoverLink || [url isEqualToString:_hoverLink]) {
        return;
    }
    [_hoverLink release];
    _hoverLink = [url copy];
    [self _updateStatus];
}

/* ---- NSTabView delegate ---- */

/* nextbsd/nextbsd#919: the address field follows the selected tab. What
 * was typed and not entered stays with the tab it was typed in. */
- (void)tabView:(NSTabView *)tv willSelectTabViewItem:(NSTabViewItem *)item
{
    (void)tv; (void)item;
    BrowserTab *old = [self _currentTab];
    if (!old || ![_urlField currentEditor])
        return;
    NSString *typed = [_urlField stringValue];
    NSString *u = [[old webView] mainFrameURL];
    [old setTypedAddress:([typed length] && ![typed isEqualToString:u ? u : @""]) ? typed : nil];
}

- (void)tabView:(NSTabView *)tv didSelectTabViewItem:(NSTabViewItem *)item
{
    (void)tv; (void)item;
    BrowserTab *cur = [self _currentTab];
    /* A page in full screen gives the screen up with its tab. */
    if (_fullScreenTab && _fullScreenTab != cur) {
        [self exitPageFullScreen];
    }
    [cur loadDeferredURL];
    if (_urlField && cur) {
        NSString *typed = [cur typedAddress];
        NSString *u = typed ? typed : [[cur webView] mainFrameURL];
        if ([_urlField currentEditor])
            [_urlField abortEditing];
        [_urlField setStringValue:u ? u : @""];
        [cur setTypedAddress:nil];
        if (typed || ![u length])
            [self focusURLField:nil];
        else
            [_window makeFirstResponder:[cur webView]];
    }
    [self tabDidChangeState:nil];
    BFTabDidSwitch(self);   /* the find bar follows (FindBar.h) */
}

/* ---- NSWindow delegate ---- */

- (void)windowWillClose:(NSNotification *)n
{
    (void)n;
    /* Closing the last window ends Browser: the session to come back to is
       the one with this window in it. */
    if ([sWindows count] == 1) {
        BSSessionWillEnd();
    }
    /* Recently Closed */
    for (BrowserTab *t in _tabs)
        BHTabWillClose([t webView], [t title]);
    /* Its pages end with the window (apps-browser#8). */
    [_tabs makeObjectsPerformSelector:@selector(close)];
    [sWindows removeObject:self];
    BSSessionDidChange();
    SDOpenSitesDidChange();
    if ([sWindows count] == 0)
        [NSApp terminate:nil];
}

@end
