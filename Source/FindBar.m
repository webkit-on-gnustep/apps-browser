/*
 * Copyright (C) 2026 Joseph Maloney <pkgdemonteam@gmail.com>
 * SPDX-License-Identifier: MIT
 */

#import "FindBar.h"
#import "BrowserWindowController.h"
#import "BrowserTab.h"
#import "BrowserFeatures.h"
#import "Localized.h"

#define FIND_BAR_HEIGHT 30.0

/* The script: a function of (text, match case, direction, start over).
 * Text null clears the highlights, leaving the current match selected.
 * Otherwise it returns {n: matches, i: the current one, max: hit the 1000
 * limit, hl: highlights available}. The matches stay in the page between
 * calls, so Find Next only moves on. */
static NSString *const FindScript =
@"(function(q,cs,dir,fresh){\n"
    @"var H=!!(window.CSS&&CSS.highlights&&window.Highlight);\n"
    @"function clear(){if(H){CSS.highlights.delete('nb-find');CSS.highlights.delete('nb-find-cur');}}\n"
    @"var F=window.__nbFind;\n"
    @"if(q===null){\n"
    @"clear();\n"
    @"if(F&&F.r.length&&F.i>=0&&H){try{var s0=getSelection();s0.removeAllRanges();s0.addRange(F.r[F.i]);}catch(e){}}\n"
    @"window.__nbFind=null;return '{}';\n"
    @"}\n"
    @"if(H&&!window.__nbFindCSS){\n"
    @"window.__nbFindCSS=1;\n"
    @"var t='::highlight(nb-find){background-color:#ffe24d;color:#000}::highlight(nb-find-cur){background-color:#ff9632;color:#000}';\n"
    @"try{var sh=new CSSStyleSheet();sh.replaceSync(t);document.adoptedStyleSheets=document.adoptedStyleSheets.concat([sh]);}\n"
    @"catch(e){var st=document.createElement('style');st.textContent=t;(document.head||document.documentElement).appendChild(st);}\n"
    @"}\n"
    @"if(!F||fresh||F.q!==q||F.cs!==cs){\n"
    @"var r=[],parts=q.trim().split(/\\s+/).filter(function(p){return p.length;});\n"
    @"if(parts.length){\n"
    @"var re=new RegExp(parts.map(function(p){return p.replace(/[.*+?^${}()|[\\]\\\\]/g,'\\\\$&');}).join('\\\\s+'),'g'+(cs?'':'i'));\n"
    @"var skip={SCRIPT:1,STYLE:1,NOSCRIPT:1,TEXTAREA:1,TEMPLATE:1,SELECT:1,OPTION:1,TITLE:1,HEAD:1};\n"
    @"var vis=new Map(),blk=new Map();\n"
    @"var visible=function(el){\n"
    @"if(vis.has(el))return vis.get(el);\n"
    @"var v=el.checkVisibility?el.checkVisibility({visibilityProperty:true}):el.getClientRects().length>0;\n"
    @"vis.set(el,v);return v;};\n"
    @"var block=function(el){\n"
    @"if(blk.has(el))return blk.get(el);\n"
    @"var e=el;\n"
    @"while(e&&e!==document.body){var d=getComputedStyle(e).display;if(d.indexOf('inline')!==0&&d!=='contents')break;e=e.parentElement;}\n"
    @"blk.set(el,e);return e;};\n"
    @"var root=document.body||document.documentElement;\n"
    @"var w=document.createTreeWalker(root,NodeFilter.SHOW_TEXT,null);\n"
    @"var txt='',seg=[],pb=null,n;\n"
    @"while((n=w.nextNode())){\n"
    @"var p=n.parentElement;\n"
    @"if(!p||skip[p.tagName]||!n.data.length||!visible(p))continue;\n"
    @"var b=block(p);if(pb&&b!==pb)txt+='\\n';pb=b;\n"
    @"seg.push([n,txt.length]);txt+=n.data;\n"
    @"}\n"
    @"var at=function(off,end){\n"
    @"var lo=0,hi=seg.length-1;\n"
    @"while(lo<hi){var mid=(lo+hi+1)>>1;if(seg[mid][1]<=off)lo=mid;else hi=mid-1;}\n"
    @"if(end&&lo>0&&seg[lo][1]===off)lo--;\n"
    @"return lo;};\n"
    @"var m;\n"
    @"while(seg.length&&(m=re.exec(txt))&&r.length<1000){\n"
    @"var a=at(m.index,false),z=at(m.index+m[0].length,true);\n"
    @"try{var rg=document.createRange();rg.setStart(seg[a][0],m.index-seg[a][1]);rg.setEnd(seg[z][0],m.index+m[0].length-seg[z][1]);r.push(rg);}catch(e){}\n"
    @"}\n"
    @"}\n"
    @"F={q:q,cs:cs,r:r,i:-1};window.__nbFind=F;\n"
    @"if(r.length){\n"
    @"var i0=0;\n"
    @"for(var k=0;k<r.length;k++){if(r[k].getBoundingClientRect().bottom>=0){i0=k;break;}}\n"
    @"F.i=dir<0?(i0-1+r.length)%r.length:i0;\n"
    @"}\n"
    @"}else if(F.r.length){\n"
    @"F.i=(F.i+dir+F.r.length)%F.r.length;\n"
    @"}\n"
    @"var R=F.r;\n"
    @"clear();\n"
    @"if(R.length){\n"
    @"if(H){\n"
    @"var all=new Highlight();R.forEach(function(x){all.add(x);});CSS.highlights.set('nb-find',all);\n"
    @"var cur=new Highlight(R[F.i]);cur.priority=1;CSS.highlights.set('nb-find-cur',cur);\n"
    @"}else{try{var s=getSelection();s.removeAllRanges();s.addRange(R[F.i]);}catch(e){}}\n"
    @"var c=R[F.i],el=c.startContainer.parentElement;\n"
    @"if(el&&el.scrollIntoView)el.scrollIntoView({block:'nearest',inline:'nearest'});\n"
    @"var bb=c.getBoundingClientRect();\n"
    @"if(bb.top<innerHeight*0.1||bb.bottom>innerHeight*0.9)window.scrollBy(0,bb.top-innerHeight*0.4);\n"
    @"}\n"
    @"return JSON.stringify({n:R.length,i:F.i,max:R.length>=1000,hl:H});\n"
    @"})\n";

static NSString *jsString(NSString *s)
{
    if (!s) return @"null";
    NSData *d = [NSJSONSerialization dataWithJSONObject:[NSArray arrayWithObject:s]
                                                options:0 error:NULL];
    NSString *a = d ? [[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] autorelease]
                    : @"[\"\"]";
    return [a substringWithRange:NSMakeRange(1, [a length] - 2)];
}

@interface FindBar ()
- (id)initWithFrame:(NSRect)f controller:(BrowserWindowController *)c;
- (NSTextField *)field;
- (void)focus;
- (void)setText:(NSString *)s;
- (void)pageChanged;
- (void)findNext:(id)sender;
- (void)findPrevious:(id)sender;
- (void)done:(id)sender;
- (void)_run:(int)dir fresh:(BOOL)fresh;
- (void)_clearIn:(WebView *)w;
@end

@implementation FindBar

- (NSButton *)_button:(NSString *)title frame:(NSRect)f action:(SEL)sel
{
    NSButton *b = [[NSButton alloc] initWithFrame:f];
    [b setTitle:title];
    [b setBezelStyle:NSRoundedBezelStyle];
    [b setFont:[NSFont systemFontOfSize:11.0]];
    [b setTarget:self];
    [b setAction:sel];
    [self addSubview:b];
    return [b autorelease];
}

- (id)initWithFrame:(NSRect)f controller:(BrowserWindowController *)c
{
    self = [super initWithFrame:f];
    if (!self) return nil;
    _controller = c;

    CGFloat x = 8.0, y = 4.0, h = 22.0;
    _field = [[NSTextField alloc] initWithFrame:NSMakeRect(x, y, 220, h)];
    [[_field cell] setPlaceholderString:LZString(@"Find in page")];
    [[_field cell] setScrollable:YES];
    [_field setDelegate:(id)self];
    [_field setTarget:self];
    [_field setAction:@selector(_returnPressed:)];
    [self addSubview:_field];
    [_field release];
    x += 224;

    _prev = [self _button:@"<" frame:NSMakeRect(x, y, 28, h) action:@selector(findPrevious:)];
    [_prev setToolTip:LZString(@"Find Previous (⇧⌘G)")];
    x += 30;
    _next = [self _button:@">" frame:NSMakeRect(x, y, 28, h) action:@selector(findNext:)];
    [_next setToolTip:LZString(@"Find Next (⌘G)")];
    x += 38;

    _matchCase = [[NSButton alloc] initWithFrame:NSMakeRect(x, y, 96, h)];
    [_matchCase setButtonType:NSSwitchButton];
    [_matchCase setTitle:LZString(@"Match case")];
    [_matchCase setFont:[NSFont systemFontOfSize:11.0]];
    [_matchCase setTarget:self];
    [_matchCase setAction:@selector(_optionsChanged:)];
    [self addSubview:_matchCase];
    [_matchCase release];
    x += 104;

    _status = [[NSTextField alloc] initWithFrame:NSMakeRect(x, y + 2, 160, 18)];
    [_status setEditable:NO];
    [_status setSelectable:NO];
    [_status setBordered:NO];
    [_status setBezeled:NO];
    [_status setDrawsBackground:NO];
    [_status setFont:[NSFont systemFontOfSize:11.0]];
    [_status setStringValue:@""];
    [self addSubview:_status];
    [_status release];

    _done = [self _button:LZString(@"Done") frame:NSMakeRect(NSWidth(f) - 70, y, 62, h)
                   action:@selector(done:)];
    [_done setAutoresizingMask:NSViewMinXMargin];
    return self;
}

- (void)dealloc
{
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [_searched release];
    [super dealloc];
}

- (void)drawRect:(NSRect)r
{
    (void)r;
    NSRect b = [self bounds];
    [[NSColor windowBackgroundColor] set];
    NSRectFill(b);
    [[NSColor controlShadowColor] set];
    NSRectFill(NSMakeRect(0, [self isFlipped] ? NSMaxY(b) - 1 : 0, NSWidth(b), 1));
}

- (NSTextField *)field { return _field; }

- (void)focus
{
    [[self window] makeFirstResponder:_field];
    [[_field currentEditor] selectAll:nil];
}

- (void)setText:(NSString *)s
{
    [_field setStringValue:s ? s : @""];
}

- (void)_setStatus:(NSString *)s red:(BOOL)red
{
    [_status setTextColor:red ? [NSColor systemRedColor] : [NSColor controlTextColor]];
    [_status setStringValue:s];
}

- (void)pageChanged
{
    [self _setStatus:@"" red:NO];
    [_searched release];
    _searched = nil;
}

/* Run the script in the selected tab's page. dir: 1 next, -1 previous,
 * 0 start over from the top of what is showing. */
- (void)_run:(int)dir fresh:(BOOL)fresh
{
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(_typed) object:nil];
    WebView *w = [[_controller _currentTab] webView];
    if (!w) return;
    if (_searched != w) {
        [self _clearIn:_searched];
        [_searched release];
        _searched = [w retain];
        fresh = YES;
    }
    NSString *q = [_field stringValue];
    if (![[q stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] length]) {
        [self _clearIn:w];
        [self _setStatus:@"" red:NO];
        return;
    }
    NSString *script = [NSString stringWithFormat:@"%@(%@,%@,%d,%@)",
        FindScript, jsString(q), [_matchCase state] ? @"true" : @"false",
        dir < 0 ? -1 : (dir > 0 ? 1 : 0), fresh ? @"true" : @"false"];
    FindBar *me = [self retain];
    [w evaluateJavaScript:script completionHandler:^(NSString *result, NSError *error) {
        NSDictionary *r = nil;
        if (!error && [result length]) {
            NS_DURING
                r = [NSJSONSerialization JSONObjectWithData:
                        [result dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
            NS_HANDLER
                r = nil;
            NS_ENDHANDLER
        }
        if (![r isKindOfClass:[NSDictionary class]]) {
            [me _setStatus:LZString(@"Can't search this page") red:YES];
        } else {
            int n = [[r objectForKey:@"n"] intValue], i = [[r objectForKey:@"i"] intValue];
            BOOL max = [[r objectForKey:@"max"] boolValue];
            if (n == 0)
                [me _setStatus:LZString(@"Not found") red:YES];
            else
                [me _setStatus:[NSString stringWithFormat:LZString(@"%d of %d%@"), i + 1, n, max ? @"+" : @""]
                           red:NO];
        }
        [me release];
    }];
}

- (void)_clearIn:(WebView *)w
{
    if (w)
        [w evaluateJavaScript:[NSString stringWithFormat:@"%@(null,false,0,false)", FindScript]
            completionHandler:nil];
}

- (void)_typed { [self _run:0 fresh:YES]; }

- (void)controlTextDidChange:(NSNotification *)n
{
    (void)n;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(_typed) object:nil];
    [self performSelector:@selector(_typed) withObject:nil afterDelay:0.2];
}

/* Return finds the next match, Shift-Return the one before. */
- (void)_returnPressed:(id)sender
{
    (void)sender;
    BOOL shift = ([[NSApp currentEvent] modifierFlags] & NSShiftKeyMask) != 0;
    [self _run:shift ? -1 : 1 fresh:NO];
}

/* Esc in the field closes the bar. */
- (BOOL)control:(NSControl *)c textView:(NSTextView *)tv doCommandBySelector:(SEL)sel
{
    (void)c; (void)tv;
    if (sel_isEqual(sel, @selector(cancelOperation:)) || sel_isEqual(sel, @selector(complete:))) {
        [self done:nil];
        return YES;
    }
    return NO;
}

- (void)findNext:(id)sender     { (void)sender; [self _run:1 fresh:NO]; }
- (void)findPrevious:(id)sender { (void)sender; [self _run:-1 fresh:NO]; }
- (void)_optionsChanged:(id)sender { (void)sender; [self _run:0 fresh:YES]; }

/* Done: the highlights go, the current match stays selected. */
- (void)done:(id)sender
{
    (void)sender;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(_typed) object:nil];
    [self _clearIn:_searched];
    [_searched release];
    _searched = nil;
    [self _setStatus:@"" red:NO];

    NSTabView *tv = (NSTabView *)[self superview];
    WebView *w = [[_controller _currentTab] webView];
    [self removeFromSuperview];
    if (w && tv) {
        [w setFrame:[tv contentRect]];
        [[w window] makeFirstResponder:w];
    }
}

@end

/* ---- the bar in a window ---- */

static FindBar *findBarOf(BrowserWindowController *c, BOOL create)
{
    NSTabView *tv = [c tabView];
    for (NSView *v in [tv subviews])
        if ([v isKindOfClass:[FindBar class]])
            return (FindBar *)v;
    if (!create || !tv)
        return nil;

    NSRect cr = [tv contentRect];
    FindBar *bar = [[FindBar alloc] initWithFrame:
        NSMakeRect(NSMinX(cr), 0, NSWidth(cr), FIND_BAR_HEIGHT) controller:c];
    [bar setAutoresizingMask:NSViewWidthSizable
                           | ([tv isFlipped] ? NSViewMaxYMargin : NSViewMinYMargin)];
    [tv addSubview:bar];
    [bar release];
    return bar;
}

/* The bar across the top of the page, the page under it. NSTabView sizes
 * the page to its whole content area on every tab switch, so this runs
 * again then. */
static void layoutFindBar(BrowserWindowController *c)
{
    FindBar *bar = findBarOf(c, NO);
    NSTabView *tv = [c tabView];
    if (!bar) return;
    NSRect cr = [tv contentRect];
    NSRect bf = cr, pf = cr;
    bf.size.height = FIND_BAR_HEIGHT;
    pf.size.height -= FIND_BAR_HEIGHT;
    if ([tv isFlipped])
        pf.origin.y += FIND_BAR_HEIGHT;
    else
        bf.origin.y = NSMaxY(cr) - FIND_BAR_HEIGHT;
    [bar setFrame:bf];
    [[[c _currentTab] webView] setFrame:pf];
    [tv setNeedsDisplay:YES];
}

static FindBar *showFindBar(BrowserWindowController *c)
{
    FindBar *bar = findBarOf(c, YES);
    layoutFindBar(c);
    return bar;
}

void FBTabDidSwitch(BrowserWindowController *c)
{
    FindBar *bar = findBarOf(c, NO);
    if (!bar) return;
    layoutFindBar(c);
    [bar _run:0 fresh:YES];
}

void FBPageDidCommit(BrowserTab *tab, BrowserWindowController *c)
{
    FindBar *bar = findBarOf(c, NO);
    if (bar && tab == [c _currentTab])
        [bar pageChanged];
}

void FBPageDidFinish(BrowserTab *tab, BrowserWindowController *c)
{
    FindBar *bar = findBarOf(c, NO);
    if (bar && tab == [c _currentTab] && [[[bar field] stringValue] length])
        [bar _run:0 fresh:YES];
}

@implementation BrowserWindowController (Find)

- (void)browserFind:(id)sender
{
    (void)sender;
    if (![self tabView] || ![self _currentTab]) return;
    [showFindBar(self) focus];
}

- (void)browserFindNext:(id)sender
{
    FindBar *bar = findBarOf(self, NO);
    if (!bar || ![[[bar field] stringValue] length]) {
        [self browserFind:sender];
        return;
    }
    [bar findNext:sender];
}

- (void)browserFindPrevious:(id)sender
{
    FindBar *bar = findBarOf(self, NO);
    if (!bar || ![[[bar field] stringValue] length]) {
        [self browserFind:sender];
        return;
    }
    [bar findPrevious:sender];
}

/* ⌘E: what is selected in the page becomes the text to find. */
- (void)browserUseSelectionForFind:(id)sender
{
    (void)sender;
    WebView *w = [[self _currentTab] webView];
    NSString *sel = [[w selectedText] stringByTrimmingCharactersInSet:
                         [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![sel length]) {
        NSBeep();
        return;
    }
    FindBar *bar = showFindBar(self);
    [bar setText:sel];
    [bar _run:0 fresh:YES];
}

@end
