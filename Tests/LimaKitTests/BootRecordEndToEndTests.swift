import Foundation
import Testing
@testable import LimaKit

/// `limactl start` gives up while the VM goes on booting: the VM is listed as running, its record
/// says "booting", and the same record turns "running" by itself. About a minute.
/// Run with `HANALIMA_E2E=1 swift test --filter BootRecordEndToEnd`.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HANALIMA_E2E"] == "1"))
struct BootRecordEndToEndTests {
    let vm = "hanalima-e2e-bootrecord"
    let client = LimaClient(limactlURL: LimaClient.locate()!)

    @Test(.timeLimit(.minutes(5)))
    func aStartThatGaveUpIsStillBootingAndGetsReady() async throws {
        E2ECleanup.deleteInstances([vm])
        defer { E2ECleanup.deleteInstances([vm]) }
        _ = try await drain(client.create(CreateOptions(name: vm, template: "alpine", cpus: 1, memoryGiB: 1,
                                                        diskGiB: 10, vmType: .vz, mountNone: true)))
        let start = Process()
        start.executableURL = LimaClient.locate()!
        start.arguments = ["start", "--tty=false", "--timeout=5s", vm]
        start.standardOutput = FileHandle.nullDevice
        start.standardError = FileHandle.nullDevice
        try start.run()
        while start.isRunning { try await Task.sleep(for: .milliseconds(200)) }
        #expect(start.terminationStatus != 0)

        let running = try #require(try await client.list().first { $0.name == vm })
        #expect(running.isRunning)
        let booting = try #require(BootRecord(instanceDir: running.instanceDir))
        guard case .booting = booting.phase else { Issue.record("already \(booting.phase)"); return }

        var now = booting
        for _ in 0..<120 where now.phase != .running {
            try await Task.sleep(for: .seconds(1))
            now = try #require(BootRecord(instanceDir: running.instanceDir))
        }
        #expect(now.phase == .running)
        #expect(now.startedAt == booting.startedAt)
    }

    private func drain(_ stream: AsyncThrowingStream<LogEntry, Error>) async throws -> [LogEntry] {
        var entries: [LogEntry] = []
        for try await entry in stream { entries.append(entry) }
        return entries
    }
}
