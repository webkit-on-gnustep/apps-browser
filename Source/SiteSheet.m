/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "SiteSheet.h"
#import "SiteData.h"
#import "CookieList.h"
#import "WebsitesWindow.h"
#import "ConnectionSecurity.h"
#import "Permissions.h"
#import "AppearanceMetrics.h"
#import "SheetControls.h"
#import "WebSerial.h"
#import "Localized.h"
#import <WebKit/WebKit.h>

/* What the page captures now, for the sheet; nil when nothing. */
static NSString *captureText(WebView *view)
{
    BOOL camera = [view cameraCaptureState] != WebMediaCaptureNone;
    BOOL microphone = [view microphoneCaptureState] != WebMediaCaptureNone;

    if (camera && microphone) {
        return LZString(@"This page is using your camera and microphone.");
    }
    if (camera) {
        return LZString(@"This page is using your camera.");
    }
    if (microphone) {
        return LZString(@"This page is using your microphone.");
    }
    return nil;
}

/* ---- the sheet ---- */

@interface SDSitePanel : NSPanel
{
    WebView *_view;
    NSWindow *_browserWindow;
    NSString *_site;
    NSButton *_forget;
    SDCookieList *_cookies;
}
- (id)initWithView:(WebView *)view site:(NSString *)site parent:(NSWindow *)parent;
@end

@implementation SDSitePanel

- (id)initWithView:(WebView *)view site:(NSString *)site parent:(NSWindow *)parent
{
    CGFloat w = METRICS_ALERT_MIN_WIDTH, m = METRICS_CONTENT_SIDE_MARGIN, inner = w - 2 * m;
    CGFloat listH = 140.0, y;
    NSArray *permissions = PMPermissions();
    NSArray *serialPorts = WSGrantedPorts(site);
    CGFloat rowH = METRICS_TEXT_INPUT_FIELD_HEIGHT, rowGap = METRICS_SPACE_8;
    CGFloat labelW = 110.0, popupW = 120.0;
    NSUInteger i;
    NSTextField *summary = SCLabel(CSSummary(view), inner, METRICS_FONT_SYSTEM_REGULAR_13);
    NSTextField *note = SCLabel(LZString(@"Its cookies, storage and cache are removed 30 seconds after you "
                                         @"leave it, and when Browser quits. Cookies you keep stay."),
                                inner - 20, METRICS_FONT_SYSTEM_REGULAR_11);
    NSTextField *heading = SCLabel([NSString stringWithFormat:LZString(@"Cookies of %@:"), site], inner,
                                   METRICS_FONT_SYSTEM_REGULAR_13);
    NSButton *certificate = [view serverCertificate]
        ? SCButton(LZString(@"Show Certificate…"), self, @selector(showCertificate:)) : nil;
    NSString *capturing = captureText(view);
    NSTextField *capture = capturing ? SCLabel(capturing, inner, METRICS_FONT_SYSTEM_BOLD_13) : nil;
    NSButton *stop = capturing ? SCButton(LZString(@"Stop"), self, @selector(stopCapture:)) : nil;
    NSButton *done = SCButton(LZString(@"Done"), self, @selector(done:));
    NSButton *all = SCButton(LZString(@"All Websites…"), self, @selector(allWebsites:));
    NSButton *clear = SCButton(LZString(@"Clear Site Now"), self, @selector(clearSite:));
    CGFloat h = METRICS_CONTENT_TOP_MARGIN + NSHeight([summary frame])
              + (certificate ? METRICS_SPACE_8 + METRICS_BUTTON_HEIGHT : 0)
              + (capture ? METRICS_BUTTON_VERT_INTERSPACE + NSHeight([capture frame])
                           + METRICS_SPACE_8 + METRICS_BUTTON_HEIGHT : 0)
              + METRICS_BUTTON_VERT_INTERSPACE + METRICS_RADIO_BUTTON_SIZE
              + NSHeight([note frame]) + METRICS_BUTTON_VERT_INTERSPACE
              + ([permissions count] + [serialPorts count]) * (rowH + rowGap) - rowGap
              + METRICS_BUTTON_VERT_INTERSPACE
              + NSHeight([heading frame]) + METRICS_SPACE_8 + listH
              + METRICS_BUTTON_VERT_INTERSPACE + METRICS_BUTTON_HEIGHT + METRICS_CONTENT_BOTTOM_MARGIN;
    NSView *cv;

    self = [super initWithContentRect:NSMakeRect(0, 0, w, h) styleMask:NSTitledWindowMask
                              backing:NSBackingStoreBuffered defer:YES];
    if (!self) {
        return nil;
    }
    [self setTitle:site];
    _view = [view retain];
    _browserWindow = parent;
    _site = [site copy];
    cv = [self contentView];

    y = h - METRICS_CONTENT_TOP_MARGIN - NSHeight([summary frame]);
    [summary setFrameOrigin:NSMakePoint(m, y)];
    [cv addSubview:summary];
    if (certificate) {
        y -= METRICS_SPACE_8 + METRICS_BUTTON_HEIGHT;
        [certificate setFrameOrigin:NSMakePoint(m, y)];
        [cv addSubview:certificate];
    }
    if (capture) {
        y -= METRICS_BUTTON_VERT_INTERSPACE + NSHeight([capture frame]);
        [capture setFrameOrigin:NSMakePoint(m, y)];
        [cv addSubview:capture];
        y -= METRICS_SPACE_8 + METRICS_BUTTON_HEIGHT;
        [stop setFrameOrigin:NSMakePoint(m, y)];
        [cv addSubview:stop];
    }

    y -= METRICS_BUTTON_VERT_INTERSPACE + METRICS_RADIO_BUTTON_SIZE;
    _forget = [SCCheckbox(LZString(@"Forget this site when I leave"), self, @selector(forgetChanged:), inner)
                  retain];
    [_forget setFrameOrigin:NSMakePoint(m, y)];
    [_forget setState:SDForgetsSite(site) ? NSOnState : NSOffState];
    [cv addSubview:_forget];
    y -= NSHeight([note frame]);
    [note setFrameOrigin:NSMakePoint(m + 20, y)];
    [note setTextColor:[NSColor disabledControlTextColor]];
    [cv addSubview:note];

    y -= METRICS_BUTTON_VERT_INTERSPACE - rowGap;
    for (i = 0; i < [permissions count]; i++) {
        WebPermissions p = [[permissions objectAtIndex:i] unsignedIntegerValue];
        NSTextField *name = SCLabel([PMTitleOfPermission(p) stringByAppendingString:@":"], labelW,
                                    METRICS_FONT_SYSTEM_REGULAR_13);
        y -= rowGap + rowH;
        [name setAlignment:NSRightTextAlignment];
        [name setFrameOrigin:NSMakePoint(m, y + (rowH - NSHeight([name frame])) / 2)];
        [cv addSubview:name];
        [cv addSubview:PMDecisionButton(site, p, NSMakeRect(m + labelW + METRICS_SPACE_8, y,
                                                            popupW, rowH))];
    }

    /* The ports the site may use (Web Serial), each with a way to take
       that back. */
    for (i = 0; i < [serialPorts count]; i++) {
        NSDictionary *granted = [serialPorts objectAtIndex:i];
        NSButton *forget = SCButton(LZString(@"Forget"), self, @selector(forgetSerialPort:));
        CGFloat nameW = inner - labelW - METRICS_SPACE_8 - NSWidth([forget frame]) - METRICS_SPACE_8;
        NSTextField *portName = SCLabel([granted objectForKey:@"name"], nameW,
                                        METRICS_FONT_SYSTEM_REGULAR_13);
        y -= rowGap + rowH;
        if (i == 0) {
            NSTextField *name = SCLabel(LZString(@"Serial ports:"), labelW, METRICS_FONT_SYSTEM_REGULAR_13);
            [name setAlignment:NSRightTextAlignment];
            [name setFrameOrigin:NSMakePoint(m, y + (rowH - NSHeight([name frame])) / 2)];
            [cv addSubview:name];
        }
        /* One line per port, so the rows keep their pitch. */
        [[portName cell] setWraps:NO];
        [[portName cell] setLineBreakMode:NSLineBreakByTruncatingTail];
        [portName setFrameSize:NSMakeSize(nameW, NSHeight([SCLabel(@"X", nameW,
                                              METRICS_FONT_SYSTEM_REGULAR_13) frame]))];
        [portName setFrameOrigin:NSMakePoint(m + labelW + METRICS_SPACE_8,
                                             y + (rowH - NSHeight([portName frame])) / 2)];
        [cv addSubview:portName];
        [[forget cell] setRepresentedObject:[granted objectForKey:@"key"]];
        [forget setFrameOrigin:NSMakePoint(m + inner - NSWidth([forget frame]),
                                           y + (rowH - NSHeight([forget frame])) / 2)];
        [cv addSubview:forget];
    }

    y -= METRICS_BUTTON_VERT_INTERSPACE + NSHeight([heading frame]);
    [heading setFrameOrigin:NSMakePoint(m, y)];
    [cv addSubview:heading];
    y -= METRICS_SPACE_8 + listH;
    _cookies = [[SDCookieList alloc] initWithFrame:NSMakeRect(m, y, inner, listH)];
    [cv addSubview:[_cookies view]];
    [_cookies showSite:site];

    [done setKeyEquivalent:@"\r"];
    [done setFrameOrigin:NSMakePoint(w - m - NSWidth([done frame]), METRICS_CONTENT_BOTTOM_MARGIN)];
    [all setFrameOrigin:NSMakePoint(NSMinX([done frame]) - METRICS_BUTTON_HORIZ_INTERSPACE
                                        - NSWidth([all frame]), METRICS_CONTENT_BOTTOM_MARGIN)];
    [clear setFrameOrigin:NSMakePoint(m, METRICS_CONTENT_BOTTOM_MARGIN)];
    [cv addSubview:done];
    [cv addSubview:all];
    [cv addSubview:clear];
    return self;
}

- (void)dealloc
{
    [_view release];
    [_site release];
    [_forget release];
    [_cookies release];
    [super dealloc];
}

- (void)forgetChanged:(id)sender
{
    SDSetForgetsSite(_site, [sender state] == NSOnState);
}

- (void)forgetSerialPort:(id)sender
{
    WSForgetPort(_site, [[sender cell] representedObject]);
    [sender setTitle:LZString(@"Forgotten")];
    [sender setEnabled:NO];
}

- (void)stopCapture:(id)sender
{
    (void)sender;
    [_view stopMediaCapture];
    [NSApp endSheet:self];
}

- (void)clearSite:(id)sender
{
    (void)sender;
    [self retain];
    SDForget([NSArray arrayWithObject:_site], ^{
        [_cookies showSite:_site];
        [self release];
    });
}

- (void)done:(id)sender
{
    (void)sender;
    [NSApp endSheet:self];
}

/* Escape, as in an alert: the sheet only shows and keeps settings. */
- (void)cancelOperation:(id)sender
{
    [self done:sender];
}

- (void)showCertificate:(id)sender
{
    (void)sender;
    [NSApp endSheet:self];
    /* One sheet at a time on a window: the certificate comes once this
       one is gone. */
    [self performSelector:@selector(_certificate) withObject:nil afterDelay:0];
}

- (void)_certificate
{
    CSShowCertificate(_view, _browserWindow);
}

- (void)allWebsites:(id)sender
{
    (void)sender;
    [NSApp endSheet:self];
    SDShowWebsites();
}

@end

@interface SDSheetEnder : NSObject
@end

@implementation SDSheetEnder
+ (void)sheetDidEnd:(NSWindow *)sheet returnCode:(NSInteger)code contextInfo:(void *)info
{
    (void)code;
    (void)info;
    [sheet orderOut:nil];
    [sheet autorelease];
}
@end

void SDShowSiteSheet(WebView *view, NSWindow *window)
{
    NSString *site = SDSiteOfView(view);
    SDSitePanel *panel;

    /* A file or a blank page keeps nothing for a site. */
    if (!site) {
        CSShowCertificate(view, window);
        return;
    }
    panel = [[SDSitePanel alloc] initWithView:view site:site parent:window];
    [panel setReleasedWhenClosed:NO];
    [NSApp beginSheet:panel modalForWindow:window modalDelegate:[SDSheetEnder class]
       didEndSelector:@selector(sheetDidEnd:returnCode:contextInfo:) contextInfo:NULL];
}
