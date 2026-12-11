import AllInOneIMECore
import Foundation
import Testing

@testable import AllInOneIMELinux

/// The packaging contract (review batch 5): the .deb once shipped without rime data because the
/// Makefile's default data path was wrong and the miss was a log note, and uninstall once stranded
/// allinoneime-firstrun. These tests pin the agreements check-package.sh asserts at build time, so
/// a drift fails here even when nobody builds a package.
struct PackagingTests {
    /// The Linux folder, from this file's place in the tree (Tests/AllInOneIMELinuxTests/).
    private var linuxDir: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func read(_ relative: String) throws -> String {
        try String(contentsOf: linuxDir.appendingPathComponent(relative), encoding: .utf8)
    }

    @Test func manifestAndMakefileAgree() throws {
        let manifest = try read("packaging/installed-files.txt")
        let makefile = try read("IBus/Makefile")
        let paths = manifest.split(separator: "\n").compactMap { line -> String? in
            let parts = line.split(separator: " ")
            guard parts.count == 2, ["file", "dir", "purge-dir"].contains(parts[0]) else { return nil }
            return String(parts[1])
        }
        #expect(paths.contains("/usr/libexec/allinoneime-firstrun"))
        for path in paths where path != "/usr/local/share/allinoneime/voice" {
            #expect(makefile.contains(path), "Makefile does not install manifest path \(path)")
        }
        // The voice package's tree is never the from-source uninstall's to remove.
        #expect(!paths.contains("/usr/share/allinoneime/voice"))
        #expect(!paths.contains("/usr/share/allinoneime"))
        let uninstall = try read("packaging/uninstall.sh")
        #expect(uninstall.contains("installed-files.txt"))
    }

    @Test func rimeDataIsRequiredAndQuickShips() throws {
        let makefile = try read("IBus/Makefile")
        #expect(makefile.contains("RIME_ICE_DIR   ?= $(RIME_BUILD_DIR)/rime-ice"))
        #expect(makefile.contains("REQUIRE_RIME_DATA ?= 1"))
        for file in ["quick5.schema.yaml", "quick5.dict.yaml", "quick5.supplement.dict.yaml",
                     "cangjie5.base.dict.yaml", "essay.txt", "default.custom.yaml",
                     "allinoneime_removed.lua"] {
            #expect(makefile.contains(file), "Makefile install does not carry \(file)")
        }
        let check = try read("packaging/check-package.sh")
        #expect(check.contains("usr/share/allinoneime/rime/quick5.schema.yaml"))
        #expect(check.contains("usr/share/allinoneime/rime/rime_ice.schema.yaml"))
    }

    @Test func debDependsAndRpathAreHonest() throws {
        let build = try read("packaging/build-deb.sh")
        for dep in ["ibus-gtk3", "libx11-6", "alsa-utils", "libsecret-tools", "wl-clipboard",
                    "xdg-utils", "xclip", "libnotify-bin", "libglib2.0-0t64"] {
            #expect(build.contains(dep), "build-deb.sh Depends does not name \(dep)")
        }
        // The notification's D-Bus call links GIO (libglib2.0-0t64 above carries libgio;
        // libnotify-bin stays for the generic fallback), and the engine's link names its
        // object and libraries, as it names every target's.
        let makefile = try read("IBus/Makefile")
        #expect(makefile.contains("CNotify.o"))
        #expect(makefile.contains("gio-2.0"))
        #expect(build.contains("$ORIGIN/../lib/allinoneime"))
        #expect(build.contains("env -u LD_LIBRARY_PATH ldd"))
        #expect(!build.contains("LD_LIBRARY_PATH=\""))
        #expect(build.contains("DEBIAN/conffiles"))
        #expect(build.contains("ibus write-cache"))
        #expect(build.contains("patchelf"))
        // The build's output is shown: no make invocation is silenced.
        #expect(!build.contains(">/dev/null\n"))
    }

    @Test func voiceModelHashIsPinned() throws {
        let voice = try read("packaging/build-voice-deb.sh")
        #expect(voice.contains("WHISPER_MODEL_SHA256:-"))
        let pinned = voice.components(separatedBy: "WHISPER_MODEL_SHA256:-").last?
            .prefix(64) ?? ""
        #expect(pinned.count == 64 && pinned.allSatisfy { $0.isHexDigit })
        #expect(voice.contains("sha256sum \"$WHISPER_MODEL\""))
    }

    @Test func componentXmlMatchesAbout() throws {
        let xml = try read("IBus/allinoneime.xml")
        #expect(xml.contains("<version>\(AppVersion.string)</version>"))
        #expect(xml.contains("<license>FSL-1.1-ALv2</license>"))
        #expect(!xml.contains("<license>Apache</license>"))
    }

    @Test func dataDirIsNotDoubleNested() {
        #expect(LinuxPaths.dataDir == CorePaths.dataDir)
        #expect(!LinuxPaths.dataDir.path.hasSuffix("allinoneime/allinoneime"))
    }

    @Test func shippedSwiftHasNoForceShortcuts() throws {
        // Rule 7, for this shell: no try!/as!/force-unwrap in Sources. (The grep is textual; a
        // string literal containing one would need rewording, which is the point.)
        let sources = linuxDir.appendingPathComponent("Sources")
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        #expect(!files.isEmpty)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(!text.contains("try!"), "\(file.lastPathComponent) contains try!")
            #expect(!text.contains("as!"), "\(file.lastPathComponent) contains as!")
        }
    }
}
