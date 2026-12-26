/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "SponsorSkip.h"
#import "SponsorSegments.h"
#import "URLFetch.h"
#import "AppearanceMetrics.h"
#import "SheetControls.h"
#import "Localized.h"
#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>

static NSString *const kSkipKey = @"SkipVideoSegments";
static NSString *const kHandlerName = @"browserSponsorSkip";
static NSString *const kWorldName = @"BrowserSponsorSkip";

BOOL SSSkipsSegments(void)
{
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];

    return [ud objectForKey:kSkipKey] ? [ud boolForKey:kSkipKey] : YES;
}

void SSSetSkipsSegments(BOOL flag)
{
    [[NSUserDefaults standardUserDefaults] setBool:flag forKey:kSkipKey];
}

/* Looks the segments up off the main thread and answers the page. */
@interface SSLookup : NSObject
{
@public
    NSString *video;
    NSURL *url;
    NSArray *categories;
    id<WebScriptMessageReply> reply;
}
@end

@implementation SSLookup

- (void)dealloc
{
    [video release];
    [url release];
    [categories release];
    [(id)reply release];
    [super dealloc];
}

- (void)run
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSData *answer = UFDataAtURL(url);

    [self performSelectorOnMainThread:@selector(answer:) withObject:answer waitUntilDone:NO];
    [pool release];
}

- (void)answer:(NSData *)answer
{
    [reply replyWithObject:SSSegmentsFromAnswer(answer, video, categories)];
}

@end

@interface SSHandler : NSObject <WebScriptMessageHandler>
@end

@implementation SSHandler

- (void)userContentController:(WebUserContentController *)controller
      didReceiveScriptMessage:(WebScriptMessage *)message
                        reply:(id<WebScriptMessageReply>)reply
{
    NSDictionary *body = [message body];
    NSString *video = [body isKindOfClass:[NSDictionary class]] ? [body objectForKey:@"video"] : nil;
    NSString *prefix = [body isKindOfClass:[NSDictionary class]] ? [body objectForKey:@"prefix"] : nil;
    NSCharacterSet *hex = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"]
                              invertedSet];
    NSArray *categories = SSChosenCategories();
    NSData *json;
    NSString *list;
    SSLookup *lookup;

    (void)controller;
    if (![video isKindOfClass:[NSString class]] || ![prefix isKindOfClass:[NSString class]]
        || [prefix length] != 4 || [prefix rangeOfCharacterFromSet:hex].location != NSNotFound
        || ![categories count]) {
        [reply replyWithObject:[NSArray array]];
        return;
    }
    json = [NSJSONSerialization dataWithJSONObject:categories options:0 error:NULL];
    list = [[[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] autorelease];
    lookup = [[[SSLookup alloc] init] autorelease];
    lookup->video = [video copy];
    lookup->categories = [categories retain];
    lookup->reply = [(id)reply retain];
    lookup->url = [[NSURL alloc] initWithString:[NSString stringWithFormat:
        @"https://sponsor.ajay.app/api/skipSegments/%@?categories=%@", prefix,
        [list stringByAddingPercentEncodingWithAllowedCharacters:
            [NSCharacterSet URLQueryAllowedCharacterSet]]]];
    [NSThread detachNewThreadSelector:@selector(run) toTarget:lookup withObject:nil];
}

@end

void SSPrepareView(WebView *view)
{
    static SSHandler *handler;
    static NSString *source;
    WebUserContentController *content = [view userContentController];

    if (!SSSkipsSegments()) {
        return;
    }
    if (!source) {
        NSString *path = [[NSBundle mainBundle] pathForResource:@"SponsorSkip" ofType:@"js"];
        source = [[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding
                                               error:NULL] retain];
        if (!source) {
            [NSException raise:NSInternalInconsistencyException
                        format:@"SponsorSkip.js is missing from Browser's resources"];
        }
        handler = [[SSHandler alloc] init];
    }
    [content addUserScript:[[[WebUserScript alloc] initWithSource:source
                                                   injectionTime:WebUserScriptInjectAtDocumentEnd
                                                forMainFrameOnly:NO
                                                       worldName:kWorldName] autorelease]];
    [content addScriptMessageHandler:handler name:kHandlerName worldName:kWorldName];
}

/* The choice of what to skip, with where the segments come from. */
@interface SSSettings : NSObject
{
    NSPanel *_panel;
    NSMutableArray *_boxes;
}
- (void)show;
@end

@implementation SSSettings

- (id)init
{
    CGFloat w = METRICS_ALERT_MIN_WIDTH, m = METRICS_CONTENT_SIDE_MARGIN, inner = w - 2 * m;
    NSTextField *intro, *credit;
    NSButton *done;
    NSArray *categories = SSCategories();
    CGFloat h, y;
    NSUInteger i;

    if (!(self = [super init])) {
        return nil;
    }
    intro = SCLabel(LZString(@"Skip these parts of YouTube videos, as SponsorBlock's contributors marked them:"),
                    inner, METRICS_FONT_SYSTEM_REGULAR_13);
    credit = SCLabel(LZString(@"Segments from SponsorBlock (sponsor.ajay.app) by its contributors, under "
                              @"CC BY-NC-SA 4.0. Only the start of a hash of the video goes there, not "
                              @"which video you watch."), inner, METRICS_FONT_SYSTEM_REGULAR_11);
    h = METRICS_CONTENT_TOP_MARGIN + NSHeight([intro frame]) + METRICS_SPACE_8
        + [categories count] * METRICS_RADIO_BUTTON_LINE_SPACING + METRICS_SPACE_8
        + NSHeight([credit frame]) + METRICS_BUTTON_VERT_INTERSPACE * 2 + METRICS_BUTTON_HEIGHT
        + METRICS_CONTENT_BOTTOM_MARGIN;
    _panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, w, h)
                                        styleMask:NSTitledWindowMask | NSClosableWindowMask
                                          backing:NSBackingStoreBuffered defer:YES];
    [_panel setTitle:LZString(@"Skipping in Videos")];
    [_panel setReleasedWhenClosed:NO];

    y = h - METRICS_CONTENT_TOP_MARGIN - NSHeight([intro frame]);
    [intro setFrameOrigin:NSMakePoint(m, y)];
    [[_panel contentView] addSubview:intro];
    y -= METRICS_SPACE_8;
    _boxes = [[NSMutableArray alloc] init];
    for (i = 0; i < [categories count]; i++) {
        NSButton *box = SCCheckbox([[categories objectAtIndex:i] objectForKey:@"Title"],
                                   self, @selector(categoryChanged:), inner);
        y -= METRICS_RADIO_BUTTON_LINE_SPACING;
        [box setFrameOrigin:NSMakePoint(m, y + (METRICS_RADIO_BUTTON_LINE_SPACING
                                                - METRICS_RADIO_BUTTON_SIZE) / 2)];
        [box setTag:(NSInteger)i];
        [[_panel contentView] addSubview:box];
        [_boxes addObject:box];
    }
    y -= METRICS_SPACE_8 + NSHeight([credit frame]);
    [credit setFrameOrigin:NSMakePoint(m, y)];
    [[_panel contentView] addSubview:credit];

    done = SCButton(LZString(@"Done"), self, @selector(done:));
    [done setKeyEquivalent:@"\r"];
    [done setFrameOrigin:NSMakePoint(w - m - NSWidth([done frame]), METRICS_CONTENT_BOTTOM_MARGIN)];
    [[_panel contentView] addSubview:done];
    [_panel center];
    return self;
}

- (void)show
{
    NSArray *categories = SSCategories();
    NSUInteger i;

    for (i = 0; i < [_boxes count]; i++) {
        [[_boxes objectAtIndex:i] setState:
            SSSkipsCategory([[categories objectAtIndex:i] objectForKey:@"Identifier"])
                ? NSOnState : NSOffState];
    }
    [_panel makeKeyAndOrderFront:nil];
}

- (void)categoryChanged:(id)sender
{
    SSSetSkipsCategory([[SSCategories() objectAtIndex:(NSUInteger)[sender tag]] objectForKey:@"Identifier"],
                       [sender state] == NSOnState);
}

- (void)done:(id)sender
{
    (void)sender;
    [_panel orderOut:nil];
}

@end

void SSShowSettings(void)
{
    static SSSettings *settings;

    if (!settings) {
        settings = [[SSSettings alloc] init];
    }
    [settings show];
}
