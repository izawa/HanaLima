import Foundation

/// A saved state of a VZ instance's disk, made by HanaLima (Lima 2.2's VZ driver has no
/// snapshots).
///
/// A snapshot is an APFS clone of `disk` (and of `vz-efi`, the EFI variable store) in a folder
/// next to the disk: instant, and it takes space only as the disk changes afterwards. Restoring
/// clones it back over the disk. Clones work only within a volume, so the folder is on the
/// disk's volume: `~/.lima/_hanalima-snapshots/<VM id>/<id>/` (keyed by the id in
/// `InstanceMetadata`, so it follows a rename), or `HanaLima Disks/<name>/snapshots/<id>/` for a
/// disk moved to another drive. Not inside the instance folder: `limactl clone` fails on
/// subfolders there ("permission denied"), and Lima skips `_` folders in `~/.lima`. Only the
/// boot disk and EFI variables are saved; settings (CPUs, memory…) and additional disks are not.
public struct DiskSnapshot: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var createdAt: Date
    /// The VM's name when the snapshot was made (shown if the VM is deleted outside HanaLima).
    public var instance: String?

    public init(id: UUID = UUID(), name: String, createdAt: Date = .now, instance: String? = nil) {
        self.id = id
        self.name = name
        self.createdAt = createdAt.wholeSeconds
        self.instance = instance
    }

    static let localFolderName = "_hanalima-snapshots"
    static let externalFolderName = "snapshots"
    static let infoName = "snapshot.json"
    static let efiName = "vz-efi"
    /// The store is 128 KiB; a drive can hold anything under its name.
    static let maxEFIBytes = 64 << 20

    /// Where `instanceDir`'s snapshots are kept; nil while a moved disk's drive is away (or another is in its place), or (for
    /// a local disk) when the VM has no record yet and `createRecord` is false.
    public static func folder(instanceDir: URL, createRecord: Bool = false) -> URL? {
        switch ExternalDisk.placement(instanceDir: instanceDir) {
        case .local:
            var record = InstanceMetadata.load(instanceDir: instanceDir)
            if record == nil, createRecord {
                record = InstanceMetadata(instanceDir: instanceDir, createdAt: nil)
                try? record?.save()
            }
            return record.map { localFolder(limaHome: instanceDir.deletingLastPathComponent(), id: $0.id) }
        case .external(let disk):
            return disk.deletingLastPathComponent().appending(path: externalFolderName, directoryHint: .isDirectory)
        case .missing, .unrecognized:
            return nil
        }
    }

    static func localFolder(limaHome: URL, id: UUID) -> URL {
        limaHome.appending(path: localFolderName, directoryHint: .isDirectory)
            .appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    /// Closes the local snapshots to other accounts (made before the folder was private).
    public static func closeToOthers(limaHome: URL) {
        PrivateFolder.close(limaHome.appending(path: localFolderName, directoryHint: .isDirectory))
    }

    public static func list(instanceDir: URL) -> [DiskSnapshot] {
        guard let folder = folder(instanceDir: instanceDir) else { return [] }
        return list(in: folder)
    }

    static func list(in folder: URL) -> [DiskSnapshot] {
        guard let entries = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return [] }
        return entries.compactMap { dir in
            guard let data = try? OpenFolder(dir).read(infoName, limit: maxInfoBytes),
                  let info = try? decoder.decode(DiskSnapshot.self, from: data), info.id.uuidString == dir.lastPathComponent else { return nil }
            return info
        }
        .sorted { $0.createdAt < $1.createdAt }
    }

    /// `folder` held open, made if `creating`. On a drive, `snapshots` must be a real folder in the disk's.
    private static func openFolder(instanceDir: URL, disk: ExternalDisk.Opened, creating: Bool = false) throws -> OpenFolder {
        guard let url = folder(instanceDir: instanceDir, createRecord: creating) else { throw failure(String(localized: "ディスクが見つかりません。")) }
        if case .local = ExternalDisk.placement(instanceDir: instanceDir) {
            if creating { try PrivateFolder.create(url) }
            return try OpenFolder(url)
        }
        return try creating ? disk.folder.makeFolder(externalFolderName) : disk.folder.folder(externalFolderName)
    }

    /// Saves the current disk. The instance must be stopped.
    public static func create(instanceDir: URL, name: String) throws -> DiskSnapshot {
        let disk = try ExternalDisk.open(instanceDir: instanceDir)
        let snapshot = DiskSnapshot(name: name, instance: instanceDir.lastPathComponent)
        let info = try encoder.encode(snapshot)
        // One the list wouldn't read back could be neither restored nor deleted.
        guard info.count <= maxInfoBytes else { throw failure(String(localized: "スナップショットの名前が長すぎます。")) }
        let folder = try openFolder(instanceDir: instanceDir, disk: disk, creating: true)
        let dir = try folder.makeFolder(snapshot.id.uuidString)
        do {
            try clone(disk.file, as: "disk", in: dir)
            if let efi = try OpenFolder(instanceDir).read(efiName, limit: maxEFIBytes) { try dir.write(efi, to: efiName, replacing: false) }
            try dir.write(info, to: infoName, replacing: false)
        } catch {
            remove(snapshot.id.uuidString, in: folder)
            throw error
        }
        return snapshot
    }

    static let restoringName = "disk.hanalima-restoring"
    private static let maxInfoBytes = 64 << 10

    private static func remove(_ name: String, in folder: OpenFolder) {
        guard let dir = try? folder.folder(name) else { return }
        for file in ["disk", efiName, infoName, ".DS_Store"] { dir.remove(file) }
        unlinkat(folder.fd, name, AT_REMOVEDIR)
    }

    /// Whether there are snapshots, also ones `list` can't read: moving the VM's disk would delete
    /// them unseen. A folder that can't be read counts.
    public static func exist(instanceDir: URL) -> Bool {
        guard let url = folder(instanceDir: instanceDir) else { return false }
        let names: [String]
        do { names = try OpenFolder(url).names() } catch { return (error as? POSIXError)?.code != .ENOENT }
        return !list(in: url).isEmpty || names.contains { UUID(uuidString: $0) != nil && FileManager.default.fileExists(atPath: url.appending(path: "\($0)/disk").path) }
    }

    /// Deletes the snapshots kept next to a moved disk, in `folder`; false when one remains.
    static func removeAll(in folder: OpenFolder) -> Bool {
        let snapshots: OpenFolder
        do { snapshots = try folder.folder(externalFolderName) } catch { return (error as? POSIXError)?.code == .ENOENT }
        guard let names = try? snapshots.names() else { return false }
        for name in names where UUID(uuidString: name) != nil { remove(name, in: snapshots) }
        snapshots.remove(".DS_Store")
        unlinkat(folder.fd, externalFolderName, AT_REMOVEDIR)
        return (try? snapshots.names().contains { UUID(uuidString: $0) != nil }) == false
    }

    /// Puts `snapshot` of `sourceDir` in place of `targetDir`'s disk (the same instance, or a
    /// copy of it made with `limactl clone`). The target must be stopped. The snapshot stays.
    public static func restore(_ snapshot: DiskSnapshot, of sourceDir: URL, into targetDir: URL) throws {
        let dir = try openFolder(instanceDir: sourceDir, disk: ExternalDisk.open(instanceDir: sourceDir)).folder(snapshot.id.uuidString)
        // Everything that is put in place is read before anything is replaced.
        let saved = try dir.file("disk")
        let efi = try dir.read(efiName, limit: maxEFIBytes)
        let disk = try ExternalDisk.open(instanceDir: targetDir)
        let restoring = restoringName
        disk.folder.remove(restoring)
        try clone(saved, as: restoring, in: disk.folder)
        do {
            // The disk may have been enlarged since: keep the larger length (the extension is a hole;
            // the guest grows its partition at boot, as after a resize).
            if saved.length < disk.file.length {
                guard truncateFile(restoring, in: disk.folder, to: disk.file.length) else { throw CheckedFile.systemError() }
            }
            try disk.folder.rename(restoring, to: disk.url.lastPathComponent, replacing: true)
        } catch {
            disk.folder.remove(restoring)
            throw failure(String(localized: "ファイルを置き換えられませんでした: \(error.localizedDescription)"))
        }
        if let efi { try OpenFolder(targetDir).write(efi, to: efiName, replacing: true) }
        forgetPinnedHostKey(instanceDir: targetDir)
    }

    /// Lima 2.3 pins the guest's SSH host key on the first boot (`ssh.known_hosts`) and refuses
    /// a different one later. A disk from an earlier point may hold other keys, or lack Lima's
    /// cloud-init setting that keeps them (snapshots taken under Lima 2.2), and then the guest
    /// makes new ones at the next boot. Forgetting the pin lets that boot pin the key again.
    static func forgetPinnedHostKey(instanceDir: URL) {
        try? FileManager.default.removeItem(at: instanceDir.appending(path: "ssh.known_hosts"))
    }

    public static func delete(_ snapshot: DiskSnapshot, instanceDir: URL) throws {
        guard let folder = folder(instanceDir: instanceDir) else { throw failure(String(localized: "ディスクが見つかりません。")) }
        try FileManager.default.removeItem(at: folder.appending(path: snapshot.id.uuidString, directoryHint: .isDirectory))
        removeIfEmpty(folder)
        let parent = folder.deletingLastPathComponent()
        if parent.lastPathComponent == localFolderName { removeIfEmpty(parent) }
    }

    /// After deleting a VM whose disk was local: its snapshots (`limactl delete` doesn't know
    /// them). A moved disk's snapshots go with its external folder.
    public static func removeLocalSnapshots(limaHome: URL, id: UUID) {
        try? FileManager.default.removeItem(at: localFolder(limaHome: limaHome, id: id))
        removeIfEmpty(limaHome.appending(path: localFolderName, directoryHint: .isDirectory))
    }

    private static func removeIfEmpty(_ folder: URL) {
        if (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.allSatisfy({ $0 == ".DS_Store" }) == true {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// "2026-10-12 11:35" as a default name.
    public static func suggestedName(_ date: Date = .now) -> String {
        date.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    }

    // MARK: -

    /// An APFS clone: only within a volume, and only on APFS (a byte copy would defeat the point).
    static func cloneFile(_ source: URL, to destination: URL) throws {
        guard clonefile(source.path, destination.path, 0) == 0 else { throw cloneFailure(CheckedFile.systemError()) }
    }

    private static func clone(_ source: OpenFile, as name: String, in folder: OpenFolder) throws {
        do { try folder.clone(source, as: name) } catch { throw cloneFailure(error) }
    }

    private static func cloneFailure(_ error: any Error) -> ExternalDisk.Failure {
        failure(String(localized: "APFS のクローンを作れませんでした（\(error.localizedDescription)）。ディスクのあるボリュームが APFS でない可能性があります。"))
    }

    private static func truncateFile(_ name: String, in folder: OpenFolder, to length: Int64) -> Bool {
        let fd = openat(folder.fd, name, O_WRONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return ftruncate(fd, length) == 0
    }

    private static func failure(_ message: String) -> ExternalDisk.Failure { ExternalDisk.Failure(message: message) }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}
