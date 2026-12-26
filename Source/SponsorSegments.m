/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "SponsorSegments.h"

static NSString *const kCategoriesKey = @"SkipVideoSegmentCategories";  /* identifier -> BOOL */

/* SponsorBlock's categories, with its own defaults: only sponsors are
 * skipped until the user chooses more. */
NSArray *SSCategories(void)
{
    static NSArray *categories;

    if (!categories) {
        NSArray *pairs = [NSArray arrayWithObjects:
            @"sponsor", NSLocalizedString(@"Sponsors", nil),
            @"selfpromo", NSLocalizedString(@"Unpaid and self promotion", nil),
            @"interaction", NSLocalizedString(@"Reminders to like or subscribe", nil),
            @"intro", NSLocalizedString(@"Intermissions and intro animations", nil),
            @"outro", NSLocalizedString(@"End cards and credits", nil),
            @"preview", NSLocalizedString(@"Previews and recaps", nil),
            @"filler", NSLocalizedString(@"Filler and tangents", nil),
            @"music_offtopic", NSLocalizedString(@"Non-music parts of music videos", nil), nil];
        NSMutableArray *a = [NSMutableArray array];
        NSUInteger i;

        for (i = 0; i < [pairs count]; i += 2) {
            [a addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                [pairs objectAtIndex:i], @"Identifier", [pairs objectAtIndex:i + 1], @"Title", nil]];
        }
        categories = [a copy];
    }
    return categories;
}

BOOL SSSkipsCategory(NSString *identifier)
{
    id choice = [[[NSUserDefaults standardUserDefaults] dictionaryForKey:kCategoriesKey]
                    objectForKey:identifier];

    return choice ? [choice boolValue] : [identifier isEqualToString:@"sponsor"];
}

void SSSetSkipsCategory(NSString *identifier, BOOL flag)
{
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *choices = [NSMutableDictionary dictionaryWithDictionary:
                                       [ud dictionaryForKey:kCategoriesKey]];

    [choices setObject:[NSNumber numberWithBool:flag] forKey:identifier];
    [ud setObject:choices forKey:kCategoriesKey];
}

NSArray *SSChosenCategories(void)
{
    NSMutableArray *chosen = [NSMutableArray array];
    NSEnumerator *e = [SSCategories() objectEnumerator];
    NSDictionary *c;

    while ((c = [e nextObject])) {
        if (SSSkipsCategory([c objectForKey:@"Identifier"])) {
            [chosen addObject:[c objectForKey:@"Identifier"]];
        }
    }
    return chosen;
}

NSArray *SSSegmentsFromAnswer(NSData *json, NSString *video, NSArray *categories)
{
    NSMutableArray *found = [NSMutableArray array];
    id answer = json ? [NSJSONSerialization JSONObjectWithData:json options:0 error:NULL] : nil;
    NSEnumerator *e;
    NSDictionary *entry;

    if (![answer isKindOfClass:[NSArray class]]) {
        return found;
    }
    e = [answer objectEnumerator];
    while ((entry = [e nextObject])) {
        NSEnumerator *se;
        NSDictionary *s;

        /* The answer holds every video whose hash starts the same. */
        if (![entry isKindOfClass:[NSDictionary class]]
            || ![[entry objectForKey:@"videoID"] isEqual:video]) {
            continue;
        }
        se = [[entry objectForKey:@"segments"] objectEnumerator];
        while ((s = [se nextObject])) {
            NSArray *range = [s objectForKey:@"segment"];
            NSString *category = [s objectForKey:@"category"];
            NSDictionary *c;
            NSString *label = category;

            if (![categories containsObject:category]
                || ![[s objectForKey:@"actionType"] isEqual:@"skip"]
                || ![range isKindOfClass:[NSArray class]] || [range count] != 2) {
                continue;
            }
            for (c in SSCategories()) {
                if ([[c objectForKey:@"Identifier"] isEqual:category]) {
                    label = [c objectForKey:@"Title"];
                }
            }
            [found addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                [range objectAtIndex:0], @"start", [range objectAtIndex:1], @"end",
                [s objectForKey:@"UUID"] ? [s objectForKey:@"UUID"] : @"", @"uuid",
                label, @"label", nil]];
        }
    }
    return found;
}
