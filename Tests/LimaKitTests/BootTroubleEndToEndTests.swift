import Foundation
import Testing
@testable import LimaKit

/// A VM whose VZ process dies while it boots (killed here): with HanaLima's driver `limactl start`
/// fails at once and says why, and with Lima's vz, which waits on, its log and process tell; a
/// forced stop ends the wait. Both start again. `scripts/build-app.sh` first; about a minute.
/// Run with `HANALIMA_E2E=1 swift test --filter BootTroubleEndToEnd`.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HANALIMA_E2E"] == "1"))
struct BootTroubleEndToEndTests {
    let client = LimaClient(limactlURL: LimaClient.locate()!, environment: Self.environment)

    static let environment = ProcessInfo.processInfo.environment.merging([
        "LIMA_DRIVERS_PATH": FileManager.default.currentDirectoryPath
            + "/build/HanaLima.app/Contents/Helpers/HanaLimaDriver.app/Contents/MacOS"]) { $1 }

    @Test(.timeLimit(.minutes(5)))
    func theDriverEndsTheStart() async throws {
        try await withVM("hanalima-e2e-bootdied", .hanalima) { vm, dir in
            async let start = startError(vm)
            try await killVZ(dir)
            let killed = Date.now
            let text = try #require(await start)
            #expect(Date.now.timeIntervalSince(killed) < 15)
            #expect(text.split(separator: "\n").contains { BootTrouble.driverEndedStart(String($0)) != nil }, "\(text)")
        }
    }

    @Test(.timeLimit(.minutes(5)))
    func limasVZLogsIt() async throws {
        try await withVM("hanalima-e2e-bootdied-vz", .vz) { vm, dir in
            async let start = startError(vm)
            try await killVZ(dir)
            for _ in 0..<50 where !BootTrouble.vzDied(instanceDir: dir) { try await Task.sleep(for: .milliseconds(100)) }
            #expect(BootTrouble.vzDied(instanceDir: dir))
            #expect(try await client.list().first { $0.name == vm }?.isRunning == true)
            for try await _ in client.stop(vm, force: true) {}
            #expect(await start != nil)
        }
    }

    /// Runs `body` on a new VM, then checks that it boots.
    private func withVM(_ vm: String, _ type: CreateOptions.VMType, body: (String, URL) async throws -> Void) async throws {
        E2ECleanup.deleteInstances([vm], environment: Self.environment)
        defer { E2ECleanup.deleteInstances([vm], environment: Self.environment) }
        for try await _ in client.create(CreateOptions(name: vm, template: "alpine", cpus: 2, memoryGiB: 1,
                                                       diskGiB: 10, vmType: type, mountNone: true)) {}
        let dir = try #require(try await client.list().first { $0.name == vm }).instanceDir
        try await body(vm, dir)
        for _ in 0..<40 where try await client.list().first(where: { $0.name == vm })?.status != .stopped {
            try await Task.sleep(for: .milliseconds(500))
        }
        #expect(await startError(vm) == nil)
        #expect(!BootTrouble.vzDied(instanceDir: dir))
        #expect(try #require(StallWatch.Sample(instanceDir: dir)).cpus.count == 2)
    }

    /// The log of a failed start; nil if it went well.
    private func startError(_ vm: String) async -> String? {
        var log = ""
        do {
            for try await entry in client.start(vm) { log += entry.displayText + "\n" }
            return nil
        } catch { return log + error.localizedDescription }
    }

    private func killVZ(_ dir: URL) async throws {
        var pid: Int32?
        for _ in 0..<200 where pid == nil {
            pid = VMProcess.vzServicePID(instanceDir: dir)
            if pid == nil { try await Task.sleep(for: .milliseconds(50)) }
        }
        try await Task.sleep(for: .milliseconds(500))
        #expect(kill(try #require(pid), SIGKILL) == 0)
    }
}
