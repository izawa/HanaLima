import Foundation
import Testing
@testable import LimaKit

/// Moves a real VM's disk to another APFS volume (a disk image mounted for the test) and back,
/// booting it at each step. Run with `HANALIMA_E2E=1 swift test --filter ExternalDiskEndToEnd`.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HANALIMA_E2E"] == "1"))
struct ExternalDiskEndToEndTests {
    let vm = "hanalima-e2e-extdisk"
    let client = LimaClient(limactlURL: LimaClient.locate()!)

    @Test(.timeLimit(.minutes(20)))
    func diskMovesOutAndBack() async throws {
        let work = FileManager.default.temporaryDirectory.appending(path: "hanalima-e2e-extdisk-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let apfs = try attach(image: work.appending(path: "apfs.asif"), fs: "APFS", size: "8g",
                              mountPoint: work.appending(path: "apfs"))
        let exfat = try attach(image: work.appending(path: "exfat.dmg"), fs: "ExFAT", size: "100m",
                               mountPoint: work.appending(path: "exfat"))
        defer {
            detach(apfs)
            detach(exfat)
            try? FileManager.default.removeItem(at: work)
        }
        _ = try? await drain(client.delete(vm, force: true))
        let copy = "\(vm)-copy"
        _ = try? await drain(client.delete(copy, force: true))
        defer { E2ECleanup.deleteInstances([vm, copy]) }

        _ = try await drain(client.create(CreateOptions(name: vm, template: "alpine", cpus: 1, memoryGiB: 1,
                                                        diskGiB: 10, vmType: .vz)))
        let inst = try #require(try await client.list().first { $0.name == vm })
        let dir = URL(filePath: inst.dir)
        let disk = StorageReport.allocatedSize(of: ExternalDisk.diskURL(instanceDir: dir))
        #expect(disk > 50 << 20)  // an Alpine image is a few hundred MB

        // The checks the move sheet shows.
        #expect(ExternalDisk.check(folder: exfat, instanceDir: dir, name: vm, required: disk).problems
            .contains { if case .notAPFS = $0 { true } else { false } })
        let check = ExternalDisk.check(folder: apfs, instanceDir: dir, name: vm, required: disk)
        #expect(check.isOK, "\(check.problems)")

        // Out: Lima still lists it, boots it, writes to it.
        try await ExternalDisk.moveOut(instanceDir: dir, name: vm, to: check.target) { _ in }
        #expect(ExternalDisk.placement(instanceDir: dir) == .external(check.target))
        #expect(StorageReport.allocatedSize(of: check.target) < disk * 2)  // stayed sparse
        #expect(try await client.list().contains { $0.name == vm })
        _ = try await drain(client.start(vm))
        _ = try await client.runner.run(["shell", vm, "sudo", "sh", "-c", "echo hanalima > /root/marker && sync"])
        _ = try await drain(client.stop(vm))

        // Resizing goes through the link and keeps it.
        _ = try await drain(client.edit(vm, set: [#".disk = "12GiB""#]))
        #expect(ExternalDisk.placement(instanceDir: dir) == .external(check.target))
        _ = try await drain(client.start(vm))
        #expect(try await marker(vm) == "hanalima")
        _ = try await drain(client.stop(vm))

        // `limactl clone` copies the link, so the copy shares the disk until it gets its own:
        // an APFS clone on the same volume. Writing in the copy leaves the original alone, and
        // deleting the copy keeps the original's disk.
        _ = try await client.runner.run(["clone", "--tty=false", vm, copy])
        let copyDir = dir.deletingLastPathComponent().appending(path: copy, directoryHint: .isDirectory)
        #expect(ExternalDisk.owner(sharingWith: copyDir).map { ExternalDisk.samePath($0, dir) } == true)
        #expect(!ExternalDisk.removeExternalFolder(of: check.target, for: copyDir, key: ExternalDisk.key(instanceDir: copyDir)))
        try await ExternalDisk.separate(instanceDir: copyDir, name: copy) { _ in }
        #expect(ExternalDisk.owner(sharingWith: copyDir) == nil)
        _ = try await drain(client.start(copy))
        #expect(try await marker(copy) == "hanalima")
        _ = try await client.runner.run(["shell", copy, "sudo", "sh", "-c", "echo copy > /root/marker && sync"])
        _ = try await drain(client.stop(copy))
        let copyDisk = try #require(ExternalDisk.placement(instanceDir: copyDir).externalURL)
        let copyKey = ExternalDisk.key(instanceDir: copyDir)
        _ = try await drain(client.delete(copy))
        #expect(ExternalDisk.removeExternalFolder(of: copyDisk, for: copyDir, key: copyKey))
        #expect(FileManager.default.fileExists(atPath: check.target.path))

        // Back: a real file again, data intact, external folder gone.
        try await ExternalDisk.moveBack(instanceDir: dir) { _ in }
        #expect(ExternalDisk.placement(instanceDir: dir) == .local)
        #expect(!FileManager.default.fileExists(atPath: check.target.deletingLastPathComponent().path))
        _ = try await drain(client.start(vm))
        #expect(try await marker(vm) == "hanalima")
        _ = try await drain(client.stop(vm))

        // Deleting removes only the link; the app then removes the external folder.
        try await ExternalDisk.moveOut(instanceDir: dir, name: vm, to: check.target) { _ in }
        let key = ExternalDisk.key(instanceDir: dir)
        _ = try await drain(client.delete(vm))
        #expect(FileManager.default.fileExists(atPath: check.target.path))
        #expect(ExternalDisk.removeExternalFolder(of: check.target, for: dir, key: key))
        #expect(!FileManager.default.fileExists(atPath: check.target.deletingLastPathComponent().path))
    }

    /// Two drives with one name, mounted where the Finder mounts them (no VM): the disk stays with
    /// the drive it was moved to, and exports from there as from the Mac.
    @Test(.timeLimit(.minutes(3)))
    func anotherDriveWithTheSameName() async throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appending(path: "hanalima-e2e-drives-\(UUID().uuidString.prefix(8))")
        let mount = URL(filePath: "/Volumes/E2E \(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        let first = work.appending(path: "first.asif"), second = work.appending(path: "second.asif")
        defer {
            detach(mount)
            try? fm.removeItem(at: work)
        }
        func attach(_ image: URL) throws {
            if !fm.fileExists(atPath: image.path) {
                try diskutil(["image", "create", "blank", "--size", "2g", "--fs", "APFS", "--volumeName", mount.lastPathComponent, image.path])
            }
            try diskutil(["image", "attach", "--nobrowse", image.path])
            #expect(fm.fileExists(atPath: mount.path))
        }
        func instance(_ name: String) throws -> URL {
            let dir = work.appending(path: "lima/\(name)", directoryHint: .isDirectory)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(repeating: 7, count: 1 << 20).write(to: dir.appending(path: "disk"))
            try Data(repeating: 8, count: 1 << 16).write(to: dir.appending(path: "vz-efi"))
            return dir
        }
        let dir = try instance("vm"), other = try instance("other")
        let target = ExternalDisk.target(in: mount, name: "vm")

        // The other drive holds a disk at the same place.
        try attach(second)
        try await ExternalDisk.moveOut(instanceDir: other, name: "vm", to: target) { _ in }
        detach(mount)
        #expect(ExternalDisk.placement(instanceDir: other) == .missing(target))

        try attach(first)
        try await ExternalDisk.moveOut(instanceDir: dir, name: "vm", to: target) { _ in }
        #expect(ExternalDisk.placement(instanceDir: dir) == .external(target))
        #expect(ExternalDisk.startProblem(instanceDir: dir) == nil)
        _ = try DiskSnapshot.create(instanceDir: dir, name: "s")
        // The disk goes in as a file, though the instance has a link.
        let archive = work.appending(path: "vm.hanalima")
        let manifest = VMArchive.Manifest(
            formatVersion: 1, exportedAt: Date(timeIntervalSince1970: 1_800_000_000), name: "vm",
            producer: .init(hanalima: "e2e", lima: "2.3.2", macOS: "e2e"),
            vmType: "vz", arch: "aarch64", cpus: 1, memory: 1 << 30, diskSize: 1 << 20, diskCapacity: 1 << 20, diskAllocated: 1 << 20,
            efiSize: 1 << 16, user: .init(name: "u", uid: 501, home: "/home/u"),
            containerdSystem: false, containerdUser: false, usernet: true, omitted: .init())
        try await VMArchive.export(instanceDir: dir, manifest: manifest, to: archive) { _ in }
        // Short: names are limited by the path of the SSH socket.
        let home = URL(filePath: "/tmp/hl-\(UUID().uuidString.prefix(6))", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: home) }
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        let imported = try await VMArchive.importVM(archive: archive, manifest: VMArchive.readManifest(archive: archive),
                                                    name: "copy", limaHome: home, limaVersion: "2.3.2") { _ in }
        #expect(try Data(contentsOf: imported.appending(path: "disk")) == Data(repeating: 7, count: 1 << 20))
        detach(mount)

        try attach(second)
        #expect(ExternalDisk.placement(instanceDir: dir) == .unrecognized(target))
        #expect(ExternalDisk.placement(instanceDir: other) == .external(target))
        detach(mount)

        try attach(first)
        #expect(ExternalDisk.placement(instanceDir: dir) == .external(target))
        // Registering again works on a real volume, too.
        try fm.removeItem(at: dir.appending(path: ExternalDisk.keyName))
        try Data(UUID().uuidString.utf8).write(to: dir.appending(path: ExternalDisk.keyName))
        #expect(ExternalDisk.placement(instanceDir: dir) == .unrecognized(target))
        try ExternalDisk.accept(instanceDir: dir, name: "vm")
        #expect(ExternalDisk.placement(instanceDir: dir) == .external(target))
    }

    private func marker(_ name: String) async throws -> String {
        try await client.runner.run(["shell", name, "sudo", "cat", "/root/marker"]).stdoutString
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func attach(image: URL, fs: String, size: String, mountPoint: URL) throws -> URL {
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        // APFS in a sparse image (ASIF, by its extension), the others raw.
        try diskutil(["image", "create", "blank", "--size", size, "--fs", fs, "--volumeName", "E2E\(fs)", image.path])
        try diskutil(["image", "attach", "--nobrowse", "--mountPoint", mountPoint.path, image.path])
        return mountPoint
    }

    private func detach(_ mountPoint: URL) {
        try? diskutil(["eject", "force", mountPoint.path])
    }

    private func diskutil(_ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(filePath: "/usr/sbin/diskutil")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw ExternalDisk.Failure(message: "diskutil \(args.prefix(2).joined(separator: " ")) failed") }
    }
}

@discardableResult
private func drain(_ s: AsyncThrowingStream<LogEntry, Error>) async throws -> [LogEntry] {
    var out: [LogEntry] = []
    for try await e in s { out.append(e) }
    return out
}
