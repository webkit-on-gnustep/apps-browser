/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "ContentBlocking.h"
#import "FilterRules.h"
#import "URLFetch.h"
#import "BookmarksHistory.h"
#import "BrowserWindowController.h"
#import "BrowserTab.h"
#import "Localized.h"
#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>

NSString *const CBStatusDidChangeNotification = @"CBStatusDidChangeNotification";

static NSString *const kBlocksKey = @"BlockContent";
static NSString *const kListsOnKey = @"FilterListsOn";        /* identifier -> BOOL, the user's choices */
static NSString *const kCustomKey = @"CustomFilterLists";     /* URL strings */
static NSString *const kCompiledKey = @"CompiledFilterLists"; /* what the compiled rules were made of */
/* As uBlock Origin: lists change daily, but every few days is enough to
 * keep up, and is fair to the people who serve them. */
static const NSTimeInterval kListMaxAge = 4 * 24 * 3600;
/* Raised whenever FilterRules turns the same lists into different rules,
 * so that rules compiled by an older Browser are made again. */
static const int kRulesVersion = 5;
/* The longest rest after compiling one unit; the rest is as long as the
   compiling took, so that preparing the rules uses at most half of a core. */
static const NSTimeInterval kCompileRestMax = 20.0;

static WebContentRuleListStore *sStore;
static NSArray *sInForce;        /* WebContentRuleList: what every view has */
static NSDictionary *sScriptlets; /* FRRuleSet's scriptletTable, with sInForce */
static NSString *const kScriptletsFile = @"Scriptlets.json";
static BOOL sUpdating, sAgain, sForce;
static NSString *sStatus;
static NSMutableDictionary *sErrors;   /* identifier -> last download error */
static NSTimer *sTimer;

static void CBRebuild(void);
static void CBCheck(BOOL force);

static void CBPost(void)
{
    [[NSNotificationCenter defaultCenter] postNotificationName:CBStatusDidChangeNotification
                                                        object:nil];
}

static void CBSetStatus(NSString *status)
{
    ASSIGN(sStatus, status);
    CBPost();
}

static NSString *CBListDirectory(void)
{
    NSString *dir = [BHLibraryDirectory() stringByAppendingPathComponent:@"FilterLists"];

    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES
                                               attributes:nil error:NULL];
    return dir;
}

/* A custom list is named after its address, so the name is stable and
 * safe as a file name. */
static NSString *CBCustomIdentifier(NSString *url)
{
    return [NSString stringWithFormat:@"custom-%08lx", (unsigned long)[url hash]];
}

static NSString *CBPathForList(NSString *identifier)
{
    return [[CBListDirectory() stringByAppendingPathComponent:identifier]
               stringByAppendingPathExtension:@"txt"];
}

BOOL CBBlocksContent(void)
{
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];

    return [ud objectForKey:kBlocksKey] ? [ud boolForKey:kBlocksKey] : YES;
}

static NSArray *CBCatalog(void)
{
    static NSArray *catalog;

    if (!catalog) {
        NSString *path = [[NSBundle mainBundle] pathForResource:@"FilterLists" ofType:@"plist"];
        catalog = [[NSArray arrayWithContentsOfFile:path] retain];
        if (![catalog count]) {
            [NSException raise:NSInternalInconsistencyException
                        format:@"FilterLists.plist is missing from Browser's resources"];
        }
    }
    return catalog;
}

NSArray *CBFilterLists(void)
{
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSDictionary *choices = [ud dictionaryForKey:kListsOnKey];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray *lists = [NSMutableArray array];
    NSMutableArray *entries = [NSMutableArray arrayWithArray:CBCatalog()];
    NSEnumerator *e;
    NSDictionary *entry;
    NSString *url;

    e = [[ud arrayForKey:kCustomKey] objectEnumerator];
    while ((url = [e nextObject])) {
        [entries addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            CBCustomIdentifier(url), @"Identifier", url, @"Title", @"Custom", @"Group",
            url, @"URL", @"YES", @"On", @"YES", @"Custom", nil]];
    }
    e = [entries objectEnumerator];
    while ((entry = [e nextObject])) {
        NSMutableDictionary *list = [[entry mutableCopy] autorelease];
        NSString *ident = [entry objectForKey:@"Identifier"];
        id choice = [choices objectForKey:ident];
        NSDate *updated = [[fm attributesOfItemAtPath:CBPathForList(ident) error:NULL] fileModificationDate];

        [list setObject:[NSNumber numberWithBool:choice ? [choice boolValue]
                                                        : [[entry objectForKey:@"On"] boolValue]]
                 forKey:@"On"];
        [list setObject:[NSNumber numberWithBool:[[entry objectForKey:@"Custom"] boolValue]]
                 forKey:@"Custom"];
        if (updated) {
            [list setObject:updated forKey:@"Updated"];
        }
        if ([sErrors objectForKey:ident]) {
            [list setObject:[sErrors objectForKey:ident] forKey:@"Error"];
        }
        [lists addObject:list];
    }
    return lists;
}

static NSArray *CBListsOn(void)
{
    return [CBFilterLists() filteredArrayUsingPredicate:
               [NSPredicate predicateWithFormat:@"On == YES"]];
}

/* What the compiled rules are made of: the lists that are on and the
 * version of each one's file. Equal means the compiled rules are current. */
static NSString *CBSignature(void)
{
    NSMutableArray *parts = [NSMutableArray array];
    NSEnumerator *e = [CBListsOn() objectEnumerator];
    NSDictionary *list;

    while ((list = [e nextObject])) {
        [parts addObject:[NSString stringWithFormat:@"%@@%.0f", [list objectForKey:@"Identifier"],
                          [[list objectForKey:@"Updated"] timeIntervalSince1970]]];
    }
    [parts sortUsingSelector:@selector(compare:)];
    return [NSString stringWithFormat:@"v%d:%@", kRulesVersion, [parts componentsJoinedByString:@","]];
}

/* A compile that was cut short (Browser quit or killed meanwhile) leaves
 * WebKit's temporary file behind, tens of megabytes each; only the
 * compiled lists themselves are kept. Called before anything compiles. */
static void CBRemoveLeftovers(NSString *dir)
{
    NSFileManager *fm = [NSFileManager defaultManager];
    /* A compiled unit is named "ContentRuleList-<list>.network" or
       ".cosmetic"; WebKit's temporary files have no dot. */
    for (NSString *name in [fm contentsOfDirectoryAtPath:dir error:NULL]) {
        BOOL unit = [name hasPrefix:@"ContentRuleList-"] && [name rangeOfString:@"."].location != NSNotFound;

        if (!unit && ![name isEqualToString:kScriptletsFile]) {
            [fm removeItemAtPath:[dir stringByAppendingPathComponent:name] error:NULL];
        }
    }
}

static NSString *CBRulesDirectory(void)
{
    NSString *caches = [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES)
                           objectAtIndex:0];

    return [[caches stringByAppendingPathComponent:@"Browser"] stringByAppendingPathComponent:@"ContentRules"];
}

static NSString *CBScriptletsPath(void)
{
    return [CBRulesDirectory() stringByAppendingPathComponent:kScriptletsFile];
}

static void CBLoadScriptlets(void)
{
    NSData *json = [NSData dataWithContentsOfFile:CBScriptletsPath()];
    id table = json ? [NSJSONSerialization JSONObjectWithData:json options:0 error:NULL] : nil;

    ASSIGN(sScriptlets, [table isKindOfClass:[NSDictionary class]] ? table : nil);
}

NSArray *CBScriptletCallsForURL(NSURL *url)
{
    if (!CBBlocksContent() || !sScriptlets) {
        return [NSArray array];
    }
    return FRScriptletCallsForHost(sScriptlets, [url host]);
}

NSString *CBScriptletsSource(NSArray *calls)
{
    static NSString *library;
    NSData *json = [NSJSONSerialization dataWithJSONObject:calls options:0 error:NULL];

    if (!library) {
        NSString *path = [[NSBundle mainBundle] pathForResource:@"Scriptlets" ofType:@"js"];
        library = [[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL] retain];
        if (!library) {
            [NSException raise:NSInternalInconsistencyException
                        format:@"Scriptlets.js is missing from Browser's resources"];
        }
    }
    return [NSString stringWithFormat:@"(function () {\n%@\n;runScriptlets(%@);\n})();\n", library,
            [[[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] autorelease]];
}

static WebContentRuleListStore *CBStore(void)
{
    if (!sStore) {
        NSString *dir = CBRulesDirectory();

        CBRemoveLeftovers(dir);
        sStore = [[WebContentRuleListStore alloc] initWithDirectory:dir];
    }
    return sStore;
}

static void CBEachView(void (^body)(WebView *view))
{
    for (NSWindow *w in [NSApp windows]) {
        id controller = [w delegate];

        if ([controller isKindOfClass:[BrowserWindowController class]]) {
            for (BrowserTab *tab in [controller tabs]) {
                body([tab webView]);
            }
        }
    }
}

/* Rules apply from a view's next request on; pages already shown keep
 * what they loaded. */
static void CBPutInForce(NSArray *lists)
{
    NSArray *old = [[sInForce retain] autorelease];

    ASSIGN(sInForce, lists);
    CBEachView(^(WebView *view) {
        WebUserContentController *uc = [view userContentController];
        for (WebContentRuleList *l in old) {
            [uc removeContentRuleList:l];
        }
        for (WebContentRuleList *l in sInForce) {
            [uc addContentRuleList:l];
        }
    });
}

void CBPrepareView(WebView *view)
{
    for (WebContentRuleList *l in sInForce) {
        [[view userContentController] addContentRuleList:l];
    }
}

static NSString *CBRulesStatus(NSUInteger rules, NSUInteger lists)
{
    NSNumberFormatter *f = [[[NSNumberFormatter alloc] init] autorelease];

    [f setNumberStyle:NSNumberFormatterDecimalStyle];
    return [NSString stringWithFormat:lists == 1 ? LZString(@"%@ rules from %lu list in force.")
                                                 : LZString(@"%@ rules from %lu lists in force."),
            [f stringFromNumber:[NSNumber numberWithUnsignedInteger:rules]],
            (unsigned long)lists];
}

static void CBFinished(void)
{
    sUpdating = NO;
    if (sAgain) {
        BOOL force = sForce;
        sAgain = sForce = NO;
        CBCheck(force);
    }
    CBPost();
}

/* Converting and compiling take long enough to be done off the main
 * thread (conversion) and asynchronously in WebKit (compiling). */
@interface CBWorker : NSObject
@end

@implementation CBWorker

+ (void)download:(NSArray *)lists
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSMutableDictionary *errors = [NSMutableDictionary dictionary];
    NSEnumerator *e = [lists objectEnumerator];
    NSDictionary *list;

    while ((list = [e nextObject])) {
        NSString *ident = [list objectForKey:@"Identifier"];
        NSData *data = UFDataAtURL([NSURL URLWithString:[list objectForKey:@"URL"]]);
        NSString *text;

        text = data ? [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]
                          autorelease] : nil;

        /* An error page is no filter list: keep the list there was. */
        if (![text length] || [text rangeOfString:@"<html" options:NSCaseInsensitiveSearch
                                            range:NSMakeRange(0, MIN([text length], 512))].location != NSNotFound) {
            [errors setObject:data ? LZString(@"Not a filter list") : LZString(@"Could not be downloaded")
                       forKey:ident];
            continue;
        }
        if (![data writeToFile:CBPathForList(ident) atomically:YES]) {
            [errors setObject:LZString(@"Could not be saved") forKey:ident];
        }
    }
    [self performSelectorOnMainThread:@selector(downloaded:) withObject:errors waitUntilDone:NO];
    [pool release];
}

+ (void)downloaded:(NSDictionary *)errors
{
    [sErrors addEntriesFromDictionary:errors];
    CBRebuild();
}

/* lists: dictionaries with Identifier, Path and Version, of the lists
 * that are on and downloaded. */
+ (void)convert:(NSArray *)lists
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    FRRuleSet *set = [[[FRRuleSet alloc] init] autorelease];
    NSMutableArray *units = [NSMutableArray array];
    NSString *exceptions;
    NSDictionary *list, *result;

    for (list in lists) {
        NSString *path = [list objectForKey:@"Path"];
        NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
        if (text) {
            [set addFilterList:text trusted:[[path lastPathComponent] hasPrefix:@"ublock-"]
                    identifier:[list objectForKey:@"Identifier"]];
        }
    }
    exceptions = [set exceptionsSignature];
    for (list in lists) {
        NSString *ident = [list objectForKey:@"Identifier"];
        /* What a list's compiled rules are made of: its own file, every
           list's exceptions, and the converter. */
        NSString *signature = [NSString stringWithFormat:@"%@#%@#v%d", [list objectForKey:@"Version"],
                               exceptions, kRulesVersion];

        [units addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            [ident stringByAppendingString:@".network"], @"ident", signature, @"signature",
            [NSJSONSerialization dataWithJSONObject:[set networkRulesForList:ident] options:0 error:NULL],
            @"json", nil]];
        [units addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            [ident stringByAppendingString:@".cosmetic"], @"ident", signature, @"signature",
            [NSJSONSerialization dataWithJSONObject:[set cosmeticRulesForList:ident] options:0 error:NULL],
            @"json", nil]];
    }
    result = [NSDictionary dictionaryWithObjectsAndKeys:
        units, @"units",
        [NSJSONSerialization dataWithJSONObject:[set scriptletTable] options:0 error:NULL], kScriptletsFile,
        [NSNumber numberWithUnsignedInteger:[set ruleCount]], @"count",
        [NSNumber numberWithUnsignedInteger:[lists count]], @"lists", nil];
    [self performSelectorOnMainThread:@selector(converted:) withObject:result waitUntilDone:NO];
    [pool release];
}

/* All made: the new rules go in force, and what is no longer needed goes. */
+ (void)finish:(NSArray *)done made:(NSDictionary *)made result:(NSDictionary *)result
{
    NSDictionary *before = [[[NSUserDefaults standardUserDefaults] dictionaryForKey:kCompiledKey]
                               objectForKey:@"Units"];
    NSUInteger count = [[result objectForKey:@"count"] unsignedIntegerValue];
    NSUInteger lists = [[result objectForKey:@"lists"] unsignedIntegerValue];

    [[NSUserDefaults standardUserDefaults] setObject:
        [NSDictionary dictionaryWithObjectsAndKeys:[result objectForKey:@"signature"], @"Signature",
            [NSNumber numberWithUnsignedInteger:count], @"Count",
            [NSNumber numberWithUnsignedInteger:lists], @"Lists",
            made, @"Units",
            [done valueForKey:@"identifier"], @"Identifiers", nil]
                                              forKey:kCompiledKey];
    /* Written out at once: rules that took minutes to make must not be
       made again because Browser was ended before its defaults were
       saved. */
    [[NSUserDefaults standardUserDefaults] synchronize];
    /* WebKit makes the folder only when it compiles a list. */
    [[NSFileManager defaultManager] createDirectoryAtPath:CBRulesDirectory()
                              withIntermediateDirectories:YES attributes:nil error:NULL];
    if (![[result objectForKey:kScriptletsFile] writeToFile:CBScriptletsPath() atomically:YES]) {
        CBSetStatus(LZString(@"The scriptlets could not be saved."));
        CBFinished();
        return;
    }
    CBLoadScriptlets();
    if (CBBlocksContent()) {
        CBPutInForce(done);
    }
    for (NSString *ident in before) {
        if (![made objectForKey:ident]) {
            [CBStore() removeContentRuleListForIdentifier:ident completionHandler:^(NSError *error) {
                (void)error;
            }];
        }
    }
    CBSetStatus(lists ? CBRulesStatus(count, lists) : LZString(@"No filter list is on."));
    CBFinished();
}

/* One unit after the other, so that a failure leaves the rules in force as
 * they were. A unit made of the same as last time is only looked up in the
 * store; WebKit refuses an empty one, which is left out. */
+ (void)compile:(NSMutableArray *)pending into:(NSMutableArray *)done made:(NSMutableDictionary *)made
         result:(NSDictionary *)result total:(NSUInteger)total
{
    NSDictionary *before = [[[NSUserDefaults standardUserDefaults] dictionaryForKey:kCompiledKey]
                               objectForKey:@"Units"];
    NSDictionary *unit;
    NSString *ident, *signature;
    void (^next)(WebContentRuleList *);
    void (^make)(void);

    if (![pending count]) {
        [self finish:done made:made result:result];
        return;
    }
    unit = [[[pending objectAtIndex:0] retain] autorelease];
    [pending removeObjectAtIndex:0];
    ident = [unit objectForKey:@"ident"];
    signature = [unit objectForKey:@"signature"];
    if ([[unit objectForKey:@"json"] length] <= 2) {
        [self compile:pending into:done made:made result:result total:total];
        return;
    }
    next = ^(WebContentRuleList *list) {
        [done addObject:list];
        [made setObject:signature forKey:ident];
        [self compile:pending into:done made:made result:result total:total];
    };
    make = ^{
        NSDate *began = [NSDate date];

        CBSetStatus([NSString stringWithFormat:LZString(@"Preparing the rules… (%lu of %lu)"),
                     (unsigned long)(total - [pending count]), (unsigned long)total]);
        [CBStore() compileContentRuleListForIdentifier:ident
                                encodedContentRuleList:[unit objectForKey:@"json"]
                                     completionHandler:^(WebContentRuleList *list, NSError *error) {
            if (!list) {
                CBSetStatus([NSString stringWithFormat:LZString(@"The rules could not be prepared: %@"),
                             [error localizedDescription]]);
                CBFinished();
                return;
            }
            /* WebKit compiles on a thread of its own that this process cannot
               give a lower priority; resting between the units keeps the
               first start from holding a core for minutes, where the
               desktop and the page need it. */
            [self performSelector:@selector(run:) withObject:[[^{ next(list); } copy] autorelease]
                       afterDelay:MIN(-[began timeIntervalSinceNow], kCompileRestMax)];
        }];
    };
    if ([[before objectForKey:ident] isEqual:signature]) {
        [CBStore() lookUpContentRuleListForIdentifier:ident
                                    completionHandler:^(WebContentRuleList *list, NSError *error) {
            (void)error;
            if (list) {
                next(list);
            } else {
                make();   /* gone from the cache meanwhile */
            }
        }];
        return;
    }
    make();
}

+ (void)run:(void (^)(void))block
{
    block();
}

+ (void)converted:(NSDictionary *)result
{
    NSMutableDictionary *r = [NSMutableDictionary dictionaryWithDictionary:result];
    NSMutableArray *units = [NSMutableArray arrayWithArray:[result objectForKey:@"units"]];

    [r setObject:CBSignature() forKey:@"signature"];
    CBSetStatus(LZString(@"Preparing the rules…"));
    [self compile:units into:[NSMutableArray array] made:[NSMutableDictionary dictionary]
           result:r total:[units count]];
}

+ (void)lookUp:(NSMutableArray *)pending into:(NSMutableArray *)found compiled:(NSDictionary *)compiled
{
    NSString *ident;

    if (![pending count]) {
        sUpdating = NO;
        CBLoadScriptlets();
        if (CBBlocksContent()) {
            CBPutInForce(found);
            CBSetStatus(CBRulesStatus([[compiled objectForKey:@"Count"] unsignedIntegerValue],
                                      [[compiled objectForKey:@"Lists"] unsignedIntegerValue]));
        }
        CBCheck(NO);
        return;
    }
    ident = [[[pending objectAtIndex:0] retain] autorelease];
    [pending removeObjectAtIndex:0];
    [CBStore() lookUpContentRuleListForIdentifier:ident
                                completionHandler:^(WebContentRuleList *list, NSError *error) {
        (void)error;
        if (!list) {
            /* Gone from the cache: made again from the lists. */
            sUpdating = NO;
            [[NSUserDefaults standardUserDefaults] removeObjectForKey:kCompiledKey];
            CBCheck(NO);
            return;
        }
        [found addObject:list];
        [self lookUp:pending into:found compiled:compiled];
    }];
}

+ (void)timer:(NSTimer *)t
{
    (void)t;
    CBCheck(NO);
}

@end

/* Turns the downloaded lists that are on into rules, unless the compiled
 * ones were made of exactly these. */
static void CBRebuild(void)
{
    NSDictionary *compiled = [[NSUserDefaults standardUserDefaults] dictionaryForKey:kCompiledKey];
    NSMutableArray *paths = [NSMutableArray array];
    NSEnumerator *e;
    NSDictionary *list;

    if (compiled && [[compiled objectForKey:@"Signature"] isEqual:CBSignature()]) {
        CBSetStatus(CBRulesStatus([[compiled objectForKey:@"Count"] unsignedIntegerValue],
                                  [[compiled objectForKey:@"Lists"] unsignedIntegerValue]));
        CBFinished();
        return;
    }
    e = [CBListsOn() objectEnumerator];
    while ((list = [e nextObject])) {
        if ([list objectForKey:@"Updated"]) {
            [paths addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                [list objectForKey:@"Identifier"], @"Identifier",
                CBPathForList([list objectForKey:@"Identifier"]), @"Path",
                [NSString stringWithFormat:@"%.0f", [[list objectForKey:@"Updated"] timeIntervalSince1970]],
                @"Version", nil]];
        }
    }
    CBSetStatus(LZString(@"Reading the filter lists…"));
    [NSThread detachNewThreadSelector:@selector(convert:) toTarget:[CBWorker class] withObject:paths];
}

/* Downloads the lists that are on and due (all of them when forced),
 * then rebuilds the rules. */
static void CBCheck(BOOL force)
{
    NSMutableArray *due = [NSMutableArray array];
    NSEnumerator *e;
    NSDictionary *list;

    if (!CBBlocksContent()) {
        return;
    }
    if (sUpdating) {
        sAgain = YES;
        sForce = sForce || force;
        return;
    }
    sUpdating = YES;
    e = [CBListsOn() objectEnumerator];
    while ((list = [e nextObject])) {
        NSDate *updated = [list objectForKey:@"Updated"];
        if (force || !updated || -[updated timeIntervalSinceNow] > kListMaxAge) {
            [due addObject:list];
        }
    }
    if (![due count]) {
        CBRebuild();
        return;
    }
    [sErrors removeObjectsForKeys:[due valueForKey:@"Identifier"]];
    CBSetStatus(LZString(@"Downloading the filter lists…"));
    [NSThread detachNewThreadSelector:@selector(download:) toTarget:[CBWorker class] withObject:due];
}

void CBStart(void)
{
    NSDictionary *compiled = [[NSUserDefaults standardUserDefaults] dictionaryForKey:kCompiledKey];

    if (!sErrors) {
        sErrors = [[NSMutableDictionary alloc] init];
    }
    if (!sTimer) {
        sTimer = [[NSTimer scheduledTimerWithTimeInterval:3600 target:[CBWorker class]
                                                 selector:@selector(timer:) userInfo:nil
                                                  repeats:YES] retain];
    }
    if (!CBBlocksContent()) {
        CBSetStatus(LZString(@"Content blocking is off."));
        return;
    }
    if (![[compiled objectForKey:@"Signature"] length]) {
        CBCheck(NO);
        return;
    }
    /* Pages may load while the lists are checked: last time's rules first. */
    sUpdating = YES;
    [CBWorker lookUp:[NSMutableArray arrayWithArray:[compiled objectForKey:@"Identifiers"]]
                into:[NSMutableArray array] compiled:compiled];
}

void CBSetBlocksContent(BOOL flag)
{
    [[NSUserDefaults standardUserDefaults] setBool:flag forKey:kBlocksKey];
    if (!flag) {
        CBPutInForce(nil);
        CBSetStatus(LZString(@"Content blocking is off."));
        return;
    }
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:kCompiledKey];
    CBCheck(NO);
}

void CBSetListOn(NSString *identifier, BOOL on)
{
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *choices = [NSMutableDictionary dictionaryWithDictionary:
                                       [ud dictionaryForKey:kListsOnKey]];

    [choices setObject:[NSNumber numberWithBool:on] forKey:identifier];
    [ud setObject:choices forKey:kListsOnKey];
    CBPost();
    CBCheck(NO);
}

BOOL CBAddCustomList(NSString *url)
{
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSMutableArray *custom = [NSMutableArray arrayWithArray:[ud arrayForKey:kCustomKey]];
    NSString *scheme = [[[NSURL URLWithString:url] scheme] lowercaseString];

    if (!([scheme isEqualToString:@"https"] || [scheme isEqualToString:@"http"])
        || [custom containsObject:url] || [[CBCatalog() valueForKey:@"URL"] containsObject:url]) {
        return NO;
    }
    [custom addObject:url];
    [ud setObject:custom forKey:kCustomKey];
    CBPost();
    CBCheck(NO);
    return YES;
}

void CBRemoveCustomList(NSString *identifier)
{
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSMutableArray *custom = [NSMutableArray array];
    NSEnumerator *e = [[ud arrayForKey:kCustomKey] objectEnumerator];
    NSString *url;

    while ((url = [e nextObject])) {
        if (![CBCustomIdentifier(url) isEqualToString:identifier]) {
            [custom addObject:url];
        }
    }
    [ud setObject:custom forKey:kCustomKey];
    [[NSFileManager defaultManager] removeItemAtPath:CBPathForList(identifier) error:NULL];
    CBPost();
    CBCheck(NO);
}

void CBUpdateNow(void)
{
    CBCheck(YES);
}

BOOL CBIsUpdating(void)
{
    return sUpdating;
}

NSString *CBStatus(void)
{
    return sStatus ? sStatus : @"";
}
