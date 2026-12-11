import Foundation
import Testing

@testable import AllInOneIMELinux

/// How a clipboard tool is run and waited for: wl-copy, xclip and xsel leave a process behind
/// that serves the copy, and every look of the history's poll runs a tool.
struct ClipboardToolRunTests {
    @Test func aToolThatLeavesAProcessBehindEndsAtOnce() {
        // As wl-copy does: the tool exits, a process it started lives on with its descriptors.
        let tool = LinuxClipboard.Tool(path: "/bin/sh", arguments: ["-c", "sleep 5 & exit 0"])
        let started = Date()
        let result = LinuxClipboard.run(tool, input: Data("copied".utf8), outputLimit: 0)
        #expect(Date().timeIntervalSince(started) < 1.5)
        #expect(!result.failed)
        #expect(result.status == 0)
    }

    @Test func aToolsExitStatusIsReported() {
        let tool = LinuxClipboard.Tool(path: "/bin/sh", arguments: ["-c", "exit 3"])
        let result = LinuxClipboard.run(tool, input: nil, outputLimit: 0)
        #expect(!result.failed)
        #expect(result.status == 3)
    }

    @Test func runningToolsLeaksNoDescriptors() {
        func descriptorCount() -> Int {
            (try? FileManager.default.contentsOfDirectory(atPath: "/proc/self/fd").count) ?? -1
        }
        let tool = LinuxClipboard.Tool(path: "/bin/echo", arguments: ["text/plain"])
        // Warm up: Foundation's own descriptors (its process monitor) open on first use.
        _ = LinuxClipboard.run(tool, input: nil, outputLimit: 1024)
        Thread.sleep(forTimeInterval: 0.2)
        let before = descriptorCount()
        #expect(before > 0)
        for _ in 0..<300 {
            let result = LinuxClipboard.run(tool, input: nil, outputLimit: 1024)
            #expect(String(data: result.output, encoding: .utf8) == "text/plain\n")
        }
        // The Processes are let go of on a global queue once Foundation has seen each end.
        let deadline = Date().addingTimeInterval(5)
        while descriptorCount() > before + 50, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        // A leak keeps at least one descriptor per run; the slack covers other tests' transient ones.
        #expect(descriptorCount() <= before + 50)
    }
}
