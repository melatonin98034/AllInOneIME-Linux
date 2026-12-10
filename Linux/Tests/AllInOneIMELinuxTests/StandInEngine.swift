import AllInOneIMECore
import Foundation

/// Level one's stand-in, the tests' engine only (it lives in the test target: no production fallback
/// ships — the shell's engine is `RimeEngine`, the `SessionBridge` convenience init's default): hand
/// one of these to `SessionBridge` and level one is this again, no other change. The core's `AllInOneIMERime` is in the core's package
/// only where librime is built (today macOS and Windows; the core's Package.swift leaves the product out on
/// Linux), so this shell carries its own wrapper (`CRimeLinux` + `RimeEngine`). This stand-in is the core's
/// tests' `FakeEngine` (Core/Tests/AllInOneIMETestSupport) under a shell's name: the same whole-input
/// candidates from a tiny dictionary, fed the same X11 keysyms (`RimeKey`), so the bridge, the panel and the
/// composer run end to end without librime's data or deployment. Its dictionary is three words; it is
/// scaffolding, not a pinyin engine, and says so wherever it is described.
public final class StandInEngine: PinyinEngine {
    public var dictionary = [
        "nihao": ["你好", "拟好"],
        "wo": ["我", "窝"],
        "jintian": ["今天", "金天"],
    ]
    public var input = ""
    public var highlighted = 0
    public var ascii = false
    private var pendingCommit: String?

    public init() {}

    public func candidates() -> [String] { menu().words }

    /// The candidates for the input and how many letters picking one uses up: a whole-input entry, else (like Rime's
    /// partial candidates) the longest known prefix, else the letters as typed.
    public func menu() -> (words: [String], length: Int) {
        guard !input.isEmpty else { return ([], 0) }
        if let words = dictionary[input] { return (words, input.count) }
        for n in stride(from: input.count - 1, to: 0, by: -1) {
            if let words = dictionary[String(input.prefix(n))] { return (words, n) }
        }
        return ([input], input.count)
    }

    public func processKey(_ keycode: Int32, mask: Int32) -> Bool {
        if ascii { return false }
        let composing = !input.isEmpty
        switch keycode {
        case 0x61...0x7A:
            input.append(Character(Unicode.Scalar(UInt8(keycode))))
            highlighted = 0
            return true
        case RimeKey.space where composing: return select(highlighted)
        case 0x31...0x35 where composing: return select(Int(keycode - 0x31))
        case RimeKey.returnKey where composing:
            emit(input)
            input = ""
            return true
        case RimeKey.backSpace where composing:
            input.removeLast()
            return true
        case RimeKey.escape where composing:
            input = ""
            return true
        case RimeKey.down where composing:
            highlighted = min(highlighted + 1, candidates().count - 1)
            return true
        case 0x2C:  // ','
            if composing { emit(candidates()[highlighted]); input = "" }
            emit("，")
            return true
        default:
            return composing
        }
    }

    private func select(_ index: Int) -> Bool {
        let (all, length) = menu()
        guard all.indices.contains(index) else { return true }
        emit(all[index])
        input.removeFirst(length)
        highlighted = 0
        return true
    }

    private func emit(_ s: String) { pendingCommit = (pendingCommit ?? "") + s }

    public func takeCommit() -> String? {
        defer { pendingCommit = nil }
        return pendingCommit
    }

    public func snapshot() -> EngineSnapshot {
        EngineSnapshot(
            isComposing: !input.isEmpty, preedit: input, cursor: input.count,
            candidates: candidates().enumerated().map { EngineCandidate(label: String($0.offset + 1), text: $0.element) },
            highlighted: highlighted, isAsciiMode: ascii)
    }

    public func selectCandidate(onPage index: Int) -> Bool {
        guard !input.isEmpty, candidates().indices.contains(index) else { return false }
        return select(index)
    }

    public func deleteCandidate(onPage index: Int) -> Bool {
        guard !input.isEmpty, candidates().indices.contains(index) else { return false }
        if var words = dictionary[input] {
            words.append(words.remove(at: index))
            dictionary[input] = words
        }
        highlighted = 0
        return true
    }

    /// Like librime: the highlighted candidate, then any letters it doesn't cover, as typed.
    public func commitComposition() -> String? {
        guard !input.isEmpty else { return nil }
        let (all, length) = menu()
        emit(all[min(highlighted, all.count - 1)])
        emit(String(input.dropFirst(length)))
        input = ""
        highlighted = 0
        return takeCommit()
    }

    public var rawInput: String { input }
    public func clearComposition() { input = "" }
    public func setAsciiMode(_ on: Bool) { ascii = on }
}
