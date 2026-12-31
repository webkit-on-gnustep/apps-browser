# Browser

A web browser for GNUstep desktops, on real WebKit: NextBSD's browser, and
one for Gershwin.

- Tabs and windows, back/forward/reload/stop, and an address bar that
  suggests from history and bookmarks and searches when the text isn't an
  address
- Bookmarks and history (Bookmarks and History menus, and a Library window)
- Downloads, find in page, page zoom and a context menu
- Video and audio, and calls with camera, microphone and screen sharing
  where the system provides them
- Web apps: a site in a window of its own, as an app
- Private windows, and last time's windows and tabs back at launch
- Ads, trackers and malware blocked with uBlock Origin's filter lists,
  downloaded when needed, with the scriptlets that answer cookie notices and
  remove ads from videos; lists are chosen in Preferences
- Privacy: cross-site tracking prevention, third-party cookies blocked, Do Not
  Track, tracking codes removed from addresses, and per-site cookies, website
  data and permissions (Cookies and Website Data)
- Full screen for a page (a video's button), smooth wheel scrolling in the
  direction the desktop uses, and frames that reach the window without
  copies where the engine can draw on the GPU
- Web MIDI and Web Serial, and Browser as the default browser for links and
  HTML files
- `--snapshot <file>` saves the page as a picture without showing a window

WebKit comes from [webkit-on-gnustep](https://github.com/webkit-on-gnustep):
the **engine SDK** ([webkit-engine](https://github.com/webkit-on-gnustep/webkit-engine),
WebKit's WPE port with its own GLib, libsoup and FFmpeg, whose libav plays
all media) and
**WebKit.framework** ([webkit-framework](https://github.com/webkit-on-gnustep/webkit-framework),
the WebView API GNUstep apps use). Each is a GNUstep package that installs
into a domain with `gmake install`, like Browser itself.

## On the NextBSD appliance reference desktop

Open **Software**, find **Browser** (Internet) and click **Install**.

Software installs what Browser needs first, in the place you choose (just
you, this computer or the network), then builds and installs Browser:

1. the engine SDK, downloaded for your computer,
2. WebKit.framework,
3. WebKit's media plugins
   ([webkit-media-plugins](https://github.com/webkit-on-gnustep/webkit-media-plugins)):
   screen sharing through WindowServer, cameras through camerad, and
   microphones and speakers named as in Sound, through audiod.

There's nothing else to do. Software keeps them up to date with Browser
(Updates), and Remove… takes Browser away.

## On Gershwin Desktop environment (any version)

For Gershwin installed from
[gershwin-developer](https://github.com/gershwin-desktop/gershwin-developer),
on **Devuan or Debian** (glibc 2.30 or newer), **FreeBSD 15.1 or newer** or
**NextBSD**, amd64 or arm64. Gershwin's GNUstep is built with clang, which WebKit's API
needs (it takes Objective-C blocks); Debian's own `gnustep-*` packages use
GCC and can't build it.

The steps below install everything for your user, in `~/Library` and
`~/Applications`, without root. They're the same steps Software does on
NextBSD, by hand.

### 1. What the build and the engine need

The engine SDK carries WebKit's runtime with it: its own GLib, libsoup,
FFmpeg, ICU and HarfBuzz. What it leaves to the
system is what belongs to the machine: graphics drivers (EGL from Mesa,
libdrm, libepoxy), fonts (Fontconfig, FreeType), sound (ALSA on Linux),
keyboard layouts (xkbcommon) and a few base libraries (expat, libpng, zlib).
A Gershwin desktop has nearly all of them already; the commands below make
sure, and add the tools to build WebKit.framework and Browser.

WebKit.framework and Browser are compiled with **clang** (LLVM's C and
Objective-C compiler), the one Gershwin's GNUstep is built with.
gershwin-developer's bootstrap installs it on Devuan and Debian, and FreeBSD
has it in its base system; the command below makes sure. The engine SDK
comes already built, so nothing else from LLVM is needed.

On **Devuan or Debian**:

```sh
sudo apt-get install --no-install-recommends clang git make pkg-config zstd curl ca-certificates \
    libxkbcommon-dev libegl1 libepoxy0 libdrm2 libfontconfig1 libfreetype6 libexpat1 zlib1g \
    libpng16-16t64 libasound2t64
```

(Devuan 5 and Debian 12 call the last two `libpng16-16` and `libasound2`.)

On **FreeBSD**:

```sh
sudo pkg install git gmake pkgconf zstd libxkbcommon mesa-libs libepoxy libdrm \
    fontconfig freetype2 expat png
```

On **NextBSD**, NextBSD's own base packages have all of it, clang included
(the developer toolchain, the display libraries, Mesa, libepoxy and
libpng):

```sh
sudo pkg install NextBSD-toolchain NextBSD-displayserver-support NextBSD-mesa \
    NextBSD-xlibre NextBSD-gnustep-support
```

If something is still missing, the engine's `gmake` (step 3) names it, with
the `apt-get` command for it on Devuan and Debian.

### 2. GNUstep's environment

In a terminal, as your user (not root):

```sh
. /System/Library/Makefiles/GNUstep.sh
export GNUSTEP_INSTALLATION_DOMAIN=USER
mkdir -p ~/src && cd ~/src
```

On Devuan and Debian, GNU make is `make`: type `make` wherever these steps
say `gmake`.

### 3. The engine SDK

`gmake` checks this system, downloads the SDK for it (about 150 MB) and
checks that; `gmake install` copies it into your `~/Library`.

```sh
git clone https://github.com/webkit-on-gnustep/webkit-engine.git
cd webkit-engine && gmake && gmake install && cd ..
```

### 4. WebKit.framework

Built against the SDK you just installed:

```sh
git clone https://github.com/webkit-on-gnustep/webkit-framework.git
cd webkit-framework && gmake && gmake install && cd ..
```

### 5. Browser

```sh
git clone https://github.com/webkit-on-gnustep/apps-browser.git
cd apps-browser && gmake && gmake install && cd ..
```

Browser is now in `~/Applications`. On Devuan, Debian and FreeBSD that's
all: the engine plays sound itself (ALSA on Linux, OSS on FreeBSD). For
screen sharing on an X11 desktop, build the `x11display` media plugin from
[webkit-media-plugins](https://github.com/webkit-on-gnustep/webkit-media-plugins)
(`gmake build && gmake install`, Xlib needed).

On **NextBSD**, also install WebKit's media plugins
([webkit-media-plugins](https://github.com/webkit-on-gnustep/webkit-media-plugins)),
so pages get screen sharing through WindowServer, cameras through camerad,
and microphones and speakers named as in Sound through audiod:

```sh
git clone https://github.com/webkit-on-gnustep/webkit-media-plugins.git
cd webkit-media-plugins && gmake && gmake install && cd ..
```

### 6. Open it

Double-click **Browser** in `~/Applications`, or from a terminal with
GNUstep's environment:

```sh
openapp Browser https://www.nextbsd.org/
```

A Gershwin session finds the engine's libraries in `~/Library/Libraries`
through GNUstep's environment, which it sets up at login. To check
WebKit renders without opening a window:

```sh
openapp Browser --snapshot ~/page.png https://www.nextbsd.org/
```

### Updating and removing

**Update:** in each folder, in the same order (engine, framework, Browser),
`git pull`, then `gmake && gmake install`. The engine's install replaces the
SDK installed before.

**Remove:** `gmake uninstall` in each folder, in the reverse order
(Browser, framework, engine).
