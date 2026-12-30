import Foundation
import Testing
@testable import LimaKit

/// The readings behind the performance graphs, on a real VM: the VZ service that runs the
/// guest is found by its open disk, its CPU time and disk writes follow a load in the guest,
/// and the guest's memory script prints readings. Alpine on vz, one boot, about a minute.
/// Run with `HANALIMA_E2E=1 swift test --filter PerformanceEndToEnd`.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HANALIMA_E2E"] == "1"))
struct PerformanceEndToEndTests {
    let vm = "hanalima-e2e-perf"
    let client = LimaClient(limactlURL: LimaClient.locate()!)

    @Test(.timeLimit(.minutes(10)))
    func hostCountersAndGuestMemory() async throws {
        _ = try? await drain(client.delete(vm, force: true))
        defer { E2ECleanup.deleteInstances([vm]) }
        _ = try await drain(client.create(CreateOptions(name: vm, template: "alpine", cpus: 1, memoryGiB: 1,
                                                        diskGiB: 10, vmType: .vz, mountNone: true)))
        _ = try await drain(client.start(vm))
        let dir = try #require(try await client.list().first { $0.name == vm }).instanceDir

        let pid = try #require(VMProcess.vzServicePID(instanceDir: dir))
        let before = try #require(VMProcess.reading(instanceDir: dir, qemuPID: nil, known: nil))
        #expect(before.pid == pid)

        // Five seconds of one busy CPU and 100 MB written to the disk.
        for try await _ in client.runScript(in: vm, script: """
            timeout 5 sh -c 'while :; do :; done'
            dd if=/dev/urandom of=/root/hanalima-perf bs=1M count=100 2>/dev/null; sync
            """, asRoot: true) {}
        let after = try #require(VMProcess.reading(instanceDir: dir, qemuPID: nil, known: before))
        #expect(after.start == before.start)
        #expect(after.cpuSeconds - before.cpuSeconds > 3, "\(before.cpuSeconds) → \(after.cpuSeconds)")
        #expect(after.diskWritten - before.diskWritten > 80 << 20, "\(before.diskWritten) → \(after.diskWritten)")

        // The memory script: two readings, a few seconds apart, then the stream is dropped
        // and limactl must go away with it.
        var readings: [GuestMemory.Reading] = []
        for try await line in client.runScript(in: vm, script: GuestMemory.script(), asRoot: false) {
            if case .stdout(let text) = line, let reading = GuestMemory.reading(fromLine: text) { readings.append(reading) }
            if readings.count == 2 { break }
        }
        #expect(readings.count == 2)
        let total = try #require(readings.first).total
        #expect(total > 800 << 20 && total <= 1 << 30, "\(total)")
        #expect(readings[0].used > 0 && readings[0].used < total)
        try await Task.sleep(for: .seconds(5))
        #expect(memoryScripts() == 0)

        // Stopped: the process is gone, and nothing is found for the VM.
        _ = try await drain(client.stop(vm))
        #expect(VMProcess.reading(instanceDir: dir, qemuPID: nil, known: after) == nil)
    }

    /// `limactl shell <vm> sh -s` processes still running.
    private func memoryScripts() -> Int {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = ["-f", "limactl shell --tty=false \(vm) "]
        let pipe = Pipe()
        process.standardOutput = pipe
        try? process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return output.split(separator: "\n").count
    }
}

private func drain(_ s: AsyncThrowingStream<LogEntry, Error>) async throws -> [LogEntry] {
    var out: [LogEntry] = []
    for try await e in s { out.append(e) }
    return out
}
