import Foundation
import Testing
@testable import LimaKit

struct BootRecordTests {
    private func event(_ status: String) -> String {
        #"{"time":"2026-12-29T08:54:10.875393+09:00","status":{\#(status)}}"# + "\n"
    }
    private func requirement(_ step: Int, _ what: String, _ state: String = "") -> String {
        #""requirementProgress":{"step":\#(step),"total":5,"description":"\#(what)"\#(state)}"#
    }
    /// Handed over in small pieces, so lines are cut anywhere.
    private func phase(_ log: String, chunk: Int = 7) -> BootRecord.Phase {
        var rest = Data(log.utf8)[...]
        return BootRecord.phase {
            defer { rest = rest.dropFirst(chunk) }
            return rest.isEmpty ? nil : Data(rest.prefix(chunk))
        }
    }

    @Test func aBootSaysWhatItWaitsFor() {
        #expect(phase("") == .booting(nil))  // the first event takes some ten seconds
        let first = event(#""sshLocalPort":57184"#)
        #expect(phase(first) == .booting(nil))
        let waiting = first + event(requirement(1, "ssh"))
        let ssh = WatchEvent.RequirementProgress(step: 1, total: 5, description: "ssh")
        #expect(phase(waiting) == .booting(ssh))
        // An event without one (a port forward) leaves it; its end, met or not, clears it.
        #expect(phase(waiting + first) == .booting(ssh))
        #expect(phase(waiting + event(requirement(1, "ssh", #","done":true"#))) == .booting(nil))
        #expect(phase(waiting + event(requirement(1, "ssh", #","failed":true"#))) == .booting(nil))
    }

    @Test func readyLateAndDegraded() {
        let ready = event(requirement(1, "ssh")) + event(#""running":true"#)
        #expect(phase(ready) == .running)
        #expect(phase(ready + event(#""running":true,"portForward":{"type":"forwarding"}"#)) == .running)
        #expect(phase(event(#""running":true,"degraded":true,"errors":["failed to\nmount","second"]"#)) == .degraded(["failed to mount", "second"]))
        #expect(phase(String(ready.dropLast())) == .running)
        // Far down the log, after megabytes of cloud-init's output.
        let long = String(repeating: event(#""cloudInitProgress":{"logLine":"\#(String(repeating: "x", count: 4000))"}"#), count: 500)
        #expect(phase(long + ready, chunk: 64 * 1024) == .running)
        // A line that isn't JSON, or half of one, is passed over.
        #expect(phase("not json\n\n" + ready + #"{"time":"2026"#) == .running)
    }

    @Test func eachStartsLogIsAnotherBootAndLinksAreNotRead() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "bootrecord-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(BootRecord(instanceDir: dir) == nil)
        let log = dir.appending(path: "ha.stdout.log")
        let before = Date.now
        try Data().write(to: log)
        let booting = try #require(BootRecord(instanceDir: dir))
        #expect(booting.phase == .booting(nil) && booting.startedAt >= before)
        let handle = try FileHandle(forWritingTo: log)
        try handle.write(contentsOf: Data(event(#""running":true"#).utf8))
        try handle.close()
        let running = try #require(BootRecord(instanceDir: dir))
        #expect(running.phase == .running && running.startedAt == booting.startedAt)
        // Lima removes the log and makes it anew.
        try FileManager.default.moveItem(at: log, to: dir.appending(path: "old"))
        try Data().write(to: log)
        #expect(try #require(BootRecord(instanceDir: dir)).startedAt > running.startedAt)

        try FileManager.default.removeItem(at: log)
        try FileManager.default.createSymbolicLink(at: log, withDestinationURL: dir.appending(path: "old"))
        #expect(BootRecord(instanceDir: dir) == nil)
    }

    /// A guest can make the log before "running" long: it is read once.
    @Test func aBootThatIsOverIsntReadAgain() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "bootrecord-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = dir.appending(path: "ha.stdout.log")
        func write(_ text: String) throws {  // into the same file
            let handle = try FileHandle(forWritingTo: log)
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: Data(text.utf8))
        }
        #expect(FileManager.default.createFile(atPath: log.path, contents: nil))
        let booting = try #require(BootRecord(instanceDir: dir))
        try write(event(#""running":true"#))
        let over = try #require(BootRecord(instanceDir: dir, last: booting))
        #expect(over.phase == .running)
        try write("")
        #expect(BootRecord(instanceDir: dir, last: over) == over)
        #expect(BootRecord(instanceDir: dir)?.phase == .booting(nil))
        // The next boot has a new file.
        try FileManager.default.removeItem(at: log)
        try Data().write(to: log)
        #expect(BootRecord(instanceDir: dir, last: over)?.phase == .booting(nil))
    }
}
