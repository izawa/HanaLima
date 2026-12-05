import Foundation
import Testing
@testable import LimaKit

/// Disposable mode (docs/22 B, `Disposable`): a `hanalima` VM with `vmOpts.hanalima.disposable`
/// boots on clones of `disk` and `vz-efi`, and the driver deletes them when it stops. A file
/// written in one boot is gone in the next, the base disk isn't written, nothing is left behind,
/// hibernation is refused, and a clone keeps booting. With the mode off again, a write survives a restart.
///
/// Needs `scripts/build-app.sh` first (the installed driver ignores the setting and would write
/// the base). Alpine, seven boots, about 4 minutes.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HANALIMA_E2E"] == "1"))
struct DriverDisposableEndToEndTests {
    let vm = "hanalima-e2e-disposable"
    let copy = "hanalima-e2e-disposable-copy"
    let template = ProcessInfo.processInfo.environment["HANALIMA_E2E_TEMPLATE"] ?? "alpine"
    static let drivers = URL(filePath: FileManager.default.currentDirectoryPath)
        .appending(path: "build/HanaLima.app/Contents/Helpers/HanaLimaDriver.app/Contents/MacOS")
    let client = LimaClient(limactlURL: LimaClient.locate()!,
                            environment: ProcessInfo.processInfo.environment.merging(["LIMA_DRIVERS_PATH": drivers.path]) { $1 })

    @Test(.timeLimit(.minutes(20)))
    func changesAreDiscardedAtStop() async throws {
        try #require(FileManager.default.isExecutableFile(atPath: Self.drivers.appending(path: "lima-driver-hanalima").path),
                     "run scripts/build-app.sh first")
        _ = try? await drain(client.delete(vm, force: true))
        _ = try? await drain(client.delete(copy, force: true))
        defer { E2ECleanup.deleteInstances([vm, copy], environment: ["LIMA_DRIVERS_PATH": Self.drivers.path]) }
        _ = try await drain(client.create(CreateOptions(name: vm, template: template, cpus: 2, memoryGiB: 2, diskGiB: 10,
                                                        vmType: .hanalima, mountNone: true)))
        let created = try #require(try await client.list().first { $0.name == vm })
        let dir = URL(filePath: created.dir, directoryHint: .isDirectory)
        // The first boot prepares the base (cloud-init); the mode is turned on after it.
        _ = try await drain(client.start(vm))
        _ = try await drain(client.stop(vm))
        _ = try await drain(client.edit(vm, set: ["\(Disposable.setExpression) = true"]))
        let base = try stamp(dir)

        _ = try await drain(client.start(vm))
        #expect(Disposable.leftovers(instanceDir: dir).count == 2, "the boot runs on clones of disk and vz-efi")
        _ = try await sh("echo kept > ~/marker && sync")
        #expect(try await sh("cat ~/marker") == "kept")
        #expect(throws: DriverControl.Failure.self) { try DriverControl.send(DriverControl.Request(op: .hibernate), instanceDir: dir) }
        _ = try await drain(client.stop(vm))
        #expect(Disposable.leftovers(instanceDir: dir).isEmpty)
        #expect(try stamp(dir) == base, "the base disk and EFI store weren't written")

        _ = try await drain(client.start(vm))
        #expect(try await sh("cat ~/marker 2>/dev/null || echo none") == "none")
        _ = try await drain(client.stop(vm))
        #expect(Disposable.leftovers(instanceDir: dir).isEmpty)

        // A clone inherits the setting with its own hostname and host keys: every boot of it,
        // each on fresh clones of its base, still reaches SSH.
        _ = try await drain(client.clone(vm, as: copy))
        for _ in 0..<2 {
            _ = try await drain(client.start(copy))
            #expect(try await client.runner.run(["shell", copy, "hostname"]).stdoutString
                .trimmingCharacters(in: .whitespacesAndNewlines) == "lima-\(copy)")
            _ = try await drain(client.stop(copy))
        }
        _ = try? await drain(client.delete(copy, force: true))

        // Off again (written as false, as the app does): the next boot writes the base and keeps its changes.
        _ = try await drain(client.edit(vm, set: ["\(Disposable.setExpression) = false"]))
        _ = try await drain(client.start(vm))
        #expect(Disposable.leftovers(instanceDir: dir).isEmpty)
        _ = try await sh("echo kept > ~/marker && sync")
        _ = try await drain(client.stop(vm))
        #expect(try stamp(dir) != base)
        _ = try await drain(client.start(vm))
        #expect(try await sh("cat ~/marker") == "kept")
        _ = try await drain(client.stop(vm))
    }

    /// Inode, size and modification time of `disk` and `vz-efi`.
    private func stamp(_ dir: URL) throws -> [String] {
        try ["disk", "vz-efi"].map { name in
            let a = try FileManager.default.attributesOfItem(atPath: dir.appending(path: name).path)
            return "\(name) \(a[.systemFileNumber] ?? "") \(a[.size] ?? "") \((a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        }
    }

    private func sh(_ script: String) async throws -> String {
        let out = try? await client.runner.run(["shell", vm, "sh", "-c", script])
        if out == nil { print("failed: \(script.prefix(80))") }
        return (out?.stdoutString ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

@discardableResult
private func drain(_ s: AsyncThrowingStream<LogEntry, Error>) async throws -> [LogEntry] {
    var out: [LogEntry] = []
    for try await e in s { out.append(e) }
    return out
}
