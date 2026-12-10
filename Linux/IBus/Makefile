# Builds the Linux shell: the Swift package (../) first, then the IBus engine in C against its library.
#
#   make            debug build into ./build (allinoneime-ibus, its component XML and the core's resource bundle)
#   make CONFIG=release
#   make test       the Swift package's tests (the bridge's headless smoke tests)
#   make install    /usr/libexec/allinoneime-ibus + /usr/share/ibus/component/allinoneime.xml (DESTDIR honoured),
#                   plus level one's data (below) when its folder is at hand
#
# SWIFT is the toolchain's swift/swiftc (this shell is built with the Swift 6.4 toolchain); CC is any C compiler.
#
# Level one is librime 1.16.1, built from the official source release (with its lua, octagram and predict
# plugins) and installed under /usr/local: `pkg-config rime` finds it there, and its data is rime-ice's (the
# root Makefile pins the release: tag 2026.06.30 and its SHA-256). RIME_ICE_DIR is that release unpacked;
# install copies it to /usr/share/allinoneime/rime, where the engine reads it (`LinuxPaths.rimeSharedDir`).

SWIFT      ?= swift
SWIFTC     ?= swiftc
CC         ?= cc
CONFIG     ?= debug
BUILD      := build
PRODUCTS   := ../.build/out/Products/$(shell echo $(CONFIG) | sed 's/debug/Debug/;s/release/Release/')-linux-x86_64
IBUS_FLAGS := $(shell pkg-config --cflags ibus-1.0)
IBUS_LIBS  := $(shell pkg-config --libs ibus-1.0)
RIME_LIBS  := $(shell pkg-config --libs rime)
SECRET_LIBS := $(shell pkg-config --libs libsecret-1)
RIME_ICE_DIR ?= /tmp/rime-build/rime-ice
# The voice assets (whisper.cpp's binary and the small model the shell's recognizer runs): installed
# where the shell looks for them (/usr/local/share/allinoneime/voice, `LinuxSpeechRecognizer`). The
# whisper.cpp build tree lives outside this repo; point WHISPER_BUILD at it. Missing assets skip
# with a note — dictation then reports itself absent.
WHISPER_BUILD ?= $(HOME)/workspace/whisper-build

.PHONY: all swift test clean install
all: $(BUILD)/allinoneime-ibus $(BUILD)/allinoneime.xml

swift:
	cd .. && $(SWIFT) build -c $(CONFIG)

$(BUILD)/main.o: main.c aioime_bridge.h | swift $(BUILD)
	$(CC) $(IBUS_FLAGS) -Wall -c main.c -o $@

$(BUILD)/engine.o: engine.c aioime_bridge.h | swift $(BUILD)
	$(CC) $(IBUS_FLAGS) -Wall -c engine.c -o $@

# The package's merged per-target objects (the shell's library, the core and its C targets), linked by swiftc so
# the Swift runtime comes with them; the core's resource bundle goes beside the binary, where Bundle.module
# looks for it. `swift` is a regular prerequisite, not an order-only one: the objects it rebuilds are this
# target's real inputs (a Swift-only change relinks the engine), and make cannot name them before they exist.
$(BUILD)/allinoneime-ibus: $(BUILD)/main.o $(BUILD)/engine.o swift
	$(SWIFTC) $(BUILD)/main.o $(BUILD)/engine.o $(filter-out %Tests%,$(wildcard $(PRODUCTS)/*.o)) \
		$(IBUS_LIBS) $(RIME_LIBS) $(SECRET_LIBS) -lX11 -Xlinker -lstdc++ -o $@
	cp -r $(PRODUCTS)/AllInOneIME-Core_AllInOneIMECore.bundle $(BUILD)/

$(BUILD)/allinoneime.xml: allinoneime.xml | $(BUILD)
	sed 's|/usr/libexec/allinoneime-ibus|$(abspath $(BUILD))/allinoneime-ibus|' allinoneime.xml > $@

$(BUILD):
	mkdir -p $(BUILD)

test:
	cd .. && $(SWIFT) test

install: all
	install -Dm755 $(BUILD)/allinoneime-ibus $(DESTDIR)/usr/libexec/allinoneime-ibus
	install -Dm644 allinoneime.xml $(DESTDIR)/usr/share/ibus/component/allinoneime.xml
	cp -r $(PRODUCTS)/AllInOneIME-Core_AllInOneIMECore.bundle $(DESTDIR)/usr/libexec/
	install -Dm755 ../.build/$(CONFIG)/allinoneime-config $(DESTDIR)/usr/libexec/allinoneime-config
	install -Dm755 ../Settings/allinoneime-settings $(DESTDIR)/usr/libexec/allinoneime-settings
	install -Dm644 ../Settings/allinoneime-settings.desktop $(DESTDIR)/usr/share/applications/allinoneime-settings.desktop
	install -Dm644 allinoneime-reminders.desktop $(DESTDIR)/etc/xdg/autostart/allinoneime-reminders.desktop
	@if [ -f "$(WHISPER_BUILD)/src/build/bin/whisper-cli" ] && [ -f "$(WHISPER_BUILD)/ggml-small.bin" ]; then \
		echo "installing voice assets from $(WHISPER_BUILD)"; \
		install -d $(DESTDIR)/usr/local/share/allinoneime/voice; \
		install -m 755 "$(WHISPER_BUILD)/src/build/bin/whisper-cli" $(DESTDIR)/usr/local/share/allinoneime/voice/whisper-cli; \
		install -m 644 "$(WHISPER_BUILD)/ggml-small.bin" $(DESTDIR)/usr/local/share/allinoneime/voice/ggml-small.bin; \
	else \
		echo "note: no whisper.cpp build at WHISPER_BUILD=$(WHISPER_BUILD); voice assets skipped (dictation unavailable)"; \
	fi
	@if [ -d "$(RIME_ICE_DIR)" ]; then \
		echo "installing rime-ice data from $(RIME_ICE_DIR)"; \
		install -d $(DESTDIR)/usr/share/allinoneime/rime; \
		cp -r $(RIME_ICE_DIR)/. $(DESTDIR)/usr/share/allinoneime/rime/; \
		install -Dm644 ../../Resources/rime/lua/allinoneime_removed.lua $(DESTDIR)/usr/share/allinoneime/rime/lua/allinoneime_removed.lua; \
		install -Dm644 ../../Resources/rime/default.custom.yaml $(DESTDIR)/usr/share/allinoneime/rime/default.custom.yaml; \
	else \
		echo "note: no rime-ice data at RIME_ICE_DIR=$(RIME_ICE_DIR); level one has no data until it is put in /usr/share/allinoneime/rime"; \
	fi

clean:
	rm -rf $(BUILD)
