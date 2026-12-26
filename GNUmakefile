# Copyright (C) 2026 Joseph Maloney <pkgdemonteam@gmail.com>
# SPDX-License-Identifier: MIT

# Build.app runs "gmake install" without a domain; Browser belongs with the
# system's applications.
GNUSTEP_INSTALLATION_DOMAIN ?= SYSTEM

include $(GNUSTEP_MAKEFILES)/common.make

APP_NAME = Browser
Browser_OBJC_FILES = \
	Source/main.m \
	Source/BrowserWindowController.m \
	Source/BrowserTab.m \
	Source/WebApp.m \
	Source/BrowserFeatures.m \
	Source/Downloads.m \
	Source/FindBar.m \
	Source/PageZoom.m \
	Source/ContextMenu.m \
	Source/Bookmarks.m \
	Source/BookmarkStar.m \
	Source/BookmarksHistoryMenus.m \
	Source/History.m \
	Source/LibraryWindow.m \
	Source/AddressSuggestions.m \
	Source/LoadingBar.m \
	Source/TabStrip.m \
	Source/Glyphs.m \
	Source/BrowserToolbar.m \
	Source/PageDialogs.m \
	Source/ConnectionSecurity.m \
	Source/WebInspector.m \
	Source/FullScreen.m \
	Source/SearchEngines.m \
	Source/Preferences.m \
	Source/Session.m \
	Source/PageRecovery.m \
	Source/Permissions.m \
	Source/Privacy.m \
	Source/SiteData.m \
	Source/CookieList.m \
	Source/SiteSheet.m \
	Source/WebsitesWindow.m \
	Source/TrackingCodes.m \
	Source/FilterRules.m \
	Source/URLFetch.m \
	Source/AddressFieldCell.m \
	Source/StatusBar.m \
	Source/PageFullScreen.m \
	Source/DefaultBrowser.m \
	Source/ContentBlocking.m \
	Source/FilterListsWindow.m \
	Source/SponsorSegments.m \
	Source/SponsorSkip.m \
	Source/SiteIcons.m \
	Source/PageBridge.m \
	Source/SheetControls.m \
	Source/WebMIDI.m \
	Source/WebSerial.m \
	Source/SerialChooser.m \
	Source/Localized.m
Browser_C_FILES = \
	Source/WakeQueue.c \
	Source/WebMIDIBytes.c \
	Source/WebMIDIPorts.c \
	Source/WebMIDIAlsa.c \
	Source/WebMIDIStream.c \
	Source/WebSerialPorts.c \
	Source/WebSerialAccess.c

# Builds against WebKit.framework (webkit-on-gnustep/webkit-framework) and the
# engine SDK it uses (webkit-on-gnustep/webkit-engine), installed in any GNUstep
# domain; see README.md. WebKit's API takes blocks, so GNUstep must use clang.
ADDITIONAL_OBJCFLAGS += -fblocks -Wall

ADDITIONAL_GUI_LIBS += -lWebKit
# History.db (BookmarksHistory.h): the base system's SQLite.
ADDITIONAL_GUI_LIBS += -lsqlite3
# Web MIDI's backends (Source/WebMIDIBackend.h): the ALSA sequencer on
# Linux, sndio on OpenBSD; the device nodes of the other BSDs need no
# library, and on FreeBSD, NextBSD and DragonFly the ALSA sequencer of
# alsa-seq-server is reached too where alsa-lib is installed.
WEBMIDI_OS := $(shell uname -s)
ifeq ($(WEBMIDI_OS),Linux)
ADDITIONAL_GUI_LIBS += -lasound
endif
ifeq ($(WEBMIDI_OS),OpenBSD)
ADDITIONAL_GUI_LIBS += -lsndio
endif
ifneq ($(filter FreeBSD NextBSD DragonFly,$(WEBMIDI_OS)),)
ifeq ($(shell pkg-config --exists alsa && echo yes),yes)
ADDITIONAL_CFLAGS += -DWM_HAVE_ALSA=1 $(shell pkg-config --cflags alsa)
ADDITIONAL_GUI_LIBS += $(shell pkg-config --libs alsa)
endif
endif
# Web Serial (Source/WebSerialPorts.h): the device tree, for USB ids, on
# FreeBSD, NextBSD and DragonFly.
ifneq ($(filter FreeBSD NextBSD DragonFly,$(WEBMIDI_OS)),)
ADDITIONAL_GUI_LIBS += -ldevinfo
endif
ADDITIONAL_GUI_LIBS += -lm
ADDITIONAL_CFLAGS += -Wall
# Xlib, to ask the window manager for full screen (Source/FullScreen.h)
ADDITIONAL_INCLUDE_DIRS += $(shell pkg-config --cflags x11)
ADDITIONAL_GUI_LIBS += $(shell pkg-config --libs x11)
Browser_LIBRARIES_DEPEND_UPON += -lgnustep-gui -lgnustep-base
# gnustep-make links the blocks runtime as NextBSD names it
# (-L/usr/lib/system -lsystem_blocks; nextbsd/nextbsd#817).

# Application icon: one TIFF holding 48, 64, 128 and 256 pixel versions.
Browser_APPLICATION_ICON = Browser.tiff
Browser_RESOURCE_FILES = Resources/Browser.tiff Resources/Browser.help \
	Resources/PageBridge.js Resources/WebMIDIPage.js Resources/WebSerialPage.js \
	Resources/WebMIDITest.html Resources/WebSerialTest.html \
	Resources/AudioResume.js Resources/FilterLists.plist Resources/SponsorSkip.js Resources/Scriptlets.js
# The words on screen (Source/Localized.h). Another language is one more
# <Language>.lproj, named here.
Browser_LANGUAGES = English Japanese
Browser_LOCALIZED_RESOURCE_FILES = Localizable.strings

include $(GNUSTEP_MAKEFILES)/application.make

# Web Serial opens a port the user may not open through this helper under
# sudo (Source/WebSerialAccess.h); it is a plain C tool in Resources.
SERIAL_PORT_OPENER = $(GNUSTEP_BUILD_DIR)/$(APP_NAME).app/Resources/SerialPortOpener

after-all:: $(SERIAL_PORT_OPENER)

$(SERIAL_PORT_OPENER): Source/SerialPortOpener.c Source/WebSerialAccess.c Source/WebSerialAccess.h
	$(CC) -Wall -O2 -o $@ Source/SerialPortOpener.c Source/WebSerialAccess.c
