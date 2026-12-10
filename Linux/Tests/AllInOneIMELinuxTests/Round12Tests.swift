import AllInOneIMECore
import Foundation
import Testing

@testable import AllInOneIMELinux

/// The twelfth round's pieces, driven headless: the digest a kept image is named by, a PNG's size,
/// clipboard images in the store and the recorder, the WAV pieces voice partials are made of, and
/// the language pack's scheme data linked where librime reads it. The desktop acceptance (round 12)
/// drives the same paths live.
@Suite struct Round12Tests {
    /// A small real PNG: the 1×1 the recorders meet, with a body after its header.
    private func png(width: Int, height: Int) -> Data {
        var data = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        func u32(_ value: Int) { data.append(contentsOf: [UInt8((value >> 24) & 0xFF), UInt8((value >> 16) & 0xFF),
                                                          UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]) }
        u32(13)
        data.append(contentsOf: "IHDR".utf8)
        u32(width)
        u32(height)
        data.append(contentsOf: [8, 6, 0, 0, 0])
        data.append(contentsOf: [0, 0, 0, 0])  // the CRC, unread here
        return data
    }

    @Test func sha256MatchesTheStandardsVectors() {
        #expect(LinuxSHA256.hexDigest(of: Data()) ==
                "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(LinuxSHA256.hexDigest(of: Data("abc".utf8)) ==
                "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(LinuxSHA256.hexDigest(of: Data("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)) ==
                "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
    }

    @Test func pngDimensionsComeFromItsHeader() {
        #expect(LinuxPNG.dimensions(png(width: 800, height: 600))?.width == 800)
        #expect(LinuxPNG.dimensions(png(width: 800, height: 600))?.height == 600)
        #expect(LinuxPNG.dimensions(Data("not a png at all".utf8)) == nil)
        #expect(!LinuxPNG.isPNG(Data([0x89, 0x50])))
    }

    @Test func theStoreKeepsAnImageWithItsFactsAndData() {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("aioime-clipboard-test-\(UUID().uuidString).json")
        let store = ClipboardHistoryStore(file: file)
        let image = png(width: 640, height: 480)
        let t0 = Date(timeIntervalSince1970: 3_000)
        store.record(text: "words", at: t0, keeping: 20)
        store.record(image: image, at: t0.addingTimeInterval(10), keeping: 20)

        let items = store.items()
        #expect(items.count == 2)
        #expect(items.first?.image?.width == 640)
        #expect(items.first?.image?.height == 480)
        #expect(items.first?.image?.bytes == image.count)
        #expect(items.first?.text == "")  // an image copy's text is empty; the panel words it from the facts
        #expect(store.newestImageID == LinuxSHA256.hexDigest(of: image))
        #expect(store.newestText == nil)  // the newest is the image, not a text
        #expect(store.imageData(id: LinuxSHA256.hexDigest(of: image)) == image)

        // The same image again stands first again, once; trimming takes its file with it.
        store.record(image: image, at: t0.addingTimeInterval(20), keeping: 20)
        #expect(store.items().count == 2)
        store.record(text: "newer", at: t0.addingTimeInterval(30), keeping: 1)
        #expect(store.items().map(\.text) == ["newer"])
        #expect(store.imageData(id: LinuxSHA256.hexDigest(of: image)) == nil)
    }

    @Test func theRecorderKeepsACopiedImage() {
        let store = ClipboardHistoryStore(file: FileManager.default.temporaryDirectory
            .appendingPathComponent("aioime-clipboard-test-\(UUID().uuidString).json"))
        let image = png(width: 10, height: 10)
        let clipboardImage = LockedBox<Data?>(nil)
        let recorder = LinuxClipboardRecorder(
            store: store, read: { .empty },
            readImage: { clipboardImage.withLock { $0 }.map { ClipboardRead.value($0) } ?? .empty },
            targets: { ["image/png"] }, canRead: { true },
            loadConfig: { .default }, now: { Date(timeIntervalSince1970: 700) })
        recorder.pollOnce()  // seeds: what the clipboard already held is not a copy it saw
        #expect(store.isEmpty)
        clipboardImage.withLock { $0 = image }
        recorder.pollOnce()
        #expect(store.items().first?.image?.width == 10)
        #expect(recorder.currentClipboardImageID == LinuxSHA256.hexDigest(of: image))
        recorder.pollOnce()  // unchanged: kept once
        #expect(store.items().count == 1)
    }

    @Test func wavWrapAndParseRoundTrip() {
        let pcm = Data((0..<3200).map { UInt8($0 % 251) })
        let wav = LinuxWAV.wrap(pcm: pcm, sampleRate: 16000)
        let parsed = LinuxWAV.pcm(of: wav)
        #expect(parsed?.pcm == pcm)
        #expect(parsed?.sampleRate == 16000)
        #expect(LinuxWAV.prefix(of: pcm, fraction: 0.5).count == 1600)
        #expect(LinuxWAV.prefix(of: pcm, fraction: 0.333).count % 2 == 0)  // whole samples only
        #expect(LinuxWAV.pcm(of: Data("nope".utf8)) == nil)
    }

    @Test func thePacksSchemeDataIsLinkedWhereRimeReadsIt() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aioime-pack-test-\(UUID().uuidString)")
        let store = LanguagePackStore(directory: root.appendingPathComponent("packs"))
        let folder = store.folder(.chinesePinyin)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("build"),
                                                withIntermediateDirectories: true)
        // The least of an installed pack: its record and what installing checks for, plus Quick's files.
        let record = LanguagePackRecord(id: "zh-pinyin", version: "1.1.0", source: .library)
        try JSONEncoder().encode(record).write(to: folder.appendingPathComponent("install.json"))
        for name in ["pack.json", "default.yaml", "rime_ice.schema.yaml", "build/rime_ice.table.bin"]
            + PinyinScheme.quickData {
            try Data("x".utf8).write(to: folder.appendingPathComponent(name))
        }
        let userDir = root.appendingPathComponent("rime-user")
        let placed = LinuxPackRimeData.link(into: userDir, store: store)
        #expect(placed.contains("quick5.schema.yaml"))
        #expect(LinuxPackRimeData.quickAvailable(shared: root.appendingPathComponent("none"), userDir: userDir))
        let destination = try FileManager.default.destinationOfSymbolicLink(
            atPath: userDir.appendingPathComponent("quick5.schema.yaml").path)
        #expect(destination == folder.appendingPathComponent("quick5.schema.yaml").path)
        // Again: the link stands, nothing is remade or lost.
        #expect(LinuxPackRimeData.link(into: userDir, store: store).contains("quick5.schema.yaml"))
    }
}

@testable import AllInOneIMELinux
import AllInOneIMECore
import Foundation
import Testing

@Suite struct SchemaListProbeTests {
    @Test func applyQuickOverThePacksCopiedList() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aioime-schemalist-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // The pack's own default.custom.yaml, as librime's first deployment copies it in.
        let packCopy = "# Written by AllInOneIME: only the full-pinyin schema is used (its dictionaries are prebuilt\n"
            + "# into the app bundle, so deployment on first use is quick).\npatch:\n  schema_list:\n    - schema: rime_ice\n"
        try Data(packCopy.utf8).write(to: dir.appendingPathComponent("default.custom.yaml"))
        try Data("schema: {}\n".utf8).write(to: dir.appendingPathComponent("quick5.schema.yaml"))
        let outcome = try PinyinScheme.applySchemaList(.quick, userDir: dir, sharedData: dir)
        #expect(outcome == .written)
        let text = try String(contentsOf: dir.appendingPathComponent("default.custom.yaml"), encoding: .utf8)
        #expect(text.contains("quick5"))
    }
}
