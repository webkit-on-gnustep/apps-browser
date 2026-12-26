/*
 * Copyright (C) 2026 Joseph Maloney <pkgdemonteam@gmail.com>
 * SPDX-License-Identifier: MIT
 */

#import "SheetControls.h"
#import "AppearanceMetrics.h"
#import <AppKit/AppKit.h>
#import "Bookmarks.h"
#import "BookmarksHistory.h"
#import "Localized.h"

NSString *const BHBookmarksDidChangeNotification = @"BHBookmarksDidChange";
NSString *const BHTitle = @"Title";
NSString *const BHURL = @"URL";
NSString *const BHChildren = @"Children";

BOOL BHIsFolder(NSDictionary *item)
{
    return [[item objectForKey:BHChildren] isKindOfClass:[NSArray class]];
}

static NSMutableDictionary *newFolder(NSString *title)
{
    return [NSMutableDictionary dictionaryWithObjectsAndKeys:
        title, BHTitle, [NSMutableArray array], BHChildren, nil];
}

/* A folder read from the file, made mutable and checked: what isn't a
   bookmark or a folder is left out. */
static NSMutableDictionary *cleanFolder(id plist, NSString *title)
{
    NSMutableDictionary *f = newFolder(title);
    NSArray *children = nil;

    if ([plist isKindOfClass:[NSDictionary class]]) {
        NSString *t = [plist objectForKey:BHTitle];
        if ([t isKindOfClass:[NSString class]] && [t length])
            [f setObject:t forKey:BHTitle];
        children = [plist objectForKey:BHChildren];
    }
    if (![children isKindOfClass:[NSArray class]])
        return f;
    for (id c in children) {
        if (![c isKindOfClass:[NSDictionary class]])
            continue;
        if (BHIsFolder(c)) {
            [[f objectForKey:BHChildren] addObject:cleanFolder(c, LZString(@"Untitled Folder"))];
        } else {
            NSString *u = [c objectForKey:BHURL], *t = [c objectForKey:BHTitle];
            if (![u isKindOfClass:[NSString class]] || ![u length])
                continue;
            if (![t isKindOfClass:[NSString class]] || ![t length])
                t = u;
            [[f objectForKey:BHChildren] addObject:
                [NSMutableDictionary dictionaryWithObjectsAndKeys:t, BHTitle, u, BHURL, nil]];
        }
    }
    return f;
}

@implementation BHBookmarks

+ (BHBookmarks *)sharedBookmarks
{
    static BHBookmarks *shared = nil;
    if (!shared)
        shared = [[BHBookmarks alloc] init];
    return shared;
}

- (NSString *)_path
{
    return [BHLibraryDirectory() stringByAppendingPathComponent:@"Bookmarks.plist"];
}

- (void)_collectURLs:(NSDictionary *)folder
{
    for (NSDictionary *c in [folder objectForKey:BHChildren]) {
        if (BHIsFolder(c))
            [self _collectURLs:c];
        else
            [_urls addObject:[c objectForKey:BHURL]];
    }
}

- (void)_rebuildURLs
{
    [_urls removeAllObjects];
    [self _collectURLs:[self menu]];
}

- (id)init
{
    NSData *data;
    id plist = nil;

    self = [super init];
    if (!self) return nil;
    _urls = [[NSMutableSet alloc] init];

    data = [NSData dataWithContentsOfFile:[self _path]];
    if (data) {
        NSString *err = nil;
        plist = [NSPropertyListSerialization propertyListFromData:data
                                                 mutabilityOption:NSPropertyListImmutable
                                                           format:NULL
                                                 errorDescription:&err];
        if (!plist)
            NSLog(@"Bookmarks: can't read %@: %@", [self _path], err);
    }
    if (![plist isKindOfClass:[NSDictionary class]])
        plist = nil;
    _root = [[NSMutableDictionary alloc] init];
    [_root setObject:[NSNumber numberWithInt:1] forKey:@"Version"];
    [_root setObject:cleanFolder([plist objectForKey:@"BookmarksMenu"], LZString(@"Bookmarks Menu"))
              forKey:@"BookmarksMenu"];
    [[self menu] setObject:LZString(@"Bookmarks Menu") forKey:BHTitle];
    /* Browser had a bookmarks bar, with its own folder. Bookmarks saved
       there move to the top of the Bookmarks Menu, once. */
    if ([plist objectForKey:@"BookmarksBar"]) {
        NSArray *old = [cleanFolder([plist objectForKey:@"BookmarksBar"], LZString(@"Bookmarks Bar"))
                           objectForKey:BHChildren];
        [[[self menu] objectForKey:BHChildren] replaceObjectsInRange:NSMakeRange(0, 0)
                                                 withObjectsFromArray:old];
        [self _changed];
    }
    [self _rebuildURLs];
    return self;
}

- (void)dealloc
{
    [_root release];
    [_urls release];
    [super dealloc];
}

- (void)_changed
{
    NSString *err = nil;
    NSData *data = [NSPropertyListSerialization dataFromPropertyList:_root
                                                              format:NSPropertyListXMLFormat_v1_0
                                                    errorDescription:&err];
    if (!data || ![data writeToFile:[self _path] atomically:YES])
        NSLog(@"Bookmarks: can't save %@: %@", [self _path], err ? err : @"write failed");
    [self _rebuildURLs];
    [[NSNotificationCenter defaultCenter]
        postNotificationName:BHBookmarksDidChangeNotification object:self];
}

- (NSMutableDictionary *)menu { return [_root objectForKey:@"BookmarksMenu"]; }

- (void)_folders:(NSDictionary *)folder depth:(int)depth into:(NSMutableArray *)a
{
    [a addObject:[NSDictionary dictionaryWithObjectsAndKeys:
        folder, @"Folder", [NSNumber numberWithInt:depth], @"Depth", nil]];
    for (NSDictionary *c in [folder objectForKey:BHChildren])
        if (BHIsFolder(c))
            [self _folders:c depth:depth + 1 into:a];
}

- (NSArray *)allFolders
{
    NSMutableArray *a = [NSMutableArray array];
    [self _folders:[self menu] depth:0 into:a];
    return a;
}

- (NSMutableDictionary *)_parentOf:(NSDictionary *)item in:(NSMutableDictionary *)folder
{
    NSArray *children = [folder objectForKey:BHChildren];
    if ([children indexOfObjectIdenticalTo:item] != NSNotFound)
        return folder;
    for (NSMutableDictionary *c in children) {
        if (BHIsFolder(c)) {
            NSMutableDictionary *p = [self _parentOf:item in:c];
            if (p) return p;
        }
    }
    return nil;
}

- (NSMutableDictionary *)parentOfItem:(NSDictionary *)item
{
    return [self _parentOf:item in:[self menu]];
}

- (BOOL)isItem:(NSDictionary *)item insideFolder:(NSDictionary *)folder
{
    if (item == folder)
        return YES;
    for (NSDictionary *c in [folder objectForKey:BHChildren])
        if (c == item || (BHIsFolder(c) && [self isItem:item insideFolder:c]))
            return YES;
    return NO;
}

- (BOOL)hasBookmarkForURL:(NSString *)url
{
    return url && [_urls containsObject:url];
}

- (void)_matching:(NSString *)text in:(NSDictionary *)folder into:(NSMutableArray *)a
{
    for (NSDictionary *c in [folder objectForKey:BHChildren]) {
        if (BHIsFolder(c))
            [self _matching:text in:c into:a];
        else if ([[c objectForKey:BHTitle] rangeOfString:text options:NSCaseInsensitiveSearch].location != NSNotFound
                 || [[c objectForKey:BHURL] rangeOfString:text options:NSCaseInsensitiveSearch].location != NSNotFound)
            [a addObject:c];
    }
}

- (NSArray *)bookmarksMatching:(NSString *)text
{
    NSMutableArray *a = [NSMutableArray array];
    if (![text length])
        return a;
    [self _matching:text in:[self menu] into:a];
    return a;
}

- (NSMutableDictionary *)addBookmarkTitled:(NSString *)title URL:(NSString *)url
                                  toFolder:(NSMutableDictionary *)folder
{
    NSMutableDictionary *b;
    if (![url length])
        return nil;
    if (!folder) folder = [self menu];
    b = [NSMutableDictionary dictionaryWithObjectsAndKeys:
            [title length] ? title : url, BHTitle, url, BHURL, nil];
    [[folder objectForKey:BHChildren] addObject:b];
    [self _changed];
    return b;
}

- (NSMutableDictionary *)addFolderTitled:(NSString *)title toFolder:(NSMutableDictionary *)folder
{
    NSMutableDictionary *f = newFolder([title length] ? title : LZString(@"Untitled Folder"));
    if (!folder) folder = [self menu];
    [[folder objectForKey:BHChildren] addObject:f];
    [self _changed];
    return f;
}

- (void)setTitle:(NSString *)title ofItem:(NSMutableDictionary *)item
{
    title = [title stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![title length] || [title isEqualToString:[item objectForKey:BHTitle]])
        return;
    if (item == [self menu])
        return;
    [item setObject:title forKey:BHTitle];
    [self _changed];
}

- (void)removeItems:(NSArray *)items
{
    BOOL any = NO;
    for (NSDictionary *item in items) {
        NSMutableDictionary *p = [self parentOfItem:item];
        if (p) {
            [[p objectForKey:BHChildren] removeObjectIdenticalTo:item];
            any = YES;
        }
    }
    if (any)
        [self _changed];
}

- (BOOL)moveItem:(NSMutableDictionary *)item toFolder:(NSMutableDictionary *)folder
         atIndex:(NSUInteger)index
{
    NSMutableDictionary *from = [self parentOfItem:item];
    NSMutableArray *src, *dst;
    NSUInteger old;

    if (!from || !folder || [self isItem:folder insideFolder:item])
        return NO;
    src = [from objectForKey:BHChildren];
    dst = [folder objectForKey:BHChildren];
    old = [src indexOfObjectIdenticalTo:item];
    [item retain];
    [src removeObjectAtIndex:old];
    if (src == dst && index != NSNotFound && index > old)
        index--;
    if (index == NSNotFound || index > [dst count])
        index = [dst count];
    [dst insertObject:item atIndex:index];
    [item release];
    [self _changed];
    return YES;
}

/* ---- Import ---- */

static NSString *decodeEntities(NSString *s)
{
    NSMutableString *m;
    NSUInteger pos = 0;

    if ([s rangeOfString:@"&"].location == NSNotFound)
        return s;
    m = [NSMutableString stringWithString:s];
    while (pos < [m length]) {
        NSRange amp = [m rangeOfString:@"&" options:0 range:NSMakeRange(pos, [m length] - pos)];
        NSRange semi;
        NSString *name, *rep = nil;

        if (amp.location == NSNotFound)
            break;
        semi = [m rangeOfString:@";" options:0
                          range:NSMakeRange(amp.location, MIN((NSUInteger)10, [m length] - amp.location))];
        if (semi.location == NSNotFound) {
            pos = amp.location + 1;
            continue;
        }
        name = [m substringWithRange:NSMakeRange(amp.location + 1, semi.location - amp.location - 1)];
        if ([name isEqualToString:@"amp"]) rep = @"&";
        else if ([name isEqualToString:@"lt"]) rep = @"<";
        else if ([name isEqualToString:@"gt"]) rep = @">";
        else if ([name isEqualToString:@"quot"]) rep = @"\"";
        else if ([name isEqualToString:@"apos"]) rep = @"'";
        else if ([name isEqualToString:@"nbsp"]) rep = @" ";
        else if ([name hasPrefix:@"#"] && [name length] > 1) {
            unsigned c = 0;
            if ([name hasPrefix:@"#x"] || [name hasPrefix:@"#X"])
                [[NSScanner scannerWithString:[name substringFromIndex:2]] scanHexInt:&c];
            else
                c = (unsigned)[[name substringFromIndex:1] intValue];
            if (c > 0 && c < 0x10000) {
                unichar u = (unichar)c;
                rep = [NSString stringWithCharacters:&u length:1];
            }
        }
        if (rep) {
            [m replaceCharactersInRange:NSMakeRange(amp.location, NSMaxRange(semi) - amp.location)
                             withString:rep];
            pos = amp.location + [rep length];
        } else {
            pos = amp.location + 1;
        }
    }
    return m;
}

/* The text up to `</tag>` from `pos`, and where after it to go on. */
static NSString *textUpTo(NSString *s, NSString *closing, NSUInteger *pos)
{
    NSUInteger len = [s length];
    NSRange r = [s rangeOfString:closing options:NSCaseInsensitiveSearch
                           range:NSMakeRange(*pos, len - *pos)];
    NSString *t;
    if (r.location == NSNotFound)
        return @"";
    t = [s substringWithRange:NSMakeRange(*pos, r.location - *pos)];
    *pos = NSMaxRange(r);
    return [decodeEntities(t) stringByTrimmingCharactersInSet:
               [NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static NSString *attribute(NSString *tag, NSString *name)
{
    NSRange r = [tag rangeOfString:[name stringByAppendingString:@"="] options:NSCaseInsensitiveSearch];
    NSUInteger start, end;
    unichar q;

    if (r.location == NSNotFound || NSMaxRange(r) >= [tag length])
        return nil;
    start = NSMaxRange(r);
    q = [tag characterAtIndex:start];
    if (q == '"' || q == '\'') {
        NSRange e = [tag rangeOfString:[NSString stringWithCharacters:&q length:1] options:0
                                 range:NSMakeRange(start + 1, [tag length] - start - 1)];
        start++;
        end = e.location == NSNotFound ? [tag length] : e.location;
    } else {
        NSRange e = [tag rangeOfCharacterFromSet:[NSCharacterSet whitespaceCharacterSet] options:0
                                           range:NSMakeRange(start, [tag length] - start)];
        end = e.location == NSNotFound ? [tag length] : e.location;
    }
    return decodeEntities([tag substringWithRange:NSMakeRange(start, end - start)]);
}

static NSString *escapedForHTML(NSString *s)
{
    s = [s stringByReplacingOccurrencesOfString:@"&" withString:@"&amp;"];
    s = [s stringByReplacingOccurrencesOfString:@"<" withString:@"&lt;"];
    s = [s stringByReplacingOccurrencesOfString:@">" withString:@"&gt;"];
    return [s stringByReplacingOccurrencesOfString:@"\"" withString:@"&quot;"];
}

static void appendFolder(NSMutableString *out, NSDictionary *folder, NSUInteger depth)
{
    NSString *pad = [@"" stringByPaddingToLength:depth * 4 withString:@" " startingAtIndex:0];

    [out appendFormat:@"%@<DL><p>\n", pad];
    for (NSDictionary *item in [folder objectForKey:BHChildren]) {
        if (BHIsFolder(item)) {
            [out appendFormat:@"%@    <DT><H3>%@</H3>\n", pad,
                              escapedForHTML([item objectForKey:BHTitle] ?: @"")];
            appendFolder(out, item, depth + 1);
        } else {
            [out appendFormat:@"%@    <DT><A HREF=\"%@\">%@</A>\n", pad,
                              escapedForHTML([item objectForKey:BHURL] ?: @""),
                              escapedForHTML([item objectForKey:BHTitle] ?: @"")];
        }
    }
    [out appendFormat:@"%@</DL><p>\n", pad];
}

- (BOOL)exportHTMLFile:(NSString *)path error:(NSString **)why
{
    NSMutableString *out = [NSMutableString stringWithString:
        @"<!DOCTYPE NETSCAPE-Bookmark-file-1>\n"
         "<META HTTP-EQUIV=\"Content-Type\" CONTENT=\"text/html; charset=UTF-8\">\n"
         "<TITLE>Bookmarks</TITLE>\n<H1>Bookmarks</H1>\n"];
    NSError *error = nil;

    appendFolder(out, [self menu], 0);
    if (![out writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&error]) {
        if (why) {
            *why = [error localizedDescription] ?: LZString(@"The file could not be written.");
        }
        return NO;
    }
    return YES;
}

- (NSUInteger)importHTMLFile:(NSString *)path folderTitle:(NSString **)folderTitle
                       error:(NSString **)why
{
    NSData *data = [NSData dataWithContentsOfFile:path];
    NSString *s;
    NSMutableArray *stack = [NSMutableArray array];
    NSMutableDictionary *imported;
    NSString *pendingFolder = nil, *title;
    NSUInteger pos = 0, len, count = 0, n = 1;
    BOOL sawList = NO;

    if (!data) {
        if (why) *why = LZString(@"The file can't be read.");
        return 0;
    }
    s = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
    if (!s)
        s = [[[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding] autorelease];
    if ([s rangeOfString:@"<DL" options:NSCaseInsensitiveSearch].location == NSNotFound) {
        if (why) *why = LZString(@"The file isn't a bookmarks file exported from a browser.");
        return 0;
    }

    title = LZString(@"Imported");
    for (NSDictionary *c in [[self menu] objectForKey:BHChildren])
        if ([[c objectForKey:BHTitle] isEqualToString:title])
            title = [NSString stringWithFormat:LZString(@"Imported %lu"), (unsigned long)++n];
    imported = newFolder(title);

    len = [s length];
    while (pos < len) {
        NSRange lt = [s rangeOfString:@"<" options:0 range:NSMakeRange(pos, len - pos)];
        NSRange gt;
        NSString *tag, *name;
        NSRange sp;

        if (lt.location == NSNotFound)
            break;
        gt = [s rangeOfString:@">" options:0 range:NSMakeRange(lt.location, len - lt.location)];
        if (gt.location == NSNotFound)
            break;
        tag = [s substringWithRange:NSMakeRange(lt.location + 1, gt.location - lt.location - 1)];
        pos = NSMaxRange(gt);
        sp = [tag rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        name = [(sp.location == NSNotFound ? tag : [tag substringToIndex:sp.location]) lowercaseString];

        if ([name isEqualToString:@"h3"]) {
            pendingFolder = textUpTo(s, @"</h3>", &pos);
        } else if ([name isEqualToString:@"a"]) {
            NSString *href = attribute(tag, @"href");
            NSString *t = textUpTo(s, @"</a>", &pos);
            if ([stack count] && BHIsRecordableURL(href)) {
                [[[stack lastObject] objectForKey:BHChildren] addObject:
                    [NSMutableDictionary dictionaryWithObjectsAndKeys:
                        [t length] ? t : href, BHTitle, href, BHURL, nil]];
                count++;
            }
        } else if ([name isEqualToString:@"dl"]) {
            if (!sawList) {
                sawList = YES;
                [stack addObject:imported];
            } else if ([stack count]) {
                NSMutableDictionary *f = newFolder([pendingFolder length] ? pendingFolder
                                                                          : LZString(@"Untitled Folder"));
                [[[stack lastObject] objectForKey:BHChildren] addObject:f];
                [stack addObject:f];
            }
            pendingFolder = nil;
        } else if ([name isEqualToString:@"/dl"]) {
            if ([stack count] > 1)
                [stack removeLastObject];
        }
    }

    if (count == 0) {
        if (why) *why = LZString(@"No bookmarks were found in the file.");
        return 0;
    }
    [[[self menu] objectForKey:BHChildren] addObject:imported];
    [self _changed];
    if (folderTitle) *folderTitle = title;
    return count;
}

@end

/* ---- Add Bookmark… ---- */

#define ABWidth METRICS_ALERT_MIN_WIDTH

/* A one-line label sized to its text, so a translated label is not cut. */
static NSTextField *rowLabel(NSString *s)
{
    NSTextField *t = SCLabel(s, 400, METRICS_FONT_SYSTEM_REGULAR_13);
    [t sizeToFit];
    return t;
}

/* A folder's name in a list of folders, indented under its parent. */
static NSString *indented(NSDictionary *entry)
{
    int depth = [[entry objectForKey:@"Depth"] intValue];
    NSString *pad = [@"" stringByPaddingToLength:(NSUInteger)(depth * 4) withString:@" " startingAtIndex:0];
    return [pad stringByAppendingString:[[entry objectForKey:@"Folder"] objectForKey:BHTitle]];
}

/* Ask for the name and folder; add the bookmark unless cancelled. */
static void runAddBookmarkPanel(NSString *title, NSString *url, NSWindow *parent)
{
    BHBookmarks *store = [BHBookmarks sharedBookmarks];
    NSArray *folders = [store allFolders];
    CGFloat m = METRICS_CONTENT_SIDE_MARGIN, inner = ABWidth - 2 * m;
    NSTextField *head = SCLabel(LZString(@"Add this page to your bookmarks:"), inner,
                                METRICS_FONT_SYSTEM_REGULAR_13);
    NSTextField *site = SCLabel(BHShortURL(url), inner, METRICS_FONT_SYSTEM_REGULAR_11);
    NSTextField *nameLabel = rowLabel(LZString(@"Name:")), *folderLabel = rowLabel(LZString(@"Folder:"));
    /* The labels' column is as wide as the widest of them. */
    CGFloat labelW = MAX(NSWidth([nameLabel frame]), NSWidth([folderLabel frame]));
    CGFloat fieldX = m + labelW + METRICS_SPACE_8, fieldW = ABWidth - m - fieldX;
    CGFloat h = METRICS_CONTENT_TOP_MARGIN + NSHeight([head frame]) + METRICS_SPACE_8
              + NSHeight([site frame]) + METRICS_SPACE_16 + METRICS_TEXT_INPUT_FIELD_HEIGHT
              + METRICS_SPACE_8 + METRICS_TEXT_INPUT_FIELD_HEIGHT + METRICS_SPACE_20
              + METRICS_BUTTON_HEIGHT + METRICS_CONTENT_BOTTOM_MARGIN;
    NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, ABWidth, h)
                                                styleMask:NSTitledWindowMask
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    NSView *cv = [panel contentView];
    CGFloat y = h - METRICS_CONTENT_TOP_MARGIN - NSHeight([head frame]);
    NSTextField *name;
    NSPopUpButton *folder;
    NSButton *add, *cancel;
    NSInteger answer, i, n = [folders count];
    static NSDictionary *lastFolder = nil;

    [head setFrameOrigin:NSMakePoint(m, y)];
    y -= METRICS_SPACE_8 + NSHeight([site frame]);
    [site setFrameOrigin:NSMakePoint(m, y)];
    [site setTextColor:[NSColor disabledControlTextColor]];
    y -= METRICS_SPACE_16 + METRICS_TEXT_INPUT_FIELD_HEIGHT;
    [nameLabel setFrameOrigin:NSMakePoint(m + labelW - NSWidth([nameLabel frame]),
        y + floor((METRICS_TEXT_INPUT_FIELD_HEIGHT - NSHeight([nameLabel frame])) / 2))];
    [cv addSubview:nameLabel];
    name = [[[NSTextField alloc] initWithFrame:
        NSMakeRect(fieldX, y, fieldW, METRICS_TEXT_INPUT_FIELD_HEIGHT)] autorelease];
    [name setStringValue:[title length] ? title : BHShortURL(url)];
    y -= METRICS_SPACE_8 + METRICS_TEXT_INPUT_FIELD_HEIGHT;
    [folderLabel setFrameOrigin:NSMakePoint(m + labelW - NSWidth([folderLabel frame]),
        y + floor((METRICS_TEXT_INPUT_FIELD_HEIGHT - NSHeight([folderLabel frame])) / 2))];
    [cv addSubview:folderLabel];
    folder = [[[NSPopUpButton alloc] initWithFrame:
        NSMakeRect(fieldX, y, fieldW, METRICS_TEXT_INPUT_FIELD_HEIGHT) pullsDown:NO] autorelease];
    for (i = 0; i < n; i++) {
        [folder addItemWithTitle:[NSString stringWithFormat:@"%ld", (long)i]];
        [[folder lastItem] setTitle:indented([folders objectAtIndex:i])];
        if ([[folders objectAtIndex:i] objectForKey:@"Folder"] == lastFolder)
            [folder selectItemAtIndex:i];
    }
    if (!lastFolder) {
        /* New bookmarks go in the Bookmarks Menu folder by default. */
        for (i = 0; i < n; i++)
            if ([[folders objectAtIndex:i] objectForKey:@"Folder"] == [store menu])
                [folder selectItemAtIndex:i];
    }

    add = SCButton(LZString(@"Add"), NSApp, @selector(stopModal));
    [add setFrameOrigin:NSMakePoint(ABWidth - m - NSWidth([add frame]), METRICS_CONTENT_BOTTOM_MARGIN)];
    [add setKeyEquivalent:@"\r"];
    cancel = SCButton(LZString(@"Cancel"), NSApp, @selector(abortModal));
    [cancel setFrameOrigin:NSMakePoint(NSMinX([add frame]) - METRICS_BUTTON_HORIZ_INTERSPACE
                                       - NSWidth([cancel frame]), METRICS_CONTENT_BOTTOM_MARGIN)];
    [cancel setKeyEquivalent:@"\033"];

    [panel setTitle:LZString(@"Add Bookmark")];
    [cv addSubview:head]; [cv addSubview:site]; [cv addSubview:name];
    [cv addSubview:folder]; [cv addSubview:add]; [cv addSubview:cancel];
    if (parent) {
        NSRect pf = [parent frame], f = [panel frame];
        [panel setFrameOrigin:NSMakePoint(NSMidX(pf) - NSWidth(f) / 2,
                                          NSMaxY(pf) - NSHeight(f) - 60)];
    } else {
        [panel center];
    }
    [panel makeFirstResponder:name];
    [name selectText:nil];

    answer = [NSApp runModalForWindow:panel];
    if (answer == NSModalResponseStop || answer == NSModalResponseOK) {
        NSInteger sel = [folder indexOfSelectedItem];
        NSMutableDictionary *f = (sel >= 0 && sel < n)
            ? [[folders objectAtIndex:sel] objectForKey:@"Folder"] : [store menu];
        NSString *t = [[name stringValue] stringByTrimmingCharactersInSet:
                          [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        lastFolder = f;   /* identity only, for the next time */
        [store addBookmarkTitled:t URL:url toFolder:f];
    }
    [panel orderOut:nil];
    [panel release];
}

/* The panel runs a run-loop turn later, outside any menu or key event. */
@interface BHAddBookmarkJob : NSObject
{
@public
    NSString *title, *url;
    NSWindow *parent;
}
- (void)run;
@end

@implementation BHAddBookmarkJob
- (void)dealloc { [title release]; [url release]; [parent release]; [super dealloc]; }
- (void)run { runAddBookmarkPanel(title, url, parent); }
@end

void BHAddBookmarkTitled(NSString *title, NSString *url, NSWindow *parent)
{
    BHAddBookmarkJob *job;
    if (!BHIsRecordableURL(url)) {
        NSBeep();
        return;
    }
    job = [[BHAddBookmarkJob new] autorelease];
    job->title = [title copy];
    job->url = [url copy];
    job->parent = [parent retain];
    [job performSelector:@selector(run) withObject:nil afterDelay:0];
}

/* ---- Import Bookmarks… ---- */

void BHRunExportPanel(void)
{
    NSSavePanel *sp = [NSSavePanel savePanel];
    NSString *why = nil;

    [sp setTitle:LZString(@"Export Bookmarks")];
    [sp setRequiredFileType:@"html"];
    /* Without a folder the panel starts in the app's own, which is not
       writable. */
    if ([sp runModalForDirectory:[NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,
                                      NSUserDomainMask, YES) objectAtIndex:0]
                            file:@"Bookmarks.html"] != NSOKButton) {
        return;
    }
    if (![[BHBookmarks sharedBookmarks] exportHTMLFile:[sp filename] error:&why]) {
        NSRunAlertPanel(LZString(@"The bookmarks couldn't be exported."), @"%@", @"OK", nil, nil, why);
    }
}

void BHRunImportPanel(void)
{
    NSOpenPanel *op = [NSOpenPanel openPanel];
    NSString *path, *why = nil, *folder = nil;
    NSUInteger n;

    [op setTitle:LZString(@"Import Bookmarks")];
    [op setCanChooseDirectories:NO];
    [op setAllowsMultipleSelection:NO];
    /* Where another browser's exported file usually is; without a folder
       the panel would start in the app's own. */
    if ([op runModalForDirectory:[NSSearchPathForDirectoriesInDomains(NSDownloadsDirectory,
                                      NSUserDomainMask, YES) objectAtIndex:0]
                            file:nil
                           types:[NSArray arrayWithObjects:@"html", @"htm", @"HTML", @"HTM", nil]]
            != NSOKButton)
        return;
    path = [[op filenames] lastObject];
    if (!path)
        return;
    n = [[BHBookmarks sharedBookmarks] importHTMLFile:path folderTitle:&folder error:&why];
    if (n == 0)
        NSRunAlertPanel(LZString(@"The bookmarks couldn't be imported."), @"%@", @"OK", nil, nil, why);
    else
        NSRunAlertPanel(LZString(@"Bookmarks imported"),
                        LZString(@"%lu bookmarks are in the folder “%@” in the Bookmarks Menu."),
                                 @"OK", nil, nil, (unsigned long)n, folder);
}
