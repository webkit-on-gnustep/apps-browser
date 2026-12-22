/*
 * Copyright (C) 2026 Joseph Maloney <pkgdemonteam@gmail.com>
 * SPDX-License-Identifier: MIT
 */

#import "SheetControls.h"
#import "AppearanceMetrics.h"
#import "Downloads.h"
#import "BrowserWindowController.h"
#import "BrowserTab.h"
#import "BrowserFeatures.h"

NSString *const BrowserDownloadsDidChangeNotification =
    @"BrowserDownloadsDidChangeNotification";

enum { DLRunning = 0, DLDone, DLFailed, DLStopped };

/* ---- one download ---- */

@interface DownloadItem : NSObject
{
@public
    NSString       *url;
    NSString       *path;       /* where it is (being) saved */
    NSString       *name;
    long long       received;
    long long       expected;   /* -1: not known */
    int             state;
    NSString       *error;
    BOOL            native;     /* fetched by Browser, not by a WebView */
    BOOL            stopping;

    WebDownload    *web;        /* while WebKit runs it */
    NSURLConnection *conn;      /* while Browser runs it */
    NSFileHandle   *file;

    double          speed;      /* bytes per second */
    NSTimeInterval  lastTime;
    long long       lastBytes;
}
- (NSDictionary *)plist;
+ (DownloadItem *)itemWithPlist:(NSDictionary *)d;
@end

@implementation DownloadItem

- (void)dealloc
{
    [url release]; [path release]; [name release]; [error release];
    [web release]; [conn release]; [file release];
    [super dealloc];
}

- (NSDictionary *)plist
{
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    if (url)   [d setObject:url forKey:@"URL"];
    if (path)  [d setObject:path forKey:@"Path"];
    if (name)  [d setObject:name forKey:@"Name"];
    if (error) [d setObject:error forKey:@"Error"];
    [d setObject:[NSNumber numberWithLongLong:received] forKey:@"Received"];
    [d setObject:[NSNumber numberWithLongLong:expected] forKey:@"Expected"];
    [d setObject:[NSNumber numberWithInt:state] forKey:@"State"];
    [d setObject:[NSNumber numberWithBool:native] forKey:@"Native"];
    return d;
}

+ (DownloadItem *)itemWithPlist:(NSDictionary *)d
{
    if (![d isKindOfClass:[NSDictionary class]]) return nil;
    DownloadItem *i = [[[DownloadItem alloc] init] autorelease];
    i->url = [[d objectForKey:@"URL"] copy];
    i->path = [[d objectForKey:@"Path"] copy];
    i->name = [[d objectForKey:@"Name"] copy];
    i->error = [[d objectForKey:@"Error"] copy];
    i->received = [[d objectForKey:@"Received"] longLongValue];
    i->expected = [d objectForKey:@"Expected"] ? [[d objectForKey:@"Expected"] longLongValue] : -1;
    i->state = [[d objectForKey:@"State"] intValue];
    i->native = [[d objectForKey:@"Native"] boolValue];
    if (i->state == DLRunning) {
        /* Browser quit while it ran. */
        i->state = DLFailed;
        i->error = [@"Browser quit before it finished" copy];
    }
    return i;
}

@end

/* ---- text ---- */

static NSString *byteText(long long n)
{
    if (n >= 1000000000LL) return [NSString stringWithFormat:@"%.1f GB", n / 1e9];
    if (n >= 1000000LL)    return [NSString stringWithFormat:@"%.1f MB", n / 1e6];
    if (n >= 1000LL)       return [NSString stringWithFormat:@"%.0f KB", n / 1e3];
    return [NSString stringWithFormat:@"%lld bytes", n];
}

static NSString *timeLeftText(double seconds)
{
    if (seconds < 60)   return [NSString stringWithFormat:@"%d s left", (int)seconds + 1];
    if (seconds < 3600) return [NSString stringWithFormat:@"%d min left", (int)(seconds / 60) + 1];
    return [NSString stringWithFormat:@"%.1f h left", seconds / 3600];
}

static NSString *detailText(DownloadItem *i)
{
    switch (i->state) {
    case DLDone:
        return [NSString stringWithFormat:@"%@ · done", byteText(i->received)];
    case DLStopped:
        return @"Stopped";
    case DLFailed:
        return [NSString stringWithFormat:@"Failed · %@", i->error ? i->error : @"unknown error"];
    }
    NSMutableString *s = [NSMutableString string];
    if (i->expected > 0)
        [s appendFormat:@"%@ of %@", byteText(i->received), byteText(i->expected)];
    else
        [s appendString:byteText(i->received)];
    if (i->speed > 0) {
        [s appendFormat:@" · %@/s", byteText((long long)i->speed)];
        if (i->expected > 0)
            [s appendFormat:@" · %@", timeLeftText((i->expected - i->received) / i->speed)];
    }
    return s;
}

static NSString *nameFromURL(NSString *u)
{
    NSString *n = [[[NSURL URLWithString:u] path] lastPathComponent];
    if (![n length] || [n isEqualToString:@"/"]) n = [[NSURL URLWithString:u] host];
    return [n length] ? n : @"download";
}

/* A name not yet taken in the folder: "file.zip", "file-1.zip", ... */
static NSString *freePath(NSString *folder, NSString *n)
{
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *p = [folder stringByAppendingPathComponent:n];
    NSString *base = [n stringByDeletingPathExtension], *ext = [n pathExtension];
    int k;
    for (k = 1; [fm fileExistsAtPath:p] && k < 1000; k++) {
        NSString *m = [NSString stringWithFormat:@"%@-%d", base, k];
        if ([ext length]) m = [m stringByAppendingPathExtension:ext];
        p = [folder stringByAppendingPathComponent:m];
    }
    return p;
}

/* ---- one row of the Downloads window ---- */

#define ROW_HEIGHT 56.0
#define DL_SIDE 12.0           /* a list's inset, not a dialog's margin */
#define DL_BUTTON_WIDTH METRICS_BUTTON_MIN_WIDTH

@interface DownloadRow : NSView
{
    DownloadItem        *_item;   /* retained */
    NSTextField         *_name, *_detail;
    NSButton            *_b1, *_b2;
}
- (id)initWithItem:(DownloadItem *)item width:(CGFloat)w;
- (DownloadItem *)item;
- (void)refresh;
@end

@interface DownloadManager (Rows)
- (void)stopItem:(DownloadItem *)i;
- (void)retryItem:(DownloadItem *)i;
@end

@implementation DownloadRow

static NSTextField *rowLabel(NSRect f, NSFont *font)
{
    NSTextField *t = [[NSTextField alloc] initWithFrame:f];
    [t setEditable:NO];
    [t setSelectable:NO];
    [t setBordered:NO];
    [t setBezeled:NO];
    [t setDrawsBackground:NO];
    [t setFont:font];
    [t setTextColor:[NSColor controlTextColor]];
    [t setAutoresizingMask:NSViewWidthSizable];
    [[t cell] setLineBreakMode:NSLineBreakByTruncatingMiddle];
    return [t autorelease];
}

- (NSButton *)_button:(SEL)sel
{
    NSButton *b = [[NSButton alloc] initWithFrame:NSZeroRect];
    [b setBezelStyle:NSRoundedBezelStyle];
    [b setTarget:self];
    [b setAction:sel];
    [b setAutoresizingMask:NSViewMinXMargin];
    [self addSubview:b];
    return [b autorelease];
}

- (id)initWithItem:(DownloadItem *)item width:(CGFloat)w
{
    self = [super initWithFrame:NSMakeRect(0, 0, w, ROW_HEIGHT)];
    if (!self) return nil;
    _item = [item retain];
    [self setAutoresizingMask:NSViewWidthSizable];

    CGFloat textW = w - 12 - (DL_SIDE + 2 * DL_BUTTON_WIDTH + METRICS_BUTTON_HORIZ_INTERSPACE + 8);
    _name = rowLabel(NSMakeRect(12, 30, textW, 18), METRICS_FONT_SYSTEM_BOLD_13);
    _detail = rowLabel(NSMakeRect(12, 8, textW, 16), [NSFont systemFontOfSize:11.0]);
    [_detail setTextColor:[NSColor disabledControlTextColor]];
    [self addSubview:_name];
    [self addSubview:_detail];

    _b1 = [self _button:@selector(firstButton:)];
    _b2 = [self _button:@selector(secondButton:)];
    [self refresh];
    return self;
}

- (void)dealloc
{
    [_item release];
    [super dealloc];
}

- (BOOL)isFlipped { return NO; }
- (DownloadItem *)item { return _item; }

- (void)_place:(NSButton *)b title:(NSString *)t tip:(NSString *)tip right:(CGFloat)right
{
    [b setTitle:t];
    [b setToolTip:tip];
    /* Compact buttons in a compact list, at the metrics' button height and
       spacing; centered on the row. */
    [b setFrame:NSMakeRect(NSWidth([self bounds]) - right - DL_BUTTON_WIDTH,
                           floor((ROW_HEIGHT - METRICS_BUTTON_HEIGHT) / 2),
                           DL_BUTTON_WIDTH, METRICS_BUTTON_HEIGHT)];
    [b setHidden:NO];
}

- (void)refresh
{
    DownloadItem *i = _item;
    [_name setStringValue:i->name ? i->name : @"file"];
    [_detail setStringValue:detailText(i)];
    [_detail setTextColor:(i->state == DLFailed) ? [NSColor systemRedColor]
                                                 : [NSColor disabledControlTextColor]];
    [self setNeedsDisplay:YES];   /* the progress bar */

    [_b1 setHidden:YES];
    [_b2 setHidden:YES];
    if (i->state == DLRunning) {
        [self _place:_b1 title:@"Stop" tip:@"Stop this download" right:DL_SIDE];
    } else if (i->state == DLDone) {
        [self _place:_b1 title:@"Show" tip:@"Show the file in Workspace" right:DL_SIDE];
        [self _place:_b2 title:@"Open" tip:@"Open the file"
               right:DL_SIDE + DL_BUTTON_WIDTH + METRICS_BUTTON_HORIZ_INTERSPACE];
    } else {
        [self _place:_b1 title:@"Retry" tip:@"Download it again" right:DL_SIDE];
    }
}

- (void)firstButton:(id)sender
{
    (void)sender;
    DownloadItem *i = _item;
    DownloadManager *m = [DownloadManager sharedManager];
    if (i->state == DLRunning)
        [m stopItem:i];
    else if (i->state == DLDone)
        [[NSWorkspace sharedWorkspace] selectFile:i->path
                         inFileViewerRootedAtPath:[i->path stringByDeletingLastPathComponent]];
    else
        [m retryItem:i];
}

- (void)secondButton:(id)sender
{
    (void)sender;
    if (_item->state == DLDone && _item->path)
        [[NSWorkspace sharedWorkspace] openFile:_item->path];
}

/* A double click opens a finished file, as in Safari. */
- (void)mouseDown:(NSEvent *)e
{
    if ([e clickCount] == 2 && _item->state == DLDone && _item->path)
        [[NSWorkspace sharedWorkspace] openFile:_item->path];
}

/* Where a file came from is worth keeping once the page is gone. */
- (NSMenu *)menuForEvent:(NSEvent *)e
{
    NSMenu *m;

    (void)e;
    if (![_item->url length]) {
        return nil;
    }
    m = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    [[m addItemWithTitle:@"Copy Link" action:@selector(copyLink:) keyEquivalent:@""] setTarget:self];
    return m;
}

- (void)copyLink:(id)sender
{
    NSPasteboard *pb = [NSPasteboard generalPasteboard];

    (void)sender;
    [pb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [pb setString:_item->url forType:NSStringPboardType];
}

- (void)drawRect:(NSRect)r
{
    (void)r;
    [[NSColor gridColor] set];
    NSRectFill(NSMakeRect(0, 0, NSWidth([self bounds]), 1));

    /* A thin progress bar between the name and the details. */
    if (_item->state != DLRunning) return;
    NSRect track = NSMakeRect(12, 26, NSWidth([_detail frame]), 3);
    [[NSColor controlShadowColor] set];
    NSRectFill(track);
    if (_item->expected > 0) {
        track.size.width *= MIN(1.0, (double)_item->received / _item->expected);
        [[NSColor systemBlueColor] set];
        NSRectFill(track);
    }
}

@end

/* The list: rows top to bottom, newest first. */
@interface DownloadListView : NSView
@end
@implementation DownloadListView
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)r
{
    [[NSColor controlBackgroundColor] set];
    NSRectFill(r);
}
@end

/* ---- the manager ---- */

static DownloadManager *sManager;

@implementation DownloadManager

+ (DownloadManager *)sharedManager
{
    if (!sManager)
        sManager = [[DownloadManager alloc] init];
    return sManager;
}

+ (NSString *)_listPath
{
    NSString *lib = [NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES) lastObject];
    if (!lib) lib = [NSHomeDirectory() stringByAppendingPathComponent:@"Library"];
    return [[lib stringByAppendingPathComponent:@"Browser"]
               stringByAppendingPathComponent:@"Downloads.plist"];
}

- (id)init
{
    self = [super init];
    if (!self) return nil;
    _items = [[NSMutableArray alloc] init];
    NSArray *saved = [NSArray arrayWithContentsOfFile:[DownloadManager _listPath]];
    for (NSDictionary *d in saved) {
        DownloadItem *i = [DownloadItem itemWithPlist:d];
        if (i) [_items addObject:i];
    }
    [[NSNotificationCenter defaultCenter]
        addObserver:self selector:@selector(_willTerminate:)
               name:NSApplicationWillTerminateNotification object:nil];
    return self;
}

- (void)_save
{
    NSString *p = [DownloadManager _listPath];
    [[NSFileManager defaultManager] createDirectoryAtPath:[p stringByDeletingLastPathComponent]
                              withIntermediateDirectories:YES attributes:nil error:NULL];
    NSMutableArray *a = [NSMutableArray array];
    for (DownloadItem *i in _items)
        [a addObject:[i plist]];
    NSData *d = [NSPropertyListSerialization dataWithPropertyList:a
        format:NSPropertyListXMLFormat_v1_0 options:0 error:NULL];
    [d writeToFile:p atomically:YES];
}

- (void)_willTerminate:(NSNotification *)n
{
    (void)n;
    [self _save];
}

- (DownloadItem *)_itemForWebDownload:(WebDownload *)d
{
    for (DownloadItem *i in _items)
        if (i->web == d) return i;
    return nil;
}

- (DownloadItem *)_itemForConnection:(NSURLConnection *)c
{
    for (DownloadItem *i in _items)
        if (i->conn == c) return i;
    return nil;
}

/* Something changed. structural: rows came or went. */
- (void)_changed:(BOOL)structural
{
    if (structural) {
        [self _rebuildRows];
        [self _save];
    } else {
        /* Progress: four updates a second are enough. */
        NSDate *now = [NSDate date];
        if (_lastRefresh && [now timeIntervalSinceDate:_lastRefresh] < 0.25)
            return;
        [_lastRefresh release];
        _lastRefresh = [now retain];
        for (DownloadRow *r in [_listView subviews])
            [r refresh];
    }
    [self _updateCount];
    [[NSNotificationCenter defaultCenter]
        postNotificationName:BrowserDownloadsDidChangeNotification object:self];
}

- (void)_finished:(DownloadItem *)i
{
    i->state = DLDone;
    if (i->expected < i->received) i->expected = i->received;
    [self _changed:YES];
    /* Bounce the Dock icon. */
    [NSApp requestUserAttention:NSInformationalRequest];
}

- (void)_progress:(DownloadItem *)i
{
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (i->lastTime == 0) {
        i->lastTime = now;
        i->lastBytes = i->received;
    } else if (now - i->lastTime >= 1.0) {
        double s = (i->received - i->lastBytes) / (now - i->lastTime);
        i->speed = i->speed > 0 ? 0.5 * i->speed + 0.5 * s : s;
        i->lastTime = now;
        i->lastBytes = i->received;
    }
    [self _changed:NO];
}

/* ---- WebKit's downloads ---- */

- (void)webDownloadDidBegin:(WebDownload *)d
{
    DownloadItem *i = [[[DownloadItem alloc] init] autorelease];
    i->web = [d retain];
    i->url = [[[d URL] absoluteString] copy];
    i->name = [([[d suggestedFilename] length] ? [d suggestedFilename] : nameFromURL(i->url)) copy];
    i->path = [[d destinationPath] copy];
    i->expected = [d expectedLength];
    i->state = DLRunning;
    [_items insertObject:i atIndex:0];
    [self _changed:YES];
}

- (void)_syncWeb:(DownloadItem *)i
{
    WebDownload *d = i->web;
    i->received = (long long)[d receivedLength];
    i->expected = [d expectedLength];
    NSString *p = [d destinationPath];
    if ([p length] && ![p isEqualToString:i->path]) {
        [i->path release];
        i->path = [p copy];
        [i->name release];
        i->name = [[p lastPathComponent] copy];
    }
}

- (void)webDownloadDidChangeProgress:(WebDownload *)d
{
    DownloadItem *i = [self _itemForWebDownload:d];
    if (!i) return;
    [self _syncWeb:i];
    [self _progress:i];
}

- (void)webDownloadDidFinish:(WebDownload *)d
{
    DownloadItem *i = [self _itemForWebDownload:d];
    if (!i) return;
    [self _syncWeb:i];
    [i->web release];
    i->web = nil;
    [self _finished:i];
}

- (BOOL)isStopping:(WebDownload *)d
{
    DownloadItem *i = [self _itemForWebDownload:d];
    return i && i->stopping;
}

- (void)webDownload:(WebDownload *)d didFailWithError:(NSError *)e
{
    DownloadItem *i = [self _itemForWebDownload:d];
    if (!i) return;
    [self _syncWeb:i];
    [i->web release];
    i->web = nil;
    if (i->stopping || ([[e domain] isEqualToString:NSURLErrorDomain]
                        && [e code] == NSURLErrorCancelled))
        i->state = DLStopped;
    else {
        i->state = DLFailed;
        [i->error release];
        i->error = [[e localizedDescription] copy];
    }
    [self _changed:YES];
}

/* ---- Browser's own downloads (Download Linked File, Save Image…) ---- */

- (void)downloadURL:(NSString *)url toPath:(NSString *)path
{
    NSURL *u = [NSURL URLWithString:url];
    if (!u) return;
    if (![path length]) {
        NSString *dl = [NSHomeDirectory() stringByAppendingPathComponent:@"Downloads"];
        [[NSFileManager defaultManager] createDirectoryAtPath:dl
                                  withIntermediateDirectories:YES attributes:nil error:NULL];
        path = freePath(dl, nameFromURL(url));
    }
    DownloadItem *i = [[[DownloadItem alloc] init] autorelease];
    i->native = YES;
    i->url = [url copy];
    i->path = [path copy];
    i->name = [[path lastPathComponent] copy];
    i->expected = -1;
    i->state = DLRunning;

    [[NSFileManager defaultManager] createFileAtPath:path contents:nil attributes:nil];
    i->file = [[NSFileHandle fileHandleForWritingAtPath:path] retain];
    if (!i->file) {
        i->state = DLFailed;
        i->error = [@"the file couldn't be created" copy];
        [_items insertObject:i atIndex:0];
        [self _changed:YES];
        return;
    }
    [_items insertObject:i atIndex:0];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:u];
    [req setValue:@"Mozilla/5.0 (NextBSD) AppleWebKit/605.1.15 (KHTML, like Gecko) Browser"
        forHTTPHeaderField:@"User-Agent"];
    i->conn = [[NSURLConnection alloc] initWithRequest:req delegate:self startImmediately:NO];
    [self _changed:YES];
    [i->conn start];
}

- (void)_endNative:(DownloadItem *)i
{
    [i->file closeFile];
    [i->file release];
    i->file = nil;
    [i->conn release];
    i->conn = nil;
}

- (void)connection:(NSURLConnection *)c didReceiveResponse:(NSURLResponse *)r
{
    DownloadItem *i = [self _itemForConnection:c];
    if (!i) return;
    if ([r isKindOfClass:[NSHTTPURLResponse class]]
        && [(NSHTTPURLResponse *)r statusCode] >= 400) {
        NSInteger code = [(NSHTTPURLResponse *)r statusCode];
        [c cancel];
        [self _endNative:i];
        [[NSFileManager defaultManager] removeItemAtPath:i->path error:NULL];
        i->state = DLFailed;
        i->error = [[NSString stringWithFormat:@"the server answered %ld",
                         (long)code] copy];
        [self _changed:YES];
        return;
    }
    i->expected = [r expectedContentLength];
    [self _changed:NO];
}

- (void)connection:(NSURLConnection *)c didReceiveData:(NSData *)data
{
    DownloadItem *i = [self _itemForConnection:c];
    if (!i) return;
    [i->file writeData:data];
    i->received += [data length];
    [self _progress:i];
}

- (void)connectionDidFinishLoading:(NSURLConnection *)c
{
    DownloadItem *i = [self _itemForConnection:c];
    if (!i) return;
    [self _endNative:i];
    [self _finished:i];
}

- (void)connection:(NSURLConnection *)c didFailWithError:(NSError *)e
{
    DownloadItem *i = [self _itemForConnection:c];
    if (!i) return;
    [self _endNative:i];
    [[NSFileManager defaultManager] removeItemAtPath:i->path error:NULL];
    i->state = DLFailed;
    [i->error release];
    i->error = [[e localizedDescription] copy];
    [self _changed:YES];
}

/* ---- Stop, Retry, Clear ---- */

- (void)stopItem:(DownloadItem *)i
{
    if (i->state != DLRunning) return;
    i->stopping = YES;
    if (i->web) {
        [i->web cancel];   /* the delegate hears it failed: Stopped */
        return;
    }
    if (i->conn) {
        [i->conn cancel];
        [self _endNative:i];
        [[NSFileManager defaultManager] removeItemAtPath:i->path error:NULL];
    }
    i->state = DLStopped;
    [self _changed:YES];
}

- (void)retryItem:(DownloadItem *)i
{
    NSString *url = [[i->url retain] autorelease];
    NSString *path = [[i->path retain] autorelease];
    BOOL native = i->native;
    [_items removeObjectIdenticalTo:i];
    [self _changed:YES];
    if (![url length]) return;

    if (native) {
        [self downloadURL:url toPath:path];
        return;
    }
    /* Start the URL again in a tab: WebKit sees it is a file and downloads
     * it, leaving the page as it was. */
    BrowserWindowController *c = nil;
    for (NSWindow *w in [NSApp orderedWindows])
        if ([[w delegate] isKindOfClass:[BrowserWindowController class]]) {
            c = (BrowserWindowController *)[w delegate];
            break;
        }
    if (c)
        [[c _currentTab] loadURLString:url];
    else
        [BrowserWindowController openNewWindowWithURL:url];
}

- (void)clear:(id)sender
{
    (void)sender;
    NSMutableArray *keep = [NSMutableArray array];
    for (DownloadItem *i in _items)
        if (i->state == DLRunning) [keep addObject:i];
    [_items setArray:keep];
    [self _changed:YES];
}

- (double)overallProgress
{
    long long got = 0, total = 0;
    BOOL any = NO;
    for (DownloadItem *i in _items) {
        if (i->state != DLRunning) continue;
        any = YES;
        if (i->expected > 0) {
            got += i->received;
            total += i->expected;
        }
    }
    if (!any) return -1.0;
    return total > 0 ? (double)got / total : 0.0;
}

/* ---- the window ---- */

- (void)_updateCount
{
    if (!_panel) return;
    NSUInteger n = [_items count];
    [_countField setStringValue:n == 1 ? @"1 download"
                               : [NSString stringWithFormat:@"%lu downloads", (unsigned long)n]];
    BOOL clearable = NO;
    for (DownloadItem *i in _items)
        if (i->state != DLRunning) clearable = YES;
    [_clearButton setEnabled:clearable];
}

- (void)_rebuildRows
{
    if (!_listView) return;
    NSScrollView *sv = [_listView enclosingScrollView];
    CGFloat w = [sv contentSize].width;
    while ([[_listView subviews] count])
        [[[_listView subviews] lastObject] removeFromSuperview];

    CGFloat y = 0;
    for (DownloadItem *i in _items) {
        DownloadRow *r = [[DownloadRow alloc] initWithItem:i width:w];
        [r setFrameOrigin:NSMakePoint(0, y)];
        [_listView addSubview:r];
        [r release];
        y += ROW_HEIGHT;
    }
    CGFloat h = MAX(y, [sv contentSize].height);
    [_listView setFrame:NSMakeRect(0, 0, w, h)];
    [_listView setNeedsDisplay:YES];
}

- (void)showDownloads:(id)sender
{
    (void)sender;
    if (!_panel) {
        _panel = [[NSPanel alloc]
            initWithContentRect:NSMakeRect(0, 0, METRICS_ALERT_MIN_WIDTH, 320)
                      styleMask:NSTitledWindowMask | NSClosableWindowMask
                              | NSResizableWindowMask | NSUtilityWindowMask
                        backing:NSBackingStoreBuffered
                          defer:NO];
        [_panel setTitle:@"Downloads"];
        [_panel setFloatingPanel:NO];
        [_panel setHidesOnDeactivate:NO];
        [_panel setBecomesKeyOnlyIfNeeded:NO];
        [_panel setReleasedWhenClosed:NO];
        [_panel setMinSize:NSMakeSize(METRICS_ALERT_MIN_WIDTH, 180)];
        [_panel setFrameAutosaveName:@"BrowserDownloads"];

        NSView *cv = [_panel contentView];
        NSRect b = [cv bounds];
        /* The window's own row of controls, at its margins. */
        CGFloat footer = METRICS_CONTENT_BOTTOM_MARGIN + METRICS_BUTTON_HEIGHT + METRICS_SPACE_12;

        NSScrollView *sv = [[NSScrollView alloc] initWithFrame:
            NSMakeRect(0, footer, NSWidth(b), NSHeight(b) - footer)];
        [sv setHasVerticalScroller:YES];
        [sv setBorderType:NSNoBorder];
        [sv setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
        _listView = [[DownloadListView alloc] initWithFrame:
            NSMakeRect(0, 0, [sv contentSize].width, [sv contentSize].height)];
        [_listView setAutoresizingMask:NSViewWidthSizable];
        [sv setDocumentView:_listView];
        [cv addSubview:sv];
        [sv release];

        _countField = [rowLabel(NSMakeRect(METRICS_CONTENT_SIDE_MARGIN, METRICS_CONTENT_BOTTOM_MARGIN + 1,
                                           200, 18),
                                [NSFont systemFontOfSize:11.0]) retain];
        [_countField setAutoresizingMask:NSViewMaxXMargin];
        [cv addSubview:_countField];

        _clearButton = [SCButton(@"Clear", self, @selector(clear:)) retain];
        [_clearButton setFrameOrigin:NSMakePoint(NSWidth(b) - METRICS_CONTENT_SIDE_MARGIN
                                                 - NSWidth([_clearButton frame]),
                                                 METRICS_CONTENT_BOTTOM_MARGIN)];
        [_clearButton setToolTip:@"Remove finished, stopped and failed downloads from the list"];
        [_clearButton setAutoresizingMask:NSViewMinXMargin];
        [cv addSubview:_clearButton];

        [_panel center];
        [[NSNotificationCenter defaultCenter]
            addObserver:self selector:@selector(_panelResized:)
                   name:NSWindowDidResizeNotification object:_panel];
    }
    [self _rebuildRows];
    [self _updateCount];
    [_panel makeKeyAndOrderFront:nil];
}

- (void)_panelResized:(NSNotification *)n
{
    (void)n;
    [self _rebuildRows];
}

@end

/* ---- the toolbar button ---- */

@implementation DownloadsButton

- (id)initWithFrame:(NSRect)f
{
    self = [super initWithFrame:f];
    if (!self) return nil;
    [self setTitle:@""];
    [self setBezelStyle:NSRegularSquareBezelStyle];
    [self setToolTip:@"Downloads"];
    [self setTarget:[DownloadManager sharedManager]];
    [self setAction:@selector(showDownloads:)];
    [[NSNotificationCenter defaultCenter]
        addObserver:self selector:@selector(_downloadsChanged:)
               name:BrowserDownloadsDidChangeNotification object:nil];
    return self;
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [super dealloc];
}

- (void)_downloadsChanged:(NSNotification *)n
{
    (void)n;
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)r
{
    [super drawRect:r];
    NSRect b = [self bounds];
    NSPoint c = NSMakePoint(NSMidX(b), NSMidY(b));
    CGFloat radius = MIN(NSWidth(b), NSHeight(b)) / 2.0 - 5.0;
    BOOL flipped = [self isFlipped];
    double p = [[DownloadManager sharedManager] overallProgress];

    /* The arrow: a stem and a head pointing down. */
    CGFloat top = flipped ? c.y - radius * 0.55 : c.y + radius * 0.55;
    CGFloat bottom = flipped ? c.y + radius * 0.55 : c.y - radius * 0.55;
    CGFloat headUp = flipped ? -radius * 0.45 : radius * 0.45;
    NSBezierPath *arrow = [NSBezierPath bezierPath];
    [arrow moveToPoint:NSMakePoint(c.x, top)];
    [arrow lineToPoint:NSMakePoint(c.x, bottom)];
    [arrow moveToPoint:NSMakePoint(c.x - radius * 0.45, bottom + headUp)];
    [arrow lineToPoint:NSMakePoint(c.x, bottom)];
    [arrow lineToPoint:NSMakePoint(c.x + radius * 0.45, bottom + headUp)];
    [arrow setLineWidth:1.6];
    [arrow setLineCapStyle:NSRoundLineCapStyle];
    [arrow setLineJoinStyle:NSRoundLineJoinStyle];
    [([self isEnabled] ? [NSColor controlTextColor] : [NSColor disabledControlTextColor]) set];
    [arrow stroke];

    if (p < 0) return;

    /* The ring: the track, and the part done from twelve o'clock. */
    NSBezierPath *track = [NSBezierPath bezierPath];
    [track appendBezierPathWithArcWithCenter:c radius:radius startAngle:0 endAngle:360];
    [track setLineWidth:2.0];
    [[NSColor controlShadowColor] set];
    [track stroke];

    NSBezierPath *done = [NSBezierPath bezierPath];
    CGFloat start = 90.0, sweep = 360.0 * MAX(p, 0.03);
    if (flipped)
        [done appendBezierPathWithArcWithCenter:c radius:radius
                                     startAngle:-start endAngle:-start + sweep clockwise:NO];
    else
        [done appendBezierPathWithArcWithCenter:c radius:radius
                                     startAngle:start endAngle:start - sweep clockwise:YES];
    [done setLineWidth:2.5];
    [[NSColor systemBlueColor] set];
    [done stroke];
}

@end
