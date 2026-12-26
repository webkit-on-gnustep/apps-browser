/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "WebsitesWindow.h"
#import "SiteData.h"
#import "Permissions.h"
#import "CookieList.h"
#import "AppearanceMetrics.h"
#import "SheetControls.h"
#import "Localized.h"
#import <WebKit/WebKit.h>

static NSString *const kForget = @"Forget";
static NSString *const kSite = @"Site";
static NSString *const kSize = @"Size";
static NSString *const kKinds = @"Kinds";
static NSString *const kPermissions = @"Permissions";

/* "Cookies, Storage, Cache": what a site keeps, in words. */
static NSString *kindsText(WebDataTypes types)
{
    NSMutableArray *kinds = [NSMutableArray array];

    if (types & WebDataTypeCookies) {
        [kinds addObject:LZString(@"Cookies")];
    }
    if (types & WebDataTypeStorage) {
        [kinds addObject:LZString(@"Storage")];
    }
    if (types & WebDataTypeCache) {
        [kinds addObject:LZString(@"Cache")];
    }
    return [kinds componentsJoinedByString:@", "];
}

static const CGFloat kCookiesHeight = 150.0;

@interface SDWebsites : NSObject
{
    NSWindow *_window;
    NSSearchField *_search;
    NSTableView *_sites;
    NSTextField *_heading;
    SDCookieList *_cookies;
    NSArray *_all;     /* {Site, Size}, by site */
    NSArray *_shown;   /* those the search matches */
}
- (void)show;
@end

static NSString *sizeText(unsigned long long bytes)
{
    if (bytes == 0) {
        return @"";
    }
    if (bytes < 1024 * 1024) {
        return [NSString stringWithFormat:LZString(@"%llu KB"), (bytes + 1023) / 1024];
    }
    return [NSString stringWithFormat:LZString(@"%.1f MB"), bytes / (1024.0 * 1024.0)];
}

@implementation SDWebsites

- (NSButton *)_button:(NSString *)title action:(SEL)action x:(CGFloat)x
{
    NSButton *b = SCButton(title, self, action);

    [b setFrameOrigin:NSMakePoint(x, METRICS_CONTENT_BOTTOM_MARGIN)];
    [b setAutoresizingMask:NSViewMaxXMargin | NSViewMaxYMargin];
    [[_window contentView] addSubview:b];
    return b;
}

- (NSTableColumn *)_column:(NSString *)identifier title:(NSString *)title width:(CGFloat)width
{
    NSTableColumn *c = [[[NSTableColumn alloc] initWithIdentifier:identifier] autorelease];

    [[c headerCell] setStringValue:title];
    [c setWidth:width];
    [c setEditable:NO];
    [_sites addTableColumn:c];
    return c;
}

- (id)init
{
    CGFloat w = 860.0, h = 520.0, m = METRICS_CONTENT_SIDE_MARGIN, inner = w - 2 * m;
    CGFloat y, top;
    NSScrollView *scroll;
    NSTableColumn *forget;
    NSButtonCell *box;
    NSButton *remove;
    NSTextField *intro;

    if (!(self = [super init])) {
        return nil;
    }
    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, w, h)
                                          styleMask:NSTitledWindowMask | NSClosableWindowMask
                                                  | NSMiniaturizableWindowMask | NSResizableWindowMask
                                            backing:NSBackingStoreBuffered defer:YES];
    [_window setTitle:LZString(@"Cookies and Website Data")];
    [_window setReleasedWhenClosed:NO];
    /* Narrower, the introduction no longer fits beside the search field. */
    [_window setMinSize:NSMakeSize(860, 400)];

    remove = [self _button:LZString(@"Remove Data") action:@selector(removeSelected:) x:m];
    [self _button:LZString(@"Remove All Data…") action:@selector(removeAll:)
                x:NSMaxX([remove frame]) + METRICS_BUTTON_HORIZ_INTERSPACE];

    y = METRICS_CONTENT_BOTTOM_MARGIN + METRICS_BUTTON_HEIGHT + METRICS_BUTTON_VERT_INTERSPACE;
    _cookies = [[SDCookieList alloc] initWithFrame:NSMakeRect(m, y, inner, kCookiesHeight)];
    [[_cookies view] setAutoresizingMask:NSViewWidthSizable | NSViewMaxYMargin];
    [[_window contentView] addSubview:[_cookies view]];
    y += kCookiesHeight + 4;
    _heading = [[NSTextField alloc] initWithFrame:NSMakeRect(m, y, inner, 18)];
    [_heading setEditable:NO];
    [_heading setSelectable:NO];
    [_heading setBezeled:NO];
    [_heading setBordered:NO];
    [_heading setDrawsBackground:NO];
    [_heading setStringValue:LZString(@"Choose a site to see its cookies.")];
    [_heading setAutoresizingMask:NSViewWidthSizable | NSViewMaxYMargin];
    [[_window contentView] addSubview:_heading];
    y += 18 + METRICS_BUTTON_VERT_INTERSPACE;

    top = h - METRICS_CONTENT_TOP_MARGIN - METRICS_TEXT_INPUT_FIELD_HEIGHT;
    _search = [[NSSearchField alloc] initWithFrame:
        NSMakeRect(w - m - 200, top, 200, METRICS_TEXT_INPUT_FIELD_HEIGHT)];
    [[_search cell] setPlaceholderString:LZString(@"Search")];
    [_search setTarget:self];
    [_search setAction:@selector(search:)];
    [_search setAutoresizingMask:NSViewMinXMargin | NSViewMinYMargin];
    [[_window contentView] addSubview:_search];
    intro = [[[NSTextField alloc] initWithFrame:
        NSMakeRect(m, top, inner - 200 - METRICS_BUTTON_HORIZ_INTERSPACE, 18)] autorelease];
    [intro setEditable:NO];
    [intro setSelectable:NO];
    [intro setBezeled:NO];
    [intro setBordered:NO];
    [intro setDrawsBackground:NO];
    [intro setStringValue:LZString(@"What sites keep on this computer, and what they may use:")];
    [intro setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
    [[_window contentView] addSubview:intro];

    top -= METRICS_BUTTON_VERT_INTERSPACE / 2;
    scroll = [[[NSScrollView alloc] initWithFrame:NSMakeRect(m, y, inner, top - y)] autorelease];
    [scroll setHasVerticalScroller:YES];
    [scroll setBorderType:NSBezelBorder];
    [scroll setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    _sites = [[NSTableView alloc] initWithFrame:[[scroll contentView] bounds]];
    forget = [self _column:kForget title:LZString(@"Forget when I leave") width:130];
    box = [[[NSButtonCell alloc] init] autorelease];
    [box setButtonType:NSSwitchButton];
    [box setTitle:@""];
    [forget setDataCell:box];
    [forget setEditable:YES];
    [self _column:kSite title:LZString(@"Site") width:inner - 130 - 150 - 180 - 90 - 30];
    [self _column:kKinds title:LZString(@"Keeps") width:150];
    [self _column:kPermissions title:LZString(@"Permissions") width:180];
    [self _column:kSize title:LZString(@"Size") width:90];
    [_sites setDataSource:(id)self];
    [_sites setDelegate:(id)self];
    [_sites setAllowsMultipleSelection:YES];
    [_sites setAllowsEmptySelection:YES];
    [scroll setDocumentView:_sites];
    [[_window contentView] addSubview:scroll];
    [_window center];
    return self;
}

- (void)_filter
{
    NSString *term = [[_search stringValue] lowercaseString];
    NSMutableArray *shown = [NSMutableArray array];

    for (NSDictionary *row in _all) {
        if (![term length] || [[row objectForKey:kSite] rangeOfString:term].location != NSNotFound) {
            [shown addObject:row];
        }
    }
    [_shown release];
    _shown = [shown retain];
    [_sites deselectAll:nil];
    [_sites reloadData];
    [self tableViewSelectionDidChange:nil];
}

/* One row per site, adding up what WebKit keeps for its hosts. */
- (void)reload
{
    [self retain];
    /* Not what tracking prevention knows: it has a record of every site
       visited, and this list is of what sites keep. */
    [[WebDataStore defaultDataStore] fetchDataRecordsOfTypes:WebDataTypeCookies | WebDataTypeStorage
                                                             | WebDataTypeCache
                                           completionHandler:^(NSArray *records) {
        NSMutableDictionary *sizes = [NSMutableDictionary dictionary];
        NSMutableDictionary *kinds = [NSMutableDictionary dictionary];
        NSMutableArray *rows = [NSMutableArray array];

        for (WebDataRecord *r in records) {
            NSString *site = SDSiteForHost([r displayName]);
            unsigned long long size = [[sizes objectForKey:site] unsignedLongLongValue] + [r size];
            WebDataTypes types = [[kinds objectForKey:site] unsignedIntegerValue] | [r dataTypes];
            [sizes setObject:[NSNumber numberWithUnsignedLongLong:size] forKey:site];
            [kinds setObject:[NSNumber numberWithUnsignedInteger:types] forKey:site];
        }
        /* A site set to be forgotten is listed even when it keeps nothing
           now, so the setting can be undone. */
        for (NSString *site in SDForgetSites()) {
            if (![sizes objectForKey:site]) {
                [sizes setObject:[NSNumber numberWithUnsignedLongLong:0] forKey:site];
            }
        }
        /* So is a site with permissions, which are part of what it keeps. */
        for (NSString *site in PMSitesWithDecisions()) {
            if ([PMDecisionsTextForSite(site) length] && ![sizes objectForKey:site]) {
                [sizes setObject:[NSNumber numberWithUnsignedLongLong:0] forKey:site];
            }
        }
        for (NSString *site in [[sizes allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
            [rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                site, kSite, [sizes objectForKey:site], kSize,
                [kinds objectForKey:site] ? [kinds objectForKey:site] : [NSNumber numberWithUnsignedInteger:0],
                kKinds, nil]];
        }
        [_all release];
        _all = [rows retain];
        [self _filter];
        [self release];
    }];
}

- (void)show
{
    [self reload];
    [_window makeKeyAndOrderFront:nil];
}

- (void)search:(id)sender
{
    (void)sender;
    [self _filter];
}

- (NSArray *)_selectedSites
{
    NSMutableArray *sites = [NSMutableArray array];
    NSIndexSet *rows = [_sites selectedRowIndexes];
    NSUInteger i;

    for (i = [rows firstIndex]; i != NSNotFound; i = [rows indexGreaterThanIndex:i]) {
        [sites addObject:[[_shown objectAtIndex:i] objectForKey:kSite]];
    }
    return sites;
}

- (void)removeSelected:(id)sender
{
    NSArray *sites = [self _selectedSites];

    (void)sender;
    if (![sites count]) {
        NSBeep();
        return;
    }
    [self retain];
    SDRemoveAll(sites, ^{
        [self reload];
        [self release];
    });
}

- (void)removeAll:(id)sender
{
    NSAlert *alert = [[[NSAlert alloc] init] autorelease];

    (void)sender;
    [alert setMessageText:LZString(@"Remove the data of all websites?")];
    [alert setInformativeText:LZString(@"You will be signed out of every site, kept cookies included. "
                                       @"Bookmarks, history and downloads stay.")];
    [alert addButtonWithTitle:LZString(@"Cancel")];
    [alert addButtonWithTitle:LZString(@"Remove All Data")];
    [alert beginSheetModalForWindow:_window modalDelegate:self
                     didEndSelector:@selector(removeAllDidEnd:returnCode:contextInfo:)
                        contextInfo:NULL];
}

- (void)removeAllDidEnd:(NSAlert *)alert returnCode:(NSInteger)code contextInfo:(void *)info
{
    NSMutableArray *sites = [NSMutableArray array];

    (void)info;
    [[alert window] orderOut:nil];
    if (code != NSAlertSecondButtonReturn) {
        return;
    }
    for (NSDictionary *row in _all) {
        [sites addObject:[row objectForKey:kSite]];
    }
    [self retain];
    SDRemoveAll(sites, ^{
        [self reload];
        [self release];
    });
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)table
{
    (void)table;
    return [_shown count];
}

- (id)tableView:(NSTableView *)table objectValueForTableColumn:(NSTableColumn *)column
            row:(NSInteger)row
{
    NSDictionary *r = [_shown objectAtIndex:row];
    NSString *identifier = [column identifier];

    (void)table;
    if ([identifier isEqualToString:kForget]) {
        return [NSNumber numberWithBool:SDForgetsSite([r objectForKey:kSite])];
    }
    if ([identifier isEqualToString:kPermissions]) {
        return PMDecisionsTextForSite([r objectForKey:kSite]);
    }
    if ([identifier isEqualToString:kKinds]) {
        return kindsText([[r objectForKey:kKinds] unsignedIntegerValue]);
    }
    if ([identifier isEqualToString:kSize]) {
        return sizeText([[r objectForKey:kSize] unsignedLongLongValue]);
    }
    return [r objectForKey:kSite];
}

- (void)tableView:(NSTableView *)table setObjectValue:(id)value
   forTableColumn:(NSTableColumn *)column row:(NSInteger)row
{
    (void)table;
    if ([[column identifier] isEqualToString:kForget]) {
        SDSetForgetsSite([[_shown objectAtIndex:row] objectForKey:kSite], [value boolValue]);
    }
}

- (void)tableViewSelectionDidChange:(NSNotification *)n
{
    NSArray *sites = [self _selectedSites];

    (void)n;
    if ([sites count] == 1) {
        [_heading setStringValue:[NSString stringWithFormat:LZString(@"Cookies of %@:"),
                                     [sites objectAtIndex:0]]];
        [_cookies showSite:[sites objectAtIndex:0]];
    } else {
        [_heading setStringValue:LZString(@"Choose a site to see its cookies.")];
        [_cookies showSite:nil];
    }
}

@end

void SDShowWebsites(void)
{
    static SDWebsites *websites;

    if (!websites) {
        websites = [SDWebsites new];
    }
    [websites show];
}
