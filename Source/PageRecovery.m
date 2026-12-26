/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* A page whose process crashed or stopped answering: the tab stays usable
 * and says what happened, and the rest of Browser carries on, since each
 * page runs in a process of its own. */
#import "BrowserTab.h"
#import "BrowserWindowController.h"
#import "Localized.h"

/* In BrowserTab.m. */
@interface BrowserTab (Title)
- (void)_setTitle:(NSString *)t;
@end

/* The page's address as HTML text and attribute value. */
static NSString *escapeHTML(NSString *s)
{
    s = [s stringByReplacingOccurrencesOfString:@"&" withString:@"&amp;"];
    s = [s stringByReplacingOccurrencesOfString:@"<" withString:@"&lt;"];
    s = [s stringByReplacingOccurrencesOfString:@">" withString:@"&gt;"];
    return [s stringByReplacingOccurrencesOfString:@"\"" withString:@"&quot;"];
}

/* The unresponsive-page sheet of each tab that shows one, so it can go
   when the page answers again. */
static NSMapTable *sHangSheets;

@implementation BrowserTab (PageRecovery)

- (void)webView:(WebView *)s webProcessDidTerminate:(WebProcessTerminationReason)reason
{
    NSString *url = [self pageURL];
    NSString *why, *html;

    [self _endHangSheet];
    switch (reason) {
    case WebProcessExceededMemoryLimit:
        why = LZString(@"It used more memory than a page may.");
        break;
    case WebProcessTerminatedByApplication:
        why = LZString(@"You stopped it because it was not responding.");
        break;
    default:
        why = LZString(@"Something went wrong while showing it.");
        break;
    }
    /* The page keeps its address, so Reload and the session bring the page
       back, not this one; and it is not a visit for History. */
    html = [NSString stringWithFormat:
        @"<html><head><meta charset='utf-8'><title>%@</title></head>"
         "<body style=\"font:14px sans-serif;margin:3em;color:#333\">"
         "<h2 style='font-weight:600'>%@</h2>"
         "<p style='color:#666'>%@ %@</p>"
         "<p><a href=\"%@\">%@</a></p></body></html>",
        LZString(@"Page stopped working"), LZString(@"This page stopped working"),
        why, LZString(@"The rest of Browser is not affected."),
        escapeHTML([url length] ? url : @"about:blank"), LZString(@"Load the page again")];
    _loading = NO;
    _progress = 0.0;
    _showingError = YES;
    [s loadHTMLString:html baseURL:[url length] ? url : nil];
    [self _setTitle:LZString(@"Page stopped working")];
    [_controller tabDidChangeState:self];
}

- (void)webView:(WebView *)s webProcessDidBecomeResponsive:(BOOL)responsive
{
    NSAlert *alert;
    NSString *title;

    if (responsive) {
        [self _endHangSheet];
        return;
    }
    if ([sHangSheets objectForKey:self] || [[_controller window] attachedSheet]) {
        return;
    }
    title = [self title];
    alert = [[NSAlert alloc] init];
    [alert setMessageText:LZString(@"This page is not responding")];
    [alert setInformativeText:[NSString stringWithFormat:
        LZString(@"“%@” is busy and does not answer. You can wait for it, or stop it; "
                  "the other tabs keep working either way."), [title length] ? title : [self pageURL]]];
    [alert addButtonWithTitle:LZString(@"Wait")];
    [alert addButtonWithTitle:LZString(@"Stop Page")];
    if (!sHangSheets) {
        sHangSheets = [[NSMapTable mapTableWithKeyOptions:NSPointerFunctionsObjectPointerPersonality
                                             valueOptions:NSPointerFunctionsStrongMemory] retain];
    }
    [sHangSheets setObject:alert forKey:self];
    [alert beginSheetModalForWindow:[_controller window] modalDelegate:self
                     didEndSelector:@selector(_hangSheetDidEnd:returnCode:contextInfo:)
                        contextInfo:NULL];
    [alert release];
}

- (void)_hangSheetDidEnd:(NSAlert *)alert returnCode:(NSInteger)code contextInfo:(void *)info
{
    (void)info;
    [[alert window] orderOut:nil];
    /* Only an answer the user gave stops the page: the sheet also ends
       when the page answers again. */
    if ([sHangSheets objectForKey:self] == alert && code == NSAlertSecondButtonReturn) {
        [_webView terminateWebProcess];
    }
    [sHangSheets removeObjectForKey:self];
}

- (void)_endHangSheet
{
    NSAlert *alert = [sHangSheets objectForKey:self];

    if (alert) {
        [[alert retain] autorelease];
        [sHangSheets removeObjectForKey:self];
        [NSApp endSheet:[alert window] returnCode:NSAlertFirstButtonReturn];
    }
}

@end
