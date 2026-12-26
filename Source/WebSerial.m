/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "WebSerial.h"
#import "PageBridge.h"
#import "SiteData.h"

#include "WakeQueue.h"
#include "WebSerialAccess.h"
#include "WebSerialPorts.h"
#import "Localized.h"

#include <errno.h>
#include <grp.h>
#include <math.h>
#include <pwd.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>

/* site -> array of {key, name}: the ports a site may use. */
static NSString *const kGrantsKey = @"SerialPortGrants";

#define MAX_PORTS 64
/* As for Web MIDI (WebMIDI.m): a poll left waiting is answered empty after
 * kPollTimeout, and a frame that has not polled for kSessionTimeout is
 * taken to be gone. */
static const NSTimeInterval kPollTimeout = 25.0;
static const NSTimeInterval kSessionTimeout = 15.0;

static NSString *const kLost = @"The device has been lost.";

/* What the ports' threads report, each with its open port's token. */
static WQQueue *serialQueue;

static void sink(void *context, WSEvent event, const uint8_t *bytes, size_t length)
{
    WQPush(serialQueue, (uint32_t)(uintptr_t)context, (uint32_t)event, bytes, length);
}

/* ---- grants ---- */

static NSArray *grantsOfSite(NSString *site)
{
    NSArray *grants = [[[NSUserDefaults standardUserDefaults] dictionaryForKey:kGrantsKey]
                          objectForKey:site];

    return [grants isKindOfClass:[NSArray class]] ? grants : [NSArray array];
}

static BOOL isGranted(NSString *site, NSString *key)
{
    return [[grantsOfSite(site) valueForKey:@"key"] containsObject:key];
}

static void setGrantsOfSite(NSString *site, NSArray *grants)
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *all = [[[defaults dictionaryForKey:kGrantsKey] mutableCopy] autorelease];

    if (!all) {
        all = [NSMutableDictionary dictionary];
    }
    if ([grants count]) {
        [all setObject:grants forKey:site];
    } else {
        [all removeObjectForKey:site];
    }
    [defaults setObject:all forKey:kGrantsKey];
}

static void grant(NSString *site, NSDictionary *port)
{
    NSMutableArray *grants = [[grantsOfSite(site) mutableCopy] autorelease];

    if (isGranted(site, [port objectForKey:@"key"])) {
        return;
    }
    [grants addObject:[NSDictionary dictionaryWithObjectsAndKeys:[port objectForKey:@"key"], @"key",
                                    [port objectForKey:@"name"], @"name", nil]];
    setGrantsOfSite(site, grants);
}

NSArray *WSGrantedPorts(NSString *site)
{
    return grantsOfSite(site);
}

/* ---- the objects ---- */

@class WSPage;
@class WSSession;

/* A port a frame has open. */
@interface WSOpenPort : NSObject
{
@public
    WSPort *port;
    uint32_t token;
    NSString *portId;
    WSSession *session;             /* unretained: it owns this */
    id<WebScriptMessageReply> writeReply, drainReply;
}
- (void)closeWithError:(NSString *)error;
@end

@interface WSSession : NSObject
{
@public
    NSString *identifier;
    NSString *site;
    WSPage *page;                   /* unretained: it owns this */
    id<WebScriptMessageReply> poll;
    NSDate *pollSince, *lastSeen;
    NSMutableArray *events;
    NSMutableDictionary *open;      /* port id -> WSOpenPort */
    NSMutableSet *present;          /* ids of the granted ports the page knows are there */
    BOOL opening;                   /* asking the user or sudo to open a port */
}
- (void)post:(NSDictionary *)event;
- (void)flush;
- (void)closeAll;
@end

@interface WSPage : NSObject <WebScriptMessageHandler>
{
@public
    WebView *view;                  /* unretained: it owns this, through its controller */
    NSMutableDictionary *sessions;  /* identifier -> WSSession */
    BOOL choosing;                  /* one chooser at a time */
}
- (id)initWithView:(WebView *)aView;
- (void)dropSession:(WSSession *)session;
- (NSArray *)pageInfos:(NSArray *)list;
@end

@interface WSHub : NSObject <RunLoopEvents>
{
    NSArray *ports;                 /* NSDictionary: id, key, path, name, usbVendorId, usbProductId */
    NSMutableDictionary *idsByKey;  /* key -> id, the same for the process's life */
    NSString *failure;
    NSMutableArray *pages;          /* NSValue of unretained WSPage */
    NSMutableDictionary *opens;     /* NSNumber token -> WSOpenPort */
    uint32_t nextToken;
    NSTimer *timer;
}
+ (WSHub *)sharedHub;
- (void)addPage:(WSPage *)page;
- (void)removePage:(WSPage *)page;
- (NSArray *)sessions;
/* Lists the ports again and tells sessions what came and went; nil, or why
 * the ports cannot be listed. */
- (NSString *)refresh;
/* The ports there at the last refresh. */
- (NSArray *)ports;
- (NSDictionary *)portWithId:(NSString *)identifier;
- (NSArray *)portsOfSite:(NSString *)site;
- (WSOpenPort *)openerOf:(NSString *)portId;
- (uint32_t)newToken;
- (void)adopt:(WSOpenPort *)o;
- (void)forget:(WSOpenPort *)o;
- (void)sessionsChanged;
- (void)revokeKey:(NSString *)key ofSite:(NSString *)site;
@end

/* What the page learns of a port: SerialPortInfo plus its id. */
static NSDictionary *pageInfo(NSDictionary *port)
{
    NSMutableDictionary *info = [NSMutableDictionary dictionaryWithObject:[port objectForKey:@"id"]
                                                                   forKey:@"id"];

    if ([port objectForKey:@"usbVendorId"]) {
        [info setObject:[port objectForKey:@"usbVendorId"] forKey:@"usbVendorId"];
        [info setObject:[port objectForKey:@"usbProductId"] forKey:@"usbProductId"];
    }
    return info;
}

@implementation WSOpenPort

- (void)closeWithError:(NSString *)error
{
    if (port) {
        WSPortClose(port);
        port = NULL;
    }
    [writeReply replyWithErrorMessage:error];
    DESTROY(writeReply);
    [drainReply replyWithErrorMessage:error];
    DESTROY(drainReply);
}

- (void)dealloc
{
    [self closeWithError:PBErrorString(@"InvalidStateError", @"The port is closed.")];
    [portId release];
    [super dealloc];
}

@end

@implementation WSHub

+ (WSHub *)sharedHub
{
    static WSHub *hub;

    if (!hub) {
        hub = [[WSHub alloc] init];
    }
    return hub;
}

- (id)init
{
    NSEnumerator *e;
    NSString *mode;
    char error[128] = "";

    if (!(self = [super init])) {
        return nil;
    }
    pages = [[NSMutableArray alloc] init];
    idsByKey = [[NSMutableDictionary alloc] init];
    opens = [[NSMutableDictionary alloc] init];
    ports = [[NSArray alloc] init];
    serialQueue = WQCreate(error, sizeof error);
    if (!serialQueue) {
        [NSException raise:NSInternalInconsistencyException format:@"Web Serial: %s", error];
    }
    e = [PBRunLoopModes() objectEnumerator];
    while ((mode = [e nextObject])) {
        [[NSRunLoop currentRunLoop] addEvent:(void *)(intptr_t)WQDescriptor(serialQueue)
                                        type:ET_RDESC watcher:self forMode:mode];
    }
    return self;
}

- (void)addPage:(WSPage *)page
{
    [pages addObject:[NSValue valueWithNonretainedObject:page]];
}

- (void)removePage:(WSPage *)page
{
    [pages removeObject:[NSValue valueWithNonretainedObject:page]];
    [self sessionsChanged];
}

- (NSArray *)sessions
{
    NSMutableArray *all = [NSMutableArray array];
    NSEnumerator *e = [pages objectEnumerator];
    NSValue *v;

    while ((v = [e nextObject])) {
        [all addObjectsFromArray:[((WSPage *)[v nonretainedObjectValue])->sessions allValues]];
    }
    return all;
}

- (NSArray *)ports
{
    return ports;
}

- (NSDictionary *)portWithId:(NSString *)identifier
{
    NSEnumerator *e = [ports objectEnumerator];
    NSDictionary *p;

    while ((p = [e nextObject])) {
        if ([[p objectForKey:@"id"] isEqual:identifier]) {
            return p;
        }
    }
    return nil;
}

/* The ports there now that site may use. */
- (NSArray *)portsOfSite:(NSString *)site
{
    NSArray *keys = [grantsOfSite(site) valueForKey:@"key"];
    NSMutableArray *granted = [NSMutableArray array];
    NSEnumerator *e = [ports objectEnumerator];
    NSDictionary *p;

    while ((p = [e nextObject])) {
        if ([keys containsObject:[p objectForKey:@"key"]]) {
            [granted addObject:p];
        }
    }
    return granted;
}

- (NSString *)refresh
{
    WSPortInfo list[MAX_PORTS];
    char error[256] = "";
    int n = WSListPorts(list, MAX_PORTS, error, sizeof error), i;
    NSMutableArray *found;
    NSEnumerator *e;
    WSSession *s;

    if (n < 0) {
        NSString *why = [NSString stringWithUTF8String:error];
        if (![why isEqualToString:failure]) {
            NSLog(@"Web Serial: cannot list the serial ports: %@", why);
        }
        ASSIGN(failure, why);
        return failure;
    }
    DESTROY(failure);
    found = [NSMutableArray array];
    for (i = 0; i < n && i < MAX_PORTS; i++) {
        NSString *key = [NSString stringWithUTF8String:list[i].key];
        NSString *identifier = [idsByKey objectForKey:key];
        NSMutableDictionary *p;
        if (!identifier) {
            identifier = [NSString stringWithFormat:@"serial-%lu",
                                   (unsigned long)[idsByKey count] + 1];
            [idsByKey setObject:identifier forKey:key];
        }
        p = [NSMutableDictionary dictionaryWithObjectsAndKeys:identifier, @"id", key, @"key",
                                 [NSString stringWithUTF8String:list[i].path], @"path",
                                 [NSString stringWithUTF8String:list[i].name], @"name", nil];
        if (list[i].usbVendorId >= 0) {
            [p setObject:[NSNumber numberWithInt:list[i].usbVendorId] forKey:@"usbVendorId"];
            [p setObject:[NSNumber numberWithInt:list[i].usbProductId] forKey:@"usbProductId"];
        }
        [found addObject:p];
    }
    if ([found isEqual:ports]) {
        return nil;
    }
    ASSIGN(ports, found);
    /* connect and disconnect, for each frame, of the ports its site may use. */
    e = [[self sessions] objectEnumerator];
    while ((s = [e nextObject])) {
        NSArray *now = [self portsOfSite:s->site];
        NSSet *nowIds = [NSSet setWithArray:[now valueForKey:@"id"]];
        NSEnumerator *k = [now objectEnumerator];
        NSDictionary *p;
        NSString *identifier;
        while ((p = [k nextObject])) {
            if (![s->present containsObject:[p objectForKey:@"id"]]) {
                [s post:[NSDictionary dictionaryWithObjectsAndKeys:@"connect", @"event",
                                      pageInfo(p), @"port", nil]];
            }
        }
        k = [[s->present allObjects] objectEnumerator];
        while ((identifier = [k nextObject])) {
            if (![nowIds containsObject:identifier]) {
                [s post:[NSDictionary dictionaryWithObjectsAndKeys:@"disconnect", @"event",
                                      identifier, @"port", nil]];
            }
        }
        [s->present setSet:nowIds];
    }
    return nil;
}

- (WSOpenPort *)openerOf:(NSString *)portId
{
    NSEnumerator *e = [opens objectEnumerator];
    WSOpenPort *o;

    while ((o = [e nextObject])) {
        if ([o->portId isEqual:portId]) {
            return o;
        }
    }
    return nil;
}

- (void)adopt:(WSOpenPort *)o
{
    [opens setObject:o forKey:[NSNumber numberWithUnsignedInt:o->token]];
}

- (void)forget:(WSOpenPort *)o
{
    [opens removeObjectForKey:[NSNumber numberWithUnsignedInt:o->token]];
}

- (uint32_t)newToken
{
    return ++nextToken;
}

- (void)revokeKey:(NSString *)key ofSite:(NSString *)site
{
    NSString *identifier = [idsByKey objectForKey:key];
    NSEnumerator *e = [[self sessions] objectEnumerator];
    WSSession *s;

    if (!identifier) {
        return;
    }
    while ((s = [e nextObject])) {
        WSOpenPort *o;
        if (![s->site isEqualToString:site]) {
            continue;
        }
        o = [s->open objectForKey:identifier];
        if (o) {
            [o closeWithError:PBErrorString(@"NetworkError", kLost)];
            [self forget:o];
            [s->open removeObjectForKey:identifier];
        }
        [s->present removeObject:identifier];
        [s post:[NSDictionary dictionaryWithObjectsAndKeys:@"forgotten", @"event",
                              identifier, @"port", nil]];
    }
}

/* The timer runs while a page uses Web Serial: it notices ports coming and
 * going (polling: no system here announces them to an unprivileged
 * process) and pages that went without saying so. */
- (void)tick:(NSTimer *)t
{
    NSDate *now = [NSDate date];
    NSEnumerator *e = [[self sessions] objectEnumerator];
    WSSession *s;

    (void)t;
    while ((s = [e nextObject])) {
        if (s->poll && [now timeIntervalSinceDate:s->pollSince] > kPollTimeout) {
            [s->poll replyWithObject:[NSArray array]];
            DESTROY(s->poll);
            ASSIGN(s->lastSeen, now);
        } else if (!s->poll && !s->opening && !s->page->choosing
                   && [now timeIntervalSinceDate:s->lastSeen] > kSessionTimeout) {
            [s->page dropSession:s];
        }
    }
    [self refresh];
}

- (void)sessionsChanged
{
    NSUInteger count = [[self sessions] count];

    if (count && !timer) {
        NSEnumerator *m = [PBRunLoopModes() objectEnumerator];
        NSString *mode;
        timer = [[NSTimer timerWithTimeInterval:1.0 target:self selector:@selector(tick:)
                                       userInfo:nil repeats:YES] retain];
        while ((mode = [m nextObject])) {
            [[NSRunLoop currentRunLoop] addTimer:timer forMode:mode];
        }
    } else if (!count && timer) {
        [timer invalidate];
        DESTROY(timer);
    }
}

/* What the ports' threads reported, to the frames that have them open. */
- (void)receivedEvent:(void *)data type:(RunLoopEventType)type extra:(void *)extra
              forMode:(NSString *)mode
{
    uint8_t *bytes;
    size_t length, at = 0, n;
    uint32_t token, kind;
    const uint8_t *m;
    int overflowed;
    NSMutableSet *touched = [NSMutableSet set];

    (void)data;
    (void)type;
    (void)extra;
    (void)mode;
    bytes = WQTake(serialQueue, &length, &overflowed);
    if (overflowed) {
        NSLog(@"Web Serial: a port sent faster than Browser could take it; some was dropped");
    }
    while (WQNext(bytes, length, &at, &token, &kind, &m, &n)) {
        WSOpenPort *o = [opens objectForKey:[NSNumber numberWithUnsignedInt:token]];
        WSSession *s;
        if (!o) {
            continue;   /* closed since */
        }
        s = o->session;
        switch ((WSEvent)kind) {
        case WSEventData:
            [s->events addObject:[NSDictionary dictionaryWithObjectsAndKeys:@"data", @"event",
                o->portId, @"port",
                [[NSData dataWithBytes:m length:n] base64EncodedStringWithOptions:0], @"data", nil]];
            [touched addObject:s];
            break;
        case WSEventWritten:
            [o->writeReply replyWithObject:[NSNumber numberWithBool:YES]];
            DESTROY(o->writeReply);
            break;
        case WSEventDrained:
            [o->drainReply replyWithObject:[NSNumber numberWithBool:YES]];
            DESTROY(o->drainReply);
            break;
        case WSEventFailed: {
            NSString *why = [[[NSString alloc] initWithBytes:m length:n
                                                    encoding:NSUTF8StringEncoding] autorelease];
            [o retain];
            [o closeWithError:PBErrorString(@"NetworkError", why)];
            [self forget:o];
            [s->open removeObjectForKey:o->portId];
            [s->events addObject:[NSDictionary dictionaryWithObjectsAndKeys:@"lost", @"event",
                                               o->portId, @"port", why, @"message", nil]];
            [touched addObject:s];
            [o release];
            break;
        }
        }
    }
    free(bytes);
    [touched makeObjectsPerformSelector:@selector(flush)];
}

@end

@implementation WSSession

- (void)closeAll
{
    NSEnumerator *e = [open objectEnumerator];
    WSOpenPort *o;

    while ((o = [e nextObject])) {
        [o closeWithError:PBErrorString(@"InvalidStateError", @"The port is closed.")];
        [[WSHub sharedHub] forget:o];
    }
    [open removeAllObjects];
}

- (void)dealloc
{
    [self closeAll];
    if (poll) {
        [poll replyWithErrorMessage:PBErrorString(@"InvalidStateError", @"Web Serial has ended")];
    }
    [(id)poll release];
    [identifier release];
    [site release];
    [pollSince release];
    [lastSeen release];
    [events release];
    [open release];
    [present release];
    [super dealloc];
}

- (void)post:(NSDictionary *)event
{
    [events addObject:event];
    [self flush];
}

- (void)flush
{
    if (poll && [events count]) {
        [poll replyWithObject:[[events copy] autorelease]];
        [events removeAllObjects];
        DESTROY(poll);
        ASSIGN(lastSeen, [NSDate date]);
    }
}

@end

void WSForgetPort(NSString *site, NSString *key)
{
    NSMutableArray *grants = [NSMutableArray array];
    NSEnumerator *e = [grantsOfSite(site) objectEnumerator];
    NSDictionary *g;

    while ((g = [e nextObject])) {
        if (![[g objectForKey:@"key"] isEqual:key]) {
            [grants addObject:g];
        }
    }
    setGrantsOfSite(site, grants);
    [[WSHub sharedHub] revokeKey:key ofSite:site];
}

/* ---- opening a port the user may not open ---- */

static int isExecutable(const char *path)
{
    return access(path, X_OK) == 0;
}

/* The words of a command, for NSTask. */
static NSArray *words(const WSCommand *command)
{
    NSMutableArray *a = [NSMutableArray array];
    int i;

    for (i = 0; command->argv[i] != NULL; i++) {
        [a addObject:[NSString stringWithUTF8String:command->argv[i]]];
    }
    return a;
}

/* Runs argv, a fixed list of words and no shell, with stdinFd (or nothing)
 * as its standard input; done(nil) once it exited with 0, else done(what
 * it said). */
static void runCommand(NSArray *argv, int stdinFd, void (^done)(NSString *failure))
{
    NSTask *task = [[[NSTask alloc] init] autorelease];
    NSPipe *errors = [NSPipe pipe];
    void (^finished)(NSString *) = [[done copy] autorelease];
    __block id observer = nil;

    [task setLaunchPath:[argv objectAtIndex:0]];
    [task setArguments:[argv subarrayWithRange:NSMakeRange(1, [argv count] - 1)]];
    [task setStandardError:errors];
    [task setStandardInput:stdinFd >= 0
        ? (id)[[[NSFileHandle alloc] initWithFileDescriptor:stdinFd closeOnDealloc:NO] autorelease]
        : (id)[NSFileHandle fileHandleWithNullDevice]];
    observer = [[NSNotificationCenter defaultCenter]
        addObserverForName:NSTaskDidTerminateNotification object:task queue:nil
                usingBlock:^(NSNotification *note) {
        NSString *said;
        (void)note;
        /* Removing the observer releases this block and what it holds. */
        [[observer retain] autorelease];
        [[NSNotificationCenter defaultCenter] removeObserver:observer];
        if ([task terminationStatus] == 0) {
            finished(nil);
            return;
        }
        said = [[[NSString alloc] initWithData:[[errors fileHandleForReading] readDataToEndOfFile]
                                      encoding:NSUTF8StringEncoding] autorelease];
        said = [said stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        finished([said length] ? said
                 : [NSString stringWithFormat:@"%@ exited with status %d", [argv objectAtIndex:0],
                                              [task terminationStatus]]);
    }];
    NS_DURING
        [task launch];
    NS_HANDLER
        [[NSNotificationCenter defaultCenter] removeObserver:observer];
        finished([NSString stringWithFormat:@"cannot run %@: %@", [argv objectAtIndex:0],
                                            [localException reason]]);
    NS_ENDHANDLER
}

/* Opens path as root through SerialPortOpener under sudo -A, then, with
 * addToGroup, adds the user to group (WSAccessCommands decides the
 * commands and their order). done(fd, nil) or done(-1, why); groupFailed
 * gets why adding to the group failed, if it did. */
static void openWithSudo(NSString *path, NSString *group, BOOL addToGroup,
                         void (^done)(int fd, NSString *failure),
                         void (^groupFailed)(NSString *failure))
{
    NSString *helper = [[NSBundle mainBundle] pathForResource:@"SerialPortOpener" ofType:nil];
    struct passwd *pw = getpwuid(getuid());
    const char *askpass = getenv("SUDO_ASKPASS");
    WSCommand commands[WS_MAX_COMMANDS];
    char error[256] = "";
    int n, sv[2], ours, theirs;
    NSArray *openCommand, *groupCommand;
    void (^opened)(int, NSString *) = [[done copy] autorelease];
    void (^groupProblem)(NSString *) = [[groupFailed copy] autorelease];

    if (!helper) {
        opened(-1, @"SerialPortOpener is missing from Browser's resources");
        return;
    }
    if (!pw) {
        opened(-1, @"Browser cannot tell who you are");
        return;
    }
    /* Without it sudo -A cannot ask for the password at all. */
    if (askpass == NULL || !isExecutable(askpass)) {
        opened(-1, @"sudo cannot ask for your password: SUDO_ASKPASS names no program");
        return;
    }
    n = WSAccessCommands(WSSystemName(), [helper fileSystemRepresentation],
                         [path fileSystemRepresentation], pw->pw_name, [group UTF8String],
                         addToGroup, isExecutable, commands, error, sizeof error);
    if (n < 0) {
        opened(-1, [NSString stringWithUTF8String:error]);
        return;
    }
    openCommand = words(&commands[0]);
    groupCommand = n == 2 ? words(&commands[1]) : nil;
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, sv) != 0) {
        opened(-1, [NSString stringWithFormat:@"no socket: %s", strerror(errno)]);
        return;
    }
    ours = sv[0];
    theirs = sv[1];
    runCommand(openCommand, theirs, ^(NSString *failure) {
        int fd = -1;
        char why[256] = "";
        close(theirs);
        if (!failure) {
            fd = WSReceiveDescriptor(ours, why, sizeof why);
            if (fd < 0) {
                failure = [NSString stringWithUTF8String:why];
            }
        }
        close(ours);
        opened(fd, failure);
        if (fd >= 0 && groupCommand) {
            runCommand(groupCommand, -1, ^(NSString *groupFailure) {
                if (groupFailure) {
                    NSLog(@"Web Serial: %@ failed: %@",
                          [groupCommand componentsJoinedByString:@" "], groupFailure);
                    groupProblem(groupFailure);
                }
            });
        }
    });
}

/* The group of the node at path, which may open it. */
static NSString *groupOfNode(NSString *path)
{
    struct stat st;
    struct group *g;

    if (stat([path fileSystemRepresentation], &st) != 0 || !(g = getgrgid(st.st_gid))) {
        return nil;
    }
    return [NSString stringWithUTF8String:g->gr_name];
}

/* ---- a page's calls ---- */

@implementation WSPage

- (id)initWithView:(WebView *)aView
{
    if ((self = [super init])) {
        view = aView;
        sessions = [[NSMutableDictionary alloc] init];
        [[WSHub sharedHub] addPage:self];
    }
    return self;
}

- (void)dealloc
{
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [sessions release];
    [[WSHub sharedHub] removePage:self];
    [super dealloc];
}

- (void)dropSession:(WSSession *)session
{
    [[session retain] autorelease];
    [session closeAll];
    [sessions removeObjectForKey:session->identifier];
    [[WSHub sharedHub] sessionsChanged];
}

/* SerialPortFilter: usbVendorId, optionally usbProductId; a filter for
 * Bluetooth services matches none of the ports here. nil, or the error. */
static NSString *checkFilters(id filters)
{
    NSEnumerator *e;
    id f;

    if (!filters || filters == [NSNull null]) {
        return nil;
    }
    if (![filters isKindOfClass:[NSArray class]]) {
        return PBErrorString(@"TypeError", @"filters must be a sequence");
    }
    e = [filters objectEnumerator];
    while ((f = [e nextObject])) {
        id vendor, product;
        if (![f isKindOfClass:[NSDictionary class]]) {
            return PBErrorString(@"TypeError", @"a filter must be a dictionary");
        }
        vendor = [f objectForKey:@"usbVendorId"];
        product = [f objectForKey:@"usbProductId"];
        if (product && !vendor) {
            return PBErrorString(@"TypeError", @"A filter containing a usbProductId must also "
                                               @"specify a usbVendorId.");
        }
        if (!vendor && ![f objectForKey:@"bluetoothServiceClassId"]) {
            return PBErrorString(@"TypeError", @"A filter must provide a property to filter by.");
        }
        if ((vendor && (![vendor isKindOfClass:[NSNumber class]] || [vendor intValue] < 0
                        || [vendor intValue] > 0xffff))
            || (product && (![product isKindOfClass:[NSNumber class]] || [product intValue] < 0
                            || [product intValue] > 0xffff))) {
            return PBErrorString(@"TypeError", @"USB ids are unsigned short numbers");
        }
    }
    return nil;
}

static BOOL matches(NSDictionary *port, NSArray *filters)
{
    NSEnumerator *e;
    NSDictionary *f;

    if (![filters isKindOfClass:[NSArray class]] || ![filters count]) {
        return YES;
    }
    e = [filters objectEnumerator];
    while ((f = [e nextObject])) {
        id vendor = [f objectForKey:@"usbVendorId"], product = [f objectForKey:@"usbProductId"];
        if (vendor && [vendor isEqual:[port objectForKey:@"usbVendorId"]]
            && (!product || [product isEqual:[port objectForKey:@"usbProductId"]])) {
            return YES;
        }
    }
    return NO;
}

- (void)requestPort:(NSDictionary *)body session:(WSSession *)s
              reply:(id<WebScriptMessageReply>)reply
{
    WSHub *hub = [WSHub sharedHub];
    id delegate = [view uiDelegate];
    NSArray *filters = [body objectForKey:@"filters"];
    NSString *problem = checkFilters(filters);
    NSMutableArray *candidates = [NSMutableArray array];
    NSEnumerator *e;
    NSDictionary *p;

    if (problem) {
        [reply replyWithErrorMessage:problem];
        return;
    }
    if (![[body objectForKey:@"activation"] boolValue]) {
        [reply replyWithErrorMessage:PBErrorString(@"SecurityError",
            @"Must be handling a user gesture to show a permission request.")];
        return;
    }
    if (choosing) {
        [reply replyWithErrorMessage:PBErrorString(@"InvalidStateError",
                                                   @"A port chooser is already open.")];
        return;
    }
    problem = [hub refresh];
    if (problem) {
        [reply replyWithErrorMessage:PBErrorString(@"NotFoundError", problem)];
        return;
    }
    e = [[hub ports] objectEnumerator];
    while ((p = [e nextObject])) {
        if (matches(p, filters)) {
            [candidates addObject:p];
        }
    }
    if (![delegate respondsToSelector:@selector(webView:chooseSerialPortForSite:fromPorts:answer:)]) {
        [reply replyWithErrorMessage:PBErrorString(@"NotFoundError", @"No port selected by the user.")];
        return;
    }
    choosing = YES;
    [(id)reply retain];
    [s retain];
    [delegate webView:view chooseSerialPortForSite:s->site fromPorts:candidates
               answer:^(NSDictionary *port) {
        choosing = NO;
        ASSIGN(s->lastSeen, [NSDate date]);
        if (!port) {
            [reply replyWithErrorMessage:PBErrorString(@"NotFoundError",
                                                       @"No port selected by the user.")];
        } else {
            grant(s->site, port);
            [s->present addObject:[port objectForKey:@"id"]];
            [reply replyWithObject:pageInfo(port)];
        }
        [(id)reply release];
        [s release];
    }];
}

/* The port the call names, if the frame's site may use it and it is
 * there; else nil and the call is answered. */
- (NSDictionary *)portOf:(NSDictionary *)body session:(WSSession *)s
                   reply:(id<WebScriptMessageReply>)reply
{
    NSDictionary *port = [[WSHub sharedHub] portWithId:[body objectForKey:@"port"]];

    if (!port) {
        [reply replyWithErrorMessage:PBErrorString(@"NetworkError", kLost)];
        return nil;
    }
    if (!isGranted(s->site, [port objectForKey:@"key"])) {
        [reply replyWithErrorMessage:PBErrorString(@"SecurityError",
                                                   @"This site may not use the port.")];
        return nil;
    }
    return port;
}

- (WSOpenPort *)openPortOf:(NSDictionary *)body session:(WSSession *)s
                     reply:(id<WebScriptMessageReply>)reply
{
    WSOpenPort *o = [s->open objectForKey:[body objectForKey:@"port"]];

    if (!o) {
        [reply replyWithErrorMessage:PBErrorString(@"InvalidStateError", @"The port is closed.")];
    }
    return o;
}

static double number(NSDictionary *d, NSString *key, double absent)
{
    id n = [d objectForKey:key];

    if (!n) {
        return absent;
    }
    /* NaN fails every check in WSMakeOptions. */
    return [n isKindOfClass:[NSNumber class]] ? [n doubleValue] : NAN;
}

static const char *string(NSDictionary *d, NSString *key)
{
    id s = [d objectForKey:key];

    return [s isKindOfClass:[NSString class]] ? [s UTF8String] : (s ? "" : NULL);
}

/* Hands an opened port to the frame. */
- (void)adoptPort:(WSPort *)port token:(uint32_t)token portId:(NSString *)portId
          session:(WSSession *)s reply:(id<WebScriptMessageReply>)reply
{
    WSOpenPort *o = [[[WSOpenPort alloc] init] autorelease];

    o->port = port;
    o->token = token;
    o->portId = [portId copy];
    o->session = s;
    [s->open setObject:o forKey:portId];
    [[WSHub sharedHub] adopt:o];
    [reply replyWithObject:[NSNumber numberWithBool:YES]];
}

- (void)open:(NSDictionary *)body session:(WSSession *)s reply:(id<WebScriptMessageReply>)reply
{
    WSHub *hub = [WSHub sharedHub];
    NSDictionary *port = [self portOf:body session:s reply:reply];
    NSDictionary *given = [body objectForKey:@"options"];
    NSString *portId = [body objectForKey:@"port"];
    WSOptions options;
    WSPort *opened;
    uint32_t token;
    char error[256] = "";
    int errnum;
    NSString *path, *group;
    id delegate = [view uiDelegate];

    if (!port) {
        return;
    }
    if (![given isKindOfClass:[NSDictionary class]]) {
        [reply replyWithErrorMessage:PBErrorString(@"TypeError", @"open needs SerialOptions")];
        return;
    }
    if (WSMakeOptions(number(given, @"baudRate", 0), number(given, @"dataBits", 8),
                      number(given, @"stopBits", 1), string(given, @"parity"),
                      number(given, @"bufferSize", 255), string(given, @"flowControl"),
                      &options, error, sizeof error) != 0) {
        [reply replyWithErrorMessage:PBErrorString(@"TypeError", [NSString stringWithUTF8String:error])];
        return;
    }
    if ([s->open objectForKey:portId] || s->opening) {
        [reply replyWithErrorMessage:PBErrorString(@"InvalidStateError", @"The port is already open.")];
        return;
    }
    if ([hub openerOf:portId]) {
        [reply replyWithErrorMessage:PBErrorString(@"NetworkError",
                                                   @"The port is in use by another page.")];
        return;
    }
    path = [port objectForKey:@"path"];
    token = [hub newToken];
    opened = WSPortOpen([path fileSystemRepresentation], &options, sink, (void *)(uintptr_t)token,
                        &errnum, error, sizeof error);
    if (opened) {
        [self adoptPort:opened token:token portId:portId session:s reply:reply];
        return;
    }
    if (errnum != EACCES) {
        NSLog(@"Web Serial: %s", error);
        [reply replyWithErrorMessage:PBErrorString(@"NetworkError", [NSString stringWithUTF8String:error])];
        return;
    }

    /* The user's account may not open the node: ask whether to, with the
     * password. */
    group = groupOfNode(path);
    if (!group || ![delegate respondsToSelector:@selector(webView:askToOpenSerialPort:group:answer:)]) {
        [reply replyWithErrorMessage:PBErrorString(@"NetworkError", [NSString stringWithUTF8String:error])];
        return;
    }
    s->opening = YES;
    [(id)reply retain];
    [s retain];
    [self retain];
    [delegate webView:view askToOpenSerialPort:[port objectForKey:@"name"] group:group
               answer:^(BOOL allowed, BOOL addToGroup) {
        if (!allowed) {
            s->opening = NO;
            [reply replyWithErrorMessage:PBErrorString(@"SecurityError",
                @"You did not allow Browser to open the port.")];
            [(id)reply release];
            [s release];
            [self release];
            return;
        }
        openWithSudo(path, group, addToGroup, ^(int fd, NSString *failure) {
            WSPort *p = NULL;
            char why[256] = "";
            s->opening = NO;
            ASSIGN(s->lastSeen, [NSDate date]);
            if (fd >= 0) {
                p = WSPortOpenDescriptor(fd, &options, sink, (void *)(uintptr_t)token, why, sizeof why);
                if (!p) {
                    failure = [NSString stringWithUTF8String:why];
                }
            }
            if (p && [sessions objectForKey:s->identifier] && ![hub openerOf:portId]) {
                [self adoptPort:p token:token portId:portId session:s reply:reply];
            } else {
                if (p) {
                    WSPortClose(p);
                    failure = @"The port is in use, or the page has gone.";
                }
                NSLog(@"Web Serial: cannot open %@: %@", path, failure);
                [reply replyWithErrorMessage:PBErrorString(@"NetworkError", failure)];
            }
            [(id)reply release];
            [s release];
            [self release];
        }, ^(NSString *failure) {
            if ([delegate respondsToSelector:@selector(webView:reportSerialProblem:)]) {
                [delegate webView:view reportSerialProblem:
                    [NSString stringWithFormat:LZString(@"Browser could not add you to the group “%@”: %@"),
                                               group, failure]];
            }
        });
    }];
}

- (void)taken:(NSDictionary *)body session:(WSSession *)s reply:(id<WebScriptMessageReply>)reply
{
    WSOpenPort *o = [self openPortOf:body session:s reply:reply];
    id length = [body objectForKey:@"length"];

    if (!o) {
        return;
    }
    if (![length isKindOfClass:[NSNumber class]] || [length doubleValue] < 0) {
        [reply replyWithErrorMessage:PBErrorString(@"TypeError", @"no length taken")];
        return;
    }
    WSPortTaken(o->port, (size_t)[length unsignedLongValue]);
    [reply replyWithObject:nil];
}

- (void)write:(NSDictionary *)body session:(WSSession *)s reply:(id<WebScriptMessageReply>)reply
{
    WSOpenPort *o = [self openPortOf:body session:s reply:reply];
    NSString *encoded = [body objectForKey:@"data"];
    NSData *bytes;
    char error[256] = "";

    if (!o) {
        return;
    }
    bytes = [encoded isKindOfClass:[NSString class]]
        ? [[[NSData alloc] initWithBase64EncodedString:encoded options:0] autorelease] : nil;
    if (!bytes) {
        [reply replyWithErrorMessage:PBErrorString(@"TypeError", @"no data to write")];
        return;
    }
    if (o->writeReply) {
        [reply replyWithErrorMessage:PBErrorString(@"InvalidStateError", @"A write is in progress.")];
        return;
    }
    ASSIGN(o->writeReply, (id)reply);
    if (WSPortWrite(o->port, [bytes bytes], [bytes length], error, sizeof error) != 0) {
        DESTROY(o->writeReply);
        [reply replyWithErrorMessage:PBErrorString(@"NetworkError", [NSString stringWithUTF8String:error])];
    }
}

- (void)drain:(NSDictionary *)body session:(WSSession *)s reply:(id<WebScriptMessageReply>)reply
{
    WSOpenPort *o = [self openPortOf:body session:s reply:reply];
    char error[256] = "";

    if (!o) {
        return;
    }
    if (o->drainReply) {
        [reply replyWithErrorMessage:PBErrorString(@"InvalidStateError", @"A drain is in progress.")];
        return;
    }
    ASSIGN(o->drainReply, (id)reply);
    if (WSPortDrain(o->port, error, sizeof error) != 0) {
        DESTROY(o->drainReply);
        [reply replyWithErrorMessage:PBErrorString(@"NetworkError", [NSString stringWithUTF8String:error])];
    }
}

- (void)close:(NSDictionary *)body session:(WSSession *)s reply:(id<WebScriptMessageReply>)reply
{
    WSOpenPort *o = [s->open objectForKey:[body objectForKey:@"port"]];

    if (o) {
        [o closeWithError:PBErrorString(@"InvalidStateError", @"The port is closed.")];
        [[WSHub sharedHub] forget:o];
        [s->open removeObjectForKey:o->portId];
    }
    [reply replyWithObject:[NSNumber numberWithBool:YES]];
}

- (void)setSignals:(NSDictionary *)body session:(WSSession *)s
             reply:(id<WebScriptMessageReply>)reply
{
    WSOpenPort *o = [self openPortOf:body session:s reply:reply];
    NSDictionary *signals = [body objectForKey:@"signals"];
    unsigned mask = 0, values = 0;
    char error[256] = "";
    struct {
        NSString *name;
        unsigned bit;
    } names[] = {{@"dataTerminalReady", WSSignalDTR}, {@"requestToSend", WSSignalRTS},
                 {@"break", WSSignalBreak}};
    unsigned i;

    if (!o) {
        return;
    }
    if (![signals isKindOfClass:[NSDictionary class]]) {
        [reply replyWithErrorMessage:PBErrorString(@"TypeError", @"setSignals needs SerialOutputSignals")];
        return;
    }
    for (i = 0; i < sizeof names / sizeof names[0]; i++) {
        id v = [signals objectForKey:names[i].name];
        if (v) {
            mask |= names[i].bit;
            values |= [v boolValue] ? names[i].bit : 0;
        }
    }
    if (!mask) {
        [reply replyWithErrorMessage:PBErrorString(@"TypeError",
            @"Signals dictionary must contain at least one member.")];
        return;
    }
    if (WSPortSetSignals(o->port, mask, values, error, sizeof error) != 0) {
        [reply replyWithErrorMessage:PBErrorString(@"NetworkError", [NSString stringWithUTF8String:error])];
        return;
    }
    [reply replyWithObject:[NSNumber numberWithBool:YES]];
}

- (void)getSignals:(NSDictionary *)body session:(WSSession *)s
             reply:(id<WebScriptMessageReply>)reply
{
    WSOpenPort *o = [self openPortOf:body session:s reply:reply];
    unsigned signals;
    char error[256] = "";

    if (!o) {
        return;
    }
    if (WSPortGetSignals(o->port, &signals, error, sizeof error) != 0) {
        [reply replyWithErrorMessage:PBErrorString(@"NetworkError", [NSString stringWithUTF8String:error])];
        return;
    }
    [reply replyWithObject:[NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:(signals & WSSignalCTS) != 0], @"clearToSend",
        [NSNumber numberWithBool:(signals & WSSignalDSR) != 0], @"dataSetReady",
        [NSNumber numberWithBool:(signals & WSSignalDCD) != 0], @"dataCarrierDetect",
        [NSNumber numberWithBool:(signals & WSSignalRI) != 0], @"ringIndicator", nil]];
}

- (void)userContentController:(WebUserContentController *)controller
      didReceiveScriptMessage:(WebScriptMessage *)message
                        reply:(id<WebScriptMessageReply>)reply
{
    NSDictionary *body = [message body];
    NSString *op, *sessionId, *port;
    WSHub *hub = [WSHub sharedHub];
    WSSession *s;

    (void)controller;
    if (![body isKindOfClass:[NSDictionary class]]) {
        [reply replyWithErrorMessage:PBErrorString(@"TypeError", @"bad Web Serial message")];
        return;
    }
    op = [body objectForKey:@"op"];
    sessionId = [body objectForKey:@"session"];
    port = [body objectForKey:@"port"];
    if (![op isKindOfClass:[NSString class]] || ![sessionId isKindOfClass:[NSString class]]
        || (port && ![port isKindOfClass:[NSString class]])) {
        [reply replyWithErrorMessage:PBErrorString(@"TypeError", @"bad Web Serial message")];
        return;
    }
    s = [sessions objectForKey:sessionId];
    if ([op isEqualToString:@"bye"]) {
        if (s) {
            [self dropSession:s];
        }
        [reply replyWithObject:nil];
        return;
    }
    if (!s) {
        NSString *refusal = PBCheckFrame(view, [body objectForKey:@"origin"], @"Web Serial");
        NSString *site = SDSiteForHost([[NSURL URLWithString:[view mainFrameURL]] host]);
        NSString *failure;
        if (refusal || !site) {
            [reply replyWithErrorMessage:refusal ? refusal
                : PBErrorString(@"SecurityError", @"Web Serial is for web sites")];
            return;
        }
        failure = [hub refresh];
        if (failure) {
            [reply replyWithErrorMessage:PBErrorString(@"NotSupportedError", failure)];
            return;
        }
        s = [[[WSSession alloc] init] autorelease];
        s->identifier = [sessionId copy];
        s->site = [site copy];
        s->page = self;
        s->events = [[NSMutableArray alloc] init];
        s->open = [[NSMutableDictionary alloc] init];
        s->present = [[NSMutableSet alloc] initWithArray:[[hub portsOfSite:site] valueForKey:@"id"]];
        [sessions setObject:s forKey:sessionId];
        [hub sessionsChanged];
    }
    ASSIGN(s->lastSeen, [NSDate date]);

    if ([op isEqualToString:@"poll"]) {
        /* One poll per session; an earlier one still waiting is answered
         * empty. */
        if (s->poll) {
            [s->poll replyWithObject:[NSArray array]];
        }
        ASSIGN(s->poll, (id)reply);
        ASSIGN(s->pollSince, [NSDate date]);
        [s flush];
    } else if ([op isEqualToString:@"getPorts"]) {
        NSString *failure = [hub refresh];
        if (failure) {
            [reply replyWithErrorMessage:PBErrorString(@"NotSupportedError", failure)];
            return;
        }
        [reply replyWithObject:[self pageInfos:[hub portsOfSite:s->site]]];
    } else if ([op isEqualToString:@"requestPort"]) {
        [self requestPort:body session:s reply:reply];
    } else if ([op isEqualToString:@"forget"]) {
        NSDictionary *p = [hub portWithId:port];
        NSString *key = [p objectForKey:@"key"];
        [self close:body session:s reply:reply];
        if (key && isGranted(s->site, key)) {
            WSForgetPort(s->site, key);
        }
    } else if ([op isEqualToString:@"close"]) {
        [self close:body session:s reply:reply];
    } else if (![self portOf:body session:s reply:reply]) {
        return;
    } else if ([op isEqualToString:@"open"]) {
        [self open:body session:s reply:reply];
    } else if ([op isEqualToString:@"write"]) {
        [self write:body session:s reply:reply];
    } else if ([op isEqualToString:@"taken"]) {
        [self taken:body session:s reply:reply];
    } else if ([op isEqualToString:@"drain"]) {
        [self drain:body session:s reply:reply];
    } else if ([op isEqualToString:@"setSignals"]) {
        [self setSignals:body session:s reply:reply];
    } else if ([op isEqualToString:@"getSignals"]) {
        [self getSignals:body session:s reply:reply];
    } else {
        [reply replyWithErrorMessage:PBErrorString(@"TypeError", @"unknown Web Serial call")];
    }
}

- (NSArray *)pageInfos:(NSArray *)list
{
    NSMutableArray *infos = [NSMutableArray array];
    NSEnumerator *e = [list objectEnumerator];
    NSDictionary *p;

    while ((p = [e nextObject])) {
        [infos addObject:pageInfo(p)];
    }
    return infos;
}

@end

void WSEnableWebSerial(WebView *view)
{
    PBAddPageAPI(view, @"WebSerial", @"Web Serial",
                 [[[WSPage alloc] initWithView:view] autorelease]);
}
