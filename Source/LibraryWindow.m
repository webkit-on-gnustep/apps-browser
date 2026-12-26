/*
 * Copyright (C) 2026 Joseph Maloney <pkgdemonteam@gmail.com>
 * SPDX-License-Identifier: MIT
 *
 * The Bookmarks and History window (⌘Y, ⌥⌘B): a sidebar with History,
 * the Bookmarks Menu and its folders; a search field;
 * and a table of the pages visited, by day, or of the folder's bookmarks.
 * Return or a double-click opens, Delete removes; bookmarks can be
 * renamed, put in new folders, and moved with Move Up, Move Down and
 * Move To. (No dragging rows: a table drag didn't start under NextBSD's
 * window server when this was written.)
 */

#import <AppKit/AppKit.h>
#import "BookmarksHistory.h"
#import "SiteIcons.h"
#import "SheetControls.h"
#import "AppearanceMetrics.h"
#import "Bookmarks.h"
#import "History.h"
#import "BrowserWindowController.h"
#import "Localized.h"

#define LWWidth 1000.0
#define LWHeight 560.0
#define LWSidebar 200.0
#define LWStrip 44.0
#define LWHistoryLimit 5000
#define LWMoveFixedItems 4   /* Move ▾: title, Up, Down, separator */

@interface NSObject (BHLibraryKeys)
- (void)deleteSelected:(id)sender;
- (void)openSelected:(id)sender;
@end

/* Delete and Return in the tables. */
@interface BHLibraryTable : NSTableView
@end

@implementation BHLibraryTable
- (void)keyDown:(NSEvent *)e
{
    NSString *c = [e charactersIgnoringModifiers];
    unichar k = [c length] ? [c characterAtIndex:0] : 0;
    id d = [self delegate];
    if ((k == NSDeleteCharacter || k == NSBackspaceCharacter || k == NSDeleteFunctionKey)
        && [d respondsToSelector:@selector(deleteSelected:)]) {
        [d deleteSelected:self];
        return;
    }
    if ((k == '\r' || k == NSEnterCharacter) && [d respondsToSelector:@selector(openSelected:)]) {
        [d openSelected:self];
        return;
    }
    [super keyDown:e];
}
@end

@interface BHLibrary : NSObject
{
    NSWindow       *_window;
    BHLibraryTable *_sidebar, *_table;
    NSSearchField  *_search;
    NSTextField    *_empty;
    NSTableColumn  *_timeColumn;
    NSArray        *_collections;   /* {Title, Folder (absent for History), Depth} */
    NSMutableArray *_rows;
    NSMutableArray *_historyButtons, *_bookmarkButtons;
    NSDictionary   *_folder;        /* the folder shown; nil: History */
    NSPopUpButton  *_moveTo;        /* Move To ▾: the folders */
    BOOL            _renaming;
}
+ (BHLibrary *)sharedLibrary;
- (void)showHistory:(BOOL)history;
@end

void BHShowLibrary(BOOL history)
{
    [[BHLibrary sharedLibrary] showHistory:history];
}

@implementation BHLibrary

+ (BHLibrary *)sharedLibrary
{
    static BHLibrary *shared = nil;
    if (!shared)
        shared = [[BHLibrary alloc] init];
    return shared;
}

- (NSButton *)_button:(NSString *)title action:(SEL)a
{
    NSButton *b = SCButton(title, self, a);
    [b setAutoresizingMask:NSViewMinXMargin | NSViewMinYMargin];
    return b;
}

- (NSPopUpButton *)_moveToButton
{
    /* Up, down and into a folder in one pull-down: as separate buttons they
       did not fit beside the search field. */
    _moveTo = [[[NSPopUpButton alloc] initWithFrame:
        NSMakeRect(0, 0, METRICS_BUTTON_MIN_WIDTH, METRICS_TEXT_INPUT_FIELD_HEIGHT)
                                          pullsDown:YES] autorelease];
    [_moveTo addItemWithTitle:LZString(@"Move")];
    [_moveTo addItemWithTitle:LZString(@"Up")];
    [[_moveTo lastItem] setTarget:self];
    [[_moveTo lastItem] setAction:@selector(moveUp:)];
    [_moveTo addItemWithTitle:LZString(@"Down")];
    [[_moveTo lastItem] setTarget:self];
    [[_moveTo lastItem] setAction:@selector(moveDown:)];
    [[_moveTo menu] addItem:[NSMenuItem separatorItem]];
    [_moveTo setAutoresizingMask:NSViewMinXMargin | NSViewMinYMargin];
    return _moveTo;
}

- (NSScrollView *)_scrollFor:(NSTableView *)t frame:(NSRect)f
{
    NSScrollView *s = [[[NSScrollView alloc] initWithFrame:f] autorelease];
    [s setHasVerticalScroller:YES];
    [s setBorderType:NSBezelBorder];
    [s setDocumentView:t];
    return s;
}

- (NSTableColumn *)_column:(NSString *)ident title:(NSString *)title width:(CGFloat)w
{
    NSTableColumn *c = [[[NSTableColumn alloc] initWithIdentifier:ident] autorelease];
    [[c headerCell] setStringValue:title];
    [c setWidth:w];
    [c setEditable:NO];
    return c;
}

- (id)init
{
    NSView *cv;
    NSScrollView *s;
    NSTableColumn *col;
    CGFloat x, minWidth;
    NSArray *all;

    self = [super init];
    if (!self) return nil;
    _rows = [[NSMutableArray alloc] init];

    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, LWWidth, LWHeight)
                                          styleMask:NSTitledWindowMask | NSClosableWindowMask
                                                  | NSMiniaturizableWindowMask | NSResizableWindowMask
                                            backing:NSBackingStoreBuffered
                                              defer:NO];
    [_window setReleasedWhenClosed:NO];
    [_window setDelegate:(id)self];
    [_window setFrameAutosaveName:@"BookmarksAndHistory"];
    cv = [_window contentView];

    /* Sidebar. */
    _sidebar = [[BHLibraryTable alloc] initWithFrame:NSMakeRect(0, 0, LWSidebar - 20, 100)];
    col = [self _column:@"collection" title:@"" width:LWSidebar - 24];
    [_sidebar addTableColumn:col];
    [_sidebar setHeaderView:nil];
    [_sidebar setDataSource:(id)self];
    [_sidebar setDelegate:(id)self];
    [_sidebar setRowHeight:20.0];
    s = [self _scrollFor:_sidebar frame:NSMakeRect(8, 8, LWSidebar - 8, LWHeight - 16)];
    [s setAutoresizingMask:NSViewHeightSizable];
    [cv addSubview:s];

    /* Search and buttons. */
    _search = [[NSSearchField alloc] initWithFrame:
        NSMakeRect(LWSidebar + 8, LWHeight - LWStrip + (LWStrip - METRICS_TEXT_INPUT_FIELD_HEIGHT) / 2,
                   METRICS_TOOLBAR_SEARCH_WIDTH, METRICS_TEXT_INPUT_FIELD_HEIGHT)];
    [_search setAutoresizingMask:NSViewMinYMargin];
    [_search setTarget:self];
    [_search setAction:@selector(searchChanged:)];
    [cv addSubview:_search];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(searchChanged:)
                                                 name:NSControlTextDidChangeNotification object:_search];

    _historyButtons = [[NSMutableArray alloc] initWithObjects:
        [self _button:LZString(@"Delete") action:@selector(deleteSelected:)],
        [self _button:LZString(@"Clear History…") action:@selector(clearHistory:)], nil];
    _bookmarkButtons = [[NSMutableArray alloc] initWithObjects:
        [self _button:LZString(@"New Folder") action:@selector(newFolder:)],
        [self _button:LZString(@"Rename") action:@selector(rename:)],
        [self _moveToButton],
        [self _button:LZString(@"Delete") action:@selector(deleteSelected:)],
        [self _button:LZString(@"Import…") action:@selector(importBookmarks:)], nil];
    /* Right to left from the right edge; the window may not get so narrow
       that the buttons run into the search field. */
    minWidth = 0;
    for (all in [NSArray arrayWithObjects:_historyButtons, _bookmarkButtons, nil]) {
        x = LWWidth - METRICS_CONTENT_SIDE_MARGIN;
        for (NSButton *b in [all reverseObjectEnumerator]) {
            x -= NSWidth([b frame]);
            [b setFrameOrigin:NSMakePoint(x, LWHeight - LWStrip + (LWStrip - NSHeight([b frame])) / 2)];
            x -= METRICS_BUTTON_HORIZ_INTERSPACE;
            [cv addSubview:b];
        }
        minWidth = MAX(minWidth, NSMaxX([_search frame]) + (LWWidth - x));
    }
    [_window setMinSize:NSMakeSize(MAX(minWidth, 640), 320)];

    /* The table. */
    _table = [[BHLibraryTable alloc] initWithFrame:NSMakeRect(0, 0, 600, 100)];
    /* The site's icon, as in its tab, so a site is found by it before reading. */
    col = [self _column:@"icon" title:@"" width:20];
    [col setDataCell:[[[NSImageCell alloc] init] autorelease]];
    [_table addTableColumn:col];
    col = [self _column:@"title" title:LZString(@"Title") width:330];
    [col setEditable:YES];   /* only while renaming: see -tableView:shouldEditTableColumn:row: */
    [_table addTableColumn:col];
    [_table addTableColumn:[self _column:@"address" title:LZString(@"Address") width:300]];
    _timeColumn = [self _column:@"time" title:LZString(@"Visited") width:70];
    [_table addTableColumn:_timeColumn];
    [_table setDataSource:(id)self];
    [_table setDelegate:(id)self];
    [_table setAllowsMultipleSelection:YES];
    [_table setTarget:self];
    [_table setDoubleAction:@selector(openSelected:)];
    [_table setRowHeight:20.0];
    s = [self _scrollFor:_table frame:NSMakeRect(LWSidebar + 8, 8, LWWidth - LWSidebar - 16,
                                                 LWHeight - LWStrip - 8)];
    [s setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [cv addSubview:s];

    _empty = [[NSTextField alloc] initWithFrame:
        NSMakeRect(LWSidebar + 20, LWHeight / 2, LWWidth - LWSidebar - 40, 22)];
    [_empty setEditable:NO]; [_empty setSelectable:NO]; [_empty setBordered:NO];
    [_empty setBezeled:NO]; [_empty setDrawsBackground:NO];
    [_empty setAlignment:NSCenterTextAlignment];
    [_empty setTextColor:[NSColor disabledControlTextColor]];
    [_empty setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin | NSViewMaxYMargin];
    [cv addSubview:_empty];

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(dataChanged:)
                                                 name:BHHistoryDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(dataChanged:)
                                                 name:BHBookmarksDidChangeNotification object:nil];
    return self;
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_window release];
    [_sidebar release]; [_table release]; [_search release]; [_empty release];
    [_collections release]; [_rows release];
    [_historyButtons release]; [_bookmarkButtons release];
    [super dealloc];
}

/* ---- Contents ---- */

- (BOOL)_isHistory { return _folder == nil; }
- (NSString *)_searchText
{
    return [[_search stringValue] stringByTrimmingCharactersInSet:
               [NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

- (void)_reloadCollections
{
    NSMutableArray *a = [NSMutableArray arrayWithObject:
        [NSDictionary dictionaryWithObjectsAndKeys:LZString(@"History"), BHTitle,
                                                   [NSNumber numberWithInt:0], @"Depth", nil]];
    BOOL found = (_folder == nil);
    NSInteger i, row = 0;

    for (NSDictionary *f in [[BHBookmarks sharedBookmarks] allFolders]) {
        NSDictionary *folder = [f objectForKey:@"Folder"];
        [a addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            [folder objectForKey:BHTitle], BHTitle, folder, @"Folder",
            [f objectForKey:@"Depth"], @"Depth", nil]];
        if (folder == _folder) {
            found = YES;
            row = (NSInteger)[a count] - 1;
        }
    }
    if (!found)
        _folder = nil;   /* deleted: back to History */
    [_collections release];
    _collections = [a copy];

    /* Move ▾ lists the same folders, after its title, Up, Down and the
       separator. */
    while ([_moveTo numberOfItems] > LWMoveFixedItems)
        [_moveTo removeItemAtIndex:LWMoveFixedItems];
    for (i = 1; i < (NSInteger)[_collections count]; i++) {
        NSMenuItem *it;
        [_moveTo addItemWithTitle:[NSString stringWithFormat:@"%ld", (long)i]];
        it = (NSMenuItem *)[_moveTo lastItem];
        [it setTitle:[NSString stringWithFormat:LZString(@"Into %@"),
            [[self tableView:_sidebar objectValueForTableColumn:nil row:i]
                stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]]]];
        [it setTag:i];
        [it setTarget:self];
        [it setAction:@selector(moveTo:)];
    }
    [_sidebar reloadData];
    for (i = 0; i < (NSInteger)[_collections count]; i++)
        if (i == row)
            [_sidebar selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)i]
                  byExtendingSelection:NO];
}

static NSString *dayLabel(NSTimeInterval t)
{
    if (t >= BHStartOfDay(0)) return LZString(@"Today");
    if (t >= BHStartOfDay(1)) return LZString(@"Yesterday");
    return [[NSCalendarDate dateWithTimeIntervalSince1970:t]
               descriptionWithCalendarFormat:LZString(@"%A, %e %B %Y")];
}

- (void)reload
{
    NSString *text = [self _searchText];
    BOOL history = [self _isHistory];

    [_rows removeAllObjects];
    if (history) {
        NSString *last = nil;
        for (NSDictionary *e in [[BHHistory sharedHistory] entriesMatching:text limit:LWHistoryLimit]) {
            NSString *day = dayLabel([[e objectForKey:BHEntryTime] doubleValue]);
            if (![day isEqualToString:last]) {
                [_rows addObject:[NSDictionary dictionaryWithObject:day forKey:@"Header"]];
                last = day;
            }
            [_rows addObject:e];
        }
        [_empty setStringValue:[text length] ? LZString(@"No pages in your history match.") : LZString(@"No history")];
    } else if ([text length]) {
        [_rows addObjectsFromArray:[[BHBookmarks sharedBookmarks] bookmarksMatching:text]];
        [_empty setStringValue:LZString(@"No bookmarks match.")];
    } else {
        [_rows addObjectsFromArray:[_folder objectForKey:BHChildren]];
        [_empty setStringValue:LZString(@"No bookmarks in this folder")];
    }
    [_empty setHidden:[_rows count] > 0];
    [_table deselectAll:nil];
    [_table reloadData];

    for (NSButton *b in _historyButtons) [b setHidden:!history];
    for (NSButton *b in _bookmarkButtons) [b setHidden:history];
    [[_timeColumn headerCell] setStringValue:history ? LZString(@"Visited") : @""];
    [[_table headerView] setNeedsDisplay:YES];
    [[_search cell] setPlaceholderString:history ? LZString(@"Search history") : LZString(@"Search bookmarks")];
    [_window setTitle:history ? LZString(@"History") : [NSString stringWithFormat:LZString(@"Bookmarks - %@"),
                                                 [_folder objectForKey:BHTitle]]];
}

- (void)dataChanged:(NSNotification *)n
{
    (void)n;
    if (_renaming || ![_window isVisible])
        return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(_reloadAll) object:nil];
    [self performSelector:@selector(_reloadAll) withObject:nil afterDelay:0];
}

- (void)_reloadAll
{
    [self _reloadCollections];
    [self reload];
}

- (void)showHistory:(BOOL)history
{
    BOOL wasVisible = [_window isVisible];
    _folder = history ? nil : [[BHBookmarks sharedBookmarks] menu];
    [_search setStringValue:@""];
    [self _reloadCollections];
    [self reload];
    if (!wasVisible)
        [_window center];
    [_window makeKeyAndOrderFront:nil];
    [_window makeFirstResponder:_search];
}

- (void)searchChanged:(id)sender
{
    (void)sender;
    [self reload];
}

/* ---- Rows ---- */

- (BOOL)_isHeader:(NSDictionary *)row { return [row objectForKey:@"Header"] != nil; }

- (NSArray *)_selectedRows
{
    NSMutableArray *a = [NSMutableArray array];
    NSIndexSet *set = [_table selectedRowIndexes];
    NSUInteger i = [set firstIndex];
    while (i != NSNotFound) {
        if (i < [_rows count] && ![self _isHeader:[_rows objectAtIndex:i]])
            [a addObject:[_rows objectAtIndex:i]];
        i = [set indexGreaterThanIndex:i];
    }
    return a;
}

- (void)_selectCollection:(NSDictionary *)folder
{
    NSUInteger i;
    for (i = 0; i < [_collections count]; i++)
        if ([[_collections objectAtIndex:i] objectForKey:@"Folder"] == folder) {
            [_sidebar selectRowIndexes:[NSIndexSet indexSetWithIndex:i] byExtendingSelection:NO];
            _folder = folder;
            [_search setStringValue:@""];
            [self reload];
            return;
        }
}

- (void)openSelected:(id)sender
{
    NSArray *sel = [self _selectedRows];
    (void)sender;
    if ([sel count] == 1 && BHIsFolder([sel objectAtIndex:0])) {
        [self _selectCollection:[sel objectAtIndex:0]];
        return;
    }
    for (NSDictionary *r in sel) {
        NSString *u = [r objectForKey:BHURL];   /* BHEntryURL is the same key */
        if (u) {
            BHOpenURL(u);
            break;
        }
    }
}

- (void)deleteSelected:(id)sender
{
    NSArray *sel = [self _selectedRows];
    (void)sender;
    if (![sel count])
        return;
    if ([self _isHistory]) {
        [[BHHistory sharedHistory] removeEntriesWithIDs:[sel valueForKey:BHEntryID]];
    } else {
        for (NSDictionary *r in sel)
            if (BHIsFolder(r) && [[r objectForKey:BHChildren] count]) {
                /* Cancel is the default: Return must not delete bookmarks. */
                if (NSRunAlertPanel(LZString(@"Delete the folder and the bookmarks in it?"),
                                    LZString(@"“%@” has %lu items."), LZString(@"Cancel"), LZString(@"Delete"), nil,
                                    [r objectForKey:BHTitle],
                                    (unsigned long)[[r objectForKey:BHChildren] count])
                    != NSAlertAlternateReturn)
                    return;
                break;
            }
        [[BHBookmarks sharedBookmarks] removeItems:sel];
    }
}

- (void)clearHistory:(id)sender
{
    (void)sender;
    BHRunClearHistoryPanel(_window);
}

- (void)importBookmarks:(id)sender
{
    (void)sender;
    BHRunImportPanel();
}

- (void)_selectItem:(NSDictionary *)item edit:(BOOL)edit
{
    NSUInteger i = [_rows indexOfObjectIdenticalTo:item];
    if (i == NSNotFound)
        return;
    [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:i] byExtendingSelection:NO];
    [_table scrollRowToVisible:(NSInteger)i];
    if (edit) {
        _renaming = YES;
        [_table editColumn:0 row:(NSInteger)i withEvent:nil select:YES];
    }
}

- (void)newFolder:(id)sender
{
    NSMutableDictionary *f;
    (void)sender;
    if (!_folder)
        return;
    [_search setStringValue:@""];
    f = [[BHBookmarks sharedBookmarks] addFolderTitled:LZString(@"Untitled Folder")
                                              toFolder:(NSMutableDictionary *)_folder];
    [self _reloadAll];
    [self _selectItem:f edit:YES];
}

- (void)rename:(id)sender
{
    NSArray *sel = [self _selectedRows];
    (void)sender;
    if ([self _isHistory] || [sel count] != 1) {
        NSBeep();
        return;
    }
    [self _selectItem:[sel objectAtIndex:0] edit:YES];
}

- (void)_move:(NSInteger)by
{
    NSArray *sel = [self _selectedRows];
    NSMutableDictionary *item, *parent;
    NSArray *children;
    NSInteger i;

    if ([self _isHistory] || [[self _searchText] length] || [sel count] != 1) {
        NSBeep();
        return;
    }
    item = [sel objectAtIndex:0];
    parent = [[BHBookmarks sharedBookmarks] parentOfItem:item];
    children = [parent objectForKey:BHChildren];
    i = (NSInteger)[children indexOfObjectIdenticalTo:item] + by;
    if (i < 0 || i >= (NSInteger)[children count]) {
        NSBeep();
        return;
    }
    [[BHBookmarks sharedBookmarks] moveItem:item toFolder:parent
                                    atIndex:(NSUInteger)(by > 0 ? i + 1 : i)];
    [self _reloadAll];
    [self _selectItem:item edit:NO];
}

- (void)moveTo:(id)sender
{
    NSArray *sel = [self _selectedRows];
    NSInteger row = [sender tag];
    NSMutableDictionary *folder;
    if ([self _isHistory] || ![sel count] || row < 1 || row >= (NSInteger)[_collections count]) {
        NSBeep();
        return;
    }
    folder = [[_collections objectAtIndex:(NSUInteger)row] objectForKey:@"Folder"];
    for (NSMutableDictionary *item in sel)
        if (![[BHBookmarks sharedBookmarks] moveItem:item toFolder:folder atIndex:NSNotFound])
            NSBeep();   /* a folder can't go inside itself */
}

- (void)moveUp:(id)sender   { (void)sender; [self _move:-1]; }
- (void)moveDown:(id)sender { (void)sender; [self _move:1]; }

/* ---- NSTableView data source and delegate ---- */

- (NSInteger)numberOfRowsInTableView:(NSTableView *)t
{
    return (NSInteger)(t == _sidebar ? [_collections count] : [_rows count]);
}

- (id)tableView:(NSTableView *)t objectValueForTableColumn:(NSTableColumn *)c row:(NSInteger)row
{
    NSString *ident = [c identifier];
    NSDictionary *r;

    if (t == _sidebar) {
        r = [_collections objectAtIndex:(NSUInteger)row];
        return [[@"" stringByPaddingToLength:(NSUInteger)(3 * [[r objectForKey:@"Depth"] intValue])
                                  withString:@" " startingAtIndex:0]
                   stringByAppendingString:[r objectForKey:BHTitle]];
    }
    r = [_rows objectAtIndex:(NSUInteger)row];
    if ([ident isEqualToString:@"icon"])
        return ([self _isHeader:r] || BHIsFolder(r)) ? nil : SIIconForURL([r objectForKey:BHURL]);
    if ([self _isHeader:r])
        return [ident isEqualToString:@"title"] ? [r objectForKey:@"Header"] : @"";
    if ([ident isEqualToString:@"title"]) {
        NSString *title = [r objectForKey:BHTitle];
        if (BHIsFolder(r))
            return [NSString stringWithFormat:@"%@ ▸", title];
        return [title length] ? title : BHShortURL([r objectForKey:BHURL]);
    }
    if ([ident isEqualToString:@"address"]) {
        if (BHIsFolder(r)) {
            NSUInteger n = [[r objectForKey:BHChildren] count];
            return [NSString stringWithFormat:n == 1 ? LZString(@"Folder, %lu item")
                                                     : LZString(@"Folder, %lu items"), (unsigned long)n];
        }
        return BHShortURL([r objectForKey:BHURL]);
    }
    if ([r objectForKey:BHEntryTime])
        return [[NSCalendarDate dateWithTimeIntervalSince1970:[[r objectForKey:BHEntryTime] doubleValue]]
                   descriptionWithCalendarFormat:@"%H:%M"];
    return @"";
}

- (void)tableView:(NSTableView *)t willDisplayCell:(id)cell
   forTableColumn:(NSTableColumn *)c row:(NSInteger)row
{
    (void)c;
    if (t == _table && row < (NSInteger)[_rows count]
        && [self _isHeader:[_rows objectAtIndex:(NSUInteger)row]])
        [cell setFont:[NSFont boldSystemFontOfSize:12.0]];
    else if (t == _sidebar && [[[_collections objectAtIndex:(NSUInteger)row] objectForKey:@"Depth"] intValue] == 0)
        [cell setFont:[NSFont boldSystemFontOfSize:12.0]];
    else
        [cell setFont:[NSFont systemFontOfSize:12.0]];
}

- (BOOL)tableView:(NSTableView *)t shouldSelectRow:(NSInteger)row
{
    if (t == _table)
        return ![self _isHeader:[_rows objectAtIndex:(NSUInteger)row]];
    return YES;
}

- (void)tableViewSelectionDidChange:(NSNotification *)n
{
    NSInteger row;
    NSDictionary *folder;
    if ([n object] != _sidebar)
        return;
    row = [_sidebar selectedRow];
    if (row < 0 || row >= (NSInteger)[_collections count])
        return;
    folder = [[_collections objectAtIndex:(NSUInteger)row] objectForKey:@"Folder"];
    if (folder == _folder && [_rows count])
        return;
    _folder = folder;
    [_search setStringValue:@""];
    [self reload];
}

- (BOOL)tableView:(NSTableView *)t shouldEditTableColumn:(NSTableColumn *)c row:(NSInteger)row
{
    (void)row;
    return t == _table && _renaming && ![self _isHistory] && [[c identifier] isEqualToString:@"title"];
}

- (void)tableView:(NSTableView *)t setObjectValue:(id)v forTableColumn:(NSTableColumn *)c
              row:(NSInteger)row
{
    NSMutableDictionary *item;
    (void)c;
    _renaming = NO;
    if (t != _table || row >= (NSInteger)[_rows count] || [self _isHistory])
        return;
    item = [_rows objectAtIndex:(NSUInteger)row];
    if (BHIsFolder(item) && [v hasSuffix:@" ▸"])
        v = [v substringToIndex:[v length] - 2];
    [[BHBookmarks sharedBookmarks] setTitle:v ofItem:item];
    [self dataChanged:nil];
}

/* ---- Menu commands while this window is in front ---- */

/* The browser's menu sends its commands to the key window's controller;
   with this window in front, they go to the browser window behind it. */
- (id)forwardingTargetForSelector:(SEL)s
{
    BrowserWindowController *c = BHFrontController();
    return [c respondsToSelector:s] ? c : nil;
}

- (void)closeTab:(id)sender { (void)sender; [_window performClose:nil]; }
- (void)_toBrowser:(SEL)s
{
    BrowserWindowController *c = BHFrontController();
    if (!c) return;
    [[c window] makeKeyAndOrderFront:nil];
    [c performSelector:s withObject:nil];
}
- (void)newTab:(id)sender        { (void)sender; [self _toBrowser:@selector(newTab:)]; }
- (void)focusURLField:(id)sender { (void)sender; [self _toBrowser:@selector(focusURLField:)]; }
- (void)goBack:(id)sender        { (void)sender; [BHFrontController() goBack:nil]; }
- (void)goForward:(id)sender     { (void)sender; [BHFrontController() goForward:nil]; }
- (void)reloadOrStop:(id)sender  { (void)sender; [BHFrontController() reloadOrStop:nil]; }
- (void)addToDock:(id)sender     { (void)sender; [self _toBrowser:@selector(addToDock:)]; }
- (void)openInBrowser:(id)sender { (void)sender; }

@end
