/*
 * Copyright (C) 2026 Joseph Maloney <pkgdemonteam@gmail.com>
 * SPDX-License-Identifier: MIT
 *
 * Web apps (nextbsd/nextbsd#785): File → Add to Dock… makes the current
 * site an app of its own, as Safari does on macOS.
 *
 * A web app is a bundle in ~/Applications, <Name>.app, whatever domain or
 * folder its Browser is in:
 *   <folder>/<Name>.bin             a copy of Browser's program, in a folder
 *                                   for each architecture Browser was built
 *                                   for (<cpu>-freebsd/ng-gnu-gnu)
 *   <folder>/<Name>, <Name>         the start script: WebKit is loaded from
 *                                   wherever the web app's Browser loads it
 *   Resources/Info-gnustep.plist    NSExecutable, NSIcon, CFBundleName,
 *                                   CFBundleIdentifier org.nextbsd.webapp.*,
 *                                   NBWebAppURL (the site), NBWebAppBrowser
 *                                   (the Browser.app it was made from)
 *   Resources/<Name>.tiff           the site's icon
 * Because the program runs from that bundle, it is the main bundle: the
 * process, the Dock tile and the window list are the web app's, and
 * WebKit keeps its cookies under its own identifier
 * (~/Library/WebKit/org.nextbsd.webapp.*), apart from Browser's logins.
 * Browser sees NBWebAppURL and opens the site in app mode: one window, no
 * tabs, toolbar or address bar.
 */

#import <AppKit/AppKit.h>

@class WebView;

/* Is this process a web app (its main bundle has NBWebAppURL)? */
BOOL WAIsWebApp(void);
/* The web app's site and name. */
NSString *WAStartURL(void);
NSString *WAName(void);
/* The Browser.app a web app was made from, or another if it is gone. */
NSString *WABrowserBundle(void);

/* The path of a file in Browser's Resources, or nil. A web app has only its
   icon in its own: what Browser reads as it runs comes from the Browser.app
   the web app was made from. */
NSString *WAPathForResource(NSString *name, NSString *type);

/* A web app's start script put its Browser's WebKit first in
   LD_LIBRARY_PATH: put it back as it was, so nothing the web app starts
   inherits it. Call first thing in main(). */
void WARestoreEnvironment(void);

/* A web app's process is named <Name>, not <Name>.bin. Call in main(),
   before NSApplication. */
void WANameProcess(void);

/* A web app whose Browser has been updated copies Browser's programs
   over its own and starts again, so it never runs old code. Call first
   thing in main(). */
void WAUpdateExecutable(int argc, char **argv);

/* Browser, as it starts: give web apps that can't start (made by an older
   Browser, or their Browser is gone) its programs and start script. */
void WARepairWebApps(void);

/* File → Add to Dock…: ask for the name (and show the site's icon), make
   the web app for `view`'s page and keep it in the Dock. */
void WAAddToDock(WebView *view, NSString *title, NSWindow *parent);

/* Open `url` in Browser itself (a web app's "Open in Browser"). */
void WAOpenInBrowser(NSString *url);
