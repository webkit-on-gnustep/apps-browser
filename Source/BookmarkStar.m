/*
 * Copyright (C) 2026 Joseph Maloney <pkgdemonteam@gmail.com>
 * SPDX-License-Identifier: MIT
 *
 * What Bookmarks and History add to each browser window: the star button
 * at the end of the address field and the address field's suggestions.
 * (The bookmarks bar that was under the address field is gone: it made
 * the window too tall. Bookmarks are in the Bookmarks menu and window.)
 */

#import <AppKit/AppKit.h>
#import "BookmarksHistory.h"
#import "Bookmarks.h"
#import "AddressSuggestions.h"
#import "BrowserWindowController.h"
#import "Localized.h"

#define BBStarWidth 28.0

/* ---- Each window's parts ---- */

@interface BHWindowParts : NSObject
{
@public
    BrowserWindowController *controller;   /* unretained */
    NSWindow           *window;            /* unretained */
    NSView             *bar;
    NSTextField        *urlField;
    NSTabView          *tabView;
    NSButton           *star;
    BHSuggestions      *suggestions;
    NSString           *url, *title;
}
- (void)updateStar;
@end

static NSMutableArray *sParts;

static BHWindowParts *partsFor(BrowserWindowController *c)
{
    for (BHWindowParts *p in sParts)
        if (p->controller == c)
            return p;
    return nil;
}

@implementation BHWindowParts

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [suggestions release];
    [url release];
    [title release];
    [super dealloc];
}

- (void)updateStar
{
    BOOL marked = [[BHBookmarks sharedBookmarks] hasBookmarkForURL:url];
    [star setTitle:marked ? @"★" : @"☆"];
    [star setToolTip:marked ? LZString(@"This page is in your bookmarks. Add it again")
                            : LZString(@"Add this page to your bookmarks")];
}

- (void)addBookmark:(id)sender
{
    (void)sender;
    BHAddBookmarkTitled(title, url, window);
}

- (void)windowWillClose:(NSNotification *)n
{
    (void)n;
    [suggestions hide];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [sParts removeObjectIdenticalTo:self];
}

@end

void BHInstallInWindow(BrowserWindowController *c, NSView *bar,
                       NSTextField *urlField, NSTabView *tabView)
{
    BHWindowParts *p = [[BHWindowParts new] autorelease];
    NSRect f = [urlField frame];

    if (!sParts)
        sParts = [[NSMutableArray alloc] init];
    p->controller = c;
    p->window = [c window];
    p->bar = bar;
    p->urlField = urlField;
    p->tabView = tabView;

    /* ☆ at the end of the address field. */
    f.size.width -= BBStarWidth + 4.0;
    [urlField setFrame:f];
    p->star = [[[NSButton alloc] initWithFrame:
        NSMakeRect(NSMaxX(f) + 3.0, NSMinY(f), BBStarWidth, NSHeight(f))] autorelease];
    [p->star setBezelStyle:NSRegularSquareBezelStyle];
    [p->star setFont:[NSFont systemFontOfSize:15.0]];
    [p->star setAutoresizingMask:NSViewMinXMargin];
    [p->star setTarget:p];
    [p->star setAction:@selector(addBookmark:)];
    [bar addSubview:p->star];
    [p updateStar];

    p->suggestions = [[BHSuggestions alloc] initWithField:urlField controller:c];

    [[NSNotificationCenter defaultCenter] addObserver:p selector:@selector(updateStar)
                                                 name:BHBookmarksDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:p selector:@selector(windowWillClose:)
                                                 name:NSWindowWillCloseNotification object:p->window];
    [sParts addObject:p];
}

void BHWindowDidChangeState(BrowserWindowController *c, NSString *url, NSString *title)
{
    BHWindowParts *p = partsFor(c);
    if (!p)
        return;
    if (url != p->url) {
        [p->url release];
        p->url = [url copy];
    }
    if (title != p->title) {
        [p->title release];
        p->title = [title copy];
    }
    [p updateStar];
}

/* The front window's page, for Bookmarks › Add Bookmark…. */
void BHAddBookmarkForFrontWindow(void)
{
    BHWindowParts *p = partsFor(BHFrontController());
    if (!p) {
        NSBeep();
        return;
    }
    BHAddBookmarkTitled(p->title, p->url, p->window);
}
