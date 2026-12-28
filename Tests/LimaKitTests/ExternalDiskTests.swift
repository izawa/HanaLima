import Foundation
import Testing
@testable import LimaKit

@Suite struct ExternalDiskTests {
    /// A 64 MiB sparse "disk" with 1 MiB of data, in a fake instance folder.
    private func makeInstance(_ root: URL) throws -> URL {
        let dir = root.appending(path: "lima/vm1")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let disk = dir.appending(path: "disk")
        FileManager.default.createFile(atPath: disk.path, contents: nil)
        let handle = try FileHandle(forWritingTo: disk)
        try handle.truncate(atOffset: 64 << 20)
        try handle.seek(toOffset: 8 << 20)
        try handle.write(contentsOf: Data(repeating: 7, count: 1 << 20))
        try handle.close()
        return dir
    }

    @Test func movesOutAndBack() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "hanalima-extdisk-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = try makeInstance(root)
        let original = try Data(contentsOf: dir.appending(path: "disk"))
        #expect(ExternalDisk.placement(instanceDir: dir) == .local)

        let target = ExternalDisk.target(in: root.appending(path: "drive"), name: "vm1")
        try await ExternalDisk.moveOut(instanceDir: dir, name: "vm1", to: target) { _ in }
        #expect(ExternalDisk.placement(instanceDir: dir) == .external(target))
        let allocated = StorageReport.allocatedSize(of: target)
        #expect(allocated >= 1 << 20 && allocated < 16 << 20)  // the 1 MiB of data, still sparse
        #expect(try Data(contentsOf: dir.appending(path: "disk")) == original)  // read through the link
        #expect(FileManager.default.fileExists(atPath: target.deletingLastPathComponent().appending(path: "hanalima.json").path))

        try await ExternalDisk.moveBack(instanceDir: dir) { _ in }
        #expect(ExternalDisk.placement(instanceDir: dir) == .local)
        #expect(try Data(contentsOf: dir.appending(path: "disk")) == original)
        #expect(!FileManager.default.fileExists(atPath: target.deletingLastPathComponent().path))
    }

    @Test func missingTargetAndRefusals() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "hanalima-extdisk-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = try makeInstance(root)
        let target = ExternalDisk.target(in: root.appending(path: "drive"), name: "vm1")
        try await ExternalDisk.moveOut(instanceDir: dir, name: "vm1", to: target) { _ in }

        // The drive goes away.
        let drive = root.appending(path: "drive")
        try FileManager.default.moveItem(at: drive, to: root.appending(path: "unplugged"))
        #expect(ExternalDisk.placement(instanceDir: dir) == .missing(target))
        await #expect(throws: ExternalDisk.Failure.self) { try await ExternalDisk.moveBack(instanceDir: dir) { _ in } }

        // Only folders HanaLima made are deleted.
        let foreign = root.appending(path: "foreign/disk")
        try FileManager.default.createDirectory(at: foreign.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: foreign.path, contents: Data())
        #expect(!ExternalDisk.removeExternalFolder(of: foreign, for: dir, key: ExternalDisk.key(instanceDir: dir)))
        #expect(FileManager.default.fileExists(atPath: foreign.path))
    }

    /// `limactl clone` copies the link, not the disk: the copy must not delete or write the
    /// original's disk, and can get its own.
    @Test func cloneSharingTheLink() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "hanalima-extdisk-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let dir = try makeInstance(root)
        let original = try Data(contentsOf: dir.appending(path: "disk"))
        let target = ExternalDisk.target(in: root.appending(path: "drive"), name: "vm1")
        try await ExternalDisk.moveOut(instanceDir: dir, name: "vm1", to: target) { _ in }

        let copy = root.appending(path: "lima/vm2", directoryHint: .isDirectory)
        try fm.createDirectory(at: copy, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: copy.appending(path: "disk"), withDestinationURL: target)
        #expect(ExternalDisk.owner(sharingWith: copy).map { ExternalDisk.samePath($0, dir) } == true)
        #expect(ExternalDisk.owner(sharingWith: dir) == nil)
        ExternalDisk.claim(instanceDir: copy, name: "vm2")  // the owner still links there
        #expect(ExternalDisk.owner(sharingWith: copy) != nil)
        #expect(!ExternalDisk.removeExternalFolder(of: target, for: copy, key: ExternalDisk.key(instanceDir: copy)))
        #expect(fm.fileExists(atPath: target.path))

        try await ExternalDisk.separate(instanceDir: copy, name: "vm2") { _ in }
        let own = try #require(ExternalDisk.placement(instanceDir: copy).externalURL)
        #expect(own.path.hasSuffix("HanaLima Disks/vm2/disk"))
        #expect(ExternalDisk.owner(sharingWith: copy) == nil)
        #expect(try Data(contentsOf: copy.appending(path: "disk")) == original)
        #expect(ExternalDisk.removeExternalFolder(of: own, for: copy, key: ExternalDisk.key(instanceDir: copy)))
        #expect(try Data(contentsOf: dir.appending(path: "disk")) == original)
    }

    /// A VM renamed outside HanaLima takes over the marker, so a later clone of it is caught.
    @Test func renamedOwnerClaimsMarker() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "hanalima-extdisk-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let dir = try makeInstance(root)
        let target = ExternalDisk.target(in: root.appending(path: "drive"), name: "vm1")
        try await ExternalDisk.moveOut(instanceDir: dir, name: "vm1", to: target) { _ in }
        let renamed = root.appending(path: "lima/renamed", directoryHint: .isDirectory)
        try fm.moveItem(at: dir, to: renamed)
        #expect(ExternalDisk.owner(sharingWith: renamed) == nil)
        ExternalDisk.claim(instanceDir: renamed, name: "renamed")

        let copy = root.appending(path: "lima/copy", directoryHint: .isDirectory)
        try fm.createDirectory(at: copy, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: copy.appending(path: "disk"), withDestinationURL: target)
        ExternalDisk.claim(instanceDir: copy, name: "copy")  // must not steal it
        #expect(ExternalDisk.owner(sharingWith: copy).map { ExternalDisk.samePath($0, renamed) } == true)
        #expect(ExternalDisk.removeExternalFolder(of: target, for: renamed, key: ExternalDisk.key(instanceDir: renamed)))
    }

    @Test func checksDestination() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "hanalima-extdisk-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = try makeInstance(root)
        // Same volume as the instance: refused, whatever else holds.
        let check = ExternalDisk.check(folder: root, instanceDir: dir, name: "vm1", required: 1 << 20)
        #expect(check.problems.contains(.sameVolume))
        #expect(check.target.path.hasSuffix("HanaLima Disks/vm1/disk"))
    }
}

/// What a drive can hold when it was in someone else's hands, or isn't the one it seems to be.
@Suite struct UntrustedDriveTests {
    let root = FileManager.default.temporaryDirectory.appending(path: "hanalima-drive-\(UUID())", directoryHint: .isDirectory)
    let fm = FileManager.default
    var dir: URL { root.appending(path: "lima/vm", directoryHint: .isDirectory) }
    var drive: URL { root.appending(path: "drive") }
    var target: URL { ExternalDisk.target(in: drive, name: "vm") }
    var marker: URL { target.deletingLastPathComponent().appending(path: "hanalima.json") }
    var key: URL { dir.appending(path: "hanalima-disk.key") }

    private func moved() async throws {
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("disk".utf8).write(to: dir.appending(path: "disk"))
        try Data("efi".utf8).write(to: dir.appending(path: "vz-efi"))
        try await ExternalDisk.moveOut(instanceDir: dir, name: "vm", to: target) { _ in }
        #expect(ExternalDisk.placement(instanceDir: dir) == .external(target))
    }

    /// Another drive with the same names isn't used until the user says so.
    @Test func anotherDriveIsNotRecognized() async throws {
        defer { try? fm.removeItem(at: root) }
        try await moved()
        var info = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: marker)) as? [String: String])
        for other in [nil, UUID().uuidString] as [String?] {
            info["key"] = other
            try JSONSerialization.data(withJSONObject: info).write(to: marker)
            #expect(ExternalDisk.placement(instanceDir: dir) == .unrecognized(target))
            ExternalDisk.claim(instanceDir: dir, name: "vm")  // a refresh doesn't settle it
            #expect(ExternalDisk.placement(instanceDir: dir) == .unrecognized(target))
            #expect(ExternalDisk.startProblem(instanceDir: dir) != nil)
            #expect(!ExternalDisk.removeExternalFolder(of: target, for: dir, key: ExternalDisk.key(instanceDir: dir)))
            #expect(throws: ExternalDisk.Failure.self) { try DiskSnapshot.create(instanceDir: dir, name: "s") }
            await #expect(throws: ExternalDisk.Failure.self) { try await ExternalDisk.moveBack(instanceDir: dir) { _ in } }
            try ExternalDisk.accept(instanceDir: dir, name: "vm")
            #expect(ExternalDisk.placement(instanceDir: dir) == .external(target))
            #expect(ExternalDisk.startProblem(instanceDir: dir) == nil)
        }
        try fm.removeItem(at: marker)
        #expect(ExternalDisk.placement(instanceDir: dir) == .unrecognized(target))
    }

    /// Moved by an earlier HanaLima: no key anywhere. The first look registers it.
    @Test func earlierDiskIsRegistered() async throws {
        defer { try? fm.removeItem(at: root) }
        try await moved()
        try fm.removeItem(at: key)
        try JSONSerialization.data(withJSONObject: ["instance": "vm", "instanceDir": dir.path]).write(to: marker)
        #expect(ExternalDisk.placement(instanceDir: dir) == .external(target))
        ExternalDisk.claim(instanceDir: dir, name: "vm")
        let saved = try String(contentsOf: key, encoding: .utf8)
        #expect(UUID(uuidString: saved) != nil)
        #expect(try String(contentsOf: marker, encoding: .utf8).contains(saved))
        #expect(ExternalDisk.placement(instanceDir: dir) == .external(target))
    }

    /// Links, hard links and FIFOs in the disk's place are neither followed nor waited for.
    @Test(.timeLimit(.minutes(1))) func onlyAPlainFileIsADisk() async throws {
        defer { try? fm.removeItem(at: root) }
        try await moved()
        let secret = root.appending(path: "secret")
        try Data("secret".utf8).write(to: secret)
        let put: [() throws -> Void] = [
            { try fm.createSymbolicLink(at: target, withDestinationURL: secret) },
            { try fm.linkItem(at: secret, to: target) },
            { #expect(mkfifo(target.path, 0o600) == 0) },
            { try fm.createDirectory(at: target, withIntermediateDirectories: false) },
        ]
        for put in put {
            try fm.removeItem(at: target)
            try put()
            #expect(ExternalDisk.placement(instanceDir: dir) == .unrecognized(target))
            #expect(throws: ExternalDisk.Failure.self) { try ExternalDisk.accept(instanceDir: dir, name: "vm") }
            #expect(throws: ExternalDisk.Failure.self) { try DiskSnapshot.create(instanceDir: dir, name: "s") }
            await #expect(throws: ExternalDisk.Failure.self) { try await ExternalDisk.separate(instanceDir: dir, name: "own") { _ in } }
            #expect(!fm.fileExists(atPath: target.deletingLastPathComponent().deletingLastPathComponent().appending(path: "own").path))
        }
        #expect(try String(contentsOf: secret, encoding: .utf8) == "secret")
    }

    /// The marker can be a FIFO, huge, or a link to a file of the user's.
    @Test(.timeLimit(.minutes(1))) func markerIsReadAndWrittenInPlace() async throws {
        defer { try? fm.removeItem(at: root) }
        try await moved()
        let victim = root.appending(path: "victim.json")
        // As a VM renamed outside HanaLima, whose next refresh writes the marker.
        let info = try Data(contentsOf: marker)
        try info.write(to: victim)
        let renamed = root.appending(path: "lima/renamed", directoryHint: .isDirectory)
        try fm.moveItem(at: dir, to: renamed)
        try fm.removeItem(at: marker)
        try fm.createSymbolicLink(at: marker, withDestinationURL: victim)
        ExternalDisk.claim(instanceDir: renamed, name: "renamed")
        #expect(try Data(contentsOf: victim) == info)
        #expect(ExternalDisk.placement(instanceDir: renamed) == .unrecognized(target))
        // Accepting it writes a new marker over the link, not through it.
        try ExternalDisk.accept(instanceDir: renamed, name: "renamed")
        #expect(try Data(contentsOf: victim) == info)
        #expect(ExternalDisk.placement(instanceDir: renamed) == .external(target))

        try fm.removeItem(at: marker)
        #expect(mkfifo(marker.path, 0o600) == 0)
        #expect(ExternalDisk.markedOwner(of: target) == nil)
        try fm.removeItem(at: marker)
        try Data(count: 1 << 20).write(to: marker)
        #expect(ExternalDisk.markedOwner(of: target) == nil)
    }

    /// A snapshot kept on the drive is restored only from plain files, all read before anything is replaced.
    @Test func snapshotFilesAreChecked() async throws {
        defer { try? fm.removeItem(at: root) }
        try await moved()
        let secret = root.appending(path: "secret")
        try Data("secret".utf8).write(to: secret)
        for name in ["disk", "vz-efi"] {
            let snap = try DiskSnapshot.create(instanceDir: dir, name: name)
            let file = try #require(DiskSnapshot.folder(instanceDir: dir)).appending(path: "\(snap.id.uuidString)/\(name)")
            try fm.removeItem(at: file)
            try fm.createSymbolicLink(at: file, withDestinationURL: secret)
            #expect(throws: (any Error).self) { try DiskSnapshot.restore(snap, of: dir, into: dir) }
            #expect(try String(contentsOf: target, encoding: .utf8) == "disk")
            #expect(try String(contentsOf: dir.appending(path: "vz-efi"), encoding: .utf8) == "efi")
            #expect(try fm.attributesOfItem(atPath: dir.appending(path: "vz-efi").path)[.type] as? FileAttributeType == .typeRegular)
        }
    }

    /// A disk among other files, linked and registered by hand: only the disk goes with the VM.
    @Test func registeredFolderKeepsOtherFiles() async throws {
        defer { try? fm.removeItem(at: root) }
        try await moved()
        try fm.removeItem(at: marker)
        let photo = target.deletingLastPathComponent().appending(path: "photo.jpg")
        try Data("photo".utf8).write(to: photo)
        try ExternalDisk.accept(instanceDir: dir, name: "vm")
        _ = try DiskSnapshot.create(instanceDir: dir, name: "s")
        let key = ExternalDisk.key(instanceDir: dir)
        #expect(!ExternalDisk.removeExternalFolder(of: target, for: dir, key: UUID().uuidString))  // another drive by now
        #expect(!ExternalDisk.removeExternalFolder(of: target, for: dir, key: nil))
        #expect(ExternalDisk.removeExternalFolder(of: target, for: dir, key: key))
        #expect(try fm.contentsOfDirectory(atPath: target.deletingLastPathComponent().path) == ["photo.jpg"])
    }

    /// The folder is renamed while the disk is copied: the VM keeps its own disk.
    @Test func destinationThatMovedIsRefused() async throws {
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let original = Data(repeating: 7, count: 1 << 20)
        try original.write(to: dir.appending(path: "disk"))
        let folder = target.deletingLastPathComponent(), away = root.appending(path: "away")
        await #expect(throws: ExternalDisk.Failure.self) {
            try await ExternalDisk.moveOut(instanceDir: dir, name: "vm", to: target) { fraction in
                if fraction == 1 {  // the copy is made, not yet swapped in
                    try? FileManager.default.moveItem(at: folder, to: away) }
            }
        }
        #expect(ExternalDisk.placement(instanceDir: dir) == .local && ExternalDisk.key(instanceDir: dir) == nil)
        #expect(try Data(contentsOf: dir.appending(path: "disk")) == original)
        #expect(try fm.contentsOfDirectory(atPath: away.path).isEmpty)
    }

    /// A key HanaLima didn't write is replaced, and a snapshot the list wouldn't read isn't made.
    @Test func oversizedKeyAndName() async throws {
        defer { try? fm.removeItem(at: root) }
        try await moved()
        var info = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: marker)) as? [String: String])
        for key in ["", String(repeating: "k", count: 257)] {
            info["key"] = key
            try JSONSerialization.data(withJSONObject: info).write(to: marker)
            try ExternalDisk.accept(instanceDir: dir, name: "vm")
            #expect(ExternalDisk.placement(instanceDir: dir) == .external(target))
        }
        #expect(throws: (any Error).self) { try DiskSnapshot.create(instanceDir: dir, name: String(repeating: "n", count: 1 << 16)) }
        #expect(!fm.fileExists(atPath: target.deletingLastPathComponent().appending(path: "snapshots").path))
    }

    /// Another file put in the copy's place while it is made.
    @Test func replacedCopyIsRefused() async throws {
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let original = Data(repeating: 7, count: 1 << 20)
        try original.write(to: dir.appending(path: "disk"))
        let partial = target.deletingLastPathComponent().appending(path: ExternalDisk.partialName)
        await #expect(throws: ExternalDisk.Failure.self) {
            try await ExternalDisk.moveOut(instanceDir: dir, name: "vm", to: target) { fraction in
                if fraction == 1 {  // the copy is made, not yet swapped in
                    try? Data("other".utf8).write(to: partial, options: .atomic) }
            }
        }
        #expect(ExternalDisk.placement(instanceDir: dir) == .local)
        #expect(try Data(contentsOf: dir.appending(path: "disk")) == original)
        #expect(try Data(contentsOf: target) == Data("other".utf8))  // not ours to delete
    }

    /// The marker replaced, or the copy made unreadable, before the swap.
    @Test func failedMoveKeepsWhatIsNotItsOwn() async throws {
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("disk".utf8).write(to: dir.appending(path: "disk"))
        let marker = marker, partial = target.deletingLastPathComponent().appending(path: ExternalDisk.partialName)
        await #expect(throws: ExternalDisk.Failure.self) {
            try await ExternalDisk.moveOut(instanceDir: dir, name: "vm", to: target) { fraction in
                if fraction == 1 { try? Data("other".utf8).write(to: marker, options: .atomic) }
            }
        }
        #expect(try Data(contentsOf: marker) == Data("other".utf8))
        try fm.removeItem(at: target.deletingLastPathComponent())
        await #expect(throws: ExternalDisk.Failure.self) {
            try await ExternalDisk.moveOut(instanceDir: dir, name: "vm", to: target) { if $0 == 1 { chmod(partial.path, 0) } }
        }
        #expect(!fm.fileExists(atPath: target.deletingLastPathComponent().path))
        #expect(ExternalDisk.placement(instanceDir: dir) == .local)
    }

    /// Only a disk under the name it is deleted by can be registered.
    @Test func otherNamesAreNotRegistered() throws {
        defer { try? fm.removeItem(at: root) }
        for folder in [dir, target.deletingLastPathComponent()] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        let image = target.deletingLastPathComponent().appending(path: "vm.img")
        try Data("image".utf8).write(to: image)
        try fm.createSymbolicLink(at: dir.appending(path: "disk"), withDestinationURL: image)
        #expect(throws: ExternalDisk.Failure.self) { try ExternalDisk.accept(instanceDir: dir, name: "vm") }
        #expect(!fm.fileExists(atPath: marker.path))
    }

    /// A snapshot the list can't read still counts, and one that can't be deleted keeps the marker.
    @Test func snapshotsThatCannotBeReadOrDeleted() async throws {
        defer { try? fm.removeItem(at: root) }
        try await moved()
        let snap = try DiskSnapshot.create(instanceDir: dir, name: "s")
        let folder = target.deletingLastPathComponent().appending(path: "snapshots/\(snap.id.uuidString)")
        try Data(count: 1 << 20).write(to: folder.appending(path: "snapshot.json"))
        #expect(DiskSnapshot.list(instanceDir: dir).isEmpty && DiskSnapshot.exist(instanceDir: dir))
        #expect(chmod(folder.deletingLastPathComponent().path, 0) == 0)
        #expect(DiskSnapshot.exist(instanceDir: dir))
        #expect(chmod(folder.deletingLastPathComponent().path, 0o700) == 0)
        let disk = folder.appending(path: "disk"), key = ExternalDisk.key(instanceDir: dir)
        #expect(chflags(disk.path, UInt32(UF_IMMUTABLE)) == 0)
        #expect(!ExternalDisk.removeExternalFolder(of: target, for: dir, key: key))
        #expect(fm.fileExists(atPath: marker.path) && fm.fileExists(atPath: target.path))
        #expect(chflags(disk.path, 0) == 0)
        #expect(ExternalDisk.removeExternalFolder(of: target, for: dir, key: key))
        #expect(!fm.fileExists(atPath: target.deletingLastPathComponent().path))
    }

    /// `snapshots` as a link: nothing is written where it leads.
    @Test func snapshotsFolderIsNotFollowed() async throws {
        defer { try? fm.removeItem(at: root) }
        try await moved()
        let elsewhere = root.appending(path: "elsewhere")
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: target.deletingLastPathComponent().appending(path: "snapshots"), withDestinationURL: elsewhere)
        #expect(throws: (any Error).self) { try DiskSnapshot.create(instanceDir: dir, name: "s") }
        #expect(try fm.contentsOfDirectory(atPath: elsewhere.path).isEmpty)
    }
}

@Suite struct ExternalDiskCopyTests {
    private func temp() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "hanalima-copy-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 4 KiB written every 1 MiB of a 512 MiB file: data scattered like a VM disk's. rsync --sparse
    /// copied this to about twice its size; the copy must take what the original takes.
    private func scatteredFile(_ url: URL) {
        let fd = open(url.path, O_RDWR | O_CREAT | O_TRUNC, 0o644)
        ftruncate(fd, 512 << 20)
        var block = [UInt8](repeating: 7, count: 4096)
        var offset = 0
        while offset < 512 << 20 { _ = pwrite(fd, &block, 4096, off_t(offset)); offset += 1 << 20 }
        close(fd)
    }

    @Test func copyTakesTheSameSpace() async throws {
        let dir = try temp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appending(path: "src"), copy = dir.appending(path: "copy")
        scatteredFile(source)
        let folder = try OpenFolder(dir)
        try await ExternalDisk.copySparse(from: folder.file("src"), to: "copy", in: folder) { _ in }
        #expect(StorageReport.allocatedSize(of: copy) == StorageReport.allocatedSize(of: source))
        #expect(FileManager.default.contentsEqual(atPath: source.path, andPath: copy.path))
    }

    @Test func cancelledCopyLeavesNothing() async throws {
        let dir = try temp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appending(path: "src"), copy = dir.appending(path: "copy")
        scatteredFile(source)
        let folder = try OpenFolder(dir)
        let task = Task { try await ExternalDisk.copySparse(from: folder.file("src"), to: "copy", in: folder) { _ in } }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: copy.path))
    }

    @Test func noSecondDisksFolderAndEmptyOneIsRemoved() async throws {
        let dir = try temp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let chosen = dir.appending(path: "HanaLimaDisks")
        #expect(ExternalDisk.target(in: chosen, name: "vm").path.hasSuffix("HanaLimaDisks/vm/disk"))
        #expect(ExternalDisk.target(in: dir, name: "vm").path.hasSuffix("HanaLima Disks/vm/disk"))

        // Removing the last VM's folder also removes the emptied "HanaLima Disks".
        let target = ExternalDisk.target(in: dir, name: "vm")
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let instanceDir = dir.appending(path: "lima/vm")
        let marker = try JSONSerialization.data(withJSONObject: ["instanceDir": instanceDir.path])
        FileManager.default.createFile(atPath: target.deletingLastPathComponent().appending(path: "hanalima.json").path, contents: marker)
        #expect(!ExternalDisk.removeExternalFolder(of: target, for: dir.appending(path: "lima/other"), key: ExternalDisk.key(instanceDir: dir.appending(path: "lima/other"))))
        #expect(ExternalDisk.removeExternalFolder(of: target, for: instanceDir, key: ExternalDisk.key(instanceDir: instanceDir)))
        #expect(!FileManager.default.fileExists(atPath: dir.appending(path: "HanaLima Disks").path))
    }
}
