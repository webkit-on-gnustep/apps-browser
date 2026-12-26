/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "Permissions.h"
#import "BrowserTab.h"
#import "BrowserWindowController.h"
#import "SiteData.h"
#import "Localized.h"

/* site -> { permission name -> "Allow" | "Block" }; a site asked about
   nothing is not in it. */
static NSString *const kPermissionsKey = @"SitePermissions";

NSArray *PMPermissions(void)
{
    return [NSArray arrayWithObjects:[NSNumber numberWithUnsignedInteger:WebPermissionCamera],
                                     [NSNumber numberWithUnsignedInteger:WebPermissionMicrophone],
                                     [NSNumber numberWithUnsignedInteger:WebPermissionNotifications],
                                     [NSNumber numberWithUnsignedInteger:WebPermissionMIDI],
                                     [NSNumber numberWithUnsignedInteger:WebPermissionMIDISysEx],
                                     nil];
}

NSString *PMNameOfPermission(WebPermissions permission)
{
    switch (permission) {
    case WebPermissionCamera:
        return @"Camera";
    case WebPermissionMicrophone:
        return @"Microphone";
    case WebPermissionNotifications:
        return @"Notifications";
    case WebPermissionMIDI:
        return @"MIDI";
    case WebPermissionMIDISysEx:
        return @"MIDI SysEx";
    }
    [NSException raise:NSInvalidArgumentException format:@"no permission %lu",
                       (unsigned long)permission];
    return nil;
}

NSString *PMTitleOfPermission(WebPermissions permission)
{
    switch (permission) {
    case WebPermissionCamera:
        return LZString(@"Camera");
    case WebPermissionMicrophone:
        return LZString(@"Microphone");
    case WebPermissionNotifications:
        return LZString(@"Notifications");
    default:
        return PMNameOfPermission(permission);   /* MIDI: the same everywhere */
    }
}

NSArray *PMSitesWithDecisions(void)
{
    return [[[NSUserDefaults standardUserDefaults] dictionaryForKey:kPermissionsKey] allKeys];
}

NSString *PMDecisionsTextForSite(NSString *site)
{
    NSMutableArray *parts = [NSMutableArray array];

    for (NSNumber *p in PMPermissions()) {
        PMDecision d = PMDecisionForSite(site, [p unsignedIntegerValue]);

        if (d != PMAsk) {
            [parts addObject:[NSString stringWithFormat:
                d == PMAllow ? LZString(@"%@ allowed") : LZString(@"%@ blocked"),
                PMTitleOfPermission([p unsignedIntegerValue])]];
        }
    }
    return [parts componentsJoinedByString:@", "];
}

PMDecision PMDecisionForSite(NSString *site, WebPermissions permission)
{
    NSDictionary *all = [[NSUserDefaults standardUserDefaults] dictionaryForKey:kPermissionsKey];
    NSString *d = [[all objectForKey:site] objectForKey:PMNameOfPermission(permission)];

    if ([d isEqualToString:@"Allow"]) {
        return PMAllow;
    }
    if ([d isEqualToString:@"Block"]) {
        return PMBlock;
    }
    return PMAsk;
}

void PMSetDecisionForSite(NSString *site, WebPermissions permission, PMDecision decision)
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *all = [[[defaults dictionaryForKey:kPermissionsKey] mutableCopy] autorelease];
    NSMutableDictionary *ofSite;

    if (!all) {
        all = [NSMutableDictionary dictionary];
    }
    ofSite = [[[all objectForKey:site] mutableCopy] autorelease];
    if (!ofSite) {
        ofSite = [NSMutableDictionary dictionary];
    }
    if (decision == PMAsk) {
        [ofSite removeObjectForKey:PMNameOfPermission(permission)];
    } else {
        [ofSite setObject:(decision == PMAllow ? @"Allow" : @"Block")
                   forKey:PMNameOfPermission(permission)];
    }
    if ([ofSite count]) {
        [all setObject:ofSite forKey:site];
    } else {
        [all removeObjectForKey:site];
    }
    [defaults setObject:all forKey:kPermissionsKey];
}

/* ---- the pop-up of a site's sheet ---- */

@interface PMDecisionTarget : NSObject
@end

@implementation PMDecisionTarget
+ (void)decisionChanged:(NSPopUpButton *)sender
{
    PMSetDecisionForSite([[sender selectedItem] representedObject], (WebPermissions)[sender tag],
                         (PMDecision)[sender indexOfSelectedItem]);
}
@end

NSPopUpButton *PMDecisionButton(NSString *site, WebPermissions permission, NSRect frame)
{
    NSPopUpButton *b = [[[NSPopUpButton alloc] initWithFrame:frame pullsDown:NO] autorelease];
    NSArray *titles = [NSArray arrayWithObjects:LZString(@"Ask"), LZString(@"Allow"), LZString(@"Block"), nil];
    NSUInteger i;

    /* In PMDecision order, so the index is the decision. */
    for (i = 0; i < [titles count]; i++) {
        [b addItemWithTitle:[titles objectAtIndex:i]];
        [[b lastItem] setRepresentedObject:site];
    }
    [b selectItemAtIndex:PMDecisionForSite(site, permission)];
    [b setTag:(NSInteger)permission];
    [b setTarget:[PMDecisionTarget class]];
    [b setAction:@selector(decisionChanged:)];
    return b;
}

/* ---- asking ---- */

static NSString *whatIsAsked(WebPermissions permissions)
{
    if ((permissions & WebPermissionCamera) && (permissions & WebPermissionMicrophone)) {
        return LZString(@"use your camera and microphone");
    }
    if (permissions & WebPermissionCamera) {
        return LZString(@"use your camera");
    }
    if (permissions & WebPermissionMicrophone) {
        return LZString(@"use your microphone");
    }
    /* System exclusive messages can rewrite a device's settings and
       firmware: say so. */
    if (permissions & WebPermissionMIDISysEx) {
        return LZString(@"use your MIDI devices, including changing their settings");
    }
    if (permissions & WebPermissionMIDI) {
        return LZString(@"use your MIDI devices");
    }
    return LZString(@"show notifications");
}

/* One question on a tab's window; the answer is remembered per permission. */
@interface PMQuestion : NSObject
{
@public
    NSString *site;
    WebPermissions permissions;
    id<WebPermissionDecisionListener> listener;
}
@end

@implementation PMQuestion
- (void)dealloc
{
    [site release];
    [(id)listener release];
    [super dealloc];
}

- (void)alertDidEnd:(NSAlert *)alert returnCode:(NSInteger)code contextInfo:(void *)info
{
    BOOL allow = (code == NSAlertFirstButtonReturn);
    NSEnumerator *e = [PMPermissions() objectEnumerator];
    NSNumber *p;

    (void)info;
    [[alert window] orderOut:nil];
    while ((p = [e nextObject])) {
        if (permissions & [p unsignedIntegerValue]) {
            PMSetDecisionForSite(site, [p unsignedIntegerValue], allow ? PMAllow : PMBlock);
        }
    }
    if (allow) {
        [listener allow];
    } else {
        [listener deny];
    }
    [alert release];
    [self release];
}
@end

@implementation BrowserTab (Permissions)

- (void)webView:(WebView *)sender decidePermissions:(WebPermissions)permissions
      forOrigin:(NSString *)origin decisionListener:(id<WebPermissionDecisionListener>)listener
{
    NSString *site = SDSiteForHost([[NSURL URLWithString:origin] host]);
    NSWindow *window = [_controller window];
    NSEnumerator *e = [PMPermissions() objectEnumerator];
    WebPermissions unanswered = 0;
    NSNumber *p;
    PMQuestion *q;
    NSAlert *alert;

    (void)sender;
    if (!site) {
        [listener deny];
        return;
    }
    while ((p = [e nextObject])) {
        WebPermissions one = [p unsignedIntegerValue];
        if (!(permissions & one)) {
            continue;
        }
        switch (PMDecisionForSite(site, one)) {
        case PMBlock:
            [listener deny];
            return;
        case PMAsk:
            unanswered |= one;
            break;
        case PMAllow:
            break;
        }
    }
    if (!unanswered) {
        [listener allow];
        return;
    }
    /* A question for a tab in the background, or under another sheet,
       would be about a page the user is not looking at: no, this time. */
    if ([[_item tabView] selectedTabViewItem] != _item || [window attachedSheet]) {
        [listener deny];
        return;
    }

    q = [[PMQuestion alloc] init];
    q->site = [site copy];
    q->permissions = unanswered;
    q->listener = [(id)listener retain];
    alert = [[NSAlert alloc] init];
    [alert setMessageText:[NSString stringWithFormat:LZString(@"Allow “%@” to %@?"), site,
                                                     whatIsAsked(permissions)]];
    [alert setInformativeText:LZString(@"Browser remembers your answer for this site. "
                                       @"You can change it from the lock in the address field.")];
    [alert addButtonWithTitle:LZString(@"Allow")];
    [alert addButtonWithTitle:LZString(@"Don't Allow")];
    [alert beginSheetModalForWindow:window modalDelegate:q
                     didEndSelector:@selector(alertDidEnd:returnCode:contextInfo:)
                        contextInfo:NULL];
}


/* WebKit keeps what was allowed, so nothing is stored here; the question is
   only shown for the tab in front, as the others are. */
- (void)webView:(WebView *)sender decideStorageAccessForDomain:(NSString *)domain
         onSite:(NSString *)site decisionListener:(id<WebPermissionDecisionListener>)listener
{
    NSWindow *window = [_controller window];
    PMQuestion *q;
    NSAlert *alert;

    (void)sender;
    if ([[_item tabView] selectedTabViewItem] != _item || [window attachedSheet]) {
        [listener deny];
        return;
    }
    q = [[PMQuestion alloc] init];
    q->site = [site copy];
    q->permissions = 0;
    q->listener = [(id)listener retain];
    alert = [[NSAlert alloc] init];
    [alert setMessageText:[NSString stringWithFormat:
        LZString(@"Allow “%@” to use its cookies and website data on “%@”?"), domain, site]];
    [alert setInformativeText:[NSString stringWithFormat:
        LZString(@"This lets it sign you in or remember you here, as a sign-in box from another site "
                 @"needs to. It also lets “%@” see that you use “%@”."), domain, site]];
    [alert addButtonWithTitle:LZString(@"Allow")];
    [alert addButtonWithTitle:LZString(@"Don't Allow")];
    [alert beginSheetModalForWindow:window modalDelegate:q
                     didEndSelector:@selector(alertDidEnd:returnCode:contextInfo:)
                        contextInfo:NULL];
}

@end
