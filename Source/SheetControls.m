/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "SheetControls.h"
#import "AppearanceMetrics.h"

/* The cell's own measure gives one line here for text that wraps, so the
   text is laid out as a text view would. */
static CGFloat textHeight(NSString *text, NSFont *font, CGFloat width)
{
    NSTextStorage *storage = [[[NSTextStorage alloc] initWithString:text
        attributes:[NSDictionary dictionaryWithObject:font forKey:NSFontAttributeName]] autorelease];
    NSLayoutManager *layout = [[[NSLayoutManager alloc] init] autorelease];
    /* The cell insets its text by a couple of points on each side. */
    NSTextContainer *container = [[[NSTextContainer alloc]
        initWithContainerSize:NSMakeSize(width - 4, 1.0e6)] autorelease];

    /* Characters the font lacks are measured in the font that shows them:
       without this they count as nothing, and Japanese as one line. */
    [storage fixAttributesInRange:NSMakeRange(0, [storage length])];
    [layout addTextContainer:container];
    [storage addLayoutManager:layout];
    [layout glyphRangeForTextContainer:container];
    return ceil(NSHeight([layout usedRectForTextContainer:container])) + 4;
}

NSTextField *SCLabel(NSString *text, CGFloat width, NSFont *font)
{
    NSTextField *t = [[[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, width, 10)] autorelease];

    [t setStringValue:text];
    [t setEditable:NO];
    [t setSelectable:NO];
    [t setBezeled:NO];
    [t setBordered:NO];
    [t setDrawsBackground:NO];
    [t setFont:font];
    [[t cell] setWraps:YES];
    [t setFrameSize:NSMakeSize(width, textHeight(text, font, width))];
    return t;
}

NSButton *SCButton(NSString *title, id target, SEL action)
{
    NSButton *b = [[[NSButton alloc] initWithFrame:
        NSMakeRect(0, 0, METRICS_BUTTON_MIN_WIDTH, METRICS_BUTTON_HEIGHT)] autorelease];

    [b setTitle:title];
    [b setBezelStyle:NSRoundedBezelStyle];
    [b setTarget:target];
    [b setAction:action];
    /* sizeToFit gives the title's width, and a height of the theme's own
       that is not the metrics' button height. */
    [b sizeToFit];
    [b setFrameSize:NSMakeSize(MAX(ceil(NSWidth([b frame])), METRICS_BUTTON_MIN_WIDTH),
                               METRICS_BUTTON_HEIGHT)];
    return b;
}

NSButton *SCCheckbox(NSString *title, id target, SEL action, CGFloat width)
{
    NSButton *b = [[[NSButton alloc] initWithFrame:
        NSMakeRect(0, 0, width, METRICS_RADIO_BUTTON_SIZE)] autorelease];

    [b setButtonType:NSSwitchButton];
    [b setTitle:title];
    [b setTarget:target];
    [b setAction:action];
    return b;
}
