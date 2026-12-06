import Darwin
import Foundation
import Synchronization
import Testing
import NetworkKit

private let tshark = "/opt/homebrew/bin/tshark"

/// A growing capture streamed into a real viewer's standard input, as the app does for
/// Wireshark (`-k -S -i -`). tshark reads stdin the same way and prints what it decoded, so
/// it stands in for the window. Runs only with HANALIMA_E2E=1 and tshark installed.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HANALIMA_E2E"] == "1"
    && FileManager.default.isExecutableFile(atPath: tshark)))
struct CaptureViewerEndToEndTests {
    @Test(.timeLimit(.minutes(2)))
    func tsharkDecodesEveryFrameWhileTheCaptureGrows() async throws {
        let final = FileManager.default.temporaryDirectory.appending(path: "viewer-\(UUID()).pcap")
        let partial = URL(filePath: final.path + ".partial")
        defer { for url in [final, partial] { try? FileManager.default.removeItem(at: url) } }
        try PcapFormat.fileHeader().write(to: partial)
        let writer = try FileHandle(forWritingTo: partial)
        try writer.seekToEnd()

        let pipe = Pipe(), output = Pipe()
        // As WiresharkViewer sets them: close-on-exec on both ends, no SIGPIPE.
        for fd in [pipe.fileHandleForWriting.fileDescriptor, pipe.fileHandleForReading.fileDescriptor] {
            try #require(fcntl(fd, F_SETFD, FD_CLOEXEC) == 0)
        }
        try #require(fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0)
        let viewer = Process()
        viewer.executableURL = URL(filePath: tshark)
        viewer.arguments = ["-l", "-n", "-i", "-", "-T", "fields", "-e", "arp.dst.proto_ipv4"]
        viewer.standardInput = pipe.fileHandleForReading
        viewer.standardOutput = output
        viewer.standardError = FileHandle.nullDevice
        try viewer.run()
        try pipe.fileHandleForReading.close()

        let decoded = Mutex((text: "", ended: false))
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            decoded.withLock { if data.isEmpty { $0.ended = true } else { $0.text += String(decoding: data, as: UTF8.self) } }
            if data.isEmpty { handle.readabilityHandler = nil }
        }
        defer { output.fileHandleForReading.readabilityHandler = nil }
        func lines() -> [String] { decoded.withLock { $0.text }.split(separator: "\n").map(String.init) }
        let follower = Task { await CaptureFollower.run(file: final.path, to: pipe.fileHandleForWriting, isFinished: { false }) }

        // ARP requests for 10.0.0.1…20. The first ten reach the viewer while the capture still grows.
        func write(_ range: ClosedRange<Int>) throws {
            for i in range {
                let arp: [UInt8] = [UInt8](repeating: 0xff, count: 6) + [2, 0, 0, 0, 0, 1, 8, 6, 0, 1, 8, 0, 6, 4, 0, 1,
                                    2, 0, 0, 0, 0, 1, 10, 0, 0, 99] + [UInt8](repeating: 0, count: 6) + [10, 0, 0, UInt8(i)]
                try writer.write(contentsOf: arp.withUnsafeBytes { PcapFormat.record($0, at: .now) })
            }
        }
        try write(1...10)
        let deadline = ContinuousClock.now + .seconds(20)
        while lines().count < 10, .now < deadline { try await Task.sleep(for: .milliseconds(100)) }
        #expect(lines() == (1...10).map { "10.0.0.\($0)" } && FileManager.default.fileExists(atPath: partial.path))
        try write(11...20)
        try writer.close()
        try FileManager.default.moveItem(at: partial, to: final)

        #expect(await follower.value == .completed)
        // tshark reads to the pipe's end, prints the rest and exits cleanly.
        let end = ContinuousClock.now + .seconds(20)
        while !decoded.withLock({ $0.ended }) || viewer.isRunning, .now < end { try await Task.sleep(for: .milliseconds(100)) }
        #expect(!viewer.isRunning && viewer.terminationStatus == 0)
        #expect(lines() == (1...20).map { "10.0.0.\($0)" }, "\(lines())")
    }
}
