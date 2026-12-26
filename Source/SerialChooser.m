/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The tab's side of Web Serial (WebSerial.h): the sheet where the user
 * picks the port a site may use, and the question whether Browser may open
 * a port the user's account may not. */
#import "WebSerial.h"
#import "BrowserTab.h"
#import "BrowserWindowController.h"
#import "SheetControls.h"
#import "AppearanceMetrics.h"
#import "Localized.h"

/* ---- a sheet with a Cancel and a default button ---- */

@interface SCSheet : NSPanel
{
@public
    NSButton *ok;
    BOOL accepted;
    void (^ended)(SCSheet *sheet);
}
- (id)initWithWidth:(CGFloat)w height:(CGFloat)h okTitle:(NSString *)okTitle;
/* y of the buttons' top edge: content goes above it. */
- (CGFloat)buttonsTop;
- (void)beginOn:(NSWindow *)window ended:(void (^)(SCSheet *sheet))block;
@end

@implementation SCSheet

- (id)initWithWidth:(CGFloat)w height:(CGFloat)h okTitle:(NSString *)okTitle
{
    NSButton *cancel;
    CGFloat m = METRICS_CONTENT_SIDE_MARGIN;

    self = [super initWithContentRect:NSMakeRect(0, 0, w, h) styleMask:NSTitledWindowMask
                              backing:NSBackingStoreBuffered defer:YES];
    if (!self) {
        return nil;
    }
    [self setReleasedWhenClosed:NO];
    ok = [SCButton(okTitle, self, @selector(accept:)) retain];
    cancel = SCButton(LZString(@"Cancel"), self, @selector(cancel:));
    [ok setKeyEquivalent:@"\r"];
    [cancel setKeyEquivalent:@"\e"];
    [ok setFrameOrigin:NSMakePoint(w - m - NSWidth([ok frame]), METRICS_CONTENT_BOTTOM_MARGIN)];
    [cancel setFrameOrigin:NSMakePoint(NSMinX([ok frame]) - METRICS_BUTTON_HORIZ_INTERSPACE
                                           - NSWidth([cancel frame]), METRICS_CONTENT_BOTTOM_MARGIN)];
    [[self contentView] addSubview:ok];
    [[self contentView] addSubview:cancel];
    return self;
}

- (void)dealloc
{
    [ok release];
    if (ended) {
        Block_release(ended);
    }
    [super dealloc];
}

- (CGFloat)buttonsTop
{
    return METRICS_CONTENT_BOTTOM_MARGIN + METRICS_BUTTON_HEIGHT;
}

- (void)beginOn:(NSWindow *)window ended:(void (^)(SCSheet *sheet))block
{
    ended = Block_copy(block);
    [self retain];   /* until it ends */
    [NSApp beginSheet:self modalForWindow:window modalDelegate:self
       didEndSelector:@selector(sheetDidEnd:returnCode:contextInfo:) contextInfo:NULL];
}

- (void)sheetDidEnd:(NSWindow *)sheet returnCode:(NSInteger)code contextInfo:(void *)info
{
    (void)sheet;
    (void)code;
    (void)info;
    [self orderOut:nil];
    ended(self);
    [self autorelease];
}

- (void)accept:(id)sender
{
    (void)sender;
    accepted = YES;
    [NSApp endSheet:self];
}

- (void)cancel:(id)sender
{
    (void)sender;
    [NSApp endSheet:self];
}

@end

/* ---- the port chooser ---- */

@interface SCPortChooser : SCSheet <NSTableViewDataSource, NSTableViewDelegate>
{
@public
    NSArray *ports;
    NSTableView *table;
}
- (id)initWithSite:(NSString *)site ports:(NSArray *)ports;
- (NSDictionary *)chosen;
@end

@implementation SCPortChooser

- (id)initWithSite:(NSString *)site ports:(NSArray *)list
{
    CGFloat w = METRICS_ALERT_MIN_WIDTH, m = METRICS_CONTENT_SIDE_MARGIN, inner = w - 2 * m, listH = 140.0;
    NSTextField *question = SCLabel([NSString stringWithFormat:
        LZString(@"“%@” wants to connect to a serial port."), site], inner, METRICS_FONT_SYSTEM_BOLD_13);
    NSTextField *empty = [list count] ? nil
        : SCLabel(LZString(@"No compatible devices found."), inner, METRICS_FONT_SYSTEM_REGULAR_13);
    CGFloat h = METRICS_CONTENT_TOP_MARGIN + NSHeight([question frame]) + METRICS_SPACE_8 + listH
              + METRICS_BUTTON_VERT_INTERSPACE + METRICS_BUTTON_HEIGHT + METRICS_CONTENT_BOTTOM_MARGIN;
    NSScrollView *scroll;
    NSTableColumn *column;
    CGFloat y;

    if (!(self = [super initWithWidth:w height:h okTitle:LZString(@"Connect")])) {
        return nil;
    }
    [self setTitle:LZString(@"Serial Port")];
    ports = [list copy];
    y = h - METRICS_CONTENT_TOP_MARGIN - NSHeight([question frame]);
    [question setFrameOrigin:NSMakePoint(m, y)];
    [[self contentView] addSubview:question];
    y -= METRICS_SPACE_8 + listH;

    scroll = [[[NSScrollView alloc] initWithFrame:NSMakeRect(m, y, inner, listH)] autorelease];
    [scroll setHasVerticalScroller:YES];
    [scroll setBorderType:NSBezelBorder];
    table = [[NSTableView alloc] initWithFrame:[[scroll contentView] bounds]];
    column = [[[NSTableColumn alloc] initWithIdentifier:@"name"] autorelease];
    [column setWidth:[scroll contentSize].width];
    [column setEditable:NO];
    [table addTableColumn:column];
    [table setHeaderView:nil];
    [table setAllowsEmptySelection:YES];
    [table setDataSource:self];
    [table setDelegate:self];
    [table setDoubleAction:@selector(accept:)];
    [table setTarget:self];
    [scroll setDocumentView:table];
    [[self contentView] addSubview:scroll];
    if (empty) {
        [empty setFrameOrigin:NSMakePoint(m + METRICS_SPACE_8,
                                          y + listH - METRICS_SPACE_8 - NSHeight([empty frame]))];
        [empty setTextColor:[NSColor disabledControlTextColor]];
        [[self contentView] addSubview:empty];
    }
    [table deselectAll:nil];
    [ok setEnabled:NO];
    return self;
}

- (void)dealloc
{
    [table setDataSource:nil];
    [table setDelegate:nil];
    [table release];
    [ports release];
    [super dealloc];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView
{
    (void)tableView;
    return (NSInteger)[ports count];
}

- (id)tableView:(NSTableView *)tableView objectValueForTableColumn:(NSTableColumn *)column
            row:(NSInteger)row
{
    (void)tableView;
    (void)column;
    return [[ports objectAtIndex:(NSUInteger)row] objectForKey:@"name"];
}

- (void)tableViewSelectionDidChange:(NSNotification *)note
{
    (void)note;
    [ok setEnabled:[table selectedRow] >= 0];
}

- (void)accept:(id)sender
{
    /* A double click on no row picks nothing. */
    if ([table selectedRow] < 0) {
        return;
    }
    [super accept:sender];
}

- (NSDictionary *)chosen
{
    NSInteger row = [table selectedRow];

    return accepted && row >= 0 ? [ports objectAtIndex:(NSUInteger)row] : nil;
}

@end

/* ---- opening a port with the password ---- */

@interface SCAccessQuestion : SCSheet
{
@public
    NSButton *addToGroup;
}
- (id)initWithPort:(NSString *)name group:(NSString *)group;
@end

@implementation SCAccessQuestion

- (id)initWithPort:(NSString *)name group:(NSString *)group
{
    CGFloat w = METRICS_ALERT_MIN_WIDTH, m = METRICS_CONTENT_SIDE_MARGIN, inner = w - 2 * m;
    NSTextField *question = SCLabel(LZString(@"Browser needs permission to use serial ports."), inner,
                                    METRICS_FONT_SYSTEM_BOLD_13);
    NSTextField *detail = SCLabel([NSString stringWithFormat:
        LZString(@"Your account may not use “%@”. Allow Browser to give you access to it? "
                 @"You will be asked for your password."), name], inner, METRICS_FONT_SYSTEM_REGULAR_13);
    /* The check box says what it does in a few words; what it changes on
       the system goes under it, where it can wrap. */
    NSTextField *groupNote = SCLabel([NSString stringWithFormat:
        LZString(@"Adds your account to the “%@” group, so serial ports open without asking "
                 @"from your next login on."), group], inner - 20, METRICS_FONT_SYSTEM_REGULAR_11);
    CGFloat h = METRICS_CONTENT_TOP_MARGIN + NSHeight([question frame]) + METRICS_SPACE_8
              + NSHeight([detail frame]) + METRICS_BUTTON_VERT_INTERSPACE
              + METRICS_RADIO_BUTTON_SIZE + NSHeight([groupNote frame])
              + METRICS_BUTTON_VERT_INTERSPACE
              + METRICS_BUTTON_HEIGHT + METRICS_CONTENT_BOTTOM_MARGIN;
    CGFloat y;

    if (!(self = [super initWithWidth:w height:h okTitle:LZString(@"Allow")])) {
        return nil;
    }
    [self setTitle:LZString(@"Serial Port")];
    y = h - METRICS_CONTENT_TOP_MARGIN - NSHeight([question frame]);
    [question setFrameOrigin:NSMakePoint(m, y)];
    [[self contentView] addSubview:question];
    y -= METRICS_SPACE_8 + NSHeight([detail frame]);
    [detail setFrameOrigin:NSMakePoint(m, y)];
    [[self contentView] addSubview:detail];
    y -= METRICS_BUTTON_VERT_INTERSPACE + METRICS_RADIO_BUTTON_SIZE;
    addToGroup = [SCCheckbox(LZString(@"Also allow this from now on"), nil, NULL, inner) retain];
    [addToGroup setFrameOrigin:NSMakePoint(m, y)];
    /* Changing the account is more than the page asked for: only when the
       user says so. */
    [addToGroup setState:NSOffState];
    [[self contentView] addSubview:addToGroup];
    y -= NSHeight([groupNote frame]);
    [groupNote setFrameOrigin:NSMakePoint(m + 20, y)];
    [groupNote setTextColor:[NSColor disabledControlTextColor]];
    [[self contentView] addSubview:groupNote];
    return self;
}

- (void)dealloc
{
    [addToGroup release];
    [super dealloc];
}

@end

/* ---- the tab ---- */

@implementation BrowserTab (WebSerial)

/* A sheet for a tab in the background, or over another sheet, would be
 * about a page the user is not looking at. */
- (NSWindow *)_serialSheetWindow
{
    NSWindow *window = [_controller window];

    if ([[_item tabView] selectedTabViewItem] != _item || [window attachedSheet]) {
        return nil;
    }
    return window;
}

- (void)webView:(WebView *)view chooseSerialPortForSite:(NSString *)site
      fromPorts:(NSArray *)ports answer:(void (^)(NSDictionary *port))answer
{
    NSWindow *window = [self _serialSheetWindow];
    SCPortChooser *chooser;
    void (^reply)(NSDictionary *) = [[answer copy] autorelease];

    (void)view;
    if (!window) {
        reply(nil);
        return;
    }
    chooser = [[[SCPortChooser alloc] initWithSite:site ports:ports] autorelease];
    [chooser beginOn:window ended:^(SCSheet *sheet) {
        reply([(SCPortChooser *)sheet chosen]);
    }];
}

- (void)webView:(WebView *)view askToOpenSerialPort:(NSString *)name group:(NSString *)group
         answer:(void (^)(BOOL allowed, BOOL addToGroup))answer
{
    NSWindow *window = [self _serialSheetWindow];
    SCAccessQuestion *question;
    void (^reply)(BOOL, BOOL) = [[answer copy] autorelease];

    (void)view;
    if (!window) {
        reply(NO, NO);
        return;
    }
    question = [[[SCAccessQuestion alloc] initWithPort:name group:group] autorelease];
    [question beginOn:window ended:^(SCSheet *sheet) {
        SCAccessQuestion *q = (SCAccessQuestion *)sheet;
        reply(q->accepted, q->accepted && [q->addToGroup state] == NSOnState);
    }];
}

- (void)webView:(WebView *)view reportSerialProblem:(NSString *)problem
{
    NSAlert *alert = [[[NSAlert alloc] init] autorelease];

    (void)view;
    [alert setMessageText:LZString(@"Serial port access")];
    [alert setInformativeText:problem];
    [alert addButtonWithTitle:@"OK"];
    [alert runModal];
}

@end
