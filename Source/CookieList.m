/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "CookieList.h"
#import "SiteData.h"
#import "Localized.h"
#import <WebKit/WebKit.h>

static NSString *const kName = @"Name";
static NSString *const kUntil = @"Until";
static NSString *const kKeep = @"Keep";

@implementation SDCookieList

- (NSTableColumn *)_column:(NSString *)identifier title:(NSString *)title width:(CGFloat)width
{
    NSTableColumn *c = [[[NSTableColumn alloc] initWithIdentifier:identifier] autorelease];

    [[c headerCell] setStringValue:title];
    [c setWidth:width];
    [c setEditable:NO];
    [_table addTableColumn:c];
    return c;
}

- (id)initWithFrame:(NSRect)frame
{
    NSTableColumn *keep;
    NSButtonCell *box;

    if (!(self = [super init])) {
        return nil;
    }
    _scroll = [[NSScrollView alloc] initWithFrame:frame];
    [_scroll setHasVerticalScroller:YES];
    [_scroll setBorderType:NSBezelBorder];
    _table = [[NSTableView alloc] initWithFrame:[[_scroll contentView] bounds]];
    keep = [self _column:kKeep title:LZString(@"Keep") width:40];
    box = [[[NSButtonCell alloc] init] autorelease];
    [box setButtonType:NSSwitchButton];
    [box setTitle:@""];
    [keep setDataCell:box];
    [keep setEditable:YES];
    [self _column:kName title:LZString(@"Name") width:NSWidth(frame) - 40 - 150 - 30];
    [self _column:kUntil title:LZString(@"Expires") width:150];
    [_table setDataSource:(id)self];
    [_table setDelegate:(id)self];
    [_table setAllowsEmptySelection:YES];
    [_scroll setDocumentView:_table];
    return self;
}

- (void)dealloc
{
    [_table setDataSource:nil];
    [_table setDelegate:nil];
    [_table release];
    [_scroll release];
    [_cookies release];
    [_site release];
    [super dealloc];
}

- (NSScrollView *)view
{
    return _scroll;
}

- (NSUInteger)numberOfCookies
{
    return [_cookies count];
}

- (void)_setCookies:(NSArray *)cookies
{
    [_cookies release];
    _cookies = [cookies retain];
    [_table reloadData];
}

- (void)showSite:(NSString *)site
{
    [_site release];
    _site = [site copy];
    [self _setCookies:[NSArray array]];
    if (!site) {
        return;
    }
    [self retain];
    [[WebDataStore defaultDataStore] getAllCookies:^(NSArray *cookies) {
        NSMutableArray *mine = [NSMutableArray array];

        /* Another site may have been asked for meanwhile. */
        if ([_site isEqualToString:site]) {
            for (NSHTTPCookie *c in cookies) {
                if (SDNameBelongsToSite([c domain], site)) {
                    [mine addObject:c];
                }
            }
            [mine sortUsingComparator:^NSComparisonResult(id a, id b) {
                return [[a name] caseInsensitiveCompare:[b name]];
            }];
            [self _setCookies:mine];
        }
        [self release];
    }];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)table
{
    (void)table;
    return [_cookies count];
}

- (id)tableView:(NSTableView *)table objectValueForTableColumn:(NSTableColumn *)column
            row:(NSInteger)row
{
    NSHTTPCookie *c = [_cookies objectAtIndex:row];
    NSString *identifier = [column identifier];

    (void)table;
    if ([identifier isEqualToString:kKeep]) {
        return [NSNumber numberWithBool:SDKeepsCookie(c)];
    }
    if ([identifier isEqualToString:kName]) {
        return [c name];
    }
    if ([c isSessionOnly] || ![c expiresDate]) {
        return LZString(@"When Browser quits");
    }
    return [NSDateFormatter localizedStringFromDate:[c expiresDate]
                                          dateStyle:NSDateFormatterMediumStyle
                                          timeStyle:NSDateFormatterNoStyle];
}

- (void)tableView:(NSTableView *)table setObjectValue:(id)value
   forTableColumn:(NSTableColumn *)column row:(NSInteger)row
{
    (void)table;
    if ([[column identifier] isEqualToString:kKeep]) {
        SDSetKeepsCookie([_cookies objectAtIndex:row], [value boolValue]);
    }
}

@end
