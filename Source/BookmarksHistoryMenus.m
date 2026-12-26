/*
 * Copyright (C) 2026 Joseph Maloney <pkgdemonteam@gmail.com>
 * SPDX-License-Identifier: MIT
 *
 * The View, History and Bookmarks menus, Reopen Closed Tab, and the hooks
 * BrowserTab calls as pages load and tabs close.
 */

#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>
#import "BookmarksHistory.h"
#import "SiteIcons.h"
#import "Bookmarks.h"
#import "History.h"
#import "BrowserWindowController.h"
#import "WebApp.h"
#import "Localized.h"

#define BHTodayInMenu 15
#define BHMenuTitleLength 50

/* ---- Small shared things ---- */

NSString *BHLibraryDirectory(void)
{
    static NSString *dir = nil;
    if (!dir) {
        dir = [[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Browser"] retain];
        [[NSFileManager defaultManager] createDirectoryAtPath:dir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:NULL];
    }
    return dir;
}

BOOL BHIsRecordableURL(NSString *url)
{
    return [url hasPrefix:@"https://"] || [url hasPrefix:@"http://"] || [url hasPrefix:@"file:"];
}

NSString *BHShortURL(NSString *url)
{
    NSString *s = url ? url : @"";
    NSRange r = [s rangeOfString:@"://"];
    if (r.location != NSNotFound)
        s = [s substringFromIndex:NSMaxRange(r)];
    if ([s hasPrefix:@"www."])
        s = [s substringFromIndex:4];
    if ([s hasSuffix:@"/"] && [s length] > 1)
        s = [s substringToIndex:[s length] - 1];
    return s;
}

static NSString *menuTitle(NSString *title, NSString *url)
{
    NSString *t = [title length] ? title : BHShortURL(url);
    if ([t length] > BHMenuTitleLength)
        t = [[t substringToIndex:BHMenuTitleLength - 1] stringByAppendingString:@"…"];
    return t;
}

/* The browser window the user was last in. */
static BrowserWindowController *sFront;

static void noteKeyWindow(NSNotification *n)
{
    id d = [[n object] delegate];
    if ([d isKindOfClass:[BrowserWindowController class]])
        sFront = d;
}

BrowserWindowController *BHFrontController(void)
{
    if (sFront)
        return sFront;
    for (NSWindow *w in [NSApp windows]) {
        id d = [w delegate];
        if ([d isKindOfClass:[BrowserWindowController class]] && [w isVisible])
            return d;
    }
    return nil;
}

void BHOpenURL(NSString *url)
{
    BrowserWindowController *c = BHFrontController();
    if (![url length])
        return;
    if (!c) {
        [BrowserWindowController openNewWindowWithURL:url];
        return;
    }
    [[c window] makeKeyAndOrderFront:nil];
    [c loadURLString:url];
}

/* ---- Hooks from BrowserTab ---- */

/* Private pages are not part of history, not even of the recently closed. */
void BHRecordVisit(WebView *view)
{
    if (!WAIsWebApp() && ![view usesPrivateBrowsing])
        [[BHHistory sharedHistory] recordVisitToURL:[view mainFrameURL]];
}

void BHRecordTitle(WebView *view, NSString *title)
{
    if (!WAIsWebApp() && ![view usesPrivateBrowsing])
        [[BHHistory sharedHistory] setTitle:title forURL:[view mainFrameURL]];
}

void BHTabWillClose(WebView *view, NSString *title)
{
    if (!WAIsWebApp() && ![view usesPrivateBrowsing])
        [[BHHistory sharedHistory] noteClosedURL:[view mainFrameURL] title:title];
}

/* ---- The menus' target ---- */

@interface BHMenuController : NSObject
{
@public
    NSMenu *history, *bookmarks;
    NSMenuItem *barItem;
}
@end

static BHMenuController *sMenus;

static NSMenuItem *addItem(NSMenu *m, NSString *title, SEL action, NSString *key)
{
    NSMenuItem *i = (NSMenuItem *)[m addItemWithTitle:title action:action keyEquivalent:key ? key : @""];
    /* Back and Forward go to the key window, the way the rest of the menu does. */
    if (action && !sel_isEqual(action, @selector(goBack:)) && !sel_isEqual(action, @selector(goForward:)))
        [i setTarget:sMenus];
    return i;
}

NSMenu *BHMenuForFolder(NSDictionary *folder, NSString *title)
{
    NSMenu *m = [[[NSMenu alloc] initWithTitle:title ? title : @""] autorelease];
    for (NSDictionary *c in [folder objectForKey:BHChildren]) {
        NSMenuItem *i;
        if (BHIsFolder(c)) {
            i = addItem(m, menuTitle([c objectForKey:BHTitle], nil), NULL, nil);
            [m setSubmenu:BHMenuForFolder(c, [c objectForKey:BHTitle]) forItem:i];
        } else {
            i = addItem(m, menuTitle([c objectForKey:BHTitle], [c objectForKey:BHURL]),
                        @selector(openURLOfItem:), nil);
            [i setRepresentedObject:[c objectForKey:BHURL]];
            [i setImage:SIIconForURL([c objectForKey:BHURL])];
        }
    }
    if ([m numberOfItems] == 0)
        [[m addItemWithTitle:LZString(@"(Empty)") action:NULL keyEquivalent:@""] setEnabled:NO];
    return m;
}

static void emptyMenu(NSMenu *m)
{
    while ([m numberOfItems])
        [m removeItemAtIndex:[m numberOfItems] - 1];
}

@implementation BHMenuController

- (void)rebuildHistory
{
    BHHistory *h = [BHHistory sharedHistory];
    NSArray *closed = [h recentlyClosed], *today = [h todaysEntries:BHTodayInMenu];
    NSMenu *rc = [[[NSMenu alloc] initWithTitle:LZString(@"Recently Closed")] autorelease];
    NSMenuItem *i;
    NSUInteger k;

    emptyMenu(history);
    addItem(history, LZString(@"Back"), @selector(goBack:), @"[");
    addItem(history, LZString(@"Forward"), @selector(goForward:), @"]");
    addItem(history, LZString(@"Home"), @selector(goHome:), @"H");
    addItem(history, LZString(@"Show All History"), @selector(showAllHistory:), @"y");
    [history addItem:[NSMenuItem separatorItem]];

    for (k = 0; k < [closed count]; k++) {
        NSDictionary *d = [closed objectAtIndex:k];
        i = addItem(rc, menuTitle([d objectForKey:BHEntryTitle], [d objectForKey:BHEntryURL]),
                    @selector(reopenClosedItem:), nil);
        [i setTag:(NSInteger)k];
        [i setImage:SIIconForURL([d objectForKey:BHEntryURL])];
    }
    if ([closed count] == 0)
        [[rc addItemWithTitle:LZString(@"(None)") action:NULL keyEquivalent:@""] setEnabled:NO];
    i = addItem(history, LZString(@"Recently Closed"), NULL, nil);
    [history setSubmenu:rc forItem:i];

    if ([today count]) {
        [history addItem:[NSMenuItem separatorItem]];
        [addItem(history, LZString(@"Today"), NULL, nil) setEnabled:NO];
        for (NSDictionary *e in today) {
            i = addItem(history, menuTitle([e objectForKey:BHEntryTitle], [e objectForKey:BHEntryURL]),
                        @selector(openURLOfItem:), nil);
            [i setRepresentedObject:[e objectForKey:BHEntryURL]];
            [i setImage:SIIconForURL([e objectForKey:BHEntryURL])];
        }
    }
    [history addItem:[NSMenuItem separatorItem]];
    addItem(history, LZString(@"Clear History…"), @selector(clearHistory:), nil);
}

- (void)rebuildBookmarks
{
    BHBookmarks *b = [BHBookmarks sharedBookmarks];
    NSMenuItem *i;
    NSMenu *menu;

    emptyMenu(bookmarks);
    addItem(bookmarks, LZString(@"Add Bookmark…"), @selector(addBookmark:), @"d");
    i = addItem(bookmarks, LZString(@"Show All Bookmarks"), @selector(showAllBookmarks:), @"b");
    [i setKeyEquivalentModifierMask:NSCommandKeyMask | NSAlternateKeyMask];
    addItem(bookmarks, LZString(@"Import Bookmarks…"), @selector(importBookmarks:), nil);
    addItem(bookmarks, LZString(@"Export Bookmarks…"), @selector(exportBookmarks:), nil);
    menu = BHMenuForFolder([b menu], LZString(@"Bookmarks Menu"));
    if ([[[b menu] objectForKey:BHChildren] count]) {
        [bookmarks addItem:[NSMenuItem separatorItem]];
        while ([menu numberOfItems]) {
            NSMenuItem *it = [[[menu itemAtIndex:0] retain] autorelease];
            [menu removeItemAtIndex:0];
            [bookmarks addItem:it];
        }
    }
}

- (BOOL)validateMenuItem:(NSMenuItem *)item
{
    SEL a = [item action];
    if (sel_isEqual(a, @selector(reopenClosedTab:)))
        return [[[BHHistory sharedHistory] recentlyClosed] count] > 0;
    if (sel_isEqual(a, @selector(addBookmark:)) || sel_isEqual(a, @selector(goHome:)))
        return BHFrontController() != nil;
    return YES;
}

- (void)openURLOfItem:(id)sender     { BHOpenURL([sender representedObject]); }
- (void)showAllHistory:(id)sender    { (void)sender; BHShowLibrary(YES); }
- (void)showAllBookmarks:(id)sender  { (void)sender; BHShowLibrary(NO); }
- (void)addBookmark:(id)sender       { (void)sender; BHAddBookmarkForFrontWindow(); }
- (void)importBookmarks:(id)sender   { (void)sender; BHRunImportPanel(); }
- (void)exportBookmarks:(id)sender   { (void)sender; BHRunExportPanel(); }

- (void)clearHistory:(id)sender
{
    (void)sender;
    BHRunClearHistoryPanel([[BHFrontController() window] isVisible] ? [BHFrontController() window] : nil);
}

- (void)goHome:(id)sender
{
    NSString *home = [[NSUserDefaults standardUserDefaults] stringForKey:@"Homepage"];
    (void)sender;
    BHOpenURL(home);
}

- (void)_reopen:(NSDictionary *)d
{
    BrowserWindowController *c = BHFrontController();
    NSString *url = [d objectForKey:BHEntryURL];
    if (!url)
        return;
    if (!c) {
        [BrowserWindowController openNewWindowWithURL:url];
        return;
    }
    [[c window] makeKeyAndOrderFront:nil];
    [c newTabReturningTab];
    [c loadURLString:url];
}

- (void)reopenClosedTab:(id)sender
{
    (void)sender;
    [self _reopen:[[BHHistory sharedHistory] takeRecentlyClosedAtIndex:0]];
}

- (void)reopenClosedItem:(id)sender
{
    [self _reopen:[[BHHistory sharedHistory] takeRecentlyClosedAtIndex:(NSUInteger)[sender tag]]];
}

- (void)windowWillClose:(NSNotification *)n
{
    if ([[n object] delegate] == (id)sFront)
        sFront = nil;
}

- (void)windowDidBecomeKey:(NSNotification *)n { noteKeyWindow(n); }

@end

/* The index in `m` of the first item whose action is `a`, or -1. */
static NSInteger indexOfAction(NSMenu *m, SEL a)
{
    NSInteger i, n = [m numberOfItems];
    for (i = 0; i < n; i++)
        if (sel_isEqual([[m itemAtIndex:i] action], a))
            return i;
    return -1;
}

static NSMenu *submenuTitled(NSMenu *main, NSString *title, NSInteger at)
{
    NSInteger i = [main indexOfItemWithTitle:title];
    NSMenu *m;
    NSMenuItem *item;
    if (i >= 0 && [[main itemAtIndex:i] hasSubmenu])
        return [[main itemAtIndex:i] submenu];
    m = [[[NSMenu alloc] initWithTitle:title] autorelease];
    item = [[[NSMenuItem alloc] initWithTitle:title action:NULL keyEquivalent:@""] autorelease];
    [main insertItem:item atIndex:at];
    [main setSubmenu:m forItem:item];
    return m;
}

void BHInstallMenus(NSMenu *main)
{
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    NSInteger at, i;
    NSMenu *view, *file;
    NSMenuItem *item;

    if (sMenus)
        return;
    sMenus = [BHMenuController new];

    /* Reopen Closed Tab, after Close Tab in the File menu. */
    file = [[main itemWithTitle:LZString(@"File")] submenu];
    i = indexOfAction(file, @selector(closeTab:));
    item = [[[NSMenuItem alloc] initWithTitle:LZString(@"Reopen Closed Tab")
                                       action:@selector(reopenClosedTab:)
                                keyEquivalent:@"T"] autorelease];
    [item setTarget:sMenus];
    [file insertItem:item atIndex:i >= 0 ? i + 1 : 0];

    /* View, History and Bookmarks go before Window. */
    at = [main indexOfItemWithTitle:LZString(@"Window")];
    if (at < 0) at = [main numberOfItems];

    view = submenuTitled(main, LZString(@"View"), at);
    if ([main indexOfItemWithSubmenu:view] == at) at++;

    sMenus->history = [submenuTitled(main, LZString(@"History"), at) retain];
    at = [main indexOfItemWithSubmenu:sMenus->history] + 1;
    sMenus->bookmarks = [submenuTitled(main, LZString(@"Bookmarks"), at) retain];
    [sMenus->history setAutoenablesItems:YES];
    [sMenus->bookmarks setAutoenablesItems:YES];
    [sMenus rebuildHistory];
    [sMenus rebuildBookmarks];

    [nc addObserver:sMenus selector:@selector(rebuildHistory)
               name:BHHistoryDidChangeNotification object:nil];
    [nc addObserver:sMenus selector:@selector(rebuildBookmarks)
               name:BHBookmarksDidChangeNotification object:nil];
    [nc addObserver:sMenus selector:@selector(windowDidBecomeKey:)
               name:NSWindowDidBecomeKeyNotification object:nil];
    [nc addObserver:sMenus selector:@selector(windowWillClose:)
               name:NSWindowWillCloseNotification object:nil];
}
