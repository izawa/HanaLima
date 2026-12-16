import Foundation
import Testing
@testable import LimaKit

/// Export and import on a real VM: an Alpine on vz is exported, imported under another name while
/// the source still exists, and started; the guest keeps its user and files, gets a new host name
/// and MAC, and its disk comes back sparse. Two boots, about a minute and a half.
/// Run with `HANALIMA_E2E=1 swift test --filter VMArchiveEndToEnd`.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HANALIMA_E2E"] == "1"))
struct VMArchiveEndToEndTests {
    let source = "hanalima-e2e-export"
    let copy = "hanalima-e2e-import"
    let client = LimaClient(limactlURL: LimaClient.locate()!)

    @Test(.timeLimit(.minutes(10)))
    func exportThenImportAndBoot() async throws {
        for vm in [source, copy] { _ = try? await drain(client.delete(vm, force: true)) }
        let archive = FileManager.default.temporaryDirectory.appending(path: "hanalima-e2e-\(UUID().uuidString).hanalima")
        defer {
            E2ECleanup.deleteInstances([source, copy])
            try? FileManager.default.removeItem(at: archive)
        }
        _ = try await drain(client.create(CreateOptions(name: source, template: "alpine", cpus: 1, memoryGiB: 1,
                                                        diskGiB: 10, vmType: .vz, mountNone: true)))
        _ = try await drain(client.start(source))
        let before = try await guest(source, "echo kept > ~/note.txt; sync; id -u; id -un; ip link show eth0 | awk '/ether/{print $2}'")
        _ = try await drain(client.stop(source))

        let instance = try #require(try await client.list().first { $0.name == source })
        let record = InstanceMetadata.load(instanceDir: instance.instanceDir)
        let manifest = try VMArchive.manifest(for: instance, record: record,
                                              producer: .init(hanalima: "e2e", lima: try await client.version(), macOS: "e2e"),
                                              snapshots: 0)
        #expect(manifest.user.name == before[1] && String(manifest.user.uid) == before[0])
        try await VMArchive.export(instanceDir: instance.instanceDir, manifest: manifest, to: archive) { _ in }
        let size = try #require(try archive.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(Int64(size) < manifest.diskAllocated, "the file is compressed: \(size) of \(manifest.diskAllocated)")

        let read = try await VMArchive.readManifest(archive: archive)
        #expect(read == manifest)
        let home = try await client.limaHome()
        let dir = try await VMArchive.importVM(archive: archive, manifest: read, name: copy, limaHome: home,
                                               limaVersion: try await client.version()) { _ in }
        // Sparse again: no more than the source took (APFS reserves far more around scattered
        // writes unless the gaps are punched; xz and Apple Archive filled the holes outright).
        let allocated = StorageReport.allocatedSize(of: dir.appending(path: "disk"))
        #expect(allocated <= manifest.diskAllocated + (16 << 20), "\(allocated) of \(manifest.diskAllocated)")
        #expect(try await client.list().contains { $0.name == copy && $0.status == .stopped })
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.path).allSatisfy { !$0.hasPrefix(VMArchive.workPrefix) })

        _ = try await drain(client.start(copy))
        let after = try await guest(copy, "cat ~/note.txt; id -u; id -un; ip link show eth0 | awk '/ether/{print $2}'; cat /etc/hostname")
        #expect(after.count == 5)
        #expect(after.first == "kept")
        #expect(Array(after[1...2]) == Array(before[0...1]), "the same guest user")
        #expect(after[3] != before[2], "a new MAC")
        #expect(after[4] == "lima-\(copy)")
        _ = try await drain(client.stop(copy))
    }

    private func guest(_ vm: String, _ script: String) async throws -> [String] {
        var lines: [String] = []
        for try await line in client.runScript(in: vm, script: script, asRoot: false) {
            if case .stdout(let text) = line { lines.append(text) }
        }
        return lines
    }
}

private func drain(_ s: AsyncThrowingStream<LogEntry, Error>) async throws -> [LogEntry] {
    var out: [LogEntry] = []
    for try await e in s { out.append(e) }
    return out
}
