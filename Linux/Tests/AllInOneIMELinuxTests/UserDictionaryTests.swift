import AllInOneIMECore
import Foundation
import Testing

@testable import AllInOneIMELinux

/// The settings window's Dictionary page, headless: its entries round-trip through the core's
/// `PersonalDictionaryStore` (the store is pointed at a fixture Rime folder), and the store's own
/// files — its manifest, its table, the schema patch — are what hold them. The desktop acceptance
/// (round 10) drives the same store through the page and the engine.
@Suite(.serialized) struct UserDictionaryTests {
    /// A fixture Rime folder: a user folder (empty) and a shared folder with the smallest rime-ice
    /// the store's import reads (its schema, and its dictionary's header to flatten from).
    private struct Fixture {
        let user: URL
        let shared: URL

        init() throws {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("aioime-userdict-\(UUID().uuidString)")
            user = root.appendingPathComponent("user")
            shared = root.appendingPathComponent("shared")
            try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
            try "---\nname: rime_ice\nversion: \"1\"\nsort: by_weight\n...\n"
                .write(to: shared.appendingPathComponent("rime_ice.dict.yaml"), atomically: true, encoding: .utf8)
            try "# a schema\n".write(to: shared.appendingPathComponent("rime_ice.schema.yaml"),
                                     atomically: true, encoding: .utf8)
            LinuxUserDictionary.store = PersonalDictionaryStore(
                userDirectory: user, schema: shared.appendingPathComponent("rime_ice.schema.yaml"))
        }
    }

    @Test func entriesRoundTripThroughTheStore() throws {
        let fixture = try Fixture()
        #expect(try LinuxUserDictionary.entries().isEmpty)
        #expect(try LinuxUserDictionary.dictionaries().isEmpty)

        try LinuxUserDictionary.add(.init(text: "紫葡萄鲸", code: "zi pu tao jing"), config: .default)
        #expect(try LinuxUserDictionary.entries() == [.init(text: "紫葡萄鲸", code: "zi pu tao jing")])
        #expect(try LinuxUserDictionary.dictionaries().map(\.name) == [LinuxUserDictionary.dictionaryName])
        #expect(try LinuxUserDictionary.dictionaries().first?.entryCount == 1)
        // The schema patch names the wrapper dictionary, as an import from the Mac's Settings leaves it.
        let patch = try String(contentsOf: fixture.user.appendingPathComponent("rime_ice.custom.yaml"),
                               encoding: .utf8)
        #expect(patch.contains("translator/dictionary: allinoneime_personal"))

        // The same text and code again replaces (the weight is the new one's); another entry joins it.
        try LinuxUserDictionary.add(.init(text: "紫葡萄鲸", code: "zi pu tao jing", weight: "500"), config: .default)
        try LinuxUserDictionary.add(.init(text: "蓝莓象", code: "lan mei xiang"), config: .default)
        #expect(try LinuxUserDictionary.entries() == [
            .init(text: "紫葡萄鲸", code: "zi pu tao jing", weight: "500"),
            .init(text: "蓝莓象", code: "lan mei xiang"),
        ])

        try LinuxUserDictionary.remove(text: "紫葡萄鲸", code: "zi pu tao jing", config: .default)
        #expect(try LinuxUserDictionary.entries() == [.init(text: "蓝莓象", code: "lan mei xiang")])
        // The last one's removal removes the dictionary itself, through the store.
        try LinuxUserDictionary.remove(text: "蓝莓象", code: "lan mei xiang", config: .default)
        #expect(try LinuxUserDictionary.entries().isEmpty)
        #expect(try LinuxUserDictionary.dictionaries().isEmpty)
    }

    @Test func aListedDictionaryWithNoTableThrowsInsteadOfReadingEmpty() throws {
        let fixture = try Fixture()
        try LinuxUserDictionary.add(.init(text: "紫葡萄鲸", code: "zi pu tao jing"), config: .default)
        #expect(try LinuxUserDictionary.entries().count == 1)
        // The table goes missing under a manifest that still lists the dictionary: entries
        // must throw, and add must refuse rather than replace the whole dictionary.
        let folder = fixture.user.appendingPathComponent("allinoneime_personal")
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path)
        where name.hasSuffix(".dict.yaml") {
            try FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        #expect(throws: PersonalDictionaryError.self) { try LinuxUserDictionary.entries() }
        #expect(throws: PersonalDictionaryError.self) {
            try LinuxUserDictionary.add(.init(text: "蓝莓象", code: "lan mei xiang"), config: .default)
        }
        #expect(!LinuxUserDictionary.isValidToken("../../etc/passwd"))
        #expect(!LinuxUserDictionary.isValidToken("a/b"))
        #expect(LinuxUserDictionary.isValidToken("abc-123_X"))
    }

    @Test func invalidEntriesAreRefusedBeforeTheStore() throws {
        _ = try Fixture()
        #expect(throws: PersonalDictionaryError.self) {
            try LinuxUserDictionary.add(.init(text: "", code: "zi"), config: .default)
        }
        #expect(throws: PersonalDictionaryError.self) {
            try LinuxUserDictionary.add(.init(text: "词\t条", code: "ci tiao"), config: .default)
        }
        #expect(throws: PersonalDictionaryError.self) {
            try LinuxUserDictionary.add(.init(text: "词条", code: "Ci Tiao"), config: .default)
        }
        #expect(throws: PersonalDictionaryError.self) {
            try LinuxUserDictionary.add(.init(text: "词条", code: "ci tiao", weight: "-1"), config: .default)
        }
        #expect(try LinuxUserDictionary.entries().isEmpty)
    }
}
