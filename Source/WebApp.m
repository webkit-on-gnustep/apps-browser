/*
 * Copyright (C) 2026 Joseph Maloney <pkgdemonteam@gmail.com>
 * SPDX-License-Identifier: MIT
 */

#import "AppearanceMetrics.h"
#import "SheetControls.h"
#import "WebApp.h"
#import "Localized.h"
#import <WebKit/WebKit.h>
#include <objc/runtime.h>

#include <sys/stat.h>
#include <sys/utsname.h>
#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <unistd.h>

static NSString *const WADockKeepNotification = @"org.nextbsd.Dock.KeepApplications";

static NSDictionary *WAInfo(void)
{
    return [[NSBundle mainBundle] infoDictionary];
}

BOOL WAIsWebApp(void)
{
    return [[WAInfo() objectForKey:@"NBWebAppURL"] length] > 0;
}

NSString *WAStartURL(void)
{
    return [WAInfo() objectForKey:@"NBWebAppURL"];
}

NSString *WAName(void)
{
    NSString *n = [WAInfo() objectForKey:@"CFBundleName"];
    return [n length] ? n : [[NSProcessInfo processInfo] processName];
}

/* ---- Where a web app's Browser and WebKit are ----
   A web app is always made in the user's own ~/Applications, but its Browser,
   and the WebKit that Browser uses, may be in any domain or any folder
   (~/Applications, /Local, /Network, /System, or elsewhere on other
   systems). Browser's program finds WebKit by paths relative to itself, which
   a copy in ~/Applications can't use. So the web app starts through a script
   that asks the system's loader where its Browser's program gets
   libWebKit, puts that folder first in LD_LIBRARY_PATH and starts the copy;
   the copy puts LD_LIBRARY_PATH back as it was before it starts anything
   (WARestoreEnvironment). */

static BOOL WAIsBrowser(NSString *bundle)
{
    return [bundle length] && [[NSFileManager defaultManager] isExecutableFileAtPath:
                                  [bundle stringByAppendingPathComponent:@"Browser"]];
}

/* The Applications folders of every GNUstep domain, the user's first. */
static NSArray *WAApplicationFolders(void)
{
    return NSSearchPathForDirectoriesInDomains(NSApplicationDirectory, NSAllDomainsMask, YES);
}

/* The Browser.app a web app came from, or a Browser.app in a domain. */
NSString *WABrowserBundle(void)
{
    NSString *from = [WAInfo() objectForKey:@"NBWebAppBrowser"];

    if ([from isKindOfClass:[NSString class]] && WAIsBrowser(from))
        return from;
    for (NSString *apps in WAApplicationFolders()) {
        NSString *b = [apps stringByAppendingPathComponent:@"Browser.app"];
        if (WAIsBrowser(b))
            return b;
    }
    return nil;
}

NSString *WAPathForResource(NSString *name, NSString *type)
{
    NSString *browser = WAIsWebApp() ? WABrowserBundle() : nil;
    NSBundle *bundle = browser ? [NSBundle bundleWithPath:browser] : [NSBundle mainBundle];

    return [bundle pathForResource:name ofType:type];
}

/* ---- A web app's programs (nextbsd/nextbsd#893) ----
   Software builds Browser for each architecture NextBSD runs on
   (nextbsd/nextbsd#839): Browser.app/Browser is then a launcher script and
   the programs are in <cpu>-freebsd/ng-gnu-gnu/. Otherwise Browser.app/Browser
   is the program. A web app <Name>.app holds, in a folder for each
   architecture its Browser was built for:
     <folder>/<Name>.bin   a copy of Browser's program
     <folder>/<Name>       the start script
   and the start script again as <Name>. The script is what NSBundle, the
   Dock and Workspace find and start, wherever they look; the program it
   starts is inside <Name>.app, so the process is the web app's. */

static NSString *const WAProgramSuffix = @"bin";
static NSString *const WALibraryPathVariable = @"BROWSER_WEBAPP_LIBRARY_PATH";
static NSString *const WAOldLibraryPathVariable = @"BROWSER_WEBAPP_OLD_LD_LIBRARY_PATH";

@interface NSBundle (WAGNUstepTarget)
+ (NSString *)_gnustep_target_dir;
+ (NSString *)_library_combo;
@end

static NSString *WAThisCPU(void)
{
    struct utsname u;

    if (uname(&u) == 0 && (!strcmp(u.machine, "arm64") || !strcmp(u.machine, "aarch64")))
        return @"aarch64";
    return @"x86_64";
}

/* Software's folder for one architecture's program. */
static NSString *WACPUFolder(NSString *cpu)
{
    return [NSString stringWithFormat:@"%@-freebsd/ng-gnu-gnu", cpu];
}

/* This system's own folder for programs, as gnustep-make names it. */
static NSString *WAOwnFolder(void)
{
    return [[NSBundle _gnustep_target_dir] stringByAppendingPathComponent:
               [NSBundle _library_combo]];
}

static BOOL WAIsBinary(NSString *path)
{
    char magic[4];
    int fd = open([path fileSystemRepresentation], O_RDONLY);
    BOOL yes = fd >= 0 && read(fd, magic, 4) == 4 && !memcmp(magic, "\177ELF", 4);

    if (fd >= 0)
        close(fd);
    return yes;
}

/* Put data at `to` (mode 0755), unless it is there already. Written beside,
   then renamed over: a running program can be replaced by rename, not
   written. */
static BOOL WAWriteProgram(NSData *data, NSString *to, BOOL *changed)
{
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *next = [NSString stringWithFormat:@"%@.new-%d", to, getpid()];

    if (!data)
        return NO;
    if ([[fm contentsAtPath:to] isEqualToData:data])
        return YES;
    if ([fm createDirectoryAtPath:[to stringByDeletingLastPathComponent]
            withIntermediateDirectories:YES attributes:nil error:NULL]
        && [data writeToFile:next atomically:NO]
        && chmod([next fileSystemRepresentation], 0755) == 0
        && rename([next fileSystemRepresentation], [to fileSystemRepresentation]) == 0) {
        *changed = YES;
        return YES;
    }
    unlink([next fileSystemRepresentation]);
    return NO;
}

/* 'text', for sh. */
static NSString *WAShellQuoted(NSString *text)
{
    return [NSString stringWithFormat:@"'%@'",
               [text stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"]];
}

/* The start script of a web app whose program is <name>.bin, made from the
   Browser at `browser`. If that Browser is gone, a Browser.app in a domain's
   Applications folder; if none answers, the program starts as it is (WebKit
   on the system's own library path). */
static NSString *WAStartScript(NSString *name, NSString *browser)
{
    NSMutableString *browsers = [NSMutableString stringWithString:WAShellQuoted(browser)];

    for (NSString *apps in WAApplicationFolders()) {
        NSString *b = [apps stringByAppendingPathComponent:@"Browser.app"];
        if (![b isEqualToString:browser])
            [browsers appendFormat:@" \\\n    %@", WAShellQuoted(b)];
    }
    return [NSString stringWithFormat:
        @"#!/bin/sh\n"
        @"# %@: a website kept in the Dock, made by Browser's Add to Dock.\n"
        @"# Its program, %@.%@, is a copy of Browser's. WebKit loads from wherever\n"
        @"# its Browser loads it, the loader says, so Browser may be in any folder.\n"
        @"# Browser rewrites this file; changes here don't last.\n"
        @"name=%@\n"
        @"me=$(realpath \"$0\") || exit 1\n"
        @"app=${me%%/*}\n"
        @"while [ -n \"$app\" ] && [ \"${app%%.app}\" = \"$app\" ]; do app=${app%%/*}; done\n"
        @"[ -n \"$app\" ] || { echo \"$name: not inside an .app\" >&2; exit 1; }\n"
        @"case $(uname -m) in\n"
        @"    amd64|x86_64)  cpu=x86_64 ;;\n"
        @"    arm64|aarch64) cpu=aarch64 ;;\n"
        @"    *)             cpu=$(uname -m) ;;\n"
        @"esac\n"
        @"prog=\n"
        @"for p in \"$app\"/\"$cpu\"-*/*/\"$name.%@\"; do\n"
        @"    [ -x \"$p\" ] && { prog=$p; break; }\n"
        @"done\n"
        @"[ -n \"$prog\" ] || { echo \"$name: no program for $cpu in $app\" >&2; exit 1; }\n"
        @"lib=\n"
        @"for b in %@; do\n"
        @"    for bp in \"$b\"/\"$cpu\"-*/*/Browser \"$b\"/Browser; do\n"
        @"        [ -f \"$bp\" ] || continue\n"
        @"        lib=$(LD_TRACE_LOADED_OBJECTS=1 \"$bp\" 2>/dev/null |\n"
        @"              sed -n 's|^[[:space:]]*libWebKit\\.so[^ ]* => \\(/.*\\)/[^/]* (.*|\\1|p' | head -n 1)\n"
        @"        [ -n \"$lib\" ] && break 2\n"
        @"    done\n"
        @"done\n"
        @"if [ -n \"$lib\" ]; then\n"
        @"    if [ \"${LD_LIBRARY_PATH+set}\" = set ]; then\n"
        @"        %@=$LD_LIBRARY_PATH\n"
        @"        export %@\n"
        @"        LD_LIBRARY_PATH=$lib:$LD_LIBRARY_PATH\n"
        @"    else\n"
        @"        LD_LIBRARY_PATH=$lib\n"
        @"    fi\n"
        @"    %@=$lib\n"
        @"    export LD_LIBRARY_PATH %@\n"
        @"fi\n"
        @"exec \"$prog\" \"$@\"\n",
        name, name, WAProgramSuffix, WAShellQuoted(name), WAProgramSuffix, browsers,
        WAOldLibraryPathVariable, WAOldLibraryPathVariable,
        WALibraryPathVariable, WALibraryPathVariable];
}

/* Give the web app at `path` (its programs called `name`) the programs of
   the Browser at `browser` and a start script that uses that Browser's
   WebKit, and record that Browser in its Info-gnustep.plist. NO when that
   Browser has no program for this computer or a file can't be written.
   *changed: a program or the start script changed. */
static BOOL WAInstallPrograms(NSString *browser, NSString *path, NSString *name, BOOL *changed)
{
    NSArray *cpus = [NSArray arrayWithObjects:@"x86_64", @"aarch64", nil];
    NSString *start = [browser stringByAppendingPathComponent:@"Browser"];
    NSString *plist = [path stringByAppendingPathComponent:@"Resources/Info-gnustep.plist"];
    NSMutableDictionary *programs = [NSMutableDictionary dictionary];   /* folder → Browser's */
    NSMutableDictionary *info;
    NSData *script;
    NSString *mine;

    *changed = NO;
    if (WAIsBinary(start)) {
        mine = WAOwnFolder();
        [programs setObject:start forKey:mine];
    } else {
        mine = WACPUFolder(WAThisCPU());
        for (NSString *cpu in cpus) {
            NSString *from = [[browser stringByAppendingPathComponent:WACPUFolder(cpu)]
                                 stringByAppendingPathComponent:@"Browser"];
            if (WAIsBinary(from))
                [programs setObject:from forKey:WACPUFolder(cpu)];
        }
    }
    if (![programs objectForKey:mine])
        return NO;

    script = [WAStartScript(name, browser) dataUsingEncoding:NSUTF8StringEncoding];
    for (NSString *folder in programs) {
        NSString *dir = [path stringByAppendingPathComponent:folder];
        NSString *prog = [dir stringByAppendingPathComponent:
                             [name stringByAppendingPathExtension:WAProgramSuffix]];
        NSData *data = [NSData dataWithContentsOfFile:[programs objectForKey:folder]];

        /* the program first: the script starts it */
        if (!WAWriteProgram(data, prog, changed)
            || !WAWriteProgram(script, [dir stringByAppendingPathComponent:name], changed))
            return NO;
    }
    /* A folder a Browser built differently left behind: its old program
       would be started without the script. */
    for (NSString *cpu in cpus) {
        NSString *old = [[path stringByAppendingPathComponent:WACPUFolder(cpu)]
                            stringByAppendingPathComponent:name];
        if (![programs objectForKey:WACPUFolder(cpu)] && WAIsBinary(old)
            && !WAWriteProgram(script, old, changed))
            return NO;
    }
    if (!WAWriteProgram(script, [path stringByAppendingPathComponent:name], changed))
        return NO;

    info = [NSMutableDictionary dictionaryWithContentsOfFile:plist];
    if (info && ![[info objectForKey:@"NBWebAppBrowser"] isEqual:browser]) {
        [info setObject:browser forKey:@"NBWebAppBrowser"];
        if (![info writeToFile:plist atomically:YES])
            return NO;
    }
    return YES;
}

/* The web app's environment as it was before its start script: in the C
   library's (GLib and WebKit's helpers start from it) and in GNUstep's
   NSProcessInfo, which took its copy before main() and which NSTask and
   NSWorkspace give the programs they start. */
static NSDictionary *sWAEnvironment;

static id WAEnvironment(id self, SEL _cmd)
{
    (void)self; (void)_cmd;
    return sWAEnvironment;
}

void WARestoreEnvironment(void)
{
    NSAutoreleasePool *pool;
    NSMutableDictionary *env;
    const char *old;
    NSString *oldValue;

    if (!getenv([WALibraryPathVariable UTF8String]))
        return;
    old = getenv([WAOldLibraryPathVariable UTF8String]);
    if (old)
        setenv("LD_LIBRARY_PATH", old, 1);
    else
        unsetenv("LD_LIBRARY_PATH");
    unsetenv([WALibraryPathVariable UTF8String]);
    unsetenv([WAOldLibraryPathVariable UTF8String]);

    pool = [NSAutoreleasePool new];
    env = [[[NSProcessInfo processInfo] environment] mutableCopy];
    oldValue = [env objectForKey:WAOldLibraryPathVariable];
    if (oldValue)
        [env setObject:oldValue forKey:@"LD_LIBRARY_PATH"];
    else
        [env removeObjectForKey:@"LD_LIBRARY_PATH"];
    [env removeObjectForKey:WALibraryPathVariable];
    [env removeObjectForKey:WAOldLibraryPathVariable];
    sWAEnvironment = [env copy];
    [env release];
    class_replaceMethod([NSProcessInfo class], @selector(environment),
                        (IMP)WAEnvironment, "@@:");
    [pool release];
}

/* A web app's program is <Name>.bin; its process is <Name>, the name
   GNUstep's NSWorkspace and WindowServer know the app by: without it the Dock
   can't find the running web app and starts another. */
void WANameProcess(void)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSString *name = [WAInfo() objectForKey:@"NSExecutable"];

    if (WAIsWebApp() && [name isKindOfClass:[NSString class]] && [name length])
        [[NSProcessInfo processInfo] setProcessName:name];
    [pool release];
}

void WAUpdateExecutable(int argc, char **argv)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSString *path, *name, *browser;
    BOOL changed = NO;

    (void)argc;
    if (!WAIsWebApp()) { [pool release]; return; }
    path = [[NSBundle mainBundle] bundlePath];
    name = [WAInfo() objectForKey:@"NSExecutable"];
    browser = WABrowserBundle();
    if ([path length] && [name length] && [browser length]
        && WAInstallPrograms(browser, path, name, &changed) && changed) {
        /* again through the start script: its Browser's WebKit may be
           somewhere else now */
        NSString *start = [path stringByAppendingPathComponent:name];

        NSLog(@"%@: updated from %@", WAName(), browser);
        argv[0] = (char *)[start fileSystemRepresentation];
        execv(argv[0], argv);
        NSLog(@"%@: can't start again: %s", WAName(), strerror(errno));
    }
    [pool release];
}

/* Browser, as it starts, looks at the web apps in ~/Applications. One that
   can't start gets this Browser's programs and start script: made before
   its start script found WebKit in any domain (its <Name> is a copy of
   Browser's program, or Browser's launcher), or its Browser is gone. */
void WARepairWebApps(void)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *apps = [[NSSearchPathForDirectoriesInDomains(NSApplicationDirectory,
                          NSUserDomainMask, YES) lastObject] copy];
    NSString *me = [[NSBundle mainBundle] bundlePath];

    [apps autorelease];
    if (WAIsWebApp() || ![apps length]) { [pool release]; return; }
    for (NSString *file in [fm contentsOfDirectoryAtPath:apps error:NULL]) {
        NSString *path = [apps stringByAppendingPathComponent:file], *name, *start, *browser;
        NSDictionary *info;
        BOOL changed = NO, current;

        if (![[file pathExtension] isEqualToString:@"app"])
            continue;
        info = [NSDictionary dictionaryWithContentsOfFile:
                   [path stringByAppendingPathComponent:@"Resources/Info-gnustep.plist"]];
        name = [info objectForKey:@"NSExecutable"];
        browser = [info objectForKey:@"NBWebAppBrowser"];
        if (![[info objectForKey:@"NBWebAppURL"] length] || ![name length]
            || ![name isEqualToString:[name lastPathComponent]])
            continue;
        start = [path stringByAppendingPathComponent:name];
        current = [[NSString stringWithContentsOfFile:start] hasPrefix:@"#!/bin/sh\n# "]
                  && [[NSString stringWithContentsOfFile:start]
                         rangeOfString:@"LD_TRACE_LOADED_OBJECTS"].location != NSNotFound;
        if (current && [browser isKindOfClass:[NSString class]] && WAIsBrowser(browser))
            continue;
        if (WAInstallPrograms(me, path, name, &changed) && changed)
            NSLog(@"web app %@ repaired", path);
    }
    [pool release];
}

void WAOpenInBrowser(NSString *url)
{
    NSString *browser = WABrowserBundle();

    if (![url length] || !browser)
        return;
    [NSTask launchedTaskWithLaunchPath:[browser stringByAppendingPathComponent:@"Browser"]
                             arguments:[NSArray arrayWithObject:url]];
}

/* ---- Add to Dock ---- */

/* What the page says about itself, as JSON: the names it declares (meta
   application-name, apple-mobile-web-app-title, og:site_name), its web app
   manifest, and its icons, largest first (apple-touch-icon without sizes
   counts as 180), SVG left out: NSImage can't draw it. */
static NSString *const WAPageScript =
    @"(function(){function m(s){var e=document.querySelector(s);"
    @"return e?(e.getAttribute('content')||''):'';}"
    @"var ls=document.querySelectorAll('link[rel~=\"icon\"],link[rel~=\"apple-touch-icon\"],"
    @"link[rel~=\"apple-touch-icon-precomposed\"]'),ic=[];"
    @"for(var i=0;i<ls.length;i++){var l=ls[i],s=0;"
    @"var z=(l.getAttribute('sizes')||'').match(/(\\d+)x/);if(z)s=+z[1];"
    @"if(/apple-touch/.test(l.rel)&&!s)s=180;"
    @"if(/svg/i.test(l.type||'')||/\\.svg(\\?|$)/i.test(l.href))continue;"
    @"ic.push({h:l.href,s:s});}"
    @"ic.sort(function(a,b){return b.s-a.s;});"
    @"var mf=document.querySelector('link[rel~=\"manifest\"]');"
    @"return JSON.stringify({names:[m('meta[name=\"application-name\"]'),"
    @"m('meta[name=\"apple-mobile-web-app-title\"]'),m('meta[property=\"og:site_name\"]')],"
    @"manifest:mf?mf.href:'',icons:ic.map(function(x){return x.h;}),"
    @"favicon:location.origin+'/favicon.ico'});})()";

static NSData *WAFetchData(NSString *url)
{
    NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:
                        [NSString stringWithFormat:@"webapp-fetch-%d", getpid()]];
    NSTask *fetch;
    NSData *data = nil;

    if (![url hasPrefix:@"http"])
        return nil;
    fetch = [[NSTask alloc] init];
    [fetch setLaunchPath:@"/usr/bin/fetch"];
    [fetch setArguments:[NSArray arrayWithObjects:@"-q", @"-T", @"10", @"-o", tmp, url, nil]];
    NS_DURING
        [fetch launch];
        [fetch waitUntilExit];
        if ([fetch terminationStatus] == 0)
            data = [NSData dataWithContentsOfFile:tmp];
    NS_HANDLER
        data = nil;
    NS_ENDHANDLER
    [fetch release];
    [[NSFileManager defaultManager] removeFileAtPath:tmp handler:nil];
    return data;
}

static NSImage *WAImageFromData(NSData *data)
{
    NSImage *img = nil;
    const unsigned char *b = [data bytes];
    NSUInteger len = [data length];

    if (len == 0)
        return nil;
    NS_DURING
        img = [[[NSImage alloc] initWithData:data] autorelease];
    NS_HANDLER
        img = nil;
    NS_ENDHANDLER
    if (img && [[img representations] count] > 0 && [img size].width >= 1)
        return img;
    /* An .ico: take the largest image stored in it as PNG (Hacker News's
       favicon.ico is one 256x256 PNG). */
    if (len >= 6 && b[0] == 0 && b[1] == 0 && b[2] == 1 && b[3] == 0) {
        unsigned count = b[4] | (b[5] << 8), best = 0, bestSize = 0;
        NSRange bestRange = NSMakeRange(0, 0);
        for (unsigned i = 0; i < count && 6 + 16 * (i + 1) <= len; i++) {
            const unsigned char *e = b + 6 + 16 * i;
            unsigned w = e[0] ? e[0] : 256;
            uint32_t size = e[8] | (e[9] << 8) | (e[10] << 16) | ((uint32_t)e[11] << 24);
            uint32_t off = e[12] | (e[13] << 8) | (e[14] << 16) | ((uint32_t)e[15] << 24);
            if (off + 8 > len || size > len - off)
                continue;
            if (memcmp(b + off, "\x89PNG\r\n\x1a\n", 8) == 0 && w > bestSize) {
                bestSize = w;
                bestRange = NSMakeRange(off, size);
                best = 1;
            }
        }
        if (best) {
            img = [[[NSImage alloc] initWithData:[data subdataWithRange:bestRange]] autorelease];
            if (img && [[img representations] count] > 0 && [img size].width >= 1)
                return img;
        }
    }
    return nil;
}

/* The first of `urls` that gives an image. */
static NSImage *WAFetchIcon(NSArray *urls)
{
    for (NSString *u in urls) {
        NSImage *img = WAImageFromData(WAFetchData(u));
        if (img)
            return img;
    }
    return nil;
}

/* [size, url] pairs, largest first. */
static NSInteger WALargestFirst(id a, id b, void *context)
{
    (void)context;
    return [[b objectAtIndex:0] compare:[a objectAtIndex:0]];
}

/* A name that fits under a Dock tile, or nil. */
static NSString *WAShortName(id name)
{
    if (![name isKindOfClass:[NSString class]])
        return nil;
    name = [name stringByTrimmingCharactersInSet:
               [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return [name length] > 0 && [name length] <= 24 ? name : nil;
}

/* "Jitsi Meet - Secure video conferencing" → "Jitsi Meet". */
static NSString *WADefaultName(NSString *title, NSString *url)
{
    NSArray *seps = [NSArray arrayWithObjects:@" - ", @" | ", @" — ", @" · ", @": ", nil];
    NSString *name = title;

    for (NSString *s in seps) {
        NSRange r = [name rangeOfString:s];
        if (r.location != NSNotFound && r.location > 0)
            name = [name substringToIndex:r.location];
    }
    name = [name stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    /* a title that is a sentence ("Stream and listen to music online for
       free with SoundCloud"): the site's host instead */
    if (![name length] || [name length] > 30) {
        name = [[NSURL URLWithString:url] host];
        if ([name hasPrefix:@"www."])
            name = [name substringFromIndex:4];
    }
    return [name length] ? name : @"Web App";
}

/* Every kind of space (Apple's titles have non-breaking ones) as " ". */
static NSString *WAPlainSpaces(NSString *name)
{
    NSMutableString *s = [NSMutableString string];
    NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];

    for (NSUInteger i = 0; i < [name length]; i++) {
        unichar c = [name characterAtIndex:i];
        if ([ws characterIsMember:c] || c == 0x00a0 || c == 0x202f || c == 0x2007)
            [s appendString:@" "];
        else if (c >= 0xe000 && c <= 0xf8ff)
            ;   /* private use: Apple's logo in "\uf8ff Music", unreadable */
        else if ((c >= 0x200b && c <= 0x200f) || (c >= 0x202a && c <= 0x202e)
                 || (c >= 0x2060 && c <= 0x206f) || c == 0xfeff)
            ;   /* invisible marks: Apple Music's title starts with U+200E */
        else
            [s appendFormat:@"%C", c];
    }
    return [s stringByTrimmingCharactersInSet:ws];
}

/* A file name: plain ASCII (the session's C strings may be ASCII, and
   paths go through them), no slashes, no leading dot. The name people
   see, CFBundleName, keeps every character. */
static NSString *WASafeName(NSString *name)
{
    /* "é" → "e": take the base letter, then keep plain ASCII only */
    NSString *plain = [WAPlainSpaces(name) decomposedStringWithCanonicalMapping];
    NSMutableString *s = [NSMutableString string];

    for (NSUInteger i = 0; i < [plain length]; i++) {
        unichar c = [plain characterAtIndex:i];
        if (c >= 0x20 && c < 0x7f)
            [s appendFormat:@"%C", c];
    }
    [s setString:[s stringByTrimmingCharactersInSet:
                     [NSCharacterSet whitespaceCharacterSet]]];

    [s replaceOccurrencesOfString:@"/" withString:@"-" options:0
                            range:NSMakeRange(0, [s length])];
    while ([s hasPrefix:@"."])
        [s deleteCharactersInRange:NSMakeRange(0, 1)];
    return [s length] ? s : @"Web App";
}

/* "Jitsi Meet" → "jitsi-meet", for the bundle identifier. */
static NSString *WASlug(NSString *name)
{
    NSMutableString *s = [NSMutableString string];
    NSString *lower = [name lowercaseString];
    BOOL dash = NO;

    for (NSUInteger i = 0; i < [lower length]; i++) {
        unichar c = [lower characterAtIndex:i];
        if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) {
            [s appendFormat:@"%C", c];
            dash = NO;
        } else if (!dash && [s length]) {
            [s appendString:@"-"];
            dash = YES;
        }
    }
    while ([s hasSuffix:@"-"])
        [s deleteCharactersInRange:NSMakeRange([s length] - 1, 1)];
    return [s length] ? s : @"webapp";
}

/* Make <Name>.app in ~/Applications; its path, or nil and *why. */
static NSString *WAMakeBundle(NSString *name, NSString *url, NSImage *icon, NSString **why)
{
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *apps = [[NSSearchPathForDirectoriesInDomains(NSApplicationDirectory,
                          NSUserDomainMask, YES) lastObject] copy];
    NSString *base = WASafeName(name), *path, *res;
    NSMutableDictionary *info;
    NSData *tiff;
    BOOL changed;
    int n = 1;

    [apps autorelease];
    if (![apps length])
        apps = [NSHomeDirectory() stringByAppendingPathComponent:@"Applications"];
    [fm createDirectoryAtPath:apps withIntermediateDirectories:YES attributes:nil error:NULL];
    path = [apps stringByAppendingPathComponent:[base stringByAppendingPathExtension:@"app"]];
    while ([fm fileExistsAtPath:path]) {
        n++;
        path = [apps stringByAppendingPathComponent:
                   [[NSString stringWithFormat:@"%@ %d", base, n] stringByAppendingPathExtension:@"app"]];
    }
    if (n > 1) {
        name = [NSString stringWithFormat:@"%@ %d", name, n];
        base = [NSString stringWithFormat:@"%@ %d", base, n];
    }
    res = [path stringByAppendingPathComponent:@"Resources"];
    if (![fm createDirectoryAtPath:res withIntermediateDirectories:YES attributes:nil error:NULL]) {
        *why = [NSString stringWithFormat:LZString(@"Can't create %@."), path];
        return nil;
    }
    if (!WAInstallPrograms([[NSBundle mainBundle] bundlePath], path, base, &changed)) {
        *why = LZString(@"Can't copy Browser into the new app.");
        return nil;
    }
    info = [NSMutableDictionary dictionary];
    [info setObject:base forKey:@"NSExecutable"];
    [info setObject:@"NSApplication" forKey:@"NSPrincipalClass"];
    [info setObject:name forKey:@"CFBundleName"];
    [info setObject:[@"org.nextbsd.webapp." stringByAppendingString:
                        [NSString stringWithFormat:@"%@-%08x", WASlug(name),
                            (unsigned)[path hash]]]
             forKey:@"CFBundleIdentifier"];
    [info setObject:url forKey:@"NBWebAppURL"];
    [info setObject:[[NSBundle mainBundle] bundlePath] forKey:@"NBWebAppBrowser"];
    if (icon && (tiff = [icon TIFFRepresentation])) {
        NSString *iconName = [base stringByAppendingPathExtension:@"tiff"];
        if ([tiff writeToFile:[res stringByAppendingPathComponent:iconName] atomically:YES])
            [info setObject:iconName forKey:@"NSIcon"];
    }
    if (![info writeToFile:[res stringByAppendingPathComponent:@"Info-gnustep.plist"]
                atomically:YES]) {
        *why = LZString(@"Can't write the new app's Info-gnustep.plist.");
        return nil;
    }
    return path;
}

/* The Add to Dock panel's spacing, as an alert's: the theme's
   AppearanceMetrics.h (nextbsd/nextbsd#871). */
#define WAPanelWidth 500.0	/* METRICS_ALERT_MIN_WIDTH */
#define WAMargin 24.0		/* METRICS_CONTENT_SIDE_MARGIN, METRICS_ICON_TOP */
#define WABottomMargin 20.0	/* METRICS_CONTENT_BOTTOM_MARGIN */
#define WAIconSide 64.0		/* METRICS_ICON_SIDE */
#define WATextLeft 104.0	/* METRICS_TEXT_LEFT */
#define WATextWidth (WAPanelWidth - WATextLeft - WAMargin)
#define WAFieldHeight 22.0	/* METRICS_TEXT_INPUT_FIELD_HEIGHT */
#define WAButtonWidth 100.0	/* METRICS_BUTTON_MIN_WIDTH */
#define WAButtonHeight 20.0	/* METRICS_BUTTON_HEIGHT */
#define WAButtonGap 12.0	/* METRICS_BUTTON_HORIZ_INTERSPACE */
#define WALabelGap 8.0		/* METRICS_SPACE_8 */
#define WAGroupGap 20.0		/* METRICS_SPACE_20 */

/* The Add to Dock panel: the icon, the name, Cancel and Add. Returns the
   name, or nil if cancelled. */
static NSString *WAAskName(NSString *name, NSImage *icon, NSString *url)
{
    /* The label, the site under it, the field, then the buttons; the
       label wraps, as a translation may need. */
    NSTextField *label = SCLabel(LZString(@"Add this website to the Dock as an app:"), WATextWidth,
                                 METRICS_FONT_SYSTEM_REGULAR_13);
    NSTextField *site = SCLabel([[NSURL URLWithString:url] host] ?: url, WATextWidth,
                                METRICS_FONT_SYSTEM_REGULAR_11);
    CGFloat height = MAX(WAMargin + NSHeight([label frame]) + WALabelGap + NSHeight([site frame])
                             + WALabelGap,
                         WAMargin + WAIconSide + WALabelGap)
                     + WAFieldHeight + WAGroupGap + WAButtonHeight + WABottomMargin;
    NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, WAPanelWidth, height)
                                                styleMask:NSTitledWindowMask
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    NSView *cv = [panel contentView];
    NSImageView *iv = [[[NSImageView alloc] initWithFrame:
        NSMakeRect(WAMargin, height - WAMargin - WAIconSide,
                   WAIconSide, WAIconSide)] autorelease];
    NSTextField *field = [[[NSTextField alloc] initWithFrame:
        NSMakeRect(WATextLeft, WABottomMargin + WAButtonHeight + WAGroupGap,
                   WATextWidth, WAFieldHeight)] autorelease];
    NSButton *add = [[[NSButton alloc] initWithFrame:
        NSMakeRect(WAPanelWidth - WAMargin - WAButtonWidth, WABottomMargin,
                   WAButtonWidth, WAButtonHeight)] autorelease];
    NSButton *cancel = [[[NSButton alloc] initWithFrame:
        NSMakeRect(WAPanelWidth - WAMargin - 2 * WAButtonWidth - WAButtonGap,
                   WABottomMargin, WAButtonWidth, WAButtonHeight)] autorelease];
    NSInteger answer;
    NSString *result = nil;

    [panel setTitle:LZString(@"Add to Dock")];
    [iv setImage:icon];
    [iv setImageScaling:NSImageScaleProportionallyUpOrDown];
    [label setFrameOrigin:NSMakePoint(WATextLeft, height - WAMargin - NSHeight([label frame]))];
    [site setFrameOrigin:NSMakePoint(WATextLeft, NSMinY([label frame]) - WALabelGap
                                                 - NSHeight([site frame]))];
    [field setStringValue:name];
    [add setTitle:LZString(@"Add")];
    [add setKeyEquivalent:@"\r"];
    [add setTarget:NSApp]; [add setAction:@selector(stopModal)];
    [add setTag:NSModalResponseOK];
    [cancel setTitle:LZString(@"Cancel")];
    [cancel setKeyEquivalent:@"\033"];
    [cancel setTarget:NSApp]; [cancel setAction:@selector(abortModal)];
    [cv addSubview:iv]; [cv addSubview:label]; [cv addSubview:site];
    [cv addSubview:field]; [cv addSubview:add]; [cv addSubview:cancel];
    [panel center];
    [panel makeFirstResponder:field];
    answer = [NSApp runModalForWindow:panel];
    if (answer == NSModalResponseStop || answer == NSModalResponseOK) {
        result = [[field stringValue] stringByTrimmingCharactersInSet:
                     [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (![result length])
            result = nil;
    }
    [panel orderOut:nil];
    [panel release];
    return result;
}

/* The rest of Add to Dock, a run-loop turn after the icon script has
   answered: the panel is modal, and starting a modal loop inside WebKit's
   callback would run WebKit's events from within its own callback. */
@interface WAAddToDockJob : NSObject
{
@public
    NSString *url, *title, *pageInfo;
}
- (void)finish;
@end

@implementation WAAddToDockJob
- (void)dealloc
{
    [url release]; [title release]; [pageInfo release];
    [super dealloc];
}

- (void)finish
{
    NSDictionary *info = nil, *manifest = nil;
    NSMutableArray *icons = [NSMutableArray array];
    NSString *name = nil, *why = nil, *path = nil, *manifestURL;
    NSImage *icon;
    id v;

    NS_DURING
        info = [NSJSONSerialization JSONObjectWithData:
                   [pageInfo dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
    NS_HANDLER
        info = nil;
    NS_ENDHANDLER
    if (![info isKindOfClass:[NSDictionary class]])
        info = nil;
    /* The web app manifest names the app and has its best icons, as when
       a site is installed on a phone. */
    manifestURL = [info objectForKey:@"manifest"];
    if ([manifestURL isKindOfClass:[NSString class]] && [manifestURL length]) {
        NSData *d = WAFetchData(manifestURL);
        NS_DURING
            manifest = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL] : nil;
        NS_HANDLER
            manifest = nil;
        NS_ENDHANDLER
        if (![manifest isKindOfClass:[NSDictionary class]])
            manifest = nil;
    }
    name = WAShortName([manifest objectForKey:@"short_name"]);
    if (!name)
        name = WAShortName([manifest objectForKey:@"name"]);
    v = [info objectForKey:@"names"];
    if (!name && [v isKindOfClass:[NSArray class]])
        for (id n in v)
            if ((name = WAShortName(n)))
                break;
    if (!name)
        name = WADefaultName(title, url);

    /* Icons: the manifest's largest first, then the page's, then
       /favicon.ico; SVG is left out, as NSImage can't draw it. */
    v = [manifest objectForKey:@"icons"];
    if ([v isKindOfClass:[NSArray class]]) {
        NSMutableArray *sized = [NSMutableArray array];
        for (NSDictionary *ic in v) {
            NSString *src, *sizes, *type;
            NSURL *u;
            if (![ic isKindOfClass:[NSDictionary class]])
                continue;
            src = [ic objectForKey:@"src"];
            sizes = [ic objectForKey:@"sizes"];
            type = [ic objectForKey:@"type"];
            if (![src isKindOfClass:[NSString class]]
                || ([type isKindOfClass:[NSString class]] && [type rangeOfString:@"svg"].location != NSNotFound)
                || [[[src pathExtension] lowercaseString] isEqualToString:@"svg"])
                continue;
            u = [NSURL URLWithString:src relativeToURL:[NSURL URLWithString:manifestURL]];
            if (!u)
                continue;
            [sized addObject:[NSArray arrayWithObjects:
                [NSNumber numberWithInt:[sizes isKindOfClass:[NSString class]] ? [sizes intValue] : 0],
                [u absoluteString], nil]];
        }
        [sized sortUsingFunction:WALargestFirst context:NULL];
        for (NSArray *e in sized)
            [icons addObject:[e objectAtIndex:1]];
    }
    v = [info objectForKey:@"icons"];
    if ([v isKindOfClass:[NSArray class]])
        for (id u in v)
            if ([u isKindOfClass:[NSString class]] && ![icons containsObject:u])
                [icons addObject:u];
    v = [info objectForKey:@"favicon"];
    if ([v isKindOfClass:[NSString class]] && ![icons containsObject:v])
        [icons addObject:v];
    if ([icons count] == 0)
        [icons addObject:[[NSURL URLWithString:@"/favicon.ico"
                               relativeToURL:[NSURL URLWithString:url]] absoluteString]];

    icon = WAFetchIcon(icons);
    if (!icon)
        icon = [NSApp applicationIconImage];
    name = WAAskName(WAPlainSpaces(name), icon, url);
    if (!name)
        return;
    name = WAPlainSpaces(name);
    NS_DURING
        path = WAMakeBundle(name, url, icon, &why);
    NS_HANDLER
        path = nil;
        why = [NSString stringWithFormat:@"%@", [localException reason]];
    NS_ENDHANDLER
    if (!path) {
        NSRunAlertPanel(LZString(@"Add to Dock"), @"%@", @"OK", nil, nil,
                        why ?: LZString(@"The web app couldn't be made."));
        return;
    }
    [[NSDistributedNotificationCenter defaultCenter]
        postNotificationName:WADockKeepNotification
                      object:nil
                    userInfo:[NSDictionary dictionaryWithObject:
                                 [NSArray arrayWithObject:path] forKey:@"paths"]
          deliverImmediately:YES];
    NSLog(@"web app %@ made for %@", path, url);
}
@end

void WAAddToDock(WebView *view, NSString *title, NSWindow *parent)
{
    NSString *pageURL = [view mainFrameURL];
    WAAddToDockJob *job;

    (void)parent;
    if (![pageURL hasPrefix:@"http"]) {
        NSRunAlertPanel(LZString(@"Add to Dock"),
                                 LZString(@"Only a website (http or https) can be added to the Dock."),
                                 @"OK", nil, nil);
        return;
    }
    job = [[WAAddToDockJob alloc] init];
    job->url = [pageURL copy];
    job->title = [(title ?: @"") copy];
    [view evaluateJavaScript:WAPageScript completionHandler:^(NSString *result, NSError *error) {
        job->pageInfo = [(error ? @"" : (result ?: @"")) copy];
        [job performSelector:@selector(finish) withObject:nil afterDelay:0];
        [job release];
    }];
}
