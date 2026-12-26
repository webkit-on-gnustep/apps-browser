/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "Preferences.h"
#import "SearchEngines.h"
#import "Session.h"
#import "Privacy.h"
#import "ContentBlocking.h"
#import "FilterListsWindow.h"
#import "SponsorSkip.h"
#import "WebsitesWindow.h"
#import "BrowserWindowController.h"
#import "BrowserFeatures.h"
#import "BrowserTab.h"
#import "AppearanceMetrics.h"
#import "SheetControls.h"
#import "DefaultBrowser.h"
#import "Localized.h"
#import <WebKit/WebKit.h>

static const CGFloat kWidth = 500.0;          /* METRICS: the narrowest window */
static const CGFloat kLabelWidth = 110.0;
static const CGFloat kRowGap = 8.0;
/* Controls keep this far from the edges of a tab's pane. */
static const CGFloat kPaneInset = 16.0;

@interface BPPreferences : NSObject
{
    NSPanel *_panel;
    NSTextField *_homepage;
    NSPopUpButton *_engine;
    NSButton *_restore;
    NSButton *_makeDefault;
    NSTextField *_isDefault;
    NSButton *_tracking;
    NSButton *_autoplay;
    NSButton *_codes;
    NSButton *_blocking;
    NSButton *_thirdPartyCookies;
    NSButton *_doNotTrack;
    NSButton *_skipSegments;
    NSView *_pane;   /* the tab being filled */
    CGFloat _y;      /* the top of the next row, from the pane's bottom */
}
@end

@implementation BPPreferences

- (NSTextField *)_label:(NSString *)text
{
    NSTextField *l = [[[NSTextField alloc] initWithFrame:
        NSMakeRect(kPaneInset, _y - METRICS_TEXT_INPUT_FIELD_HEIGHT,
                   kLabelWidth, METRICS_TEXT_INPUT_FIELD_HEIGHT - 3)] autorelease];

    [l setStringValue:text];
    [l setAlignment:NSRightTextAlignment];
    [l setEditable:NO];
    [l setSelectable:NO];
    [l setBordered:NO];
    [l setBezeled:NO];
    [l setDrawsBackground:NO];
    [_pane addSubview:l];
    return l;
}

/* Where a row's control goes, right of its label. */
- (NSRect)_controlFrameWithHeight:(CGFloat)h width:(CGFloat)w
{
    CGFloat x = kPaneInset + kLabelWidth + kRowGap;

    if (w <= 0) {
        w = NSWidth([_pane frame]) - kPaneInset - x;
    }
    return NSMakeRect(x, _y - h, w, h);
}

/* A check box on a METRICS_RADIO_BUTTON_LINE_SPACING row: centered in it,
   so its title lines up with a label of the row's first line. */
- (NSButton *)_checkbox:(NSString *)title action:(SEL)action
{
    NSRect f = [self _controlFrameWithHeight:METRICS_RADIO_BUTTON_LINE_SPACING width:0];
    NSButton *b = [SCCheckbox(title, self, action, NSWidth(f)) retain];

    [b setFrameOrigin:NSMakePoint(NSMinX(f), NSMinY(f)
        + (METRICS_RADIO_BUTTON_LINE_SPACING - METRICS_RADIO_BUTTON_SIZE) / 2)];
    [_pane addSubview:b];
    return b;
}

- (NSButton *)_button:(NSString *)title action:(SEL)action
{
    NSRect f = [self _controlFrameWithHeight:METRICS_BUTTON_HEIGHT width:0];
    NSButton *b = SCButton(title, self, action);

    [b setFrameOrigin:f.origin];
    [_pane addSubview:b];
    return b;
}

/* A tab whose view takes the tab view's content area, origin included
 * (the tab view puts only the chosen tab's view in place itself). */
- (NSView *)_tab:(NSString *)label in:(NSTabView *)tabs
{
    NSTabViewItem *item = [[[NSTabViewItem alloc] initWithIdentifier:label] autorelease];
    NSView *view = [[[NSView alloc] initWithFrame:[tabs contentRect]] autorelease];

    [item setLabel:label];
    [item setView:view];
    [tabs addTabViewItem:item];
    _pane = view;
    _y = NSHeight([view frame]) - kPaneInset;
    return view;
}

- (id)init
{
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    /* Tall enough for the fullest tab, General: a field with a button
       under it, a pop-up, a check box and the default browser row, inside
       the pane's insets. */
    const CGFloat paneHeight = kPaneInset + METRICS_TEXT_INPUT_FIELD_HEIGHT + kRowGap
                               + METRICS_BUTTON_HEIGHT + METRICS_SPACE_16
                               + METRICS_TEXT_INPUT_FIELD_HEIGHT + METRICS_SPACE_16
                               + METRICS_RADIO_BUTTON_LINE_SPACING + METRICS_SPACE_16
                               + METRICS_BUTTON_HEIGHT + kPaneInset;
    NSRect content = NSMakeRect(0, 0, kWidth, 400);
    NSTabView *tabs;
    CGFloat spare;

    if (!(self = [super init])) {
        return nil;
    }
    _panel = [[NSPanel alloc] initWithContentRect:content
                                        styleMask:NSTitledWindowMask | NSClosableWindowMask
                                          backing:NSBackingStoreBuffered
                                            defer:YES];
    [_panel setTitle:LZString(@"Preferences")];
    /* Stays up while the user goes to a browser window to find a page for
       Set to Current Page. */
    [_panel setHidesOnDeactivate:NO];
    [_panel setReleasedWhenClosed:NO];
    [_panel setDelegate:(id)self];

    /* The tab view fills the content area inside the window margins; its
       height is set from the panes' once the theme's tab strip is known. */
    tabs = [[[NSTabView alloc] initWithFrame:
        NSMakeRect(METRICS_CONTENT_SIDE_MARGIN, METRICS_CONTENT_BOTTOM_MARGIN,
                   kWidth - 2 * METRICS_CONTENT_SIDE_MARGIN,
                   NSHeight(content) - METRICS_CONTENT_TOP_MARGIN - METRICS_CONTENT_BOTTOM_MARGIN)]
        autorelease];
    spare = NSHeight([tabs contentRect]) - paneHeight;
    [_panel setContentSize:NSMakeSize(kWidth, NSHeight(content) - spare)];
    [tabs setFrameSize:NSMakeSize(NSWidth([tabs frame]), NSHeight([tabs frame]) - spare)];
    [[_panel contentView] addSubview:tabs];

    [self _tab:LZString(@"General") in:tabs];
    [self _label:LZString(@"Homepage:")];
    _homepage = [[NSTextField alloc] initWithFrame:
        [self _controlFrameWithHeight:METRICS_TEXT_INPUT_FIELD_HEIGHT width:0]];
    [_homepage setStringValue:[ud stringForKey:@"Homepage"]];
    [_homepage setTarget:self];
    [_homepage setAction:@selector(homepageChanged:)];
    [_homepage setDelegate:(id)self];
    [_pane addSubview:_homepage];
    _y -= METRICS_TEXT_INPUT_FIELD_HEIGHT + kRowGap;
    [self _button:LZString(@"Set to Current Page") action:@selector(useCurrentPage:)];
    _y -= METRICS_BUTTON_HEIGHT + METRICS_SPACE_16;
    [self _label:LZString(@"Search engine:")];
    _engine = [[NSPopUpButton alloc] initWithFrame:
        [self _controlFrameWithHeight:METRICS_TEXT_INPUT_FIELD_HEIGHT width:180] pullsDown:NO];
    [_engine addItemsWithTitles:SEEngineNames()];
    [_engine selectItemWithTitle:SECurrentEngineName()];
    [_engine setTarget:self];
    [_engine setAction:@selector(engineChosen:)];
    [_pane addSubview:_engine];
    _y -= METRICS_TEXT_INPUT_FIELD_HEIGHT + METRICS_SPACE_16;
    [self _label:LZString(@"At launch:")];
    _restore = [self _checkbox:LZString(@"Reopen windows and tabs from last time")
                        action:@selector(restoreChanged:)];
    _y -= METRICS_RADIO_BUTTON_LINE_SPACING + METRICS_SPACE_16;
    [self _label:LZString(@"Default browser:")];
    /* One or the other shows, in the same place: the button while some
       other application opens web links. */
    _makeDefault = [[self _button:LZString(@"Make Browser the Default") action:@selector(makeDefault:)] retain];
    _isDefault = [[self _label:LZString(@"Browser opens web links and pages.")] retain];
    [_isDefault setFrame:[self _controlFrameWithHeight:METRICS_TEXT_INPUT_FIELD_HEIGHT width:0]];
    [_isDefault setAlignment:NSLeftTextAlignment];

    [self _tab:LZString(@"Privacy") in:tabs];
    [self _label:LZString(@"Privacy:")];
    _tracking = [self _checkbox:LZString(@"Prevent cross-site tracking") action:@selector(trackingChanged:)];
    _y -= METRICS_RADIO_BUTTON_LINE_SPACING;
    _thirdPartyCookies = [self _checkbox:LZString(@"Block cookies from other sites")
                                  action:@selector(thirdPartyCookiesChanged:)];
    _y -= METRICS_RADIO_BUTTON_LINE_SPACING;
    _doNotTrack = [self _checkbox:LZString(@"Ask websites not to track me") action:@selector(doNotTrackChanged:)];
    _y -= METRICS_RADIO_BUTTON_LINE_SPACING;
    _codes = [self _checkbox:LZString(@"Remove tracking codes from addresses") action:@selector(codesChanged:)];
    _y -= METRICS_RADIO_BUTTON_LINE_SPACING;
    _autoplay = [self _checkbox:LZString(@"Keep videos quiet until I play them") action:@selector(autoplayChanged:)];
    _y -= METRICS_RADIO_BUTTON_LINE_SPACING + kRowGap;
    [self _button:LZString(@"Cookies and Website Data…") action:@selector(manageWebsites:)];

    [self _tab:LZString(@"Content") in:tabs];
    [self _label:LZString(@"Ads:")];
    _blocking = [self _checkbox:LZString(@"Block ads, trackers and malware") action:@selector(blockingChanged:)];
    _y -= METRICS_RADIO_BUTTON_LINE_SPACING + kRowGap;
    [self _button:LZString(@"Filter Lists…") action:@selector(showFilterLists:)];
    _y -= METRICS_BUTTON_HEIGHT + METRICS_SPACE_16;
    [self _label:LZString(@"Videos:")];
    _skipSegments = [self _checkbox:LZString(@"Skip sponsors in YouTube videos")
                             action:@selector(skipSegmentsChanged:)];
    _y -= METRICS_RADIO_BUTTON_LINE_SPACING + kRowGap;
    [self _button:LZString(@"Choose What to Skip…") action:@selector(chooseSegments:)];

    [tabs selectTabViewItemAtIndex:0];
    [_panel center];
    return self;
}

/* Asked of a window's delegate while the menus are brought up to date. */
- (NSWindow *)window
{
    return _panel;
}

- (void)show
{
    [_homepage setStringValue:[[NSUserDefaults standardUserDefaults] stringForKey:@"Homepage"]];
    [_engine selectItemWithTitle:SECurrentEngineName()];
    [_restore setState:BSRestoresSession() ? NSOnState : NSOffState];
    [self _showDefaultBrowser];
    [_tracking setState:PRPreventsCrossSiteTracking() ? NSOnState : NSOffState];
    [_thirdPartyCookies setState:PRBlocksThirdPartyCookies() ? NSOnState : NSOffState];
    [_doNotTrack setState:PRSendsDoNotTrack() ? NSOnState : NSOffState];
    [_autoplay setState:PRKeepsAutoplayQuiet() ? NSOnState : NSOffState];
    [_codes setState:PRRemovesTrackingCodes() ? NSOnState : NSOffState];
    [_blocking setState:CBBlocksContent() ? NSOnState : NSOffState];
    [_skipSegments setState:SSSkipsSegments() ? NSOnState : NSOffState];
    [_panel makeKeyAndOrderFront:nil];
}

- (void)homepageChanged:(id)sender
{
    NSString *home = [[sender stringValue] stringByTrimmingCharactersInSet:
                         [NSCharacterSet whitespaceCharacterSet]];

    /* An empty home page means a blank one, which is what new tabs show. */
    [[NSUserDefaults standardUserDefaults] setObject:[home length] ? home : @"about:blank"
                                              forKey:@"Homepage"];
}

/* Leaving the field keeps what was typed, as Return does. */
- (void)controlTextDidEndEditing:(NSNotification *)n
{
    [self homepageChanged:[n object]];
}

- (void)useCurrentPage:(id)sender
{
    id c = [[NSApp mainWindow] delegate];
    NSString *url;

    (void)sender;
    if (![c isKindOfClass:[BrowserWindowController class]]) {
        NSBeep();
        return;
    }
    url = [[[c _currentTab] webView] mainFrameURL];
    if (![url length]) {
        NSBeep();
        return;
    }
    [_homepage setStringValue:url];
    [self homepageChanged:_homepage];
}

- (void)engineChosen:(id)sender
{
    SESetCurrentEngineName([sender titleOfSelectedItem]);
}

- (void)_showDefaultBrowser
{
    BOOL isDefault = DBIsDefaultBrowser();

    [_makeDefault setHidden:isDefault];
    [_isDefault setHidden:!isDefault];
}

- (void)makeDefault:(id)sender
{
    (void)sender;
    DBMakeDefaultBrowser();
    [self _showDefaultBrowser];
}

- (void)restoreChanged:(id)sender
{
    BSSetRestoresSession([sender state] == NSOnState);
}

- (void)trackingChanged:(id)sender
{
    PRSetPreventsCrossSiteTracking([sender state] == NSOnState);
}

- (void)thirdPartyCookiesChanged:(id)sender
{
    PRSetBlocksThirdPartyCookies([sender state] == NSOnState);
}

- (void)doNotTrackChanged:(id)sender
{
    PRSetSendsDoNotTrack([sender state] == NSOnState);
}

- (void)codesChanged:(id)sender
{
    PRSetRemovesTrackingCodes([sender state] == NSOnState);
}

/* Pages already open keep the policy they were opened with. */
- (void)autoplayChanged:(id)sender
{
    PRSetKeepsAutoplayQuiet([sender state] == NSOnState);
}

- (void)blockingChanged:(id)sender
{
    CBSetBlocksContent([sender state] == NSOnState);
}

/* Tabs already open keep what they were opened with. */
- (void)skipSegmentsChanged:(id)sender
{
    SSSetSkipsSegments([sender state] == NSOnState);
}

- (void)chooseSegments:(id)sender
{
    (void)sender;
    SSShowSettings();
}

- (void)showFilterLists:(id)sender
{
    (void)sender;
    CBShowFilterLists();
}

- (void)manageWebsites:(id)sender
{
    (void)sender;
    SDShowWebsites();
}

- (void)windowWillClose:(NSNotification *)n
{
    (void)n;
    [_panel makeFirstResponder:nil];
}

@end

void BPShowPreferences(void)
{
    static BPPreferences *prefs;

    if (!prefs) {
        prefs = [BPPreferences new];
    }
    [prefs show];
}
