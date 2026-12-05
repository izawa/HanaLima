import Foundation

/// Disposable mode (docs/22 B): a VM on HanaLima's driver boots on APFS clones of its `disk` and
/// `vz-efi`, and the driver deletes the clones when the VM stops. `disk` and `vz-efi` stay as
/// they were (the base), so whatever looks at a stopped VM (a copy, a snapshot, a switch to
/// Lima's vz, the rescue boot) sees the base, and a crash leaves nothing to undo: the next start
/// clones afresh.
///
/// The clones sit next to the originals with names ending in ".tmp", which `limactl clone`
/// skips and `limactl rename` leaves behind (Lima 2.3's `filenames.TmpFileSuffixes`).
public enum Disposable {
    /// `vmOpts.hanalima.disposable` in lima.yaml (read by the driver; written with `limactl edit`).
    public static let setExpression = ".vmOpts.hanalima.disposable"

    static let diskName = "disk.hanalima-disposable.tmp"
    static let efiName = "vz-efi.hanalima-disposable.tmp"

    /// One boot's clones, with the inodes they were made with: a driver left behind from an
    /// earlier boot must not delete the next boot's files (the same rule as its sockets).
    public struct WorkingFiles: Sendable {
        public let disk: URL
        public let efi: URL
        let diskInode: UInt64
        let efiInode: UInt64
    }

    /// Fresh clones for a boot, after removing what an earlier boot left (a crash, a forced stop).
    /// The base must have booted once (the EFI store exists): a first boot on clones would set the
    /// guest up again at every start.
    public static func prepare(instanceDir: URL) throws -> WorkingFiles {
        let fm = FileManager.default
        let disk = instanceDir.appending(path: diskName)
        let efi = instanceDir.appending(path: efiName)
        removeLeftovers(instanceDir: instanceDir)
        let base = ExternalDisk.diskURL(instanceDir: instanceDir)
        // A disk on another drive can't be cloned next to the instance (clones stay on a volume).
        guard case .local = ExternalDisk.placement(instanceDir: instanceDir) else {
            throw ExternalDisk.Failure(message: "disposable mode needs the disk in the instance folder, not on another drive")
        }
        guard fm.fileExists(atPath: base.path) else {
            throw ExternalDisk.Failure(message: "disposable mode: \(base.path) is missing")
        }
        let baseEFI = instanceDir.appending(path: DiskSnapshot.efiName)
        guard fm.fileExists(atPath: baseEFI.path) else {
            throw ExternalDisk.Failure(message: "disposable mode needs a VM that has booted once (\(baseEFI.path) is missing)")
        }
        try DiskSnapshot.cloneFile(base, to: disk)
        do {
            try DiskSnapshot.cloneFile(baseEFI, to: efi)
        } catch {
            try? fm.removeItem(at: disk)
            throw error
        }
        guard let diskInode = inode(disk), let efiInode = inode(efi) else {
            removeLeftovers(instanceDir: instanceDir)
            throw ExternalDisk.Failure(message: "disposable mode: a clone vanished")
        }
        return WorkingFiles(disk: disk, efi: efi, diskInode: diskInode, efiInode: efiInode)
    }

    /// Deletes this boot's clones, unless another boot has since made files there.
    public static func discard(_ files: WorkingFiles) {
        removeIfSame(files.disk, inode: files.diskInode)
        removeIfSame(files.efi, inode: files.efiInode)
    }

    /// Removes clones an earlier boot left (a crash, a forced stop, or the mode turned off since).
    /// Called before every start: nothing else runs on them then (Lima starts one driver per VM).
    public static func removeLeftovers(instanceDir: URL) {
        for url in leftovers(instanceDir: instanceDir) { try? FileManager.default.removeItem(at: url) }
    }

    /// The clones a boot left behind, if any (shown nowhere; for tests and cleanup).
    public static func leftovers(instanceDir: URL) -> [URL] {
        [diskName, efiName].map { instanceDir.appending(path: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    private static func removeIfSame(_ url: URL, inode expected: UInt64) {
        guard inode(url) == expected else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private static func inode(_ url: URL) -> UInt64? {
        var info = stat()
        return lstat(url.path, &info) == 0 ? UInt64(info.st_ino) : nil
    }
}
