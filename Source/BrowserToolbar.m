/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The window's toolbar: Back and Forward side by side as one control,
 * Reload, the address field taking the width that is left, and a search
 * field beside it. A real NSToolbar, so the theme draws it like every other
 * window's toolbar. */
#import "BrowserWindowController.h"
#import "AddressFieldCell.h"
#import "BrowserFeatures.h"
#import "BookmarksHistory.h"
#import "Glyphs.h"
#import "SiteSheet.h"
#import "AppearanceMetrics.h"
#import "SearchEngines.h"
#import "SiteIcons.h"
#import "Localized.h"
#import <WebKit/WebKit.h>

static NSString *const kToolbar = @"BrowserToolbar";
static NSString *const kNavigation = @"BrowserNavigation";
static NSString *const kReload = @"BrowserReload";
static NSString *const kAddress = @"BrowserAddress";
static NSString *const kSearch = @"BrowserSearch";

/* The pages behind Back, or ahead of Forward, as a menu: on a right-click,
 * or when the button is held half a second, as in other browsers. */
@interface BrowserWindowController (HistoryMenu)
- (NSMenu *)_historyMenuForward:(BOOL)forward;
@end

@interface BrowserNavControl : NSSegmentedControl
@end

@implementation BrowserNavControl

- (NSInteger)_segmentAtEvent:(NSEvent *)e
{
    NSPoint p = [self convertPoint:[e locationInWindow] fromView:nil];
    return p.x < [self widthForSegment:0] ? 0 : 1;
}

- (NSMenu *)menuForEvent:(NSEvent *)e
{
    NSInteger segment = [self _segmentAtEvent:e];

    if (![self isEnabledForSegment:segment]) {
        return nil;
    }
    return [(BrowserWindowController *)[self target] _historyMenuForward:segment == 1];
}

- (void)mouseDown:(NSEvent *)e
{
    NSInteger segment = [self _segmentAtEvent:e];
    NSEvent *up;

    if (![self isEnabledForSegment:segment]) {
        [super mouseDown:e];
        return;
    }
    up = [NSApp nextEventMatchingMask:NSLeftMouseUpMask
                            untilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]
                               inMode:NSEventTrackingRunLoopMode dequeue:YES];
    if (up) {
        /* A click: the control handles it as always. */
        [NSApp postEvent:up atStart:YES];
        [super mouseDown:e];
        return;
    }
    [NSMenu popUpContextMenu:[self menuForEvent:e] withEvent:e forView:self];
}

@end

@implementation BrowserWindowController (HistoryMenu)

- (NSMenu *)_historyMenuForward:(BOOL)forward
{
    WebBackForwardList *list = [[self _currentWebView] backForwardList];
    NSArray *items = forward ? [list forwardListWithLimit:15] : [list backListWithLimit:15];
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:forward ? LZString(@"Forward") : LZString(@"Back")] autorelease];

    for (WebHistoryItem *item in items) {
        NSString *title = [[item title] length] ? [item title] : BHShortURL([item URLString]);
        NSMenuItem *mi = (NSMenuItem *)[menu addItemWithTitle:title
                                                       action:@selector(_goToHistoryItem:)
                                                keyEquivalent:@""];
        [mi setTarget:self];
        [mi setRepresentedObject:item];
        [mi setImage:SIIconForURL([item URLString])];
    }
    return [menu numberOfItems] ? menu : nil;
}

- (void)_goToHistoryItem:(id)sender
{
    if ([self openURLString:[[sender representedObject] URLString] forClick:[NSApp currentEvent]]) {
        return;
    }
    [[[self _currentWebView] backForwardList] goToItem:[sender representedObject]];
}

@end

@implementation BrowserWindowController (Toolbar)

- (NSButton *)_toolbarButton:(BGGlyph)glyph action:(SEL)action toolTip:(NSString *)tip
{
    NSButton *b = [[NSButton alloc] initWithFrame:NSMakeRect(0, 0, METRICS_BEVEL_BUTTON_WIDTH,
                                                             METRICS_BEVEL_BUTTON_HEIGHT)];
    [b setButtonType:NSMomentaryPushInButton];
    [b setBezelStyle:NSRegularSquareBezelStyle];
    [b setImage:BGGlyphImage(glyph, METRICS_BEVEL_ICON_SIDE)];
    [b setImagePosition:NSImageOnly];
    [b setTarget:self];
    [b setAction:action];
    [b setToolTip:tip];
    return [b autorelease];
}

- (void)_buildToolbarViews
{
    NSRect field = NSMakeRect(0, 0, METRICS_TOOLBAR_FIELD_MIN_WIDTH, METRICS_TEXT_INPUT_FIELD_HEIGHT);

    _navControl = [[BrowserNavControl alloc] initWithFrame:
        NSMakeRect(0, 0, 2 * METRICS_BEVEL_BUTTON_WIDTH, METRICS_BEVEL_BUTTON_HEIGHT)];
    [_navControl setSegmentCount:2];
    [[_navControl cell] setTrackingMode:NSSegmentSwitchTrackingMomentary];
    [_navControl setImage:BGGlyphImage(BGBack, METRICS_BEVEL_ICON_SIDE) forSegment:0];
    [_navControl setImage:BGGlyphImage(BGForward, METRICS_BEVEL_ICON_SIDE) forSegment:1];
    [_navControl setWidth:METRICS_BEVEL_BUTTON_WIDTH forSegment:0];
    [_navControl setWidth:METRICS_BEVEL_BUTTON_WIDTH forSegment:1];
    [[_navControl cell] setToolTip:LZString(@"Back") forSegment:0];
    [[_navControl cell] setToolTip:LZString(@"Forward") forSegment:1];
    [_navControl setTarget:self];
    [_navControl setAction:@selector(_navigate:)];

    _reloadButton = [[self _toolbarButton:BGReload action:@selector(reloadOrStop:)
                                  toolTip:LZString(@"Reload this page")] retain];

    /* The address field with what belongs to it: the loading bar inside it,
       the star and the Downloads button after it. */
    _addressView = [[NSView alloc] initWithFrame:field];
    [_addressView setAutoresizesSubviews:YES];
    /* The lock first, as the page's address begins with how it came. */
    _lockButton = [[NSButton alloc] initWithFrame:
        NSMakeRect(0, 0, METRICS_TEXT_INPUT_FIELD_HEIGHT, METRICS_TEXT_INPUT_FIELD_HEIGHT)];
    [_lockButton setTitle:@""];
    [_lockButton setBordered:NO];
    [_lockButton setImagePosition:NSImageOnly];
    [_lockButton setTarget:self];
    [_lockButton setAction:@selector(_showConnection:)];
    [_lockButton setAutoresizingMask:NSViewMaxXMargin];
    [_addressView addSubview:_lockButton];
    field.origin.x = NSMaxX([_lockButton frame]);
    field.size.width -= NSMaxX([_lockButton frame]);
    _urlField = [[NSTextField alloc] initWithFrame:field];
    {
        AddressFieldCell *cell = [[[AddressFieldCell alloc] initTextCell:@""] autorelease];

        [cell setEditable:YES];
        [cell setSelectable:YES];
        [cell setBezeled:YES];
        [cell setDrawsBackground:YES];
        [_urlField setCell:cell];
    }
    [_urlField setAutoresizingMask:NSViewWidthSizable];
    [_urlField setTarget:self];
    [_urlField setAction:@selector(urlEntered:)];
    [[_urlField cell] setPlaceholderString:LZString(@"Enter a URL or search term")];
    [[_urlField cell] setScrollable:YES];
    [_addressView addSubview:_urlField];
    _progress = [[LoadingBar alloc] initWithFrame:NSZeroRect];
    [_urlField addSubview:_progress];
    BFInstallToolbarItems(self, _addressView, _urlField);   /* Downloads */

    _searchField = [[NSSearchField alloc] initWithFrame:
        NSMakeRect(0, 0, METRICS_TOOLBAR_SEARCH_WIDTH, METRICS_TEXT_INPUT_FIELD_HEIGHT)];
    [[_searchField cell] setPlaceholderString:SECurrentEngineName()];
    [[_searchField cell] setSendsWholeSearchString:YES];
    [_searchField setTarget:self];
    [_searchField setAction:@selector(_searchEntered:)];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(_engineChanged:)
                                                 name:SEEngineDidChangeNotification object:nil];
}

- (void)_engineChanged:(NSNotification *)n
{
    (void)n;
    [[_searchField cell] setPlaceholderString:SECurrentEngineName()];
    [_searchField setNeedsDisplay:YES];
}

- (NSToolbar *)_makeToolbar
{
    NSToolbar *toolbar = [[[NSToolbar alloc] initWithIdentifier:kToolbar] autorelease];

    /* The items are the window's own controls, which a palette of copies
       could not be, so the set is fixed. */
    [toolbar setAllowsUserCustomization:NO];
    [toolbar setAutosavesConfiguration:NO];
    [toolbar setDisplayMode:NSToolbarDisplayModeIconOnly];
    [toolbar setDelegate:(id)self];
    return toolbar;
}

/* The toolbar sizes a control to fit each time it lays out; a plain holder
   keeps the control at its own height. */
- (NSToolbarItem *)_item:(NSString *)identifier label:(NSString *)label view:(NSView *)view
                minWidth:(CGFloat)minWidth maxWidth:(CGFloat)maxWidth
{
    NSToolbarItem *item = [[[NSToolbarItem alloc] initWithItemIdentifier:identifier] autorelease];
    CGFloat height = NSHeight([view frame]);
    NSView *holder = [[[NSView alloc] initWithFrame:NSMakeRect(0, 0, minWidth, height)] autorelease];

    [holder setAutoresizesSubviews:YES];
    [view setFrame:NSMakeRect(0, 0, minWidth, height)];
    [view setAutoresizingMask:NSViewWidthSizable];
    [holder addSubview:view];
    [item setLabel:label];
    [item setPaletteLabel:label];
    [item setView:holder];
    [item setMinSize:NSMakeSize(minWidth, height)];
    [item setMaxSize:NSMakeSize(maxWidth, height)];
    return item;
}

- (NSToolbarItem *)toolbar:(NSToolbar *)toolbar itemForItemIdentifier:(NSString *)identifier
 willBeInsertedIntoToolbar:(BOOL)flag
{
    (void)toolbar;
    (void)flag;
    if ([identifier isEqualToString:kNavigation]) {
        CGFloat w = NSWidth([_navControl frame]);
        return [self _item:identifier label:LZString(@"Back/Forward") view:_navControl minWidth:w maxWidth:w];
    }
    if ([identifier isEqualToString:kReload]) {
        return [self _item:identifier label:LZString(@"Reload") view:_reloadButton
                  minWidth:METRICS_BEVEL_BUTTON_WIDTH maxWidth:METRICS_BEVEL_BUTTON_WIDTH];
    }
    if ([identifier isEqualToString:kAddress]) {
        /* The only item that changes width: the toolbar hands spare width
           out in one pass. */
        return [self _item:identifier label:LZString(@"Address") view:_addressView
                  minWidth:METRICS_TOOLBAR_FIELD_MIN_WIDTH maxWidth:100000.0];
    }
    if ([identifier isEqualToString:kSearch]) {
        return [self _item:identifier label:LZString(@"Search") view:_searchField
                  minWidth:METRICS_TOOLBAR_SEARCH_WIDTH maxWidth:METRICS_TOOLBAR_SEARCH_WIDTH];
    }
    return nil;
}

- (NSArray *)toolbarDefaultItemIdentifiers:(NSToolbar *)toolbar
{
    (void)toolbar;
    return [NSArray arrayWithObjects:kNavigation, kReload, kAddress, kSearch, nil];
}

- (NSArray *)toolbarAllowedItemIdentifiers:(NSToolbar *)toolbar
{
    return [self toolbarDefaultItemIdentifiers:toolbar];
}

- (void)_showConnection:(id)sender
{
    WebView *view = [[self _currentTab] webView];

    (void)sender;
    if (view) {
        SDShowSiteSheet(view, _window);
    }
}

- (void)_navigate:(id)sender
{
    WebBackForwardList *list = [[self _currentWebView] backForwardList];
    NSArray *next = [sender selectedSegment] == 0 ? [list backListWithLimit:1]
                                                  : [list forwardListWithLimit:1];

    /* Command-Back: the page behind, in a new tab; this one stays. */
    if ([next count] && [self openURLString:[[next objectAtIndex:0] URLString]
                                   forClick:[NSApp currentEvent]]) {
        return;
    }
    if ([sender selectedSegment] == 0) {
        [self goBack:sender];
    } else {
        [self goForward:sender];
    }
}

- (void)_searchEntered:(id)sender
{
    NSString *terms = [[sender stringValue] stringByTrimmingCharactersInSet:
                          [NSCharacterSet whitespaceCharacterSet]];

    if ([terms length]) {
        [self loadURLString:SEURLForTerms(terms)];
    }
}

@end
