/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* What a page asks of the user: alert(), confirm(), prompt(), whether to
 * leave it, and the files for a file input. Each dialog names the site that
 * asks, so a page cannot pass its words off as Browser's own. */
#import "BrowserTab.h"
#import "AppearanceMetrics.h"
#import "SheetControls.h"
#import "Localized.h"

@interface BrowserTab (PageDialogs)
@end

static NSString *askerOf(WebView *view)
{
    NSString *host = [[NSURL URLWithString:[view mainFrameURL]] host];

    return [host length] ? [NSString stringWithFormat:LZString(@"The page at %@ says:"), host]
                         : LZString(@"This page says:");
}

/* A question with text fields under it, which NSAlert here cannot hold:
 * prompt() and logins. */
@interface AskPanel : NSPanel
{
@public
    BOOL ok;
    BOOL isSheet;
}
@end

/* Sheets here are window-modal and return at once, as in Cocoa, but a page
 * waits for its answer: so the run loop runs until the sheet has ended.
 * Other windows keep working meanwhile. */
@interface SheetWaiter : NSObject
{
@public
    BOOL ended;
    NSInteger code;
}
@end

@implementation SheetWaiter
- (void)sheetDidEnd:(id)sheet returnCode:(NSInteger)c contextInfo:(void *)info
{
    (void)info;
    if ([sheet isKindOfClass:[NSWindow class]]) {
        [sheet orderOut:nil];
    }
    code = c;
    ended = YES;
}
@end

/* Events have to be fetched and sent here as a modal loop does: the run
   loop alone receives them but delivers none. The end of a sheet can come
   from a timer rather than an event, so the loop looks again every so
   often instead of waiting for the next event. */
static void waitFor(SheetWaiter *w)
{
    while (!w->ended) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        NSEvent *e = [NSApp nextEventMatchingMask:NSAnyEventMask
                                        untilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]
                                           inMode:NSDefaultRunLoopMode
                                          dequeue:YES];
        if (e) {
            [NSApp sendEvent:e];
        }
        [pool release];
    }
}

static void runSheetAndWait(NSWindow *sheet, NSWindow *window)
{
    SheetWaiter *w = [[[SheetWaiter alloc] init] autorelease];

    [NSApp beginSheet:sheet modalForWindow:window modalDelegate:w
       didEndSelector:@selector(sheetDidEnd:returnCode:contextInfo:) contextInfo:NULL];
    waitFor(w);
}

@implementation AskPanel

- (void)answer:(id)sender
{
    ok = [sender tag] == 1;
    if (isSheet) {
        [NSApp endSheet:self];
    } else {
        [NSApp stopModal];
    }
}

/* fields: one dictionary per field, with "value", and optionally "label" and
   "secure". Returns their texts, or nil when cancelled. */
+ (NSArray *)askWithTitle:(NSString *)title message:(NSString *)message
                   fields:(NSArray *)fields okTitle:(NSString *)okTitle
                 onWindow:(NSWindow *)window
{
    CGFloat w = METRICS_ALERT_MIN_WIDTH, inner = w - 2 * METRICS_CONTENT_SIDE_MARGIN;
    NSMutableArray *views = [NSMutableArray array];   /* bottom to top */
    NSMutableArray *inputs = [NSMutableArray array];
    NSEnumerator *e = [fields reverseObjectEnumerator];
    NSDictionary *f;
    CGFloat y, h;
    AskPanel *panel;
    NSButton *okButton, *cancelButton;
    NSMutableArray *answers = nil;

    while ((f = [e nextObject])) {
        NSTextField *input = [[f objectForKey:@"secure"] boolValue]
            ? [[[NSSecureTextField alloc] init] autorelease]
            : [[[NSTextField alloc] init] autorelease];
        [input setFrameSize:NSMakeSize(inner, METRICS_TEXT_INPUT_FIELD_HEIGHT)];
        [input setStringValue:[f objectForKey:@"value"] ? [f objectForKey:@"value"] : @""];
        [inputs insertObject:input atIndex:0];
        [views addObject:input];
        if ([f objectForKey:@"label"]) {
            [views addObject:SCLabel([f objectForKey:@"label"], inner, METRICS_FONT_SYSTEM_REGULAR_13)];
        }
    }
    [views addObject:SCLabel(message, inner, METRICS_FONT_SYSTEM_REGULAR_13)];
    [views addObject:SCLabel(title, inner, METRICS_FONT_SYSTEM_BOLD_13)];

    /* Buttons, a button gap, then the rows METRICS_SPACE_8 apart. */
    h = METRICS_CONTENT_BOTTOM_MARGIN + METRICS_BUTTON_HEIGHT + METRICS_BUTTON_VERT_INTERSPACE
        + METRICS_CONTENT_TOP_MARGIN - METRICS_SPACE_8;
    for (NSView *v in views) {
        h += NSHeight([v frame]) + METRICS_SPACE_8;
    }
    panel = [[AskPanel alloc] initWithContentRect:NSMakeRect(0, 0, w, h)
                                        styleMask:NSTitledWindowMask
                                          backing:NSBackingStoreBuffered
                                            defer:YES];
    [panel setTitle:@""];

    y = METRICS_CONTENT_BOTTOM_MARGIN;
    okButton = SCButton(okTitle, panel, @selector(answer:));
    [okButton setFrameOrigin:NSMakePoint(w - METRICS_CONTENT_SIDE_MARGIN - NSWidth([okButton frame]), y)];
    [okButton setTag:1];
    [okButton setKeyEquivalent:@"\r"];
    cancelButton = SCButton(LZString(@"Cancel"), panel, @selector(answer:));
    [cancelButton setFrameOrigin:NSMakePoint(NSMinX([okButton frame]) - METRICS_BUTTON_HORIZ_INTERSPACE
                                             - NSWidth([cancelButton frame]), y)];
    [cancelButton setKeyEquivalent:@"\e"];
    [[panel contentView] addSubview:okButton];
    [[panel contentView] addSubview:cancelButton];
    y += METRICS_BUTTON_HEIGHT + METRICS_BUTTON_VERT_INTERSPACE;
    for (NSView *v in views) {
        [v setFrameOrigin:NSMakePoint(METRICS_CONTENT_SIDE_MARGIN, y)];
        [[panel contentView] addSubview:v];
        y += NSHeight([v frame]) + METRICS_SPACE_8;
    }

    /* Tab goes from field to field, round. */
    for (NSUInteger i = 0; i < [inputs count]; i++) {
        [[inputs objectAtIndex:i] setNextKeyView:
            [inputs objectAtIndex:(i + 1) % [inputs count]]];
    }
    [panel setReleasedWhenClosed:NO];
    [panel makeFirstResponder:[inputs objectAtIndex:0]];
    [[inputs objectAtIndex:0] selectText:nil];
    /* A sheet on the page's window, so it is clear which page asks. */
    if (window) {
        panel->isSheet = YES;
        runSheetAndWait(panel, window);
    } else {
        [panel center];
        [NSApp runModalForWindow:panel];
    }
    if (panel->ok) {
        answers = [NSMutableArray array];
        for (NSTextField *input in inputs) {
            [answers addObject:[[[input stringValue] copy] autorelease]];
        }
    }
    [panel orderOut:nil];
    [panel release];
    return answers;
}

@end

/* NSAlert as a sheet on window, answered before this returns. */
static NSInteger runAlertSheet(NSAlert *alert, NSWindow *window)
{
    SheetWaiter *w = [[[SheetWaiter alloc] init] autorelease];

    if (!window) {
        return [alert runModal];
    }
    [alert beginSheetModalForWindow:window modalDelegate:w
                     didEndSelector:@selector(sheetDidEnd:returnCode:contextInfo:)
                        contextInfo:NULL];
    waitFor(w);
    return w->code;
}

@implementation BrowserTab (PageDialogs)

- (void)webView:(WebView *)sender runJavaScriptAlertPanelWithMessage:(NSString *)message
    initiatedByFrame:(WebFrame *)frame
{
    NSAlert *alert = [[[NSAlert alloc] init] autorelease];

    (void)frame;
    [alert setMessageText:askerOf(sender)];
    [alert setInformativeText:message];
    [alert addButtonWithTitle:@"OK"];
    runAlertSheet(alert, [sender window]);
}

- (BOOL)webView:(WebView *)sender runJavaScriptConfirmPanelWithMessage:(NSString *)message
    initiatedByFrame:(WebFrame *)frame
{
    NSAlert *alert = [[[NSAlert alloc] init] autorelease];

    (void)frame;
    [alert setMessageText:askerOf(sender)];
    [alert setInformativeText:message];
    [alert addButtonWithTitle:@"OK"];
    [alert addButtonWithTitle:LZString(@"Cancel")];
    return runAlertSheet(alert, [sender window]) == NSAlertFirstButtonReturn;
}

- (NSString *)webView:(WebView *)sender runJavaScriptTextInputPanelWithPrompt:(NSString *)prompt
          defaultText:(NSString *)defaultText initiatedByFrame:(WebFrame *)frame
{
    (void)frame;
    return [[AskPanel askWithTitle:askerOf(sender) message:prompt
                            fields:[NSArray arrayWithObject:
                                       [NSDictionary dictionaryWithObject:defaultText ? defaultText : @""
                                                                   forKey:@"value"]]
                           okTitle:@"OK"
                          onWindow:[sender window]] lastObject];
}

/* A page's own words are not shown: pages have used them to keep people
   from leaving, so browsers ask in their own words. */
- (BOOL)webView:(WebView *)sender runBeforeUnloadConfirmPanelWithMessage:(NSString *)message
    initiatedByFrame:(WebFrame *)frame
{
    NSAlert *alert = [[[NSAlert alloc] init] autorelease];

    (void)message;
    (void)frame;
    [alert setMessageText:LZString(@"Leave this page?")];
    [alert setInformativeText:LZString(@"Changes you made on it may not be saved.")];
    /* Staying is the default: Return must not lose what the user typed. */
    [alert addButtonWithTitle:LZString(@"Stay on Page")];
    [alert addButtonWithTitle:LZString(@"Leave Page")];
    return runAlertSheet(alert, [sender window]) == NSAlertSecondButtonReturn;
}

/* The site's realm is its own words, so it is quoted as the site's. The
   password is kept until Browser quits, not on disk. */
- (NSURLCredential *)webView:(WebView *)sender
    credentialForAuthenticationChallengeOnHost:(NSString *)host
                                          port:(NSInteger)port
                                         realm:(NSString *)realm
                                       isProxy:(BOOL)isProxy
                          previousFailureCount:(NSUInteger)previousFailureCount
{
    NSString *where = port && port != 80 && port != 443
        ? [NSString stringWithFormat:@"%@:%ld", host, (long)port] : host;
    NSString *title = isProxy ? [NSString stringWithFormat:LZString(@"Log In to the Proxy %@"), where]
                              : [NSString stringWithFormat:LZString(@"Log In to %@"), where];
    NSString *message = previousFailureCount
        ? LZString(@"The user name or password was not accepted. Try again.")
        : [realm length] ? [NSString stringWithFormat:LZString(@"The site says: “%@”"), realm]
                         : LZString(@"The site asks for a user name and password.");
    NSArray *answers;

    answers = [AskPanel askWithTitle:title message:message
                              fields:[NSArray arrayWithObjects:
                                  [NSDictionary dictionaryWithObjectsAndKeys:
                                      LZString(@"User name:"), @"label", @"", @"value", nil],
                                  [NSDictionary dictionaryWithObjectsAndKeys:
                                      LZString(@"Password:"), @"label", @"", @"value",
                                      [NSNumber numberWithBool:YES], @"secure", nil],
                                  nil]
                             okTitle:LZString(@"Log In")
                            onWindow:[sender window]];
    if (!answers) {
        return nil;
    }
    return [NSURLCredential credentialWithUser:[answers objectAtIndex:0]
                                      password:[answers objectAtIndex:1]
                                   persistence:NSURLCredentialPersistenceForSession];
}

- (void)webView:(WebView *)sender
    runOpenPanelForFileButtonWithResultListener:(id<WebOpenPanelResultListener>)resultListener
                             allowMultipleFiles:(BOOL)allowMultipleFiles
{
    /* Documents the first time, then where the last file came from: with
       no folder given the panel showed Browser's own Resources folder. */
    static NSString *lastFolder;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    NSString *folder = lastFolder ? lastFolder
        : [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)
              objectAtIndex:0];

    (void)sender;
    [panel setCanChooseFiles:YES];
    [panel setCanChooseDirectories:NO];
    [panel setAllowsMultipleSelection:allowMultipleFiles];
    if ([panel runModalForDirectory:folder file:nil types:nil] == NSOKButton) {
        [lastFolder release];
        lastFolder = [[panel directory] copy];
        [resultListener chooseFilenames:[panel filenames]];
    } else {
        [resultListener cancel];
    }
}

@end
