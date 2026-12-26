/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* What each site may use: the camera, the microphone, notifications, MIDI
 * devices (Web MIDI, WebMIDI.h) and their system exclusive messages.
 * Browser asks the first time a site wants one and remembers the answer;
 * the site's sheet (the lock) changes it. */
#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>

typedef enum {
    PMAsk,
    PMAllow,
    PMBlock
} PMDecision;

/* The permissions a site can be asked about, in the order they are shown. */
NSArray *PMPermissions(void);   /* NSNumber of WebPermissions, one bit each */
/* The name answers are stored under, and the one that is shown. */
NSString *PMNameOfPermission(WebPermissions permission);
NSString *PMTitleOfPermission(WebPermissions permission);

PMDecision PMDecisionForSite(NSString *site, WebPermissions permission);
/* Every site with an answer remembered for some permission. */
NSArray *PMSitesWithDecisions(void);
/* "Camera allowed, Notifications blocked": a site's remembered answers. */
NSString *PMDecisionsTextForSite(NSString *site);
void PMSetDecisionForSite(NSString *site, WebPermissions permission, PMDecision decision);

/* A pop-up button of Ask / Allow / Block for one permission of site; it
 * stores what the user picks. */
NSPopUpButton *PMDecisionButton(NSString *site, WebPermissions permission, NSRect frame);
