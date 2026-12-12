# Builds the Linux shell: the Swift package (../) first, then the IBus engine in C against its library.
#
#   make            debug build into ./build (allinoneime-ibus, its component XML and the core's resource bundle)
#   make CONFIG=release
#   make test       the Swift package's tests (the bridge's headless smoke tests)
#   make install    /usr/libexec/allinoneime-ibus + /usr/share/ibus/component/allinoneime.xml (DESTDIR honoured),
#                   plus level one's data (below) — required, see REQUIRE_RIME_DATA
#
# SWIFT is the toolchain's swift/swiftc (this shell is built with the Swift 6.4 toolchain); CC is any C compiler.
# CFLAGS/CPPFLAGS/LDFLAGS from the environment are honoured (added to, not replaced).
#
# Level one is librime 1.16.1, built from the official source release (with its lua, octagram and predict
# plugins linked into librime.so itself — there are no separate plugin files to ship) and found through
# pkg-config (`rime`). Its data is rime-ice's (the root Makefile pins the release: tag 2026.06.30 and its
# SHA-256), plus Quick's staged data (rime-quick's schema/dictionaries, rime-cangjie's base dictionary and
# rime-essay's essay.txt — the files the published zh-pinyin pack 1.0.0 lacks), Zhuyin's (rime-bopomofo's
# schema and spelling rules, rime-terra-pinyin's dictionary, rime-stroke's reverse lookup — the files the
# Mac app carries, `PinyinScheme.zhuyinData`, at the root Makefile's pinned commits) and Wubi 86's
# (rime-wubi's schema and dictionary, `PinyinScheme.wubiData`, likewise). Without those last two the
# settings offer schemes that cannot type, which is how they shipped once (round 18). The data folders default to
# the acceptance machine's ~/workspace/rime-build/<name> and are each overridable; install copies them to
# /usr/share/allinoneime/rime, where the engine reads them (`LinuxPaths.rimeSharedDir`).
#
# Missing data fails the install: a package without schemas types nothing, and a note in the build log is
# how that shipped once. REQUIRE_RIME_DATA=0 is the explicit opt-out for a data-less development install;
# packaging/build-deb.sh never sets it and asserts the data is in the staged tree afterwards.

SWIFT      ?= swift
SWIFTC     ?= swiftc
CC         ?= cc
CONFIG     ?= debug
ifeq ($(filter $(CONFIG),debug release),)
$(error CONFIG must be debug or release, not '$(CONFIG)')
endif
BUILD      := build
# The Swift products folder for this machine's architecture (x86_64 here; aarch64 names itself the same
# way in SwiftPM's layout). packaging/build-deb.sh checks this against dpkg's architecture name.
SWIFT_ARCH := $(shell uname -m)
PRODUCTS   := ../.build/out/Products/$(shell echo $(CONFIG) | sed 's/debug/Debug/;s/release/Release/')-linux-$(SWIFT_ARCH)
# `sudo make install` installs what the user who ran sudo already built, and builds nothing: sudo resets
# HOME, PATH and PKG_CONFIG_PATH, so a build here as root found neither the toolchain nor librime's rime.pc,
# and the build folders it did manage to write (../.build, ./build) were left owned by root, failing the
# user's next build. Root without sudo (a root shell, a container) still builds as before.
AS_SUDO := $(if $(SUDO_USER),$(filter 0,$(shell id -u)))
SUDO_INSTALL := $(if $(and $(AS_SUDO),$(filter install,$(MAKECMDGOALS)),$(if $(filter-out install,$(MAKECMDGOALS)),,1)),1)
# Where the user's own builds live (librime's data, whisper.cpp): their home, not root's, under sudo.
BUILD_HOME := $(or $(if $(AS_SUDO),$(shell getent passwd '$(SUDO_USER)' | cut -d: -f6)),$(HOME))
# pkg-config is a hard dependency of the build: a missing .pc must stop the build here, not produce
# empty flags and a confusing compile/link failure (or worse, a link against whatever was found).
# Nothing is compiled by `clean` or by a sudo install, so neither needs it.
ifneq ($(MAKECMDGOALS),clean)
ifneq ($(SUDO_INSTALL),1)
PKG_CHECK := $(shell for p in ibus-1.0 rime libsecret-1 gio-2.0; do pkg-config --exists $$p 2>/dev/null || echo $$p; done)
ifneq ($(PKG_CHECK),)
$(error pkg-config cannot find: $(PKG_CHECK) — install the -dev packages / point PKG_CONFIG_PATH at librime's rime.pc)
endif
endif
endif
ifneq ($(SUDO_INSTALL),1)
IBUS_FLAGS := $(shell pkg-config --cflags ibus-1.0)
IBUS_LIBS  := $(shell pkg-config --libs ibus-1.0)
RIME_LIBS  := $(shell pkg-config --libs rime)
SECRET_LIBS := $(shell pkg-config --libs libsecret-1)
GIO_LIBS := $(shell pkg-config --libs gio-2.0)
endif
RIME_BUILD_DIR ?= $(BUILD_HOME)/workspace/rime-build
RIME_ICE_DIR   ?= $(RIME_BUILD_DIR)/rime-ice
RIME_QUICK_DIR ?= $(RIME_BUILD_DIR)/rime-quick
RIME_CANGJIE_DIR ?= $(RIME_BUILD_DIR)/rime-cangjie
RIME_ESSAY_DIR ?= $(RIME_BUILD_DIR)/rime-essay
RIME_BOPOMOFO_DIR ?= $(RIME_BUILD_DIR)/rime-bopomofo
RIME_TERRA_PINYIN_DIR ?= $(RIME_BUILD_DIR)/rime-terra-pinyin
RIME_STROKE_DIR ?= $(RIME_BUILD_DIR)/rime-stroke
RIME_WUBI_DIR ?= $(RIME_BUILD_DIR)/rime-wubi
REQUIRE_RIME_DATA ?= 1
# The voice assets (whisper.cpp's binary and the small model the shell's recognizer runs): installed
# under $(VOICE_PREFIX)/share/allinoneime/voice, where the shell looks for them
# (`LinuxSpeechRecognizer` checks /usr/local/share/… then /usr/share/…). The from-source route keeps
# them in /usr/local (VOICE_PREFIX's default); the .deb route never installs them from here at all
# (build-deb.sh passes WHISPER_BUILD=/nonexistent; the separate allinoneime-voice package owns
# /usr/share/allinoneime/voice). DESTDIR is prepended for staging, as everywhere else.
# Missing assets skip with a note — dictation then reports itself absent — unless REQUIRE_VOICE=1.
WHISPER_BUILD ?= $(BUILD_HOME)/workspace/whisper-build
VOICE_PREFIX  ?= /usr/local
REQUIRE_VOICE ?= 0

# The package's merged per-target objects, named one by one (not a wildcard: a stray .o in the products
# folder must not silently join the engine, and a new target must be added here on purpose — the link
# fails loudly until it is).
OBJECTS := AllInOneIMECore.o AllInOneIMELinux.o AllInOneIMEQuickJS.o AllInOneIMEScriptEngine.o \
           AllInOneIMEText.o CCryptoBoringSSL.o CNotify.o CQuickJS.o CSecretService.o CXKCP.o CXKCPShims.o \
           Crypto.o CryptoBoringWrapper.o

.PHONY: all swift test clean install built
all: $(BUILD)/allinoneime-ibus $(BUILD)/allinoneime.xml

swift:
	cd .. && $(SWIFT) build -c $(CONFIG)

$(BUILD)/main.o: main.c aioime_bridge.h | swift $(BUILD)
	$(CC) $(CPPFLAGS) $(IBUS_FLAGS) $(CFLAGS) -Wall -c main.c -o $@

$(BUILD)/engine.o: engine.c aioime_bridge.h | swift $(BUILD)
	$(CC) $(CPPFLAGS) $(IBUS_FLAGS) $(CFLAGS) -Wall -c engine.c -o $@

# The package's merged per-target objects (the shell's library, the core and its C targets), linked by swiftc so
# the Swift runtime comes with them; the core's resource bundle goes beside the binary, where Bundle.module
# looks for it. `swift` is a regular prerequisite, not an order-only one: the objects it rebuilds are this
# target's real inputs (a Swift-only change relinks the engine), and make cannot name them before they exist.
$(BUILD)/allinoneime-ibus: $(BUILD)/main.o $(BUILD)/engine.o swift
	$(SWIFTC) $(LDFLAGS) $(BUILD)/main.o $(BUILD)/engine.o $(addprefix $(PRODUCTS)/,$(OBJECTS)) \
		$(IBUS_LIBS) $(RIME_LIBS) $(SECRET_LIBS) $(GIO_LIBS) -lX11 -Xlinker -lstdc++ -o $@
	rm -rf $(BUILD)/AllInOneIME-Core_AllInOneIMECore.bundle
	cp -rL $(PRODUCTS)/AllInOneIME-Core_AllInOneIMECore.bundle $(BUILD)/
	chmod -R u=rwX,go=rX $(BUILD)/AllInOneIME-Core_AllInOneIMECore.bundle

$(BUILD)/allinoneime.xml: allinoneime.xml | $(BUILD)
	sed 's|/usr/libexec/allinoneime-ibus|$(abspath $(BUILD))/allinoneime-ibus|' allinoneime.xml > $@

$(BUILD):
	mkdir -p $(BUILD)

test:
	cd .. && $(SWIFT) test

# The built files `sudo make install` copies, checked before anything is installed.
built:
	@for f in $(BUILD)/allinoneime-ibus $(PRODUCTS)/AllInOneIME-Core_AllInOneIMECore.bundle \
	          ../.build/$(CONFIG)/allinoneime-config; do \
		[ -e "$$f" ] || { echo "error: $$f is not built; build as yourself first (make -C Linux/IBus CONFIG=$(CONFIG)), then sudo make install" >&2; exit 1; }; \
	done

install: $(if $(SUDO_INSTALL),built,all)
	install -Dm755 "$(BUILD)/allinoneime-ibus" "$(DESTDIR)/usr/libexec/allinoneime-ibus"
	install -Dm644 allinoneime.xml "$(DESTDIR)/usr/share/ibus/component/allinoneime.xml"
	rm -rf "$(DESTDIR)/usr/libexec/AllInOneIME-Core_AllInOneIMECore.bundle"
	cp -rL "$(PRODUCTS)/AllInOneIME-Core_AllInOneIMECore.bundle" "$(DESTDIR)/usr/libexec/"
	chmod -R u=rwX,go=rX "$(DESTDIR)/usr/libexec/AllInOneIME-Core_AllInOneIMECore.bundle"
	install -Dm755 ../.build/$(CONFIG)/allinoneime-config "$(DESTDIR)/usr/libexec/allinoneime-config"
	install -Dm755 ../Settings/allinoneime-settings "$(DESTDIR)/usr/libexec/allinoneime-settings"
	install -Dm755 ../Settings/allinoneime-firstrun "$(DESTDIR)/usr/libexec/allinoneime-firstrun"
	install -Dm644 ../Settings/allinoneime-settings.desktop "$(DESTDIR)/usr/share/applications/allinoneime-settings.desktop"
	install -Dm644 allinoneime-reminders.desktop "$(DESTDIR)/etc/xdg/autostart/allinoneime-reminders.desktop"
	@if [ -f "$(WHISPER_BUILD)/src/build/bin/whisper-cli" ] && [ -f "$(WHISPER_BUILD)/ggml-small.bin" ]; then \
		echo "installing voice assets from $(WHISPER_BUILD) to $(DESTDIR)$(VOICE_PREFIX)/share/allinoneime/voice"; \
		install -d "$(DESTDIR)$(VOICE_PREFIX)/share/allinoneime/voice"; \
		install -m 755 "$(WHISPER_BUILD)/src/build/bin/whisper-cli" "$(DESTDIR)$(VOICE_PREFIX)/share/allinoneime/voice/whisper-cli"; \
		install -m 644 "$(WHISPER_BUILD)/ggml-small.bin" "$(DESTDIR)$(VOICE_PREFIX)/share/allinoneime/voice/ggml-small.bin"; \
	elif [ "$(REQUIRE_VOICE)" = 1 ]; then \
		echo "error: REQUIRE_VOICE=1 but no whisper.cpp build at WHISPER_BUILD=$(WHISPER_BUILD)" >&2; exit 1; \
	else \
		echo "note: no whisper.cpp build at WHISPER_BUILD=$(WHISPER_BUILD); voice assets skipped (dictation unavailable)"; \
	fi
	@set -eu; \
	rime_dest="$(DESTDIR)/usr/share/allinoneime/rime"; \
	missing=""; \
	for f in "$(RIME_ICE_DIR)/rime_ice.schema.yaml" "$(RIME_ICE_DIR)/rime_ice.dict.yaml" \
	         "$(RIME_ICE_DIR)/default.yaml" "$(RIME_ICE_DIR)/lua" \
	         "$(RIME_QUICK_DIR)/quick5.schema.yaml" "$(RIME_QUICK_DIR)/quick5.dict.yaml" \
	         "$(RIME_QUICK_DIR)/quick5.supplement.dict.yaml" \
	         "$(RIME_CANGJIE_DIR)/cangjie5.base.dict.yaml" \
	         "$(RIME_ESSAY_DIR)/essay.txt" \
	         "$(RIME_BOPOMOFO_DIR)/bopomofo.schema.yaml" "$(RIME_BOPOMOFO_DIR)/zhuyin.yaml" \
	         "$(RIME_TERRA_PINYIN_DIR)/terra_pinyin.dict.yaml" \
	         "$(RIME_STROKE_DIR)/stroke.schema.yaml" "$(RIME_STROKE_DIR)/stroke.dict.yaml" \
	         "$(RIME_WUBI_DIR)/wubi86.schema.yaml" "$(RIME_WUBI_DIR)/wubi86.dict.yaml" \
	         "../../Resources/rime/default.custom.yaml" \
	         "../../Resources/rime/lua/allinoneime_removed.lua"; do \
		[ -e "$$f" ] || missing="$$missing $$f"; \
	done; \
	if [ -n "$$missing" ]; then \
		if [ "$(REQUIRE_RIME_DATA)" = 1 ]; then \
			echo "error: rime data missing:$$missing" >&2; \
			echo "point RIME_ICE_DIR/RIME_QUICK_DIR/RIME_CANGJIE_DIR/RIME_ESSAY_DIR/RIME_BOPOMOFO_DIR/" >&2; \
			echo "RIME_TERRA_PINYIN_DIR/RIME_STROKE_DIR/RIME_WUBI_DIR at the unpacked data" >&2; \
			echo "(defaults under RIME_BUILD_DIR=$(RIME_BUILD_DIR)), or set REQUIRE_RIME_DATA=0 for a" >&2; \
			echo "data-less development install — level one will have no schemas." >&2; \
			exit 1; \
		fi; \
		echo "note: REQUIRE_RIME_DATA=0 and rime data missing:$$missing — installing without level-one data"; \
	else \
		echo "installing rime-ice data from $(RIME_ICE_DIR) plus Quick's, Zhuyin's and Wubi's staged data"; \
		if [ -n "$$(find "$(RIME_ICE_DIR)" -type l -print -quit)" ]; then \
			echo "error: $(RIME_ICE_DIR) contains symlinks; refusing to copy data that points outside itself" >&2; \
			exit 1; \
		fi; \
		install -d "$$rime_dest"; \
		tar --exclude='./.git' -cf - -C "$(RIME_ICE_DIR)" . | tar --no-same-owner --no-same-permissions -xf - -C "$$rime_dest"; \
		install -m 644 "$(RIME_QUICK_DIR)/quick5.schema.yaml" "$$rime_dest/quick5.schema.yaml"; \
		install -m 644 "$(RIME_QUICK_DIR)/quick5.dict.yaml" "$$rime_dest/quick5.dict.yaml"; \
		install -m 644 "$(RIME_QUICK_DIR)/quick5.supplement.dict.yaml" "$$rime_dest/quick5.supplement.dict.yaml"; \
		install -m 644 "$(RIME_CANGJIE_DIR)/cangjie5.base.dict.yaml" "$$rime_dest/cangjie5.base.dict.yaml"; \
		install -m 644 "$(RIME_ESSAY_DIR)/essay.txt" "$$rime_dest/essay.txt"; \
		install -m 644 "$(RIME_BOPOMOFO_DIR)/bopomofo.schema.yaml" "$$rime_dest/bopomofo.schema.yaml"; \
		install -m 644 "$(RIME_BOPOMOFO_DIR)/zhuyin.yaml" "$$rime_dest/zhuyin.yaml"; \
		install -m 644 "$(RIME_TERRA_PINYIN_DIR)/terra_pinyin.dict.yaml" "$$rime_dest/terra_pinyin.dict.yaml"; \
		install -m 644 "$(RIME_STROKE_DIR)/stroke.schema.yaml" "$$rime_dest/stroke.schema.yaml"; \
		install -m 644 "$(RIME_STROKE_DIR)/stroke.dict.yaml" "$$rime_dest/stroke.dict.yaml"; \
		install -m 644 "$(RIME_WUBI_DIR)/wubi86.schema.yaml" "$$rime_dest/wubi86.schema.yaml"; \
		install -m 644 "$(RIME_WUBI_DIR)/wubi86.dict.yaml" "$$rime_dest/wubi86.dict.yaml"; \
		install -Dm644 ../../Resources/rime/lua/allinoneime_removed.lua "$$rime_dest/lua/allinoneime_removed.lua"; \
		install -Dm644 ../../Resources/rime/default.custom.yaml "$$rime_dest/default.custom.yaml"; \
		chmod -R u=rwX,go=rX "$$rime_dest"; \
	fi

clean:
	rm -rf $(BUILD)
