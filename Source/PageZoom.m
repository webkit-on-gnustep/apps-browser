/*
 * Copyright (C) 2026 Joseph Maloney <pkgdemonteam@gmail.com>
 * SPDX-License-Identifier: MIT
 */

#import "PageZoom.h"
#import "BrowserWindowController.h"
#import "BrowserTab.h"
#import "BrowserFeatures.h"
#import "Localized.h"

/* Safari's steps. */
static const double zoomSteps[] = {
    0.5, 0.75, 0.85, 1.0, 1.15, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0
};
#define ZOOM_STEPS (sizeof(zoomSteps) / sizeof(zoomSteps[0]))

static NSString *siteOf(WebView *w)
{
    NSString *host = [[NSURL URLWithString:[w mainFrameURL]] host];
    return [host length] ? [host lowercaseString] : nil;
}

static double zoomFor(NSString *site)
{
    if (!site) return 1.0;
    NSDictionary *all = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"PageZoom"];
    id z = [all objectForKey:site];
    double v = [z respondsToSelector:@selector(doubleValue)] ? [z doubleValue] : 1.0;
    return (v >= zoomSteps[0] && v <= zoomSteps[ZOOM_STEPS - 1]) ? v : 1.0;
}

static void setZoomFor(NSString *site, double z)
{
    if (!site) return;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *all = [NSMutableDictionary dictionaryWithDictionary:
                                   [ud dictionaryForKey:@"PageZoom"] ?: [NSDictionary dictionary]];
    if (z == 1.0)
        [all removeObjectForKey:site];
    else
        [all setObject:[NSNumber numberWithDouble:z] forKey:site];
    [ud setObject:all forKey:@"PageZoom"];
}

/* WebKit's own page zoom: the page is laid out again in fewer CSS
 * pixels, as in other browsers, rather than scaled as a picture. */
static void setPageZoom(WebView *w, double z)
{
    [w setPageZoom:z];
}

void PZApplyZoom(WebView *w)
{
    double z = zoomFor(siteOf(w));
    setPageZoom(w, z);
}

@implementation BrowserWindowController (Zoom)

- (void)_zoomStep:(int)step
{
    WebView *w = [[self _currentTab] webView];
    if (!w) return;
    NSString *site = siteOf(w);
    double z = zoomFor(site);
    unsigned i, at = 3;
    for (i = 0; i < ZOOM_STEPS; i++)
        if (zoomSteps[i] <= z + 0.001) at = i;
    if (step > 0 && at + 1 < ZOOM_STEPS) at++;
    else if (step < 0 && at > 0) at--;
    else if (step == 0) at = 3;
    z = zoomSteps[at];

    setZoomFor(site, z);
    setPageZoom(w, z);
    [[self statusBar] setText:
        [NSString stringWithFormat:LZString(@"Zoom %d%%"), (int)(z * 100 + 0.5)]];
}

- (void)browserZoomIn:(id)sender     { (void)sender; [self _zoomStep:1]; }
- (void)browserZoomOut:(id)sender    { (void)sender; [self _zoomStep:-1]; }
- (void)browserActualSize:(id)sender { (void)sender; [self _zoomStep:0]; }

@end
