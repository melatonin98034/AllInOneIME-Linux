import AllInOneIMECore
import Foundation
#if canImport(Glibc)
import Glibc
#endif
import Testing

@testable import AllInOneIMELinux

/// The eighth batch's regressions (the should-fix residue): the folder
/// digest charges over-limit files against its total budget and stamps a
/// symlink by its target, two wakes closing the wake gate do not deadlock,
/// a clipboard offer that cannot be listed hands a session nothing, a FIFO
/// at a store's name is left alone and a failed content comparison leaks no
/// descriptor, the shell's own folders are excluded from `@open` by path,
/// and concurrent open-history records land on disk in order.
@Suite struct ReviewFixesBatch8Tests {
    private func tempFolder(_ label: String) -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("aioime-batch8-\(label)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func makeSparse(_ url: URL, bytes: Int) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(bytes))
        try handle.close()
    }

    // MARK: Folder digest budget / symlink

    @Test func folderDigestChargesOversizedFilesAgainstTheBudget() throws {
        let folder = tempFolder("digest-budget")
        // Two sparse files past the per-file limit: neither is read, but
        // each charges the budget what reading it would have cost, so the
        // small file after them stamps by attributes instead of being
        // hashed — the total a digest reads stays bounded however many
        // huge files stand there.
        try makeSparse(folder.appendingPathComponent("a.bin"), bytes: 17 * 1024 * 1024)
        try makeSparse(folder.appendingPathComponent("b.bin"), bytes: 17 * 1024 * 1024)
        let small = folder.appendingPathComponent("c.txt")
        try Data("hello".utf8).write(to: small)
        let pinned = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: pinned], ofItemAtPath: small.path)
        let digest = LinuxRimeFollow.folderDigest(folder)
        #expect(digest.contains("a.bin=unreadable:"))
        #expect(digest.contains("b.bin=unreadable:"))
        #expect(digest.contains("c.txt=unreadable:"))
        // Same size, same mtime, different bytes: unhashed, so unseen.
        try Data("world".utf8).write(to: small)
        try FileManager.default.setAttributes([.modificationDate: pinned], ofItemAtPath: small.path)
        #expect(LinuxRimeFollow.folderDigest(folder) == digest)
    }

    @Test func folderDigestSeesASymlinkTargetChangeAtTheSameSize() throws {
        let folder = tempFolder("digest-link")
        let elsewhere = tempFolder("digest-target")
        let target = elsewhere.appendingPathComponent("dict.yaml")
        try Data("aaaa".utf8).write(to: target)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)],
            ofItemAtPath: target.path)
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent("dict.yaml"), withDestinationURL: target)
        let first = LinuxRimeFollow.folderDigest(folder)
        #expect(first.contains("dict.yaml=link:"))
        // Same size, new content, new mtime: the target's stamp moves.
        try Data("bbbb".utf8).write(to: target)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_700_000_100)],
            ofItemAtPath: target.path)
        #expect(LinuxRimeFollow.folderDigest(folder) != first)
    }

    // MARK: Wake gate

    @Test func wakeGateCloseFromTwoWakesDoesNotDeadlock() {
        let gate = WakeGate()
        let entered = LockedBox(0)
        let returned = LockedBox(0)
        let firsts = LockedBox<[Bool]>([])
        gate.wake = {
            entered.withLock { $0 += 1 }
            // Both wakes claimed and running before either closes: the
            // shape that deadlocked when each close waited the other out.
            let deadline = Date().addingTimeInterval(5)
            while entered.withLock({ $0 }) < 2, Date() < deadline {
                Thread.sleep(forTimeInterval: 0.01)
            }
            let first = gate.closeAndWait()
            firsts.withLock { $0.append(first) }
            returned.withLock { $0 += 1 }
        }
        let done = DispatchSemaphore(value: 0)
        for _ in 0..<2 {
            DispatchQueue.global().async {
                gate.deliver {}
                done.signal()
            }
        }
        #expect(done.wait(timeout: .now() + 5) == .success)
        #expect(done.wait(timeout: .now() + 5) == .success)
        #expect(returned.withLock { $0 } == 2)
        #expect(firsts.withLock { $0.filter { $0 }.count } == 1)
        #expect(gate.isClosed)
        // A later close from outside a wake still answers, and no wake
        // is called after the close.
        #expect(!gate.closeAndWait())
        gate.deliver {}
        #expect(entered.withLock { $0 } == 2)
    }

    // MARK: Clipboard unknown targets

    @Test func clipboardUnknownTargetsHandASessionNothing() {
        let read = ClipboardRead<String>.value("secret")
        if case .failed = LinuxClipboard.recheck(read, before: nil, after: ["text/plain"]) {
        } else { Issue.record("an unlistable offer before the read must discard it") }
        if case .failed = LinuxClipboard.recheck(read, before: ["text/plain"], after: nil) {
        } else { Issue.record("an unlistable offer after the read must discard it") }

        let reads = LockedBox(0)
        let unknown = LinuxClipboard.contentForSession(
            before: nil,
            targetsAfter: { ["text/plain"] },
            readImage: { reads.withLock { $0 += 1 }; return .value(Data([0x89])) },
            readText: { reads.withLock { $0 += 1 }; return .value("secret") })
        #expect(unknown == .none)
        #expect(reads.withLock { $0 } == 0)  // the unchecked reads never ran

        let concealed = LinuxClipboard.contentForSession(
            before: ["text/plain", "x-kde-passwordManagerHint"],
            targetsAfter: { ["text/plain"] },
            readImage: { reads.withLock { $0 += 1 }; return .empty },
            readText: { reads.withLock { $0 += 1 }; return .value("secret") })
        #expect(concealed == .none)
        #expect(reads.withLock { $0 } == 0)

        let clean = LinuxClipboard.contentForSession(
            before: ["text/plain"],
            targetsAfter: { ["text/plain"] },
            readImage: { .empty },
            readText: { .value("hello") })
        #expect(clean == .text("hello"))
    }

    // MARK: Private files

    @Test func moveAsideCorruptLeavesAFifoAlone() throws {
        let folder = tempFolder("fifo")
        let fifo = folder.appendingPathComponent("store.json")
        #expect(mkfifo(fifo.path, 0o600) == 0)
        // Completing is the assertion (no hang on opening the FIFO); it is
        // left whole for the caller to refuse to overwrite.
        #expect(LinuxPrivateFiles.moveAsideCorrupt(fifo) == nil)
        var info = stat()
        #expect(lstat(fifo.path, &info) == 0)
        #expect((info.st_mode & S_IFMT) == S_IFIFO)
        let regular = folder.appendingPathComponent("regular.json")
        try Data("x".utf8).write(to: regular)
        #expect(!LinuxPrivateFiles.filesHaveSameContent(fifo, regular))
        #expect(!LinuxPrivateFiles.filesHaveSameContent(regular, fifo))
    }

    @Test func filesHaveSameContentLeaksNoDescriptorOnFailure() throws {
        let folder = tempFolder("fd-leak")
        let present = folder.appendingPathComponent("present.bin")
        let twin = folder.appendingPathComponent("twin.bin")
        let other = folder.appendingPathComponent("other.bin")
        try Data("same bytes".utf8).write(to: present)
        try Data("same bytes".utf8).write(to: twin)
        try Data("diff bytes".utf8).write(to: other)
        #expect(LinuxPrivateFiles.filesHaveSameContent(present, twin))
        #expect(!LinuxPrivateFiles.filesHaveSameContent(present, other))
        func descriptorCount() -> Int {
            (try? FileManager.default.contentsOfDirectory(atPath: "/proc/self/fd").count) ?? -1
        }
        let before = descriptorCount()
        #expect(before > 0)
        let missing = folder.appendingPathComponent("missing.bin")
        // The first file opens, the second fails: the first descriptor
        // must still be closed, every time. A leak would add one per call;
        // the slack only covers other tests' transient descriptors.
        for _ in 0..<300 {
            #expect(!LinuxPrivateFiles.filesHaveSameContent(present, missing))
        }
        #expect(descriptorCount() <= before + 50)
    }

    // MARK: Own-store exclusion

    @Test func ownStoreFoldersAreExcludedByPathInWalkAndHistory() throws {
        let folder = tempFolder("own-folders")
        for sub in ["notes", "clipboard-images", "rime", "rime-pack-data", "voice"] {
            let dir = folder.appendingPathComponent(sub, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("own".utf8).write(to: dir.appendingPathComponent("inside.txt"))
            // The history judgement is the walk's: a nested own path is
            // excluded however it is reached.
            #expect(LinuxOpenSearch.isOwnStoreFile(
                dir.appendingPathComponent("inside.txt").path, ownDirectories: [folder]))
            #expect(LinuxOpenSearch.isOwnStoreFile(dir.path, ownDirectories: [folder]))
        }
        try Data("lock".utf8).write(to: folder.appendingPathComponent("anything.lock"))
        try Data("mine".utf8).write(to: folder.appendingPathComponent("notes.txt"))
        try Data("mine".utf8).write(to: folder.appendingPathComponent("keep.txt"))
        let sub = folder.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: sub.appendingPathComponent("inside.lock"))

        #expect(LinuxOpenSearch.isOwnStoreFile(
            folder.appendingPathComponent("anything.lock").path, ownDirectories: [folder]))
        #expect(!LinuxOpenSearch.isOwnStoreFile(
            folder.appendingPathComponent("notes.txt").path, ownDirectories: [folder]))
        #expect(!LinuxOpenSearch.isOwnStoreFile(
            sub.appendingPathComponent("inside.lock").path, ownDirectories: [folder]))
        // The same names outside the own directories are the user's.
        let elsewhere = tempFolder("not-own")
        #expect(!LinuxOpenSearch.isOwnStoreFile(
            elsewhere.appendingPathComponent("notes/diary.md").path, ownDirectories: [folder]))

        let (found, _) = LinuxOpenSearch.walk(roots: [folder], ownDirectories: [folder])
        let relative = Set(found.map { String($0.path.dropFirst(folder.path.count + 1)) })
        #expect(relative == ["keep.txt", "notes.txt", "sub", "sub/inside.lock"])
    }

    // MARK: Open history order

    @Test func openHistoryConcurrentRecordsLandOnDiskInOrder() {
        let folder = tempFolder("open-history")
        let file = folder.appendingPathComponent("open-history.json")
        let history = LinuxOpenHistory(file: file)
        DispatchQueue.concurrentPerform(iterations: 60) { index in
            history.record("/some/item-\(index).txt")
        }
        let inMemory = history.load().entries.map(\.path)
        #expect(inMemory.count == 60)
        #expect(Set(inMemory).count == 60)
        // The file holds the same order memory does: no older snapshot
        // landed after a newer one.
        let reloaded = LinuxOpenHistory(file: file).load().entries.map(\.path)
        #expect(reloaded == inMemory)
    }
}
