import Darwin
import Foundation
import Synchronization
import Testing
import NetworkKit

struct CaptureFollowerTests {
    private struct Fixture {
        let final = FileManager.default.temporaryDirectory.appending(path: "capture-\(UUID()).pcap")
        var partial: URL { final.appendingPathExtension("partial") }
        let pipe = Pipe()

        init() throws {
            try #require(fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0)
        }

        func cleanUp() {
            try? FileManager.default.removeItem(at: partial)
            try? FileManager.default.removeItem(at: final)
        }

        func follow(isFinished: @escaping @Sendable () -> Bool) -> Task<CaptureFollower.Result, Never> {
            // On its own thread: the test reads the pipe while it writes.
            Task {
                await CaptureFollower.run(file: final.path, to: pipe.fileHandleForWriting, isFinished: isFinished,
                                          sleep: { Thread.sleep(forTimeInterval: 0.005) })
            }
        }
    }

    @Test func streamsFromHeaderThroughAppendAndRename() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let header = PcapFormat.fileHeader()
        try header.write(to: fixture.partial)
        let writer = try FileHandle(forWritingTo: fixture.partial)
        try writer.seekToEnd()

        // Nobody says it ended: the rename alone does.
        let follower = fixture.follow { false }
        defer { follower.cancel() }
        let reader = fixture.pipe.fileHandleForReading
        #expect(try await blocking { try reader.read(upToCount: header.count) } == header)

        let record = Data(repeating: 0xab, count: 60).withUnsafeBytes { PcapFormat.record($0, at: .now) }
        try writer.write(contentsOf: record)
        #expect(try await blocking { try reader.read(upToCount: record.count) } == record)

        // The last batch spans several reads. It must drain even if the end is observed immediately.
        let large = Data(repeating: 0xcd, count: Int(PcapFormat.snaplen)).withUnsafeBytes { PcapFormat.record($0, at: .now) }
        let tail = large + record + large
        try writer.write(contentsOf: tail)
        try writer.close()
        try FileManager.default.moveItem(at: fixture.partial, to: fixture.final)

        #expect(try await blocking { try reader.readToEnd() } == tail)
        #expect(await follower.value == .completed)
    }

    /// A helper that went away never renames the file: the caller's word ends it, after what was written.
    @Test func endsWithoutTheRenameWhenTold() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let data = PcapFormat.fileHeader() + Data(repeating: 1, count: 100)
        try data.write(to: fixture.partial)
        let follower = fixture.follow { true }
        #expect(try await blocking { try fixture.pipe.fileHandleForReading.readToEnd() } == data)
        #expect(await follower.value == .completed)
    }

    /// Once renamed, the capture has ended even if the final file is moved on before the viewer
    /// drained it (the user tidies the Captures folder while Wireshark lags).
    @Test func endsWhenTheFinalFileMovesOnBeforeTheDrain() async throws {
        let fixture = try Fixture()
        let moved = URL(filePath: fixture.final.path + ".moved")
        defer { fixture.cleanUp(); try? FileManager.default.removeItem(at: moved) }
        let data = PcapFormat.fileHeader() + Data(repeating: 7, count: 1024 * 1024)
        try data.write(to: fixture.partial)
        let follower = fixture.follow { false }
        defer { follower.cancel() }
        let reader = fixture.pipe.fileHandleForReading
        try FileManager.default.moveItem(at: fixture.partial, to: fixture.final)
        // A few chunks later the follower has seen the final name.
        let head = try await blocking { try reader.read(upToCount: 256 * 1024) } ?? Data()
        try FileManager.default.moveItem(at: fixture.final, to: moved)
        // A follower that missed the end would wait forever: stop it, so the test fails instead.
        let watchdog = Task { try await Task.sleep(for: .seconds(10)); follower.cancel() }
        defer { watchdog.cancel() }
        let rest = try await blocking { try reader.readToEnd() } ?? Data()
        #expect(head + rest == data)
        #expect(await follower.value == .completed)
    }

    @Test func opensFinalFileWhenAlreadyFinished() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let data = PcapFormat.fileHeader()
        try data.write(to: fixture.final)
        let follower = fixture.follow { true }
        #expect(await follower.value == .completed)
        #expect(try await blocking { try fixture.pipe.fileHandleForReading.readToEnd() } == data)
    }

    @Test func closedReaderReturnsWithoutSIGPIPE() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try PcapFormat.fileHeader().write(to: fixture.partial)
        try fixture.pipe.fileHandleForReading.close()
        let follower = fixture.follow { false }
        #expect(await follower.value == .viewerClosed)
    }

    @Test func noticesReaderClosingWhileCaptureIsIdle() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let header = PcapFormat.fileHeader()
        try header.write(to: fixture.partial)
        let deadline = ContinuousClock.now + .seconds(3)
        let follower = fixture.follow { .now >= deadline }
        let reader = fixture.pipe.fileHandleForReading
        #expect(try await blocking { try reader.read(upToCount: header.count) } == header)
        try reader.close()
        #expect(await follower.value == .viewerClosed)
    }

    @Test func cancellationClosesOutputEvenWhenReaderStopsDraining() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try Data(count: 1024 * 1024).write(to: fixture.partial)
        let follower = fixture.follow { false }
        let reader = fixture.pipe.fileHandleForReading
        #expect(try await blocking { try reader.read(upToCount: 1) } == Data([0]))
        follower.cancel()
        #expect(await follower.value == .cancelled)
        _ = try await blocking { try reader.readToEnd() }
    }

    @Test func refusesSymlinkEvenWhenFinalFileExists() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try PcapFormat.fileHeader().write(to: fixture.final)
        try FileManager.default.createSymbolicLink(at: fixture.partial, withDestinationURL: fixture.final)
        let follower = fixture.follow { true }
        guard case .failed = await follower.value else {
            Issue.record("Expected opening a symbolic link to fail")
            return
        }
        #expect(try await blocking { try fixture.pipe.fileHandleForReading.readToEnd() } == nil)
    }
}

/// A blocking read on a thread of its own: the follower's task needs the cooperative pool, which
/// the test's reads must not hold.
private func blocking<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        Thread.detachNewThread { continuation.resume(with: Result { try body() }) }
    }
}
