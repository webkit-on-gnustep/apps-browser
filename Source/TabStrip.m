/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "TabStrip.h"
#import "BrowserWindowController.h"
#import "BrowserTab.h"
#import <GNUstepGUI/GSTheme.h>
#import "Glyphs.h"
#import "AppearanceMetrics.h"
#import "Localized.h"

/* GSTheme draws the tab fills with this; it is not in its public header. */
@interface GSTheme (TabStripFill)
- (void)drawTabFillInRect:(NSRect)rect forPart:(GSTabPart)part type:(NSTabViewType)type;
@end

static const NSTabViewType kType = NSTopTabsBezelBorder;
/* Like Chrome: tabs share the width up to this, then get narrower. */
static const CGFloat kMaxTabWidth = 200.0;
static const CGFloat kCloseSize = 12.0;
static const CGFloat kPadding = 3.0;
static const CGFloat kIconSize = 16.0;
static const CGFloat kCaptureDot = 8.0;
/* A pinned tab: its icon with padding on both sides. */
static const CGFloat kPinnedWidth = 16.0 + 2 * 10.0;
static const CGFloat kSeparatorWidth = 1.0;
static const CGFloat kStripMargin = 4.0;

@implementation TabStrip

+ (CGFloat)height
{
    return [[GSTheme theme] tabHeightForType:kType];
}

- (id)initWithFrame:(NSRect)frame tabView:(NSTabView *)tabView
         controller:(BrowserWindowController *)controller
{
    if ((self = [super initWithFrame:frame])) {
        _tabView = [tabView retain];
        _controller = controller;
        _pressedClose = -1;
        _hoverClose = -1;
        _draggedTab = -1;
        _closeTracking = [[NSMutableArray alloc] init];
    }
    return self;
}

- (void)dealloc
{
    [_closeTracking release];
    [_tabView release];
    [super dealloc];
}

/* As in NSTabView, which the theme's tab images are drawn for. */
- (BOOL)isFlipped
{
    return YES;
}

/* The theme's control color moved toward its text color by fraction:
   mixed here, opaque, because a fill with alpha is not blended by every
   backend. Follows the appearance, as both colors do. */
static NSColor *TSMix(CGFloat fraction)
{
    NSString *rgb = NSCalibratedRGBColorSpace;
    NSColor *base = [[NSColor controlColor] colorUsingColorSpaceName:rgb];
    NSColor *text = [[NSColor controlTextColor] colorUsingColorSpaceName:rgb];

    if (!base || !text) {
        return [NSColor gridColor];
    }
    return [base blendedColorWithFraction:fraction ofColor:text];
}

/* Between two tabs, in the theme's text color so it shows in a light
   appearance and a dark one alike. Left out beside the chosen tab, which
   its own fill sets apart. */
- (void)drawSeparatorAtX:(CGFloat)x
{
    NSRect b = [self bounds];

    [TSMix(0.25) set];
    NSRectFill(NSMakeRect(x, NSMinY(b) + 6, kSeparatorWidth, NSHeight(b) - 12));
}

/* Where tab i's label and button go: between its edge images. */
- (BOOL)isPinned:(NSInteger)i
{
    return [(BrowserTab *)[[_tabView tabViewItemAtIndex:i] identifier] isPinned];
}

/* Pinned tabs first, each kPinnedWidth wide; the others share the rest. */
- (NSRect)tabRect:(NSInteger)i
{
    NSInteger count = [_tabView numberOfTabViewItems];
    NSInteger pinned = (NSInteger)[_controller pinnedTabCount];
    /* No edge images: GNUstep's classic ones are drawn for a light theme
       and show as white marks on a dark one. A separator between tabs. */
    CGFloat left = kStripMargin;
    CGFloat junction = kSeparatorWidth;
    CGFloat right = 0;
    CGFloat room = NSWidth([self bounds]) - left - right - junction * (count - 1)
                   - METRICS_BEVEL_BUTTON_WIDTH - pinned * kPinnedWidth;
    CGFloat width = floor(MIN(kMaxTabWidth, room / MAX(count - pinned, 1)));

    if (i < pinned) {
        return NSMakeRect(left + i * (kPinnedWidth + junction), 0, kPinnedWidth,
                          NSHeight([self bounds]));
    }
    return NSMakeRect(left + pinned * (kPinnedWidth + junction) + (i - pinned) * (width + junction),
                      0, width, NSHeight([self bounds]));
}

/* New Tab, at the right end of the row, as in Safari. */
- (NSRect)plusRect
{
    NSRect b = [self bounds];

    return NSMakeRect(NSMaxX(b) - METRICS_BEVEL_BUTTON_WIDTH, 0,
                      METRICS_BEVEL_BUTTON_WIDTH, NSHeight(b));
}

- (NSRect)closeRect:(NSInteger)i
{
    NSRect t = [self tabRect:i];

    return NSMakeRect(NSMaxX(t) - kPadding - kCloseSize,
                      floor(NSMidY(t) - kCloseSize / 2.0), kCloseSize, kCloseSize);
}

- (NSInteger)tabAtPoint:(NSPoint)p
{
    NSInteger i, count = [_tabView numberOfTabViewItems];

    for (i = 0; i < count; i++) {
        NSRect t = [self tabRect:i];
        if (p.x >= NSMinX(t) && p.x < NSMaxX(t)) {
            return i;
        }
    }
    return -1;
}

/* Filled when the pointer is on it, so it shows it would close the tab;
   darker while held down. */
- (void)drawCloseButton:(NSRect)r hover:(BOOL)hover pressed:(BOOL)pressed
{
    NSBezierPath *circle = [NSBezierPath bezierPathWithOvalInRect:NSInsetRect(r, 0.5, 0.5)];
    NSBezierPath *x = [NSBezierPath bezierPath];
    NSRect cross = NSInsetRect(r, 3.5, 3.5);
    NSColor *ink = [NSColor colorWithCalibratedWhite:0.35 alpha:1.0];

    if (pressed || hover) {
        [[NSColor colorWithCalibratedWhite:pressed ? 0.25 : 0.55 alpha:1.0] set];
        [circle fill];
        ink = [NSColor whiteColor];
    } else {
        [ink set];
        [circle setLineWidth:1.0];
        [circle stroke];
    }
    [x moveToPoint:NSMakePoint(NSMinX(cross), NSMinY(cross))];
    [x lineToPoint:NSMakePoint(NSMaxX(cross), NSMaxY(cross))];
    [x moveToPoint:NSMakePoint(NSMaxX(cross), NSMinY(cross))];
    [x lineToPoint:NSMakePoint(NSMinX(cross), NSMaxY(cross))];
    [x setLineWidth:1.5];
    [ink set];
    [x stroke];
}

/* Where a tab that plays sound shows its speaker, left of its close
   button; a click there mutes or unmutes the tab. */
- (NSRect)audioRect:(NSInteger)i
{
    return NSOffsetRect([self closeRect:i], -(kCloseSize + kPadding), 0);
}

/* A speaker, with sound waves, or crossed out when muted. Drawn rather
   than an image, so it takes the text's color. */
static void drawSpeaker(NSRect r, BOOL muted)
{
    CGFloat x = NSMinX(r), y = NSMinY(r), h = NSHeight(r);
    NSBezierPath *body = [NSBezierPath bezierPath];
    NSBezierPath *marks = [NSBezierPath bezierPath];

    [body moveToPoint:NSMakePoint(x, y + h * 0.35)];
    [body lineToPoint:NSMakePoint(x + h * 0.25, y + h * 0.35)];
    [body lineToPoint:NSMakePoint(x + h * 0.55, y + h * 0.1)];
    [body lineToPoint:NSMakePoint(x + h * 0.55, y + h * 0.9)];
    [body lineToPoint:NSMakePoint(x + h * 0.25, y + h * 0.65)];
    [body lineToPoint:NSMakePoint(x, y + h * 0.65)];
    [body closePath];
    [[NSColor controlTextColor] set];
    [body fill];
    if (muted) {
        [marks moveToPoint:NSMakePoint(x + h * 0.7, y + h * 0.35)];
        [marks lineToPoint:NSMakePoint(x + h, y + h * 0.65)];
        [marks moveToPoint:NSMakePoint(x + h * 0.7, y + h * 0.65)];
        [marks lineToPoint:NSMakePoint(x + h, y + h * 0.35)];
    } else {
        [marks appendBezierPathWithArcWithCenter:NSMakePoint(x + h * 0.5, y + h * 0.5)
                                          radius:h * 0.3 startAngle:-45 endAngle:45];
        [marks moveToPoint:NSMakePoint(x + h * 0.5 + h * 0.48 * 0.7071, y + h * 0.5 - h * 0.48 * 0.7071)];
        [marks appendBezierPathWithArcWithCenter:NSMakePoint(x + h * 0.5, y + h * 0.5)
                                          radius:h * 0.48 startAngle:-45 endAngle:45];
    }
    [marks setLineWidth:1.2];
    [marks stroke];
}

- (void)drawLabel:(NSString *)label icon:(NSImage *)icon
          capture:(WebMediaCaptureState)capture audio:(NSInteger)audio inRect:(NSRect)r
{
    NSMutableParagraphStyle *style = [[[NSMutableParagraphStyle alloc] init] autorelease];
    NSDictionary *attrs;
    NSRect text;
    NSSize size;

    [style setLineBreakMode:NSLineBreakByTruncatingTail];
    attrs = [NSDictionary dictionaryWithObjectsAndKeys:
                 [NSFont systemFontOfSize:11.0], NSFontAttributeName,
                 [NSColor controlTextColor], NSForegroundColorAttributeName,
                 style, NSParagraphStyleAttributeName, nil];
    size = [label sizeWithAttributes:attrs];
    text = NSMakeRect(NSMinX(r) + kPadding, floor(NSMidY(r) - size.height / 2.0),
                      NSWidth(r) - 3.0 * kPadding - kCloseSize, size.height);
    /* audio: 0 silent, 1 playing, 2 muted. */
    if (audio) {
        drawSpeaker(NSMakeRect(NSMaxX(r) - 2.0 * kPadding - 2.0 * kCloseSize,
                               floor(NSMidY(r) - kCloseSize / 2.0), kCloseSize, kCloseSize),
                    audio == 2);
        text.size.width -= kCloseSize + kPadding;
    }
    /* The site's icon first, as people find a tab by it before reading. */
    if (icon) {
        NSRect box = NSMakeRect(NSMinX(text), floor(NSMidY(r) - kIconSize / 2.0), kIconSize, kIconSize);
        [icon drawInRect:box fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1.0
          respectFlipped:YES hints:nil];
        text.origin.x += kIconSize + kPadding;
        text.size.width -= kIconSize + kPadding;
    }
    /* A page using the camera or microphone is found among many tabs by a
       recording dot; gray while the page has paused it. */
    if (capture != WebMediaCaptureNone) {
        NSRect dot = NSMakeRect(NSMinX(text), floor(NSMidY(r) - kCaptureDot / 2.0),
                                kCaptureDot, kCaptureDot);
        [(capture == WebMediaCaptureActive
              ? [NSColor colorWithCalibratedRed:0.85 green:0.1 blue:0.1 alpha:1.0]
              : [NSColor grayColor]) set];
        [[NSBezierPath bezierPathWithOvalInRect:dot] fill];
        text.origin.x += kCaptureDot + kPadding;
        text.size.width -= kCaptureDot + kPadding;
    }
    [label drawInRect:text withAttributes:attrs];
}

/* Only the site's icon, or the first letter of the title without one. */
- (void)drawPinnedTab:(BrowserTab *)tab inRect:(NSRect)r
{
    NSImage *icon = [tab icon];

    if (icon) {
        [icon drawInRect:NSMakeRect(floor(NSMidX(r) - kIconSize / 2.0),
                                    floor(NSMidY(r) - kIconSize / 2.0), kIconSize, kIconSize)
                fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1.0
          respectFlipped:YES hints:nil];
    } else {
        NSString *letter = [[tab title] length] ? [[[tab title] substringToIndex:1] uppercaseString]
                                                : @"?";
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            [NSFont boldSystemFontOfSize:12.0], NSFontAttributeName,
            [NSColor controlTextColor], NSForegroundColorAttributeName, nil];
        NSSize size = [letter sizeWithAttributes:attrs];
        [letter drawAtPoint:NSMakePoint(floor(NSMidX(r) - size.width / 2.0),
                                        floor(NSMidY(r) - size.height / 2.0))
             withAttributes:attrs];
    }
}

/* One tracking rect per X, made again when the tabs move. */
- (void)updateCloseTracking
{
    NSInteger i, count = [_tabView numberOfTabViewItems];
    NSSize layout = NSMakeSize(count * 1000 + [_controller pinnedTabCount],
                               count ? NSWidth([self tabRect:count - 1]) : 0);

    if ([self window] == nil || NSEqualSizes(layout, _trackedLayout)) {
        return;
    }
    for (NSNumber *tag in _closeTracking) {
        [self removeTrackingRect:[tag integerValue]];
    }
    [_closeTracking removeAllObjects];
    for (i = 0; i < count; i++) {
        /* A pinned tab has no close button to light up. */
        if ([self isPinned:i]) {
            continue;
        }
        [_closeTracking addObject:[NSNumber numberWithInteger:
            [self addTrackingRect:[self closeRect:i] owner:self
                         userData:(void *)(intptr_t)i assumeInside:NO]]];
    }
    _trackedLayout = layout;
    _hoverClose = -1;
}

- (void)mouseEntered:(NSEvent *)e
{
    _hoverClose = (NSInteger)(intptr_t)[e userData];
    [self setNeedsDisplay:YES];
}

- (void)mouseExited:(NSEvent *)e
{
    if (_hoverClose == (NSInteger)(intptr_t)[e userData]) {
        _hoverClose = -1;
        [self setNeedsDisplay:YES];
    }
}

- (void)drawRect:(NSRect)dirty
{
    [self updateCloseTracking];
    [self drawTabsInRect:dirty];
}

- (void)drawTabsInRect:(NSRect)dirty
{
    GSTheme *theme = [GSTheme theme];
    NSInteger i, count = [_tabView numberOfTabViewItems];
    NSTabViewItem *selected = [_tabView selectedTabViewItem];
    CGFloat end = kStripMargin;

    (void)dirty;
    [theme drawTabFillInRect:NSMakeRect(0, 0, kStripMargin, NSHeight([self bounds]))
                     forPart:GSTabBackgroundFill
                        type:kType];
    for (i = 0; i < count; i++) {
        NSTabViewItem *item = [_tabView tabViewItemAtIndex:i];
        BOOL on = item == selected;
        BOOL previousOn = i > 0 && [_tabView tabViewItemAtIndex:i - 1] == selected;
        NSRect r = [self tabRect:i];

        if (i > 0) {
            NSRect gap = NSMakeRect(NSMinX(r) - kSeparatorWidth, 0, kSeparatorWidth,
                                    NSHeight([self bounds]));
            [theme drawTabFillInRect:gap forPart:GSTabUnSelectedFill type:kType];
            if (!on && !previousOn) {
                [self drawSeparatorAtX:NSMinX(gap)];
            }
        }
        [theme drawTabFillInRect:r forPart:on ? GSTabSelectedFill : GSTabUnSelectedFill
                            type:kType];
        if (on) {
            /* A theme may fill both kinds of tab alike: tint the chosen
               one in its text color, which stands out in either appearance. */
            [TSMix(0.12) set];
            NSRectFill(NSInsetRect(r, 0, 3));
        }
        if ([self isPinned:i]) {
            [self drawPinnedTab:(BrowserTab *)[item identifier] inRect:r];
        } else {
            [self drawLabel:[item label] icon:[(BrowserTab *)[item identifier] icon]
                    capture:[(BrowserTab *)[item identifier] captureState]
                      audio:[self audioOf:[(BrowserTab *)[item identifier] webView]] inRect:r];
            [self drawCloseButton:[self closeRect:i]
                            hover:i == _hoverClose && _pressedClose < 0
                          pressed:i == _pressedClose && _closeArmed];
        }
        if (i == count - 1) {
            end = NSMaxX(r);
        }
    }
    if (end < NSMaxX([self bounds])) {
        [theme drawTabFillInRect:NSMakeRect(end, 0, NSMaxX([self bounds]) - end,
                                            NSHeight([self bounds]))
                         forPart:GSTabBackgroundFill
                            type:kType];
    }
    {
        NSRect p = [self plusRect];
        CGFloat side = METRICS_BEVEL_ICON_SIDE;
        [BGGlyphImage(BGPlus, side) drawInRect:NSMakeRect(floor(NSMidX(p) - side / 2.0),
                                                          floor(NSMidY(p) - side / 2.0), side, side)
                                      fromRect:NSZeroRect
                                     operation:NSCompositeSourceOver
                                      fraction:1.0
                                respectFlipped:YES
                                         hints:nil];
    }
}

- (NSInteger)audioOf:(WebView *)view
{
    return [view isMuted] ? 2 : [view isPlayingAudio] ? 1 : 0;
}

/* A tab's menu: what other browsers offer on a right-click on a tab. */
- (NSMenu *)menuForEvent:(NSEvent *)e
{
    NSInteger i = [self tabAtPoint:[self convertPoint:[e locationInWindow] fromView:nil]];
    BrowserTab *tab;
    NSMenu *menu;

    if (i < 0) {
        return nil;
    }
    tab = [self tabAt:i];
    menu = [[[NSMenu alloc] initWithTitle:LZString(@"Tab")] autorelease];
    [[menu addItemWithTitle:[[tab webView] isMuted] ? LZString(@"Unmute Tab") : LZString(@"Mute Tab")
                     action:@selector(toggleMute:) keyEquivalent:@""] setRepresentedObject:tab];
    [[menu addItemWithTitle:[tab isPinned] ? LZString(@"Unpin Tab") : LZString(@"Pin Tab")
                     action:@selector(togglePin:) keyEquivalent:@""] setRepresentedObject:tab];
    [[menu addItemWithTitle:LZString(@"Duplicate Tab") action:@selector(duplicateTab:)
              keyEquivalent:@""] setRepresentedObject:tab];
    [menu addItem:[NSMenuItem separatorItem]];
    [[menu addItemWithTitle:LZString(@"Close Tab") action:@selector(closeTabFromMenu:)
              keyEquivalent:@""] setRepresentedObject:tab];
    [[menu addItemWithTitle:LZString(@"Close Other Tabs") action:@selector(closeOtherTabs:)
              keyEquivalent:@""] setRepresentedObject:tab];
    for (NSMenuItem *item in [menu itemArray]) {
        [item setTarget:self];
    }
    return menu;
}

- (void)toggleMute:(id)sender
{
    WebView *view = [[sender representedObject] webView];
    [view setMuted:![view isMuted]];
}

- (void)togglePin:(id)sender
{
    BrowserTab *tab = [sender representedObject];
    [_controller setBrowserTab:tab pinned:![tab isPinned]];
}

- (void)duplicateTab:(id)sender
{
    NSString *url = [[sender representedObject] URLString];
    if ([url length]) {
        [[_controller newTabReturningTab] loadURLString:url];
    }
}

- (void)closeTabFromMenu:(id)sender
{
    [_controller closeBrowserTab:[sender representedObject]];
}

- (void)closeOtherTabs:(id)sender
{
    BrowserTab *keep = [sender representedObject];
    for (BrowserTab *t in [[[_controller tabs] copy] autorelease]) {
        if (t != keep) {
            [_controller closeBrowserTab:t];
        }
    }
}

- (BrowserTab *)tabAt:(NSInteger)i
{
    return (BrowserTab *)[[_tabView tabViewItemAtIndex:i] identifier];
}

- (void)mouseDown:(NSEvent *)e
{
    NSPoint p = [self convertPoint:[e locationInWindow] fromView:nil];
    NSInteger i = [self tabAtPoint:p];

    if (NSPointInRect(p, [self plusRect])) {
        [_controller newTab:self];
        return;
    }
    if (i < 0) {
        return;
    }
    if (![self isPinned:i] && [self audioOf:[[self tabAt:i] webView]]
        && NSPointInRect(p, [self audioRect:i])) {
        WebView *view = [[self tabAt:i] webView];
        [view setMuted:![view isMuted]];
        return;
    }
    if (![self isPinned:i] && NSPointInRect(p, [self closeRect:i])) {
        _pressedClose = i;
        _closeArmed = YES;
        [self setNeedsDisplay:YES];
        return;
    }
    [_tabView selectTabViewItemAtIndex:i];
    _draggedTab = i;
    _dragStartX = p.x;
}

- (void)mouseDragged:(NSEvent *)e
{
    BOOL inside;
    NSPoint p = [self convertPoint:[e locationInWindow] fromView:nil];

    /* Dragging a tab along the strip moves it: once the pointer is over
       another tab, the dragged one takes that tab's place. */
    if (_draggedTab >= 0 && fabs(p.x - _dragStartX) > 4.0) {
        NSInteger count = [_tabView numberOfTabViewItems];
        NSInteger target = [self tabAtPoint:NSMakePoint(p.x, NSMidY([self tabRect:0]))];
        if (target < 0) {
            target = p.x < NSMinX([self tabRect:0]) ? 0 : count - 1;
        }
        if (target != _draggedTab) {
            [_controller moveBrowserTab:[self tabAt:_draggedTab] toIndex:target];
            _draggedTab = target;
            [self setNeedsDisplay:YES];
        }
        return;
    }
    if (_pressedClose < 0) {
        return;
    }
    inside = NSPointInRect([self convertPoint:[e locationInWindow] fromView:nil],
                           [self closeRect:_pressedClose]);
    if (inside != _closeArmed) {
        _closeArmed = inside;
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseUp:(NSEvent *)e
{
    NSInteger i = _pressedClose;
    BOOL close = _closeArmed;

    (void)e;
    _draggedTab = -1;
    _pressedClose = -1;
    _closeArmed = NO;
    [self setNeedsDisplay:YES];
    if (i >= 0 && close && i < [_tabView numberOfTabViewItems]) {
        [_controller closeBrowserTab:[self tabAt:i]];
    }
}

/* A middle click closes a tab, and on the strip beside the tabs opens a
 * new one, as in other browsers. */
- (void)otherMouseUp:(NSEvent *)e
{
    NSInteger i = [self tabAtPoint:[self convertPoint:[e locationInWindow] fromView:nil]];

    if ([e buttonNumber] != 2) {
        return;
    }
    if (i >= 0) {
        [_controller closeBrowserTab:[self tabAt:i]];
    } else {
        [_controller newTab:nil];
    }
}

@end
