/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "PageBridge.h"
#import "WebApp.h"

static NSString *resource(NSString *name)
{
    NSString *path = WAPathForResource(name, @"js");
    NSString *source = path ? [NSString stringWithContentsOfFile:path
                                                        encoding:NSUTF8StringEncoding
                                                           error:NULL] : nil;

    if (!source) {
        [NSException raise:NSInternalInconsistencyException
                    format:@"%@.js is missing from Browser's resources", name];
    }
    return source;
}

void PBAddPageAPI(WebView *view, NSString *name, NSString *label,
                  id<WebScriptMessageHandler> handler)
{
    WebUserContentController *content = [view userContentController];
    NSString *world = [@"Browser" stringByAppendingString:name];
    NSString *handlerName = [@"browser" stringByAppendingString:name];
    NSMutableString *bridgeSource = [[resource(@"PageBridge") mutableCopy] autorelease];
    WebUserScript *pageScript, *bridge;

    /* The bridge is one script for every API; its names are filled in. */
    [bridgeSource replaceOccurrencesOfString:@"__HANDLER__" withString:handlerName
                                     options:0 range:NSMakeRange(0, [bridgeSource length])];
    [bridgeSource replaceOccurrencesOfString:@"__EVENTS__"
                                  withString:[@"browser-" stringByAppendingString:[name lowercaseString]]
                                     options:0 range:NSMakeRange(0, [bridgeSource length])];
    [bridgeSource replaceOccurrencesOfString:@"__LABEL__" withString:label
                                     options:0 range:NSMakeRange(0, [bridgeSource length])];
    pageScript = [[[WebUserScript alloc] initWithSource:resource([name stringByAppendingString:@"Page"])
                                          injectionTime:WebUserScriptInjectAtDocumentStart
                                       forMainFrameOnly:NO
                                              worldName:nil] autorelease];
    bridge = [[[WebUserScript alloc] initWithSource:bridgeSource
                                      injectionTime:WebUserScriptInjectAtDocumentStart
                                   forMainFrameOnly:NO
                                          worldName:world] autorelease];
    [content addUserScript:pageScript];
    [content addUserScript:bridge];
    [content addScriptMessageHandler:handler name:handlerName worldName:world];
}

NSString *PBOriginOfURL(NSURL *url)
{
    NSString *scheme = [[url scheme] lowercaseString];
    NSString *host = [[url host] lowercaseString];
    NSNumber *port = [url port];

    if (!host || !([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"])) {
        return nil;
    }
    if ([host rangeOfString:@":"].location != NSNotFound && ![host hasPrefix:@"["]) {
        host = [NSString stringWithFormat:@"[%@]", host];
    }
    if (port && !(([scheme isEqualToString:@"http"] && [port intValue] == 80)
                  || ([scheme isEqualToString:@"https"] && [port intValue] == 443))) {
        return [NSString stringWithFormat:@"%@://%@:%@", scheme, host, port];
    }
    return [NSString stringWithFormat:@"%@://%@", scheme, host];
}

BOOL PBIsTrustworthy(NSURL *url)
{
    NSString *host = [[url host] lowercaseString];

    if ([[[url scheme] lowercaseString] isEqualToString:@"https"]) {
        return YES;
    }
    return [host isEqualToString:@"localhost"] || [host hasSuffix:@".localhost"]
        || [host isEqualToString:@"127.0.0.1"] || [host isEqualToString:@"::1"]
        || [host isEqualToString:@"[::1]"];
}

NSString *PBCheckFrame(WebView *view, id origin, NSString *label)
{
    NSURL *top = [NSURL URLWithString:[view mainFrameURL]];

    if (!PBIsTrustworthy(top) || ![origin isKindOfClass:[NSString class]]
        || ![origin isEqualToString:PBOriginOfURL(top)]) {
        return PBErrorString(@"SecurityError",
            [NSString stringWithFormat:@"%@ is for secure pages and frames of the page's own site",
                                       label]);
    }
    return nil;
}

NSString *PBErrorString(NSString *name, NSString *message)
{
    return [NSString stringWithFormat:@"%@: %@", name, message];
}

NSArray *PBRunLoopModes(void)
{
    return [NSArray arrayWithObjects:NSDefaultRunLoopMode, NSModalPanelRunLoopMode,
                                     NSEventTrackingRunLoopMode, nil];
}
