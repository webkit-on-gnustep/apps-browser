/*
 * Copyright (C) 2026 Joseph Maloney <pkgdemonteam@gmail.com>
 * SPDX-License-Identifier: MIT
 */

#import <AppKit/AppKit.h>
#import "BrowserWindowController.h"
#import "WebApp.h"
#import "BrowserFeatures.h"
#import "BookmarksHistory.h"
#import "WebInspector.h"
#import "FullScreen.h"
#import "Preferences.h"
#import "Session.h"
#import "Privacy.h"
#import "ContentBlocking.h"
#import "SiteData.h"
#import "WebsitesWindow.h"
#import "Localized.h"

@interface AppDelegate : NSObject
{ NSString *_startURL; BOOL _headless; NSString *_shotPath; }
- (void)setStartURL:(NSString *)u;
- (void)setShotPath:(NSString *)p;
@end

/* A submenu of menu, as the global menu bar shows only submenus as menus:
   an item without one would sit loose in the bar. */
static NSMenu *addSubmenu(NSMenu *menu, NSString *title)
{
    NSMenu *sub = [[[NSMenu alloc] initWithTitle:title] autorelease];
    NSMenuItem *item = (NSMenuItem *)[menu addItemWithTitle:title action:NULL keyEquivalent:@""];

    [menu setSubmenu:sub forItem:item];
    return sub;
}

/* The application menu under the app's name: About, Hide, Quit. */
static void addAppMenu(NSMenu *menu, NSString *name)
{
    NSMenu *app = addSubmenu(menu, name);

    [app addItemWithTitle:[NSString stringWithFormat:LZString(@"About %@"), name]
                   action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    [app addItem:[NSMenuItem separatorItem]];
    [app addItemWithTitle:[NSString stringWithFormat:LZString(@"Hide %@"), name]
                   action:@selector(hide:) keyEquivalent:@"h"];
    [app addItemWithTitle:LZString(@"Hide Others") action:@selector(hideOtherApplications:) keyEquivalent:@""];
    [app addItemWithTitle:LZString(@"Show All") action:@selector(unhideAllApplications:) keyEquivalent:@""];
    [app addItem:[NSMenuItem separatorItem]];
    [app addItemWithTitle:[NSString stringWithFormat:LZString(@"Quit %@"), name]
                   action:@selector(terminate:) keyEquivalent:@"q"];
}

/* After About, where every application has it; a web app has none. */
static void addPreferencesItem(NSMenu *app)
{
    [app insertItemWithTitle:LZString(@"Preferences…") action:@selector(showPreferences:)
               keyEquivalent:@"," atIndex:1];
    /* Next to the settings, where people look for what sites keep. */
    [app insertItemWithTitle:LZString(@"Cookies and Website Data") action:@selector(showWebsites:)
               keyEquivalent:@"" atIndex:2];
    [app insertItem:[NSMenuItem separatorItem] atIndex:1];
}

static void addEditMenu(NSMenu *menu)
{
    NSMenu *edit = addSubmenu(menu, LZString(@"Edit"));

    [edit addItemWithTitle:LZString(@"Cut")       action:@selector(cut:)       keyEquivalent:@"x"];
    [edit addItemWithTitle:LZString(@"Copy")      action:@selector(copy:)      keyEquivalent:@"c"];
    [edit addItemWithTitle:LZString(@"Paste")     action:@selector(paste:)     keyEquivalent:@"v"];
    [edit addItemWithTitle:LZString(@"Select All") action:@selector(selectAll:) keyEquivalent:@"a"];
}

/* Where Chrome has it, so the shortcut people know works here too. */
static void addDeveloperMenu(NSMenu *view)
{
    NSMenu *developer = addSubmenu(view, LZString(@"Developer"));
    NSMenuItem *tools = (NSMenuItem *)[developer addItemWithTitle:LZString(@"Developer Tools")
                                                           action:@selector(showDeveloperTools:)
                                                    keyEquivalent:@"i"];

    [tools setKeyEquivalentModifierMask:NSCommandKeyMask | NSAlternateKeyMask];
    tools = (NSMenuItem *)[developer addItemWithTitle:LZString(@"View Source")
                                               action:@selector(viewSource:) keyEquivalent:@"u"];
    [tools setKeyEquivalentModifierMask:NSCommandKeyMask | NSAlternateKeyMask];
    [developer addItem:[NSMenuItem separatorItem]];
    [[developer addItemWithTitle:LZString(@"Web MIDI Test Page") action:@selector(openTestPage:)
                   keyEquivalent:@""] setRepresentedObject:@"WebMIDITest"];
    [[developer addItemWithTitle:LZString(@"Web Serial Test Page") action:@selector(openTestPage:)
                   keyEquivalent:@""] setRepresentedObject:@"WebSerialTest"];
}

/* Full screen and Developer Tools also answer to F11 and F12, as in Chrome
   (BrowserWindowController.m); a menu item has room for one shortcut. */
static void addFullScreenItem(NSMenu *view)
{
    NSMenuItem *item = (NSMenuItem *)[view addItemWithTitle:LZString(@"Enter Full Screen")
                                                     action:@selector(toggleFullScreen:)
                                              keyEquivalent:@"F"];

    [item setKeyEquivalentModifierMask:NSCommandKeyMask];
}

static NSMenu *buildMenu(void)
{
    NSMenu *menu = [[NSMenu alloc] initWithTitle:LZString(@"Browser")];
    NSMenu *file, *view;

    addAppMenu(menu, LZString(@"Browser"));
    addPreferencesItem([[menu itemAtIndex:0] submenu]);
    file = addSubmenu(menu, LZString(@"File"));
    [file addItemWithTitle:LZString(@"New Window") action:@selector(newWindow:) keyEquivalent:@"n"];
    [file addItemWithTitle:LZString(@"New Private Window") action:@selector(newPrivateWindow:)
             keyEquivalent:@"N"];
    [file addItemWithTitle:LZString(@"New Tab")    action:@selector(newTab:)    keyEquivalent:@"t"];
    [file addItemWithTitle:LZString(@"Open Location…") action:@selector(focusURLField:) keyEquivalent:@"l"];
    [file addItem:[NSMenuItem separatorItem]];
    [file addItemWithTitle:LZString(@"Close Tab")  action:@selector(closeTab:)  keyEquivalent:@"w"];
    [file addItem:[NSMenuItem separatorItem]];
    [file addItemWithTitle:LZString(@"Add to Dock…") action:@selector(addToDock:) keyEquivalent:@""];
    addEditMenu(menu);
    /* Back and Forward are in the History menu (BookmarksHistory.h). */
    view = addSubmenu(menu, LZString(@"View"));
    [view addItemWithTitle:LZString(@"Reload")     action:@selector(reloadOrStop:) keyEquivalent:@"r"];
    addFullScreenItem(view);
    addDeveloperMenu(view);
    BFAddMenuItems(menu);   /* Find, View, Window › Downloads (BrowserFeatures.h) */
    [[[menu itemWithTitle:LZString(@"Window")] submenu] addItemWithTitle:LZString(@"Cookies and Website Data")
                                                        action:@selector(showWebsites:)
                                                 keyEquivalent:@""];
    return [menu autorelease];
}

/* A web app's menu: its own name, no tabs, Open in Browser. */
static NSMenu *buildWebAppMenu(void)
{
    NSMenu *menu = [[NSMenu alloc] initWithTitle:WAName()];
    NSMenu *file, *view;

    addAppMenu(menu, WAName());
    file = addSubmenu(menu, LZString(@"File"));
    [file addItemWithTitle:LZString(@"New Window") action:@selector(newWindow:) keyEquivalent:@"n"];
    [file addItemWithTitle:LZString(@"Open in Browser") action:@selector(openInBrowser:) keyEquivalent:@"o"];
    [file addItem:[NSMenuItem separatorItem]];
    [file addItemWithTitle:LZString(@"Close Window") action:@selector(performClose:) keyEquivalent:@"w"];
    addEditMenu(menu);
    view = addSubmenu(menu, LZString(@"View"));
    [view addItemWithTitle:LZString(@"Reload")     action:@selector(reloadOrStop:) keyEquivalent:@"r"];
    [view addItemWithTitle:LZString(@"Back")       action:@selector(goBack:)    keyEquivalent:@"["];
    [view addItemWithTitle:LZString(@"Forward")    action:@selector(goForward:) keyEquivalent:@"]"];
    addFullScreenItem(view);
    addDeveloperMenu(view);
    return [menu autorelease];
}

@implementation AppDelegate
- (void)setStartURL:(NSString *)u { _startURL = [u copy]; }

/* GNUstep hands every non-option argument to -application:openFile:, the start
 * URL included; without this it reports an empty error alert. The start URL is
 * already open, so accept it; open anything else (a file from Workspace) in a
 * new window. */
- (BOOL)application:(NSApplication *)app openFile:(NSString *)file
{
    (void)app;
    if ([file isEqualToString:_startURL])
        return YES;
    if ([file isAbsolutePath])
        file = [[NSURL fileURLWithPath:file] absoluteString];
    [BrowserWindowController openNewWindowWithURL:file];
    return YES;
}
/* A link opened through NSWorkspace from another application: the URL
 * Browser was launched for (-GSOpenURL) is already open as the start URL;
 * while Browser runs, every other one gets a window of its own, as a file
 * does. */
- (BOOL)application:(NSApplication *)app openURL:(NSURL *)url
{
    (void)app;
    if ([[url absoluteString] isEqualToString:_startURL]) {
        return YES;
    }
    [BrowserWindowController openNewWindowWithURL:[url absoluteString]];
    return YES;
}
- (void)setShotPath:(NSString *)p { _shotPath = [p copy]; _headless = YES; }

- (void)openFirstWindow
{
    NSArray *forget = SDForgetSites();

    /* Sites to forget are forgotten before any page can use what they
       kept: after a crash, quitting did not get to it. */
    if ([forget count] && !_headless) {
        SDForget(forget, ^{
            [self _openFirstWindow];
        });
        return;
    }
    [self _openFirstWindow];
}

- (void)_openFirstWindow
{
    if (!_headless && BSRestoreSession()) {
        /* A page Browser was started for comes on top of last time's. */
        if (_startURL) {
            BrowserWindowController *c = [[BrowserWindowController windowControllers] lastObject];
            [[c newTabReturningTab] loadURLString:_startURL];
        }
        return;
    }
    [BrowserWindowController openNewWindowWithURL:_startURL ? _startURL
        : [[NSUserDefaults standardUserDefaults] stringForKey:@"Homepage"]];
    if (_headless)
        [self performSelector:@selector(snapshot) withObject:nil afterDelay:8.0];
}
- (BOOL)isHeadless { return _headless; }
- (void)applicationDidFinishLaunching:(NSNotification *)n { (void)n; }
- (void)applicationWillTerminate:(NSNotification *)n { (void)n; BSSessionWillEnd(); }

/* Sites to forget go before Browser does; it quits once they are gone. */
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app
{
    static BOOL forgotten;
    NSArray *forget = SDForgetSites();

    /* Replying asks again. */
    if (![forget count] || forgotten) {
        return NSTerminateNow;
    }
    SDForget(forget, ^{
        forgotten = YES;
        [app replyToApplicationShouldTerminate:YES];
    });
    return NSTerminateLater;
}

/* Capture the whole window (chrome + page) so we can see the real UI. */
- (void)snapshot
{
    /* The first browser window: on NextBSD the menu is a window too. */
    NSWindow *win = nil;
    for (NSWindow *w in [NSApp windows])
        if ([[w delegate] isKindOfClass:[BrowserWindowController class]]) { win = w; break; }
    NSView *cv = [win contentView];
    if (!cv) { NSLog(@"no window to capture"); [NSApp terminate:nil]; return; }

    [cv lockFocus];
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
        initWithFocusedViewRect:[cv bounds]];
    [cv unlockFocus];

    NSData *png = [rep representationUsingType:NSPNGFileType properties:nil];
    [png writeToFile:_shotPath atomically:YES];
    NSLog(@"wrote %@ (%lu bytes)", _shotPath, (unsigned long)[png length]);
    [rep release];
    [NSApp terminate:nil];
}

/* Route menu actions to the key window's controller. */
- (BrowserWindowController *)_controller
{
    NSWindow *w = [NSApp keyWindow];
    if (!w) w = [[NSApp windows] count] ? [[NSApp windows] objectAtIndex:0] : nil;
    return (BrowserWindowController *)[w delegate];
}
- (void)newWindow:(id)s
{
    (void)s;
    [BrowserWindowController openNewWindowWithURL:WAIsWebApp() ? WAStartURL() : nil];
}
- (void)newPrivateWindow:(id)s
{
    (void)s;
    [BrowserWindowController openNewPrivateWindow];
}
- (void)showPreferences:(id)s { (void)s; BPShowPreferences(); }
- (void)showWebsites:(id)s { (void)s; SDShowWebsites(); }
- (void)addToDock:(id)s   { [[self _controller] addToDock:s]; }
- (void)openInBrowser:(id)s { [[self _controller] openInBrowser:s]; }
- (void)newTab:(id)s      { [[self _controller] newTab:s]; }
- (void)closeTab:(id)s    { [[self _controller] closeTab:s]; }
- (void)goBack:(id)s      { [[self _controller] goBack:s]; }
- (void)goForward:(id)s   { [[self _controller] goForward:s]; }
- (void)reloadOrStop:(id)s { [[self _controller] reloadOrStop:s]; }
- (void)focusURLField:(id)s { [[self _controller] focusURLField:s]; }
- (void)showDeveloperTools:(id)s
{
    WebView *view = [[[self _controller] _currentTab] webView];

    (void)s;
    if (!view) {
        NSBeep();
        return;
    }
    /* Like Chrome, the same shortcut closes the inspector again. */
    if (WIIsInspectorURL([view mainFrameURL])) {
        [[view window] performClose:nil];
        return;
    }
    WIFindInspector([view mainFrameURL], [view mainFrameTitle],
                    self, @selector(openInspector:));
}
/* The bytes of a page in the encoding the page says it has: the common
   Western ones by name, UTF-8 for the rest, which most pages are. */
static NSString *decodeSource(NSData *data, NSString *charset)
{
    NSString *c = [charset lowercaseString];
    NSStringEncoding e = NSUTF8StringEncoding;
    NSString *s;

    if ([c isEqualToString:@"windows-1252"] || [c isEqualToString:@"iso-8859-1"]) {
        e = NSWindowsCP1252StringEncoding;
    } else if ([c isEqualToString:@"iso-8859-15"]) {
        e = NSISOLatin9StringEncoding;
    }
    s = [[[NSString alloc] initWithData:data encoding:e] autorelease];
    /* Bytes that are not what the page claims: said so, not guessed at. */
    return s ? s : [NSString stringWithFormat:LZString(@"[The page's source is not valid %@ text.]"),
                                              charset ? charset : @"UTF-8"];
}

static NSString *escapeHTML(NSString *s)
{
    s = [s stringByReplacingOccurrencesOfString:@"&" withString:@"&amp;"];
    s = [s stringByReplacingOccurrencesOfString:@"<" withString:@"&lt;"];
    return [s stringByReplacingOccurrencesOfString:@">" withString:@"&gt;"];
}

/* Web MIDI and Web Serial are only for secure pages, and a page from
   localhost is one: the bundled test pages are shown as if they came from
   there, so no server has to run to try them. */
- (void)openTestPage:(id)s
{
    NSString *name = [s representedObject];
    NSString *path = [[NSBundle mainBundle] pathForResource:name ofType:@"html"];
    NSString *html = path ? [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding
                                                         error:NULL] : nil;
    BrowserTab *tab;

    if (!html) {
        NSRunAlertPanel(LZString(@"Test Page"), LZString(@"%@.html is missing from Browser's resources."),
                                 @"OK", nil, nil, name);
        return;
    }
    tab = [[self _controller] newTabReturningTab];
    if (!tab) {
        NSBeep();
        return;
    }
    [[tab webView] loadHTMLString:html
                          baseURL:[NSString stringWithFormat:@"http://localhost/%@.html", name]];
}
/* The page's source as the server sent it, in a new tab of this window. */
- (void)viewSource:(id)s
{
    BrowserWindowController *c = [self _controller];
    WebView *view = [[c _currentTab] webView];
    NSString *url = [view mainFrameURL];

    (void)s;
    if (!view || ![url length]) {
        NSBeep();
        return;
    }
    [view evaluateJavaScript:@"document.characterSet" completionHandler:^(NSString *charset, NSError *e) {
        (void)e;
        [view fetchMainResourceData:^(NSData *data) {
            NSString *html;
            if (!data) {
                NSBeep();
                return;
            }
            html = [NSString stringWithFormat:
                @"<html><head><meta charset='utf-8'><title>%@</title></head>"
                 "<body style='margin:8px'><pre style='white-space:pre-wrap;"
                 "font:12px monospace'>%@</pre></body></html>",
                [NSString stringWithFormat:LZString(@"Source of %@"), escapeHTML(url)],
                escapeHTML(decodeSource(data, charset))];
            [[[c newTabReturningTab] webView] loadHTMLString:html baseURL:nil];
        }];
    }];
}
- (void)toggleFullScreen:(id)s
{
    NSWindow *w = [[self _controller] window];

    (void)s;
    /* A page in full screen leaves it, and the window with it. */
    if ([[self _controller] exitPageFullScreen]) {
        return;
    }
    FSSetFullScreen(w, !FSIsFullScreen(w));
}
- (BOOL)validateMenuItem:(NSMenuItem *)item
{
    if ([item action] == @selector(toggleFullScreen:)) {
        NSWindow *w = [[self _controller] window];
        [item setTitle:w && FSIsFullScreen(w) ? LZString(@"Exit Full Screen") : LZString(@"Enter Full Screen")];
        return FSCanFullScreen(w);
    }
    return YES;
}
- (void)openInspector:(NSString *)url
{
    if (!url) {
        NSRunAlertPanel(LZString(@"Developer Tools"), LZString(@"WebKit does not list this page as inspectable."),
                                 @"OK", nil, nil);
        return;
    }
    [BrowserWindowController openNewWindowWithURL:url];
}
@end

int main(int argc, const char **argv)
{
    /* A web app runs Browser's newest code (WebApp.h). */
    WARestoreEnvironment();
    WAUpdateExecutable(argc, (char **)argv);
    WARepairWebApps();
    WANameProcess();
    WIStartInspectorServer();

    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSApplication *app = [NSApplication sharedApplication];

    AppDelegate *d = [AppDelegate new];
    NSString *url = nil, *shot = nil;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--snapshot") && i + 1 < argc) {
            shot = [NSString stringWithUTF8String:argv[++i]];
        } else if (!strcmp(argv[i], "-GSOpenURL") && i + 1 < argc) {
            /* NSWorkspace launches Browser this way for a link; it opens
               in the first window rather than in one of its own beside it. */
            url = [NSString stringWithUTF8String:argv[++i]];
        } else if (argv[i][0] == '-' && i + 1 < argc) {
            /* -Key value sets a default for this run (-GSScaleFactor 2):
               GNUstep reads the pair itself, neither is a page to open. */
            i++;
        } else {
            url = [NSString stringWithUTF8String:argv[i]];
        }
    }
    /* The home page is also what the + button and Cmd-T open. Last
       time's windows come back unless turned off: after a crash they are
       what is missed most. */
    [[NSUserDefaults standardUserDefaults] registerDefaults:
        [NSDictionary dictionaryWithObjectsAndKeys:@"about:blank", @"Homepage",
                         [NSNumber numberWithBool:YES], @"RestoreSession", nil]];
    [d setStartURL:url ? url : WAIsWebApp() ? WAStartURL() : nil];
    if (shot) [d setShotPath:shot];
    /* Pages asking for sans-serif get the classic web face, not Inter,
       the desktop's own font that fontconfig names for sans-serif. The
       inspector asks for the system font and keeps Inter. */
    [[WebPreferences standardPreferences] setSansSerifFontFamily:@"Helvetica"];
    PRApplyPrivacySettings();
    CBStart();

    [app setMainMenu:WAIsWebApp() ? buildWebAppMenu() : buildMenu()];
    if (!WAIsWebApp()) BHInstallMenus([app mainMenu]);   /* Bookmarks, History */
    [app setDelegate:d];

    /* Create the window up front rather than waiting for
     * -applicationDidFinishLaunching:, which does not fire reliably here. */
    [d openFirstWindow];

    if ([d isHeadless]) {
        /* Drive the run loop ourselves so the snapshot path is deterministic. */
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:45];
        while ([deadline timeIntervalSinceNow] > 0) {
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                     beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
        }
    } else {
        [app run];
    }

    [pool release];
    return 0;
}
