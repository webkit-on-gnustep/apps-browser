/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "FilterListsWindow.h"
#import "ContentBlocking.h"
#import "AppearanceMetrics.h"
#import "SheetControls.h"
#import "Localized.h"

static NSString *const kOn = @"On";
static NSString *const kList = @"Title";
static NSString *const kGroup = @"Group";
static NSString *const kUpdated = @"Updated";

@interface CBFilterListsWindow : NSObject
{
    NSWindow *_window;
    NSTableView *_table;
    NSTextField *_status;
    NSButton *_update;
    NSButton *_remove;
    NSArray *_lists;
    NSPanel *_addSheet;
    NSTextField *_addField;
}
- (void)show;
@end

static NSTextField *label(NSRect frame, NSString *text)
{
    NSTextField *l = [[[NSTextField alloc] initWithFrame:frame] autorelease];

    [l setEditable:NO];
    [l setSelectable:NO];
    [l setBezeled:NO];
    [l setBordered:NO];
    [l setDrawsBackground:NO];
    [l setStringValue:text];
    return l;
}

@implementation CBFilterListsWindow

- (NSButton *)_button:(NSString *)title action:(SEL)action x:(CGFloat)x
{
    NSButton *b = SCButton(title, self, action);

    [b setFrameOrigin:NSMakePoint(x, METRICS_CONTENT_BOTTOM_MARGIN)];
    [b setAutoresizingMask:NSViewMaxXMargin | NSViewMaxYMargin];
    [[_window contentView] addSubview:b];
    return b;
}

- (NSButton *)_square:(NSString *)title action:(SEL)action x:(CGFloat)x y:(CGFloat)y
{
    NSButton *b = [[[NSButton alloc] initWithFrame:NSMakeRect(x, y, 28, METRICS_BUTTON_HEIGHT)]
                      autorelease];

    [b setTitle:title];
    [b setBezelStyle:NSRegularSquareBezelStyle];
    [b setTarget:self];
    [b setAction:action];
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
    [_table addTableColumn:c];
    return c;
}

- (id)init
{
    CGFloat w = 600.0, h = 460.0, m = METRICS_CONTENT_SIDE_MARGIN, inner = w - 2 * m;
    CGFloat y, top;
    NSScrollView *scroll;
    NSTableColumn *on;
    NSButtonCell *box;
    NSButton *add;
    NSTextField *intro;

    if (!(self = [super init])) {
        return nil;
    }
    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, w, h)
                                          styleMask:NSTitledWindowMask | NSClosableWindowMask
                                                  | NSMiniaturizableWindowMask | NSResizableWindowMask
                                            backing:NSBackingStoreBuffered defer:YES];
    [_window setTitle:LZString(@"Filter Lists")];
    [_window setReleasedWhenClosed:NO];
    [_window setMinSize:NSMakeSize(w, 300)];

    /* The window's row: what is in force, and updating it, at the right. */
    _update = [self _button:LZString(@"Update Now") action:@selector(updateNow:) x:0];
    [_update setFrameOrigin:NSMakePoint(w - m - NSWidth([_update frame]), METRICS_CONTENT_BOTTOM_MARGIN)];
    [_update setAutoresizingMask:NSViewMinXMargin | NSViewMaxYMargin];
    _status = [label(NSMakeRect(m, METRICS_CONTENT_BOTTOM_MARGIN + 1,
                                NSMinX([_update frame]) - METRICS_BUTTON_HORIZ_INTERSPACE - m, 18), @"")
                  retain];
    [_status setAutoresizingMask:NSViewWidthSizable | NSViewMaxYMargin];
    [[_window contentView] addSubview:_status];

    /* Lists of one's own are added and removed with + and - right under
       the list; the second overlaps the first by its outline, so the two
       outlines make one line. */
    y = METRICS_CONTENT_BOTTOM_MARGIN + METRICS_BUTTON_HEIGHT + METRICS_BUTTON_VERT_INTERSPACE;
    add = [self _square:@"+" action:@selector(addList:) x:m y:y];
    [add setToolTip:LZString(@"Add a filter list by its address")];
    _remove = [self _square:@"-" action:@selector(removeList:) x:NSMaxX([add frame]) - 1 y:y];
    [_remove setToolTip:LZString(@"Remove the chosen list of your own")];
    [_remove setEnabled:NO];
    y += METRICS_BUTTON_HEIGHT;

    top = h - METRICS_CONTENT_TOP_MARGIN - 18;
    intro = label(NSMakeRect(m, top, inner, 18),
                  LZString(@"Ads, trackers and malware are blocked with these lists, as in uBlock Origin:"));
    [intro setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
    [[_window contentView] addSubview:intro];

    top -= METRICS_SPACE_8;
    scroll = [[[NSScrollView alloc] initWithFrame:NSMakeRect(m, y, inner, top - y)] autorelease];
    [scroll setHasVerticalScroller:YES];
    [scroll setBorderType:NSBezelBorder];
    [scroll setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    _table = [[NSTableView alloc] initWithFrame:[[scroll contentView] bounds]];
    on = [self _column:kOn title:LZString(@"On") width:36];
    box = [[[NSButtonCell alloc] init] autorelease];
    [box setButtonType:NSSwitchButton];
    [box setTitle:@""];
    [on setDataCell:box];
    [on setEditable:YES];
    [self _column:kList title:LZString(@"List") width:inner - 36 - 110 - 140 - 30];
    [self _column:kGroup title:LZString(@"Kind") width:110];
    [self _column:kUpdated title:LZString(@"Updated") width:140];
    [_table setDataSource:(id)self];
    [_table setDelegate:(id)self];
    [_table setAllowsEmptySelection:YES];
    [scroll setDocumentView:_table];
    [[_window contentView] addSubview:scroll];
    [_window center];

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(statusChanged:)
                                                 name:CBStatusDidChangeNotification object:nil];
    return self;
}

- (void)reload
{
    ASSIGN(_lists, CBFilterLists());
    [_table reloadData];
    [_status setStringValue:CBStatus()];
    [_update setEnabled:!CBIsUpdating()];
    [self tableViewSelectionDidChange:nil];
}

- (void)statusChanged:(NSNotification *)n
{
    (void)n;
    [self reload];
}

- (void)show
{
    [self reload];
    [_window makeKeyAndOrderFront:nil];
}

- (void)updateNow:(id)sender
{
    (void)sender;
    CBUpdateNow();
}

- (NSDictionary *)_selectedList
{
    NSInteger row = [_table selectedRow];

    return (row >= 0 && row < (NSInteger)[_lists count]) ? [_lists objectAtIndex:row] : nil;
}

- (void)removeList:(id)sender
{
    NSDictionary *list = [self _selectedList];

    (void)sender;
    if ([[list objectForKey:@"Custom"] boolValue]) {
        CBRemoveCustomList([list objectForKey:@"Identifier"]);
    }
}

- (void)addList:(id)sender
{
    CGFloat w = 420.0, m = METRICS_CONTENT_SIDE_MARGIN, inner = w - 2 * m;
    CGFloat h, y;
    NSTextField *prompt;
    NSButton *ok, *cancel;

    (void)sender;
    if (!_addSheet) {
        prompt = SCLabel(LZString(@"Address of a filter list in uBlock Origin's or a hosts file's format:"),
                         inner, METRICS_FONT_SYSTEM_REGULAR_13);
        h = METRICS_CONTENT_TOP_MARGIN + NSHeight([prompt frame]) + METRICS_BUTTON_VERT_INTERSPACE
            + METRICS_TEXT_INPUT_FIELD_HEIGHT + METRICS_CONTENT_BOTTOM_MARGIN + METRICS_BUTTON_HEIGHT
            + METRICS_BUTTON_VERT_INTERSPACE * 2;
        _addSheet = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, w, h)
                                               styleMask:NSTitledWindowMask
                                                 backing:NSBackingStoreBuffered defer:YES];
        y = h - METRICS_CONTENT_TOP_MARGIN - NSHeight([prompt frame]);
        [prompt setFrameOrigin:NSMakePoint(m, y)];
        [[_addSheet contentView] addSubview:prompt];
        y -= METRICS_BUTTON_VERT_INTERSPACE + METRICS_TEXT_INPUT_FIELD_HEIGHT;
        _addField = [[NSTextField alloc] initWithFrame:
            NSMakeRect(m, y, inner, METRICS_TEXT_INPUT_FIELD_HEIGHT)];
        [[_addField cell] setPlaceholderString:@"https://"];
        [[_addSheet contentView] addSubview:_addField];
        ok = SCButton(LZString(@"Add"), self, @selector(addSheetDone:));
        [ok setTag:NSOKButton];
        [ok setKeyEquivalent:@"\r"];
        [ok setFrameOrigin:NSMakePoint(w - m - NSWidth([ok frame]), METRICS_CONTENT_BOTTOM_MARGIN)];
        [[_addSheet contentView] addSubview:ok];
        cancel = SCButton(LZString(@"Cancel"), self, @selector(addSheetDone:));
        [cancel setTag:NSCancelButton];
        [cancel setKeyEquivalent:@"\e"];
        [cancel setFrameOrigin:NSMakePoint(NSMinX([ok frame]) - METRICS_BUTTON_HORIZ_INTERSPACE
                                           - NSWidth([cancel frame]), METRICS_CONTENT_BOTTOM_MARGIN)];
        [[_addSheet contentView] addSubview:cancel];
    }
    [_addField setStringValue:@""];
    [NSApp beginSheet:_addSheet modalForWindow:_window modalDelegate:nil
       didEndSelector:NULL contextInfo:NULL];
    [_addSheet makeFirstResponder:_addField];
}

- (void)addSheetDone:(id)sender
{
    if ([sender tag] == NSOKButton) {
        NSString *url = [[_addField stringValue] stringByTrimmingCharactersInSet:
                            [NSCharacterSet whitespaceCharacterSet]];
        if (!CBAddCustomList(url)) {
            NSBeep();
            return;
        }
    }
    [NSApp endSheet:_addSheet];
    [_addSheet orderOut:nil];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)table
{
    (void)table;
    return [_lists count];
}

- (id)tableView:(NSTableView *)table objectValueForTableColumn:(NSTableColumn *)column
            row:(NSInteger)row
{
    NSDictionary *list = [_lists objectAtIndex:row];
    NSString *identifier = [column identifier];

    (void)table;
    if ([identifier isEqualToString:kUpdated]) {
        NSDate *updated = [list objectForKey:kUpdated];

        if ([list objectForKey:@"Error"]) {
            return [list objectForKey:@"Error"];
        }
        if (!updated) {
            return [[list objectForKey:kOn] boolValue] ? LZString(@"Not yet") : @"";
        }
        return [updated descriptionWithCalendarFormat:@"%Y-%m-%d %H:%M" timeZone:nil locale:nil];
    }
    /* The groups of Resources/FilterLists.plist, and Custom. */
    if ([identifier isEqualToString:kGroup]) {
        return LZString([list objectForKey:kGroup]);
    }
    return [list objectForKey:identifier];
}

- (void)tableView:(NSTableView *)table setObjectValue:(id)value
   forTableColumn:(NSTableColumn *)column row:(NSInteger)row
{
    (void)table;
    if ([[column identifier] isEqualToString:kOn]) {
        CBSetListOn([[_lists objectAtIndex:row] objectForKey:@"Identifier"], [value boolValue]);
    }
}

- (void)tableViewSelectionDidChange:(NSNotification *)n
{
    (void)n;
    [_remove setEnabled:[[[self _selectedList] objectForKey:@"Custom"] boolValue]];
}

@end

void CBShowFilterLists(void)
{
    static CBFilterListsWindow *window;

    if (!window) {
        window = [CBFilterListsWindow new];
    }
    [window show];
}
