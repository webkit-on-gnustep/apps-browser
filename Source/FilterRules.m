/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "FilterRules.h"

/* The !#if tokens that hold here. Browser runs uBlock Origin's lists on
 * WebKit, so the filters meant for uBlock Origin on a WebKit browser
 * apply; filters for the declarative uBO Lite, for HTML filtering or for
 * other engines do not. */
static BOOL FRTokenHolds(NSString *token)
{
    static NSSet *holding;

    if (!holding) {
        holding = [[NSSet alloc] initWithObjects:@"ext_ublock", @"env_safari",
                   @"cap_user_stylesheet", nil];
    }
    return [holding containsObject:token];
}

/* A small parser for !#if expressions: tokens, !, &&, || and parentheses. */
typedef struct FRExpr {
    NSScanner *scanner;
    BOOL failed;
} FRExpr;

static BOOL FRParseOr(FRExpr *e);

static BOOL FRParseUnary(FRExpr *e)
{
    NSScanner *s = e->scanner;
    NSString *token = nil;
    static NSCharacterSet *tokenChars;

    if (!tokenChars) {
        tokenChars = [[NSCharacterSet characterSetWithCharactersInString:
            @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_"] retain];
    }
    if ([s scanString:@"!" intoString:NULL]) {
        return !FRParseUnary(e);
    }
    if ([s scanString:@"(" intoString:NULL]) {
        BOOL v = FRParseOr(e);
        if (![s scanString:@")" intoString:NULL]) {
            e->failed = YES;
        }
        return v;
    }
    if (![s scanCharactersFromSet:tokenChars intoString:&token]) {
        e->failed = YES;
        return NO;
    }
    return FRTokenHolds(token);
}

static BOOL FRParseAnd(FRExpr *e)
{
    BOOL v = FRParseUnary(e);

    while (!e->failed && [e->scanner scanString:@"&&" intoString:NULL]) {
        BOOL w = FRParseUnary(e);
        v = v && w;
    }
    return v;
}

static BOOL FRParseOr(FRExpr *e)
{
    BOOL v = FRParseAnd(e);

    while (!e->failed && [e->scanner scanString:@"||" intoString:NULL]) {
        BOOL w = FRParseAnd(e);
        v = v || w;
    }
    return v;
}

/* An expression it cannot read counts as false, as in uBlock Origin. */
static BOOL FRConditionHolds(NSString *expression)
{
    FRExpr e;

    e.scanner = [NSScanner scannerWithString:expression];
    e.failed = NO;
    BOOL v = FRParseOr(&e);
    return !e.failed && [e.scanner isAtEnd] && v;
}

static BOOL FRIsASCII(NSString *s)
{
    return [s canBeConvertedToEncoding:NSASCIIStringEncoding];
}

static NSString *FREscaped(unichar c)
{
    if (strchr(".+?{}()[]\\$^|", c)) {
        return [NSString stringWithFormat:@"\\%C", c];
    }
    return [NSString stringWithFormat:@"%C", c];
}

/* WebKit's url-filter knows literal characters, ., [classes], the
 * quantifiers ?, * and +, plain groups, ^ first and $ last; no
 * alternation, no \d \w \s \b, no {n,m}, no lookaround. */
static BOOL FRRegexIsSupported(NSString *re)
{
    NSUInteger i, n = [re length];
    BOOL inClass = NO;

    if (!FRIsASCII(re) || n == 0) {
        return NO;
    }
    for (i = 0; i < n; i++) {
        unichar c = [re characterAtIndex:i];

        if (c == '\\') {
            if (i + 1 >= n) {
                return NO;
            }
            i++;
            c = [re characterAtIndex:i];
            if (isalnum(c)) {
                return NO;   /* \d, \w, \b, \1 and friends */
            }
            continue;
        }
        if (inClass) {
            if (c == ']') {
                inClass = NO;
            }
            continue;
        }
        switch (c) {
        case '[':
            inClass = YES;
            break;
        case '|': case '{': case '}':
            return NO;
        case '(':
            if (i + 1 < n && [re characterAtIndex:i + 1] == '?') {
                return NO;
            }
            break;
        case '^':
            if (i != 0) {
                return NO;
            }
            break;
        case '$':
            if (i != n - 1) {
                return NO;
            }
            break;
        default:
            break;
        }
    }
    return !inClass;
}

static NSString *const kHostStart = @"^[^:]+:(//)?([^/]+\\.)?";
static NSString *const kSeparator = @"[^a-zA-Z0-9_.%-]";
static NSString *const kSeparatorOrEnd = @"([^a-zA-Z0-9_.%-].*)?$";

NSString *FRURLFilterForPattern(NSString *pattern)
{
    NSMutableString *out = [NSMutableString string];
    NSUInteger i, n;
    BOOL endAnchor = NO;

    if ([pattern length] > 2 && [pattern hasPrefix:@"/"] && [pattern hasSuffix:@"/"]) {
        NSString *re = [pattern substringWithRange:NSMakeRange(1, [pattern length] - 2)];
        return FRRegexIsSupported(re) ? re : nil;
    }
    if (!FRIsASCII(pattern)) {
        return nil;
    }
    if ([pattern hasPrefix:@"||"]) {
        [out appendString:kHostStart];
        pattern = [pattern substringFromIndex:2];
    } else if ([pattern hasPrefix:@"|"]) {
        [out appendString:@"^"];
        pattern = [pattern substringFromIndex:1];
    }
    if ([pattern hasSuffix:@"|"]) {
        endAnchor = YES;
        pattern = [pattern substringToIndex:[pattern length] - 1];
    }
    while ([pattern hasPrefix:@"*"] && [out length] == 0) {
        pattern = [pattern substringFromIndex:1];
    }
    while ([pattern hasSuffix:@"*"] && !endAnchor) {
        pattern = [pattern substringToIndex:[pattern length] - 1];
    }
    n = [pattern length];
    for (i = 0; i < n; i++) {
        unichar c = [pattern characterAtIndex:i];

        if (c == '*') {
            [out appendString:@".*"];
        } else if (c == '^') {
            [out appendString:(i == n - 1 && !endAnchor) ? kSeparatorOrEnd : kSeparator];
        } else {
            [out appendString:FREscaped(c)];
        }
    }
    if (endAnchor) {
        [out appendString:@"$"];
    }
    if ([out length] == 0) {
        return @".*";
    }
    if ([out isEqualToString:kHostStart] || [out isEqualToString:@"^"]) {
        return nil;
    }
    return out;
}

/* Resource types by uBlock Origin option name. */
static NSDictionary *FRTypes(void)
{
    static NSDictionary *types;

    if (!types) {
        types = [[NSDictionary alloc] initWithObjectsAndKeys:
            @"script", @"script",
            @"image", @"image",
            @"style-sheet", @"stylesheet",
            @"style-sheet", @"css",
            @"font", @"font",
            @"media", @"media",
            @"other", @"object",
            @"fetch", @"xmlhttprequest",
            @"fetch", @"xhr",
            @"websocket", @"websocket",
            @"ping", @"ping",
            @"ping", @"beacon",
            @"child-document", @"subdocument",
            @"child-document", @"frame",
            @"top-document", @"document",
            @"top-document", @"doc",
            @"popup", @"popup",
            @"other", @"other",
            nil];
    }
    return types;
}

static NSArray *FRAllTypes(void)
{
    return [NSArray arrayWithObjects:@"child-document", @"image", @"style-sheet", @"script",
            @"font", @"fetch", @"websocket", @"ping", @"other", @"media", @"svg-document", nil];
}

/* Options that only say something about the filter, not the request. */
static BOOL FRIsNoteOption(NSString *name)
{
    return [name isEqualToString:@"_"]
        || [name hasPrefix:@"__"] || [name isEqualToString:@"reason"];
}

/* "a.com|~b.com" or "a.com,~b.com" into WebKit domains ("*a.com" takes the
 * subdomains too, as uBlock Origin does). Fails on what WebKit cannot
 * express: lists mixing included and excluded domains, and lists that
 * would only be widened by leaving out a site WebKit cannot name (an
 * entity such as google.*, a regular expression): an excluded one left
 * out would be blocked, and with every included one left out the filter
 * would apply everywhere. Leaving out one of several included sites only
 * narrows the filter. */
static BOOL FRParseDomains(NSString *list, NSString *separator,
                           NSArray **ifDomains, NSArray **unlessDomains)
{
    NSMutableArray *yes = [NSMutableArray array], *no = [NSMutableArray array];
    NSEnumerator *e = [[list componentsSeparatedByString:separator] objectEnumerator];
    NSString *d;
    BOOL droppedIncluded = NO;

    while ((d = [e nextObject])) {
        BOOL negated = [d hasPrefix:@"~"];

        if (negated) {
            d = [d substringFromIndex:1];
        }
        d = [d lowercaseString];
        if ([d length] == 0) {
            continue;
        }
        if ([d hasSuffix:@".*"] || [d hasPrefix:@"/"] || !FRIsASCII(d)) {
            if (negated) {
                return NO;
            }
            droppedIncluded = YES;
            continue;
        }
        [(negated ? no : yes) addObject:[@"*" stringByAppendingString:d]];
    }
    if (droppedIncluded && ![yes count]) {
        return NO;
    }
    if ([yes count] && [no count]) {
        return NO;
    }
    if (![yes count] && ![no count]) {
        return NO;
    }
    *ifDomains = [yes count] ? yes : nil;
    *unlessDomains = [no count] ? no : nil;
    return YES;
}

static NSDictionary *FRRule(NSDictionary *trigger, NSString *action)
{
    return [NSDictionary dictionaryWithObjectsAndKeys:
            trigger, @"trigger",
            [NSDictionary dictionaryWithObject:action forKey:@"type"], @"action", nil];
}

static NSDictionary *FRHideRule(NSDictionary *trigger, NSString *selector)
{
    return [NSDictionary dictionaryWithObjectsAndKeys:
            trigger, @"trigger",
            [NSDictionary dictionaryWithObjectsAndKeys:@"css-display-none", @"type",
                selector, @"selector", nil], @"action", nil];
}

/* uBlock Origin's procedural and HTML filters run its own code in the
 * page; WebKit only hides by plain CSS. */
static BOOL FRSelectorIsPlainCSS(NSString *selector)
{
    static NSArray *procedural;
    NSEnumerator *e;
    NSString *op;

    if (!procedural) {
        procedural = [[NSArray alloc] initWithObjects:@":has-text(", @":upward(", @":xpath(",
            @":matches-css", @":min-text-length(", @":watch-attr(", @":remove(", @":style(",
            @":matches-attr(", @":matches-path(", @":matches-prop(", @":others(",
            @":remove-attr(", @":remove-class(", @":-abp-", @":if(", @":if-not(",
            @":contains(", @":matches-media(", @":shadow", @":nth-ancestor(", @":spath(", nil];
    }
    if ([selector length] == 0 || [selector hasPrefix:@"+js("] || [selector hasPrefix:@"^"]
        || !FRIsASCII(selector)) {
        return NO;
    }
    e = [procedural objectEnumerator];
    while ((op = [e nextObject])) {
        if ([selector rangeOfString:op].location != NSNotFound) {
            return NO;
        }
    }
    return YES;
}

static NSString *FRHostOfHostsLine(NSString *line)
{
    NSArray *parts;
    NSString *host;
    static NSSet *ignored;

    if (!([line hasPrefix:@"0.0.0.0"] || [line hasPrefix:@"127.0.0.1"] || [line hasPrefix:@"::"])) {
        return nil;
    }
    /* The address must stand alone before the host: "127.0.0.1##.ad" is a
       filter for that address, not a hosts line. */
    {
        NSRange gap = [line rangeOfCharacterFromSet:[NSCharacterSet whitespaceCharacterSet]];
        static NSSet *addresses;

        if (!addresses) {
            addresses = [[NSSet alloc] initWithObjects:@"0.0.0.0", @"127.0.0.1", @"::", @"::0", @"::1", nil];
        }
        if (gap.location == NSNotFound
            || ![addresses containsObject:[line substringToIndex:gap.location]]) {
            return nil;
        }
    }
    parts = [[line componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]]
             filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
    if ([parts count] < 2) {
        return nil;
    }
    if (!ignored) {
        ignored = [[NSSet alloc] initWithObjects:@"localhost", @"localhost.localdomain", @"local",
                   @"broadcasthost", @"0.0.0.0", @"ip6-localhost", @"ip6-loopback", nil];
    }
    host = [[parts objectAtIndex:1] lowercaseString];
    return [ignored containsObject:host] ? @"" : host;
}

static BOOL FRIsPlainHostname(NSString *line)
{
    static NSCharacterSet *notHost;

    if (!notHost) {
        notHost = [[[NSCharacterSet characterSetWithCharactersInString:
            @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_"] invertedSet] retain];
    }
    return [line rangeOfString:@"."].location != NSNotFound
        && [line rangeOfCharacterFromSet:notHost].location == NSNotFound
        && ![line hasPrefix:@"."] && ![line hasSuffix:@"."];
}

NSArray *FRScriptletArguments(NSString *inner)
{
    NSMutableArray *args = [NSMutableArray array];
    NSUInteger i = 0, n = [inner length];

    while (i <= n) {
        NSMutableString *arg = [NSMutableString string];
        unichar quote = 0;

        while (i < n && [inner characterAtIndex:i] == ' ') {
            i++;
        }
        if (i < n && strchr("'\"`", [inner characterAtIndex:i])) {
            quote = [inner characterAtIndex:i++];
        }
        while (i < n) {
            unichar c = [inner characterAtIndex:i];

            if (c == '\\' && i + 1 < n && ([inner characterAtIndex:i + 1] == ','
                                             || [inner characterAtIndex:i + 1] == quote)) {
                [arg appendFormat:@"%C", [inner characterAtIndex:i + 1]];
                i += 2;
                continue;
            }
            if (quote && c == quote) {
                quote = 0;
                i++;
                continue;
            }
            if (!quote && c == ',') {
                break;
            }
            [arg appendFormat:@"%C", c];
            i++;
        }
        [args addObject:[arg stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]]];
        i++;
    }
    return args;
}

/* The names a page might be told by: the host, each parent domain, and for
 * each of those its entity form (kat.* for kat.am and kat.co.uk). */
static NSArray *FRSiteKeys(NSString *host)
{
    NSMutableArray *keys = [NSMutableArray array];
    NSArray *labels = [[host lowercaseString] componentsSeparatedByString:@"."];
    NSUInteger i, n = [labels count];

    for (i = 0; i + 1 < n; i++) {
        NSArray *rest = [labels subarrayWithRange:NSMakeRange(i, n - i)];
        [keys addObject:[rest componentsJoinedByString:@"."]];
        [keys addObject:[[[rest subarrayWithRange:NSMakeRange(0, [rest count] - 1)]
                            componentsJoinedByString:@"."] stringByAppendingString:@".*"]];
        if ([rest count] > 2) {
            [keys addObject:[[[rest subarrayWithRange:NSMakeRange(0, [rest count] - 2)]
                                componentsJoinedByString:@"."] stringByAppendingString:@".*"]];
        }
    }
    return keys;
}

NSArray *FRScriptletCallsForHost(NSDictionary *table, NSString *host)
{
    NSDictionary *calls = [table objectForKey:@"calls"];
    NSDictionary *except = [table objectForKey:@"except"];
    NSMutableArray *found = [NSMutableArray array];
    NSMutableArray *removed = [NSMutableArray array];
    NSEnumerator *e;
    NSString *key;
    NSArray *call;

    if (![host length]) {
        return found;
    }
    e = [FRSiteKeys(host) objectEnumerator];
    while ((key = [e nextObject])) {
        id ex = [except objectForKey:key];

        if ([ex isEqual:@"*"]) {
            return [NSArray array];
        }
        if (ex) {
            [removed addObjectsFromArray:ex];
        }
        for (call in [calls objectForKey:key]) {
            if (![found containsObject:call]) {
                [found addObject:call];
            }
        }
    }
    [found removeObjectsInArray:removed];
    return found;
}

@implementation FRRuleSet

- (id)init
{
    if ((self = [super init])) {
        _blocks = [[NSMutableArray alloc] init];
        _exceptions = [[NSMutableArray alloc] init];
        _importantBlocks = [[NSMutableArray alloc] init];
        _blockTexts = [[NSMutableDictionary alloc] init];
        _badFilters = [[NSMutableSet alloc] init];
        _genericHide = [[NSMutableArray alloc] init];
        _specificHide = [[NSMutableArray alloc] init];
        _hideExceptions = [[NSMutableDictionary alloc] init];
        _cosmeticExceptions = [[NSMutableArray alloc] init];
        _documentExceptions = [[NSMutableArray alloc] init];
        _scriptlets = [[NSMutableDictionary alloc] init];
        _blockLists = [[NSMutableArray alloc] init];
        _importantLists = [[NSMutableArray alloc] init];
        _genericLists = [[NSMutableArray alloc] init];
        _specificLists = [[NSMutableArray alloc] init];
        _list = @"";
        _scriptletExceptions = [[NSMutableDictionary alloc] init];
    }
    return self;
}

- (void)dealloc
{
    [_blocks release];
    [_exceptions release];
    [_importantBlocks release];
    [_blockTexts release];
    [_badFilters release];
    [_genericHide release];
    [_specificHide release];
    [_hideExceptions release];
    [_cosmeticExceptions release];
    [_documentExceptions release];
    [_scriptlets release];
    [_blockLists release];
    [_importantLists release];
    [_genericLists release];
    [_specificLists release];
    [_list release];
    [_scriptletExceptions release];
    [super dealloc];
}

- (NSUInteger)skippedCount { return _skipped; }

- (NSUInteger)ruleCount
{
    NSUInteger scriptlets = 0;

    for (NSArray *calls in [_scriptlets allValues]) {
        scriptlets += [calls count];
    }
    return scriptlets + [_blocks count] + [_exceptions count] + [_importantBlocks count] + [_genericHide count] + [_specificHide count]
        + [_cosmeticExceptions count] + [_documentExceptions count];
}

- (void)_addHideException:(NSString *)selector domains:(NSArray *)domains
{
    NSMutableArray *known = [_hideExceptions objectForKey:selector];

    if ([known isEqual:@""]) {
        return;
    }
    if (!domains) {
        [_hideExceptions setObject:@"" forKey:selector];
        return;
    }
    if (!known) {
        known = [NSMutableArray array];
        [_hideExceptions setObject:known forKey:selector];
    }
    [known addObjectsFromArray:domains];
}

/* Scriptlets that can rewrite anything a page loads or runs: uBlock Origin
 * takes them from its own lists only. */
static BOOL FRScriptletIsTrusted(NSString *name)
{
    return [name hasPrefix:@"trusted-"] || [name isEqualToString:@"rpnt"]
        || [name isEqualToString:@"replace-node-text"] || [name isEqualToString:@"rpfr"];
}

- (void)_addScriptlet:(NSString *)inner hosts:(NSString *)hosts exception:(BOOL)exception
{
    NSArray *call = FRScriptletArguments(inner);
    NSString *name = [call objectAtIndex:0];
    NSEnumerator *e;
    NSString *site;

    if ([name hasSuffix:@".js"]) {
        name = [name substringToIndex:[name length] - 3];
        call = [[NSArray arrayWithObject:name]
                   arrayByAddingObjectsFromArray:[call subarrayWithRange:NSMakeRange(1, [call count] - 1)]];
    }
    if (![hosts length] || (!exception && ![name length])
        || (!exception && FRScriptletIsTrusted(name) && !_trusted)) {
        _skipped++;
        return;
    }
    e = [[hosts componentsSeparatedByString:@","] objectEnumerator];
    while ((site = [e nextObject])) {
        BOOL negated = [site hasPrefix:@"~"];
        NSMutableDictionary *into = (exception || negated) ? _scriptletExceptions : _scriptlets;
        id known;

        site = [[(negated ? [site substringFromIndex:1] : site) lowercaseString]
                   stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (![site length] || [site hasPrefix:@"/"]) {
            continue;
        }
        if (exception && ![name length]) {
            [_scriptletExceptions setObject:@"*" forKey:site];
            continue;
        }
        known = [into objectForKey:site];
        if ([known isEqual:@"*"]) {
            continue;
        }
        if (!known) {
            known = [NSMutableArray array];
            [into setObject:known forKey:site];
        }
        if (![known containsObject:call]) {
            [known addObject:call];
        }
    }
}

- (NSDictionary *)scriptletTable
{
    return [NSDictionary dictionaryWithObjectsAndKeys:
            _scriptlets, @"calls", _scriptletExceptions, @"except", nil];
}

- (BOOL)_addCosmetic:(NSString *)line
{
    NSRange sep = [line rangeOfString:@"#"];
    NSString *hosts, *rest, *selector;
    NSArray *ifDomains = nil, *unlessDomains = nil;
    BOOL exception;

    if (sep.location == NSNotFound) {
        return NO;
    }
    hosts = [line substringToIndex:sep.location];
    rest = [line substringFromIndex:sep.location];
    if ([rest hasPrefix:@"##"]) {
        exception = NO;
        selector = [rest substringFromIndex:2];
    } else if ([rest hasPrefix:@"#@#"]) {
        exception = YES;
        selector = [rest substringFromIndex:3];
    } else {
        return YES;   /* #?#, #$#, #%# and their exceptions: not CSS hiding */
    }
    selector = [selector stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if ([selector hasPrefix:@"+js("] && [selector hasSuffix:@")"]) {
        [self _addScriptlet:[selector substringWithRange:NSMakeRange(4, [selector length] - 5)]
                      hosts:hosts exception:exception];
        return YES;
    }
    if (!FRSelectorIsPlainCSS(selector)) {
        _skipped++;
        return YES;
    }
    if ([hosts length] && !FRParseDomains(hosts, @",", &ifDomains, &unlessDomains)) {
        _skipped++;
        return YES;
    }
    if (exception) {
        if (unlessDomains) {
            _skipped++;   /* "hide only on these" is no exception WebKit can make */
        } else {
            [self _addHideException:selector domains:ifDomains];
        }
        return YES;
    }
    if (!ifDomains && !unlessDomains) {
        [_genericHide addObject:selector];
        [_genericLists addObject:_list];
    } else {
        NSMutableDictionary *trigger = [NSMutableDictionary dictionaryWithObject:@".*"
                                                                          forKey:@"url-filter"];
        [trigger setObject:(ifDomains ? ifDomains : unlessDomains)
                    forKey:(ifDomains ? @"if-domain" : @"unless-domain")];
        [_specificHide addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                                  trigger, @"trigger", selector, @"selector", nil]];
        [_specificLists addObject:_list];
    }
    return YES;
}

/* Where a network filter's options start: its last $, unless that is part
 * of the pattern (a regular expression's end anchor). */
static NSRange FROptionsSeparator(NSString *line)
{
    NSRange r = [line rangeOfString:@"$" options:NSBackwardsSearch];

    if (r.location == NSNotFound) {
        return r;
    }
    if ([line hasPrefix:@"/"]) {
        NSRange close = [line rangeOfString:@"/" options:NSBackwardsSearch];
        if (close.location == 0 || close.location > r.location) {
            return NSMakeRange(NSNotFound, 0);
        }
    }
    return r;
}

- (void)_addNetwork:(NSString *)line
{
    BOOL exception = [line hasPrefix:@"@@"];
    NSString *body = exception ? [line substringFromIndex:2] : line;
    NSRange sep = FROptionsSeparator(body);
    NSString *pattern = sep.location == NSNotFound ? body : [body substringToIndex:sep.location];
    NSArray *options = sep.location == NSNotFound ? [NSArray array]
        : [[body substringFromIndex:NSMaxRange(sep)] componentsSeparatedByString:@","];
    NSMutableArray *types = [NSMutableArray array], *notTypes = [NSMutableArray array];
    NSMutableArray *toHosts = nil;
    NSMutableArray *kept = [NSMutableArray array];
    NSMutableDictionary *trigger = [NSMutableDictionary dictionary];
    NSArray *ifDomains = nil, *unlessDomains = nil;
    NSString *loadType = nil, *method = nil, *urlFilter, *text;
    BOOL badFilter = NO, caseSensitive = NO, document = NO, hideOff = NO, redirectOnly = NO;
    BOOL important = NO;
    NSEnumerator *e = [options objectEnumerator];
    NSString *opt;

    while ((opt = [e nextObject])) {
        NSRange eq = [opt rangeOfString:@"="];
        NSString *name = eq.location == NSNotFound ? opt : [opt substringToIndex:eq.location];
        NSString *value = eq.location == NSNotFound ? nil : [opt substringFromIndex:NSMaxRange(eq)];
        BOOL negated = [name hasPrefix:@"~"];
        NSString *bare = negated ? [name substringFromIndex:1] : name;
        NSString *type = [FRTypes() objectForKey:bare];

        if ([name isEqualToString:@"badfilter"]) {
            badFilter = YES;
            continue;
        }
        [kept addObject:opt];
        if (type) {
            if (exception && !negated && [type isEqualToString:@"top-document"]) {
                document = YES;
            } else {
                [(negated ? notTypes : types) addObject:type];
            }
        } else if ([bare isEqualToString:@"all"] && !negated) {
            /* every type: no resource-type */
        } else if ([bare isEqualToString:@"third-party"] || [bare isEqualToString:@"3p"]
                   || [bare isEqualToString:@"strict3p"]) {
            loadType = negated ? @"first-party" : @"third-party";
        } else if ([bare isEqualToString:@"first-party"] || [bare isEqualToString:@"1p"]
                   || [bare isEqualToString:@"strict1p"]) {
            loadType = negated ? @"third-party" : @"first-party";
        } else if (([name isEqualToString:@"domain"] || [name isEqualToString:@"from"]) && value) {
            if (!FRParseDomains(value, @"|", &ifDomains, &unlessDomains)) {
                _skipped++;
                return;
            }
        } else if ([name isEqualToString:@"to"] && value) {
            NSArray *yes = nil, *no = nil;
            if (!FRParseDomains(value, @"|", &yes, &no) || no) {
                _skipped++;
                return;
            }
            toHosts = [NSMutableArray array];
            NSEnumerator *te = [yes objectEnumerator];
            NSString *h;
            while ((h = [te nextObject])) {
                [toHosts addObject:[h substringFromIndex:1]];
            }
        } else if ([name isEqualToString:@"match-case"]) {
            caseSensitive = YES;
        } else if ([name isEqualToString:@"method"] && value
                   && [value rangeOfString:@"|"].location == NSNotFound && ![value hasPrefix:@"~"]) {
            method = [value lowercaseString];
        } else if (([name isEqualToString:@"redirect"] || [name isEqualToString:@"empty"]
                    || [name isEqualToString:@"mp4"]) && !exception) {
            /* blocked here; WebKit has no replacement resources to give */
        } else if ([name isEqualToString:@"redirect-rule"]) {
            redirectOnly = YES;
        } else if (exception && ([name isEqualToString:@"elemhide"] || [name isEqualToString:@"ehide"]
                                 || [name isEqualToString:@"generichide"]
                                 || [name isEqualToString:@"ghide"])) {
            hideOff = YES;
        } else if ([name isEqualToString:@"important"]) {
            important = YES;
        } else if (FRIsNoteOption(name)) {
            /* nothing to do */
        } else {
            _skipped++;   /* rewrites requests, or unknown: leave it to the page */
            return;
        }
    }
    if (redirectOnly) {
        _skipped++;
        return;
    }

    text = [NSString stringWithFormat:@"%@%@%@%@", exception ? @"@@" : @"", pattern,
            [kept count] ? @"$" : @"", [kept componentsJoinedByString:@","]];
    if (badFilter) {
        [_badFilters addObject:text];
        return;
    }

    if (toHosts) {
        if (!([pattern length] == 0 || [pattern isEqualToString:@"*"]) || [toHosts count] != 1) {
            _skipped++;
            return;
        }
        pattern = [NSString stringWithFormat:@"||%@^", [toHosts objectAtIndex:0]];
    }
    urlFilter = FRURLFilterForPattern(pattern);
    if (!urlFilter) {
        _skipped++;
        return;
    }

    if (document || hideOff) {
        NSMutableDictionary *t = [NSMutableDictionary dictionaryWithObject:@".*" forKey:@"url-filter"];
        NSDictionary *rule;

        [t setObject:[NSArray arrayWithObject:urlFilter] forKey:@"if-top-url"];
        rule = FRRule(t, @"ignore-previous-rules");
        if (document) {
            [_documentExceptions addObject:rule];
        } else {
            [_cosmeticExceptions addObject:rule];
        }
        [_blockTexts setObject:rule forKey:text];
        return;
    }

    [trigger setObject:urlFilter forKey:@"url-filter"];
    if (caseSensitive) {
        [trigger setObject:[NSNumber numberWithBool:YES] forKey:@"url-filter-is-case-sensitive"];
    }
    if ([notTypes count] && ![types count]) {
        [types addObjectsFromArray:FRAllTypes()];
        [types removeObjectsInArray:notTypes];
    }
    if ([types count]) {
        [trigger setObject:types forKey:@"resource-type"];
    } else if ([notTypes count]) {
        _skipped++;
        return;
    }
    if (loadType) {
        [trigger setObject:[NSArray arrayWithObject:loadType] forKey:@"load-type"];
    }
    if (ifDomains) {
        [trigger setObject:ifDomains forKey:@"if-domain"];
    } else if (unlessDomains) {
        [trigger setObject:unlessDomains forKey:@"unless-domain"];
    }
    if (method) {
        [trigger setObject:method forKey:@"request-method"];
    }

    {
        NSDictionary *rule = FRRule(trigger, exception ? @"ignore-previous-rules" : @"block");

        /* WebKit lets a rule after an exception apply again, which is how
         * $important wins over exceptions in uBlock Origin. */
        [(exception ? _exceptions : important ? _importantBlocks : _blocks) addObject:rule];
        if (!exception) {
            [(important ? _importantLists : _blockLists) addObject:_list];
        }
        [_blockTexts setObject:rule forKey:text];
    }
}

- (void)_addLine:(NSString *)line
{
    NSString *host;

    if ([line length] == 0 || [line hasPrefix:@"!"] || [line hasPrefix:@"["]) {
        return;
    }
    if ([line hasPrefix:@"#"] && !([line hasPrefix:@"##"] || [line hasPrefix:@"#@#"]
                                    || [line hasPrefix:@"#?#"] || [line hasPrefix:@"#$#"]
                                    || [line hasPrefix:@"#%#"] || [line hasPrefix:@"#@"])) {
        return;   /* a comment in a hosts file */
    }
    host = FRHostOfHostsLine(line);
    if (host) {
        if ([host length]) {
            [self _addNetwork:[NSString stringWithFormat:@"||%@^", host]];
        }
        return;
    }
    if (FRIsPlainHostname(line)) {
        [self _addNetwork:[NSString stringWithFormat:@"||%@^", [line lowercaseString]]];
        return;
    }
    {
        NSRange hash = [line rangeOfString:@"#"];
        NSRange slash = [line rangeOfString:@"/"];
        NSRange dollar = [line rangeOfString:@"$"];

        if (hash.location != NSNotFound && hash.location + 1 < [line length]
            && strchr("#@?$%", [line characterAtIndex:hash.location + 1])
            && (slash.location == NSNotFound || slash.location > hash.location)
            && (dollar.location == NSNotFound || dollar.location > hash.location)
            && ![line hasPrefix:@"|"] && ![line hasPrefix:@"@@"]) {
            [self _addCosmetic:line];
            return;
        }
    }
    [self _addNetwork:line];
}

- (void)addFilterList:(NSString *)text trusted:(BOOL)trusted
{
    [self addFilterList:text trusted:trusted identifier:@""];
}

- (void)addFilterList:(NSString *)text trusted:(BOOL)trusted identifier:(NSString *)identifier
{
    _trusted = trusted;
    ASSIGN(_list, identifier);
    [self addFilterList:text];
    _trusted = NO;
    ASSIGN(_list, @"");
}

/* 64-bit FNV-1a: a stable digest of text, unlike -hash. */
static NSString *FRDigest(NSData *data)
{
    const unsigned char *b = [data bytes];
    unsigned long long h = 14695981039346656037ULL;
    NSUInteger i;

    for (i = 0; i < [data length]; i++) {
        h = (h ^ b[i]) * 1099511628211ULL;
    }
    return [NSString stringWithFormat:@"%016llx", h];
}

- (NSString *)exceptionsSignature
{
    NSArray *keys = [[_hideExceptions allKeys] sortedArrayUsingSelector:@selector(compare:)];
    NSMutableArray *hide = [NSMutableArray array];
    NSEnumerator *e = [keys objectEnumerator];
    NSString *key;
    NSData *json;

    while ((key = [e nextObject])) {
        [hide addObject:[NSArray arrayWithObjects:key, [_hideExceptions objectForKey:key], nil]];
    }
    json = [NSJSONSerialization dataWithJSONObject:[NSArray arrayWithObjects:_exceptions,
        _documentExceptions, _cosmeticExceptions, hide,
        [[_badFilters allObjects] sortedArrayUsingSelector:@selector(compare:)], nil]
                                           options:0 error:NULL];
    return FRDigest(json);
}

- (void)addFilterList:(NSString *)text
{
    NSArray *lines = [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    NSMutableArray *active = [NSMutableArray arrayWithObject:[NSNumber numberWithBool:YES]];
    NSCharacterSet *space = [NSCharacterSet whitespaceCharacterSet];
    NSEnumerator *e = [lines objectEnumerator];
    NSString *line;
    NSUInteger count = 0;
    NSAutoreleasePool *pool = [NSAutoreleasePool new];

    while ((line = [e nextObject])) {
        BOOL on;

        /* A list has hundreds of thousands of lines and every one makes
         * thousands of temporary strings; kept until the end they grow
         * to gigabytes. */
        if (++count % 500 == 0) {
            [pool release];
            pool = [NSAutoreleasePool new];
        }
        on = [[active lastObject] boolValue];

        line = [line stringByTrimmingCharactersInSet:space];
        if ([line hasPrefix:@"!#if "]) {
            BOOL holds = FRConditionHolds([[line substringFromIndex:5] stringByTrimmingCharactersInSet:space]);
            [active addObject:[NSNumber numberWithBool:on && holds]];
            continue;
        }
        if ([line hasPrefix:@"!#else"]) {
            if ([active count] > 1) {
                BOOL outer = [[active objectAtIndex:[active count] - 2] boolValue];
                [active replaceObjectAtIndex:[active count] - 1
                                  withObject:[NSNumber numberWithBool:outer && !on]];
            }
            continue;
        }
        if ([line hasPrefix:@"!#endif"]) {
            if ([active count] > 1) {
                [active removeLastObject];
            }
            continue;
        }
        if (on) {
            [self _addLine:line];
        }
    }
    [pool release];
}

- (NSArray *)networkRules
{
    return [self networkRulesForList:nil];
}

- (NSArray *)cosmeticRules
{
    return [self cosmeticRulesForList:nil];
}

- (NSArray *)networkRulesForList:(NSString *)identifier
{
    NSMutableArray *rules = [NSMutableArray array];
    NSMutableSet *bad = [NSMutableSet set];
    NSEnumerator *e = [_badFilters objectEnumerator];
    NSString *text;

    while ((text = [e nextObject])) {
        id rule = [_blockTexts objectForKey:text];
        if (rule) {
            [bad addObject:[NSValue valueWithNonretainedObject:rule]];
        }
    }
    e = [[NSArray arrayWithObjects:_blocks, _exceptions, _importantBlocks, _documentExceptions, nil]
            objectEnumerator];
    NSArray *group;
    while ((group = (NSArray *)[e nextObject])) {
        NSArray *owners = group == _blocks ? _blockLists : group == _importantBlocks ? _importantLists : nil;
        NSUInteger i;

        for (i = 0; i < [group count]; i++) {
            id rule = [group objectAtIndex:i];

            if (identifier && owners && ![[owners objectAtIndex:i] isEqual:identifier]) {
                continue;
            }
            if (![bad containsObject:[NSValue valueWithNonretainedObject:rule]]) {
                [rules addObject:rule];
            }
        }
    }
    return rules;
}

- (NSArray *)cosmeticRulesForList:(NSString *)identifier
{
    NSMutableArray *rules = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    NSDictionary *everywhere = [NSDictionary dictionaryWithObject:@".*" forKey:@"url-filter"];
    NSString *selector;
    NSDictionary *hide;
    NSUInteger i;

    for (i = 0; i < [_genericHide count]; i++) {
        id except;

        selector = [_genericHide objectAtIndex:i];
        if (identifier && ![[_genericLists objectAtIndex:i] isEqual:identifier]) {
            continue;
        }
        except = [_hideExceptions objectForKey:selector];

        if ([seen containsObject:selector] || [except isEqual:@""]) {
            continue;
        }
        [seen addObject:selector];
        if (except) {
            NSMutableDictionary *t = [[everywhere mutableCopy] autorelease];
            NSMutableArray *unless = [NSMutableArray array];
            NSEnumerator *de = [except objectEnumerator];
            NSString *d;
            while ((d = [de nextObject])) {
                if (![unless containsObject:d]) {
                    [unless addObject:d];
                }
            }
            [t setObject:unless forKey:@"unless-domain"];
            [rules addObject:FRHideRule(t, selector)];
        } else {
            [rules addObject:FRHideRule(everywhere, selector)];
        }
    }
    for (i = 0; i < [_specificHide count]; i++) {
        NSDictionary *trigger;
        id except;

        hide = [_specificHide objectAtIndex:i];
        if (identifier && ![[_specificLists objectAtIndex:i] isEqual:identifier]) {
            continue;
        }
        trigger = [hide objectForKey:@"trigger"];

        selector = [hide objectForKey:@"selector"];
        except = [_hideExceptions objectForKey:selector];
        if ([except isEqual:@""]) {
            continue;
        }
        if (except && [trigger objectForKey:@"if-domain"]) {
            NSMutableArray *domains = [[[trigger objectForKey:@"if-domain"] mutableCopy] autorelease];
            NSMutableDictionary *t = [[trigger mutableCopy] autorelease];

            [domains removeObjectsInArray:except];
            if (![domains count]) {
                continue;
            }
            [t setObject:domains forKey:@"if-domain"];
            trigger = t;
        }
        [rules addObject:FRHideRule(trigger, selector)];
    }
    [rules addObjectsFromArray:_cosmeticExceptions];
    [rules addObjectsFromArray:_documentExceptions];
    return rules;
}

@end
