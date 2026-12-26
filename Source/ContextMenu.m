/*
 * Copyright (C) 2026 Joseph Maloney <pkgdemonteam@gmail.com>
 * SPDX-License-Identifier: MIT
 */

#import "ContextMenu.h"
#import "URLFetch.h"
#import "BrowserWindowController.h"
#import "BrowserTab.h"
#import "BrowserFeatures.h"
#import "Downloads.h"
#import "SearchEngines.h"
#import "Localized.h"

/* What is at (x, y), given as fractions of the view: {seen: the page has
 * had the right click, prevented: it handled it itself, link, linkText, image, alt, editable, selection:
 * the selected text when the point is on it}. */
static NSString *const ElementScript =
@"(function(fx,fy){\n"
    @"var x=fx*innerWidth,y=fy*innerHeight,r={};\n"
    @"var c=window.__nbCtx;\n"
    @"r.seen=!!c;r.prevented=!!(c&&c.e&&c.e.defaultPrevented);\n"
    @"var el=document.elementFromPoint(x,y);\n"
    @"while(el&&el.shadowRoot&&el.shadowRoot.elementFromPoint){var e2=el.shadowRoot.elementFromPoint(x,y);if(!e2||e2===el)break;el=e2;}\n"
    @"if(el){\n"
    @"var a=el.closest?el.closest('a[href]'):null;\n"
    @"if(a&&a.href&&!/^javascript:/i.test(a.href)){r.link=a.href;r.linkText=(a.textContent||'').trim().slice(0,200);}\n"
    @"var img=el.tagName==='IMG'?el:null;\n"
    @"if(!img&&el.tagName==='PICTURE')img=el.querySelector('img');\n"
    @"if(img&&(img.currentSrc||img.src)){r.image=img.currentSrc||img.src;r.alt=img.alt||'';}\n"
    @"r.editable=!!(el.isContentEditable||/^(INPUT|TEXTAREA)$/.test(el.tagName));\n"
    @"}\n"
    @"var s=getSelection(),t=String(s||'');\n"
    @"if(t.trim().length&&s.rangeCount){\n"
    @"for(var i=0;i<s.rangeCount&&!r.selection;i++){\n"
    @"var rs=s.getRangeAt(i).getClientRects();\n"
    @"for(var j=0;j<rs.length;j++){var q=rs[j];if(x>=q.left-2&&x<=q.right+2&&y>=q.top-2&&y<=q.bottom+2){r.selection=t;break;}}\n"
    @"}\n"
    @"}\n"
    @"return JSON.stringify(r);\n"
    @"})\n";

/* The link at (x, y), given as fractions of the view, or "". Smaller than
 * ElementScript: it runs whenever the pointer moves. */
static NSString *const HoverScript =
@"(function(fx,fy){\n"
    @"var el=document.elementFromPoint(fx*innerWidth,fy*innerHeight);\n"
    @"var a=el&&el.closest?el.closest('a[href]'):null;\n"
    @"return a&&a.href&&!/^javascript:/i.test(a.href)?a.href:'';\n"
    @"})\n";

/* A capture listener on the window sees the right click before the page's
 * own handlers; whether they cancelled it is read when Browser asks. */
static NSString *const ContextListenerScript =
    @"(function(){if(window.__nbCtxL)return;window.__nbCtxL=1;"
     "window.addEventListener('contextmenu',function(e){"
     "window.__nbCtx={t:Date.now(),e:e};},true);})();";

/* Before the click goes to the page: forget the last one. */
static NSString *const ForgetClickScript = @"window.__nbCtx=null;";

void CMInstallPageScript(WebView *w)
{
    [w evaluateJavaScript:ContextListenerScript completionHandler:nil];
}

/* ---- the menu's actions ---- */

@interface ContextMenuTarget : NSObject
{
@public
    WebView      *view;
    NSDictionary *info;
}
@end

static ContextMenuTarget *sTarget;   /* the last menu's */

static BrowserWindowController *controllerOf(WebView *w)
{
    id c = [[w window] delegate];
    return [c isKindOfClass:[BrowserWindowController class]] ? c : nil;
}

/* A new tab with the URL; behind the one showing unless front is YES. */
static void openInNewTab(WebView *w, NSString *url, BOOL front)
{
    BrowserWindowController *c = controllerOf(w);
    if (!c || ![url length]) return;
    BrowserTab *cur = [c _currentTab];
    BrowserTab *t = [c newTabReturningTab];
    [t loadURLString:url];
    if (!front && cur)
        [[c tabView] selectTabViewItem:[cur tabViewItem]];
    else
        [[c window] makeFirstResponder:[t webView]];   /* the field shows the URL */
}

static void copyString(NSString *s)
{
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [pb setString:s forType:NSStringPboardType];
}

static NSString *shortText(NSString *s, NSUInteger max)
{
    NSArray *words = [s componentsSeparatedByCharactersInSet:
                         [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableArray *w = [NSMutableArray array];
    for (NSString *x in words)
        if ([x length]) [w addObject:x];
    s = [w componentsJoinedByString:@" "];
    if ([s length] > max)
        s = [[s substringToIndex:max - 1] stringByAppendingString:@"…"];
    return s;
}

@implementation ContextMenuTarget

- (void)dealloc
{
    [view release];
    [info release];
    [super dealloc];
}

- (NSString *)link  { return [info objectForKey:@"link"]; }
- (NSString *)image { return [info objectForKey:@"image"]; }

- (void)openLinkInNewTab:(id)s    { (void)s; openInNewTab(view, [self link], NO); }
- (void)openLinkInNewWindow:(id)s { (void)s; [BrowserWindowController openNewWindowWithURL:[self link]]; }
- (void)downloadLinkedFile:(id)s  { (void)s; [[DownloadManager sharedManager] downloadURL:[self link] toPath:nil]; }
- (void)copyLink:(id)s            { (void)s; copyString([self link]); }
- (void)copySelection:(id)s       { (void)s; copyString([info objectForKey:@"selection"]); }

- (void)saveImage:(id)s
{
    (void)s;
    NSString *url = [self image];
    NSString *name = [[[NSURL URLWithString:url] path] lastPathComponent];
    if (![name length] || [url hasPrefix:@"data:"]) name = @"image";
    if (![[name pathExtension] length]) name = [name stringByAppendingPathExtension:@"png"];

    NSSavePanel *panel = [NSSavePanel savePanel];
    [panel setTitle:LZString(@"Save Image")];
    NSString *dl = [NSHomeDirectory() stringByAppendingPathComponent:@"Downloads"];
    if ([panel runModalForDirectory:dl file:name] == NSOKButton)
        [[DownloadManager sharedManager] downloadURL:url toPath:[panel filename]];
}

/* The image is fetched again, off the main thread, then put on the
 * pasteboard. */
- (void)_fetchImage:(NSString *)url
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSData *d = UFDataAtURL([NSURL URLWithString:url]);
    [self performSelectorOnMainThread:@selector(_putImage:) withObject:d waitUntilDone:NO];
    [pool release];
}

- (void)_putImage:(NSData *)d
{
    NSImage *img = d ? [[[NSImage alloc] initWithData:d] autorelease] : nil;
    NSData *tiff = [img TIFFRepresentation];
    if (!tiff) {
        NSBeep();
        return;
    }
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb declareTypes:[NSArray arrayWithObject:NSTIFFPboardType] owner:nil];
    [pb setData:tiff forType:NSTIFFPboardType];
}

- (void)copyImage:(id)s
{
    (void)s;
    [NSThread detachNewThreadSelector:@selector(_fetchImage:) toTarget:self withObject:[self image]];
}

- (void)searchSelection:(id)s
{
    (void)s;
    openInNewTab(view, SEURLForTerms(shortText([info objectForKey:@"selection"], 500)), YES);
}

- (void)cutText:(id)s   { [view cut:s]; }
- (void)copyText:(id)s  { [view copy:s]; }
- (void)pasteText:(id)s { [view paste:s]; }
- (void)back:(id)s      { [view goBack:s]; }
- (void)forward:(id)s   { [view goForward:s]; }
- (void)reloadPage:(id)s { [view reload:s]; }

@end

static void addItem(NSMenu *m, NSString *title, SEL sel, BOOL enabled)
{
    NSMenuItem *i = (NSMenuItem *)[m addItemWithTitle:title action:sel keyEquivalent:@""];
    [i setTarget:sTarget];
    [i setEnabled:enabled];
}

static NSMenu *menuFor(WebView *w, NSDictionary *info)
{
    [sTarget release];
    sTarget = [[ContextMenuTarget alloc] init];
    sTarget->view = [w retain];
    sTarget->info = [info retain];

    NSMenu *m = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    [m setAutoenablesItems:NO];
    NSString *link = [info objectForKey:@"link"];
    NSString *image = [info objectForKey:@"image"];
    NSString *sel = [info objectForKey:@"selection"];
    BOOL editable = [[info objectForKey:@"editable"] boolValue];

    if ([link length]) {
        addItem(m, LZString(@"Open Link in New Tab"), @selector(openLinkInNewTab:), YES);
        addItem(m, LZString(@"Open Link in New Window"), @selector(openLinkInNewWindow:), YES);
        addItem(m, LZString(@"Download Linked File"), @selector(downloadLinkedFile:), YES);
        addItem(m, LZString(@"Copy Link"), @selector(copyLink:), YES);
    }
    if ([image length]) {
        if ([m numberOfItems]) [m addItem:[NSMenuItem separatorItem]];
        addItem(m, LZString(@"Save Image…"), @selector(saveImage:), YES);
        addItem(m, LZString(@"Copy Image"), @selector(copyImage:), YES);
    }
    if (editable) {
        if ([m numberOfItems]) [m addItem:[NSMenuItem separatorItem]];
        addItem(m, LZString(@"Cut"), @selector(cutText:), [sel length] > 0);
        addItem(m, LZString(@"Copy"), @selector(copyText:), [sel length] > 0);
        addItem(m, LZString(@"Paste"), @selector(pasteText:), YES);
    } else if ([sel length]) {
        if ([m numberOfItems]) [m addItem:[NSMenuItem separatorItem]];
        addItem(m, LZString(@"Copy"), @selector(copySelection:), YES);
        addItem(m, [NSString stringWithFormat:LZString(@"Search %@ for “%@”"), SECurrentEngineName(),
                       shortText(sel, 28)], @selector(searchSelection:), YES);
    }
    if (![m numberOfItems]) {
        addItem(m, LZString(@"Back"), @selector(back:), [w canGoBack]);
        addItem(m, LZString(@"Forward"), @selector(forward:), [w canGoForward]);
        addItem(m, LZString(@"Reload"), @selector(reloadPage:), YES);
    }
    return m;
}

@implementation BrowserWebView

/* Run a script in the page and wait for its answer (briefly): the menu has
 * to open while the button is still down. */
- (NSDictionary *)_ask:(NSString *)script
{
    NSMutableArray *box = [NSMutableArray array];
    [self evaluateJavaScript:script completionHandler:^(NSString *result, NSError *error) {
        [box addObject:(!error && result) ? result : @""];
    }];
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:1.0];
    while (![box count] && [limit timeIntervalSinceNow] > 0)
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    if (![box count]) return nil;

    id info = nil;
    NS_DURING
        info = [NSJSONSerialization JSONObjectWithData:
                   [[box objectAtIndex:0] dataUsingEncoding:NSUTF8StringEncoding]
                                               options:0 error:NULL];
    NS_HANDLER
        info = nil;
    NS_ENDHANDLER
    return [info isKindOfClass:[NSDictionary class]] ? info : nil;
}

/* What is under the event's point. With wait, give the page a moment to
 * have had the right click (it reaches the page on its own path, so it
 * can arrive after the question). */
- (NSDictionary *)_elementAt:(NSEvent *)e waitForClick:(BOOL)wait
{
    NSRect b = [self bounds];
    if (NSWidth(b) < 1 || NSHeight(b) < 1) return nil;
    NSPoint p = [self convertPoint:[e locationInWindow] fromView:nil];
    double fx = (p.x - NSMinX(b)) / NSWidth(b);
    double fy = [self isFlipped] ? (p.y - NSMinY(b)) / NSHeight(b)
                                 : (NSMaxY(b) - p.y) / NSHeight(b);
    NSString *script = [NSString stringWithFormat:@"%@(%f,%f)", ElementScript, fx, fy];

    NSDictionary *info = [self _ask:script];
    int tries;
    for (tries = 0; wait && info && ![[info objectForKey:@"seen"] boolValue] && tries < 10; tries++) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];
        info = [self _ask:script];
    }
    return info;
}

- (void)rightMouseDown:(NSEvent *)e
{
    /* The page sees the right click first, and can handle it itself. */
    [self evaluateJavaScript:ForgetClickScript completionHandler:nil];
    [super rightMouseDown:e];
    NSDictionary *info = [self _elementAt:e waitForClick:YES];
    if (!info || [[info objectForKey:@"prevented"] boolValue])
        return;
    [NSMenu popUpContextMenu:menuFor(self, info) withEvent:e forView:self];
    /* The menu took the button's release: give the page one. */
    [super rightMouseUp:[NSEvent mouseEventWithType:NSRightMouseUp
                                           location:[e locationInWindow]
                                      modifierFlags:[e modifierFlags]
                                          timestamp:[e timestamp]
                                       windowNumber:[e windowNumber]
                                            context:nil
                                        eventNumber:[e eventNumber]
                                         clickCount:1
                                           pressure:0.0]];
}

/* The status line names the link under the pointer. The page is asked
 * without waiting, so the window keeps answering; a move while a question
 * is out is asked about when the answer comes. */
- (void)_askHover
{
    NSString *script;

    if (_hoverAsking) {
        _hoverAgain = YES;
        return;
    }
    _hoverAsking = YES;
    script = [NSString stringWithFormat:@"%@(%f,%f)", HoverScript, _hoverX, _hoverY];
    [self retain];
    [self evaluateJavaScript:script completionHandler:^(NSString *result, NSError *error) {
        id controller = [[self window] delegate];
        _hoverAsking = NO;
        if ([controller respondsToSelector:@selector(showHoveredLink:)]) {
            [controller showHoveredLink:(!error && [result length]) ? result : nil];
        }
        if (_hoverAgain) {
            _hoverAgain = NO;
            [self _askHover];
        }
        [self release];
    }];
}

- (void)mouseMoved:(NSEvent *)e
{
    NSRect b = [self bounds];
    NSPoint p = [self convertPoint:[e locationInWindow] fromView:nil];

    [super mouseMoved:e];
    if (NSWidth(b) < 1 || NSHeight(b) < 1) {
        return;
    }
    _hoverX = (p.x - NSMinX(b)) / NSWidth(b);
    _hoverY = [self isFlipped] ? (p.y - NSMinY(b)) / NSHeight(b)
                               : (NSMaxY(b) - p.y) / NSHeight(b);
    if (_hoverX < 0 || _hoverX > 1 || _hoverY < 0 || _hoverY > 1) {
        id controller = [[self window] delegate];
        if ([controller respondsToSelector:@selector(showHoveredLink:)]) {
            [controller showHoveredLink:nil];
        }
        return;
    }
    [self _askHover];
}

/* Command-click on a link, or a middle click: a new tab, behind this one
 * (in front with Shift); the page doesn't see the click. Anywhere else the
 * click goes to the page as usual. */
- (BOOL)_openLinkForClick:(NSEvent *)e
{
    NSString *link = [[self _elementAt:e waitForClick:NO] objectForKey:@"link"];

    if (![link length] || ![controllerOf(self) openURLString:link forClick:e]) {
        return NO;
    }
    _swallowMouseUp = YES;
    return YES;
}

- (void)mouseDown:(NSEvent *)e
{
    if (([e modifierFlags] & (NSCommandKeyMask | NSAlternateKeyMask)) && [e clickCount] == 1
        && [self _openLinkForClick:e]) {
        return;
    }
    [super mouseDown:e];
}

- (void)otherMouseDown:(NSEvent *)e
{
    if ([e buttonNumber] == 2 && [self _openLinkForClick:e]) {
        return;
    }
    [super otherMouseDown:e];
}

- (void)otherMouseUp:(NSEvent *)e
{
    if (_swallowMouseUp) {
        _swallowMouseUp = NO;
        return;
    }
    [super otherMouseUp:e];
}

- (void)mouseUp:(NSEvent *)e
{
    if (_swallowMouseUp) {
        _swallowMouseUp = NO;
        return;
    }
    [super mouseUp:e];
}

@end
