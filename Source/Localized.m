/*
 * SPDX-License-Identifier: MIT
 */

#import "Localized.h"
#import "WebApp.h"

NSString *LZString(NSString *key)
{
    static NSBundle *bundle;

    if (!bundle) {
        NSString *browser = WAIsWebApp() ? WABrowserBundle() : nil;

        bundle = [(browser ? [NSBundle bundleWithPath:browser] : [NSBundle mainBundle]) retain];
    }
    return [bundle localizedStringForKey:key value:key table:nil];
}
