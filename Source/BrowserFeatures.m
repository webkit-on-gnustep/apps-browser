/*
 * Copyright (C) 2026 Joseph Maloney <pkgdemonteam@gmail.com>
 * SPDX-License-Identifier: MIT
 */

#import "BrowserFeatures.h"
#import "BrowserWindowController.h"
#import "BrowserTab.h"
#import "Downloads.h"
#import "FindBar.h"
#import "PageZoom.h"
#import "ContextMenu.h"
#import "Localized.h"

@implementation BrowserWindowController (Features)
- (NSTabView *)tabView        { return _tabView; }
- (BrowserStatusBar *)statusBar { return _status; }
@end

/* ---- menus ---- */

static NSMenuItem *menuItemTitled(NSMenu *menu, NSString *title)
{
    NSInteger i = [menu indexOfItemWithTitle:title];
    return i >= 0 ? [menu itemAtIndex:i] : nil;
}

/* The submenu called title, made at index if there isn't one yet. */
static NSMenu *submenu(NSMenu *menu, NSString *title, NSInteger index)
{
    NSMenuItem *item = menuItemTitled(menu, title);
    if (item && [item submenu])
        return [item submenu];
    NSMenu *sub = [[[NSMenu alloc] initWithTitle:title] autorelease];
    if (index < 0 || index > [menu numberOfItems])
        index = [menu numberOfItems];
    item = (NSMenuItem *)[menu insertItemWithTitle:title action:NULL keyEquivalent:@"" atIndex:index];
    [menu setSubmenu:sub forItem:item];
    return sub;
}

static NSMenuItem *add(NSMenu *m, NSString *title, SEL sel, NSString *key)
{
    return (NSMenuItem *)[m addItemWithTitle:title action:sel keyEquivalent:key];
}

void BFAddMenuItems(NSMenu *menu)
{
    /* Edit › Find */
    NSMenu *edit = submenu(menu, LZString(@"Edit"), -1);
    NSMenu *find = [[[NSMenu alloc] initWithTitle:LZString(@"Find")] autorelease];
    add(find, LZString(@"Find…"), @selector(browserFind:), @"f");
    add(find, LZString(@"Find Next"), @selector(browserFindNext:), @"g");
    add(find, LZString(@"Find Previous"), @selector(browserFindPrevious:), @"G");
    add(find, LZString(@"Use Selection for Find"), @selector(browserUseSelectionForFind:), @"e");
    NSMenuItem *findItem = add(edit, LZString(@"Find"), NULL, @"");
    [edit setSubmenu:find forItem:findItem];

    /* View, after Edit */
    NSInteger at = [menu indexOfItemWithTitle:LZString(@"Edit")];
    NSMenu *view = submenu(menu, LZString(@"View"), at >= 0 ? at + 1 : -1);
    add(view, LZString(@"Zoom In"), @selector(browserZoomIn:), @"+");
    add(view, LZString(@"Zoom Out"), @selector(browserZoomOut:), @"-");
    add(view, LZString(@"Actual Size"), @selector(browserActualSize:), @"0");

    /* Window, last */
    NSMenu *window = submenu(menu, LZString(@"Window"), -1);
    NSMenuItem *dl = add(window, LZString(@"Downloads"), @selector(showDownloads:), @"l");
    [dl setKeyEquivalentModifierMask:NSCommandKeyMask | NSAlternateKeyMask];
    [dl setTarget:[DownloadManager sharedManager]];
}

/* ---- the toolbar ---- */

void BFInstallToolbarItems(BrowserWindowController *c, NSView *bar, NSTextField *urlField)
{
    (void)c;
    if (!bar || !urlField) return;
    NSRect f = [urlField frame];
    CGFloat w = 30.0;
    f.size.width -= w + 3.0;
    [urlField setFrame:f];
    DownloadsButton *b = [[DownloadsButton alloc] initWithFrame:
        NSMakeRect(NSMaxX(f) + 3.0, NSMinY(f), w, NSHeight(f))];
    [b setAutoresizingMask:NSViewMinXMargin];
    [bar addSubview:b];
    [b release];
}

/* ---- tabs and pages ---- */

void BFTabDidSwitch(BrowserWindowController *c)
{
    FBTabDidSwitch(c);
}

static BrowserWindowController *controllerOfTab(BrowserTab *tab)
{
    id c = [[[tab webView] window] delegate];
    return [c isKindOfClass:[BrowserWindowController class]] ? c : nil;
}

void BFPageDidCommit(BrowserTab *tab)
{
    WebView *w = [tab webView];
    PZApplyZoom(w);
    CMInstallPageScript(w);
    FBPageDidCommit(tab, controllerOfTab(tab));
}

void BFPageDidFinish(BrowserTab *tab)
{
    WebView *w = [tab webView];
    PZApplyZoom(w);
    CMInstallPageScript(w);
    FBPageDidFinish(tab, controllerOfTab(tab));
}
