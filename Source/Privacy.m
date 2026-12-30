/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "Privacy.h"
#import "WebApp.h"
#import <WebKit/WebKit.h>

static NSString *const kTrackingKey = @"PreventCrossSiteTracking";
static NSString *const kAutoplayKey = @"KeepAutoplayQuiet";
static NSString *const kTrackingCodesKey = @"RemoveTrackingCodes";
static NSString *const kThirdPartyCookiesKey = @"BlockThirdPartyCookies";
static NSString *const kDoNotTrackKey = @"SendDoNotTrack";

static void registerDefaults(void)
{
    static BOOL done;

    if (!done) {
        [[NSUserDefaults standardUserDefaults] registerDefaults:
            [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:YES], kTrackingKey,
                [NSNumber numberWithBool:YES], kAutoplayKey,
                [NSNumber numberWithBool:YES], kTrackingCodesKey,
                [NSNumber numberWithBool:YES], kThirdPartyCookiesKey,
                [NSNumber numberWithBool:YES], kDoNotTrackKey, nil]];
        done = YES;
    }
}

BOOL PRPreventsCrossSiteTracking(void)
{
    registerDefaults();
    return [[NSUserDefaults standardUserDefaults] boolForKey:kTrackingKey];
}

void PRSetPreventsCrossSiteTracking(BOOL flag)
{
    [[NSUserDefaults standardUserDefaults] setBool:flag forKey:kTrackingKey];
    PRApplyPrivacySettings();
}

BOOL PRBlocksThirdPartyCookies(void)
{
    registerDefaults();
    return [[NSUserDefaults standardUserDefaults] boolForKey:kThirdPartyCookiesKey];
}

void PRSetBlocksThirdPartyCookies(BOOL flag)
{
    [[NSUserDefaults standardUserDefaults] setBool:flag forKey:kThirdPartyCookiesKey];
    PRApplyPrivacySettings();
}

BOOL PRSendsDoNotTrack(void)
{
    registerDefaults();
    return [[NSUserDefaults standardUserDefaults] boolForKey:kDoNotTrackKey];
}

void PRSetSendsDoNotTrack(BOOL flag)
{
    [[NSUserDefaults standardUserDefaults] setBool:flag forKey:kDoNotTrackKey];
    PRApplyPrivacySettings();
}

BOOL PRRemovesTrackingCodes(void)
{
    registerDefaults();
    return [[NSUserDefaults standardUserDefaults] boolForKey:kTrackingCodesKey];
}

/* Asked at each page that is opened, so nothing else needs telling. */
void PRSetRemovesTrackingCodes(BOOL flag)
{
    [[NSUserDefaults standardUserDefaults] setBool:flag forKey:kTrackingCodesKey];
}

BOOL PRKeepsAutoplayQuiet(void)
{
    registerDefaults();
    return [[NSUserDefaults standardUserDefaults] boolForKey:kAutoplayKey];
}

void PRSetKeepsAutoplayQuiet(BOOL flag)
{
    [[NSUserDefaults standardUserDefaults] setBool:flag forKey:kAutoplayKey];
    PRApplyPrivacySettings();
}

void PRApplyPrivacySettings(void)
{
    WebPreferences *prefs = [WebPreferences standardPreferences];

    [WebView setPreventsCrossSiteTracking:PRPreventsCrossSiteTracking()];
    [WebView setBlocksThirdPartyCookies:PRBlocksThirdPartyCookies()];
    /* Do Not Track, and its successor Global Privacy Control, which some
       laws make binding: both say the same, so both are sent. */
    [WebView setAdditionalRequestHeaders:PRSendsDoNotTrack()
        ? [NSDictionary dictionaryWithObjectsAndKeys:@"1", @"DNT", @"1", @"Sec-GPC", nil]
        : [NSDictionary dictionary]];
    /* Muted videos may still play by themselves: sites use them in place
       of animated pictures. */
    [prefs setAutoplayPolicy:PRKeepsAutoplayQuiet() ? WebAutoplayAllowedWithoutSound
                                                    : WebAutoplayAllowed];
}

void PRPreparePages(WebView *view)
{
    NSString *path, *source;

    /* Like the autoplay policy, fixed when the view is made. */
    if (!PRKeepsAutoplayQuiet()) {
        return;
    }
    path = WAPathForResource(@"AudioResume", @"js");
    source = path ? [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding
                                                  error:NULL] : nil;
    if (!source) {
        [NSException raise:NSInternalInconsistencyException
                    format:@"AudioResume.js is missing from Browser's resources"];
    }
    [[view userContentController] addUserScript:
        [[[WebUserScript alloc] initWithSource:source
                                 injectionTime:WebUserScriptInjectAtDocumentStart
                              forMainFrameOnly:NO
                                     worldName:nil] autorelease]];
}
