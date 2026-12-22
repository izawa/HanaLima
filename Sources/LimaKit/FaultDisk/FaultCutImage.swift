import Darwin
import Foundation

/// The fault disk as a power cut left it, before anything repaired it (docs/28 chapter 7): a
/// read-only APFS clone in the VM's folder, never attached itself. It holds guest data.
public enum FaultCutImage {
    public struct File: Equatable, Identifiable, Sendable {
        /// The ID of the cut's record, when that could be saved.
        public let id: UUID
        /// The disk's size.
        public let bytes: Int64
        /// Blocks in use, also those shared with the disk it was cloned from.
        public let allocatedBytes: Int64
        public let modified: Date
    }

    private static let prefix = "hanalima-fault-image-", suffix = ".raw"

    public static func url(instanceDir: URL, id: UUID) -> URL {
        instanceDir.appending(path: prefix + id.uuidString.lowercased() + suffix)
    }

    /// Before the cut is armed: tries it with an empty file, on the volume of the disk.
    public static func checkCloning(instanceDir: URL) throws {
        let probe = url(instanceDir: instanceDir, id: UUID())
        let source = probe.appendingPathExtension("probe")
        try CheckedFile.write(Data(), to: source, replacing: false)
        defer { unlink(source.path) }
        guard clonefile(source.path, probe.path, 0) == 0 else {
            throw DriverControl.Failure("files can't be cloned on the VM's volume (\(String(cString: strerror(errno)))): keepImage needs APFS")
        }
        unlink(probe.path)
    }

    /// Clones the open disk `fd`. Never a byte copy, and never over a file.
    public static func save(disk fd: Int32, instanceDir: URL, id: UUID) throws {
        try clone(fd, to: url(instanceDir: instanceDir, id: id), mode: 0o400)
    }

    private static func clone(_ fd: Int32, to url: URL, mode: mode_t) throws {
        guard fclonefileat(fd, AT_FDCWD, url.path, 0) == 0 else { throw CheckedFile.systemError() }
        guard lchmod(url.path, mode) == 0 else {
            let error = CheckedFile.systemError()
            unlink(url.path)
            throw error
        }
    }

    /// The newest first.
    public static func list(instanceDir: URL) -> [File] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: instanceDir.path)) ?? []
        return names.compactMap { name -> File? in
            guard let id = parse(name) else { return nil }
            var info = stat()
            guard lstat(instanceDir.appending(path: name).path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            return File(id: id, bytes: info.st_size, allocatedBytes: info.st_blocks * 512,
                        modified: Date(timeIntervalSince1970: TimeInterval(info.st_ctimespec.tv_sec)))
        }.sorted { ($0.modified, $0.id.uuidString) > ($1.modified, $1.id.uuidString) }
    }

    /// A new fault disk with the image's bytes, for a stopped VM. The image stays as it is.
    public static func createDisk(instanceDir: URL, from id: UUID) throws -> UUID {
        let fd = open(url(instanceDir: instanceDir, id: id).path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw CheckedFile.systemError() }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw CheckedFile.systemError() }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_size > 0, info.st_size.isMultiple(of: Int64(FaultDiskRequest.sectorSize)) else {
            throw POSIXError(.EINVAL)
        }
        let disk = UUID()
        try clone(fd, to: FaultDiskImage.url(instanceDir: instanceDir, id: disk), mode: 0o600)
        return disk
    }

    public static func delete(instanceDir: URL, id: UUID) throws {
        guard unlink(url(instanceDir: instanceDir, id: id).path) == 0 else { throw CheckedFile.systemError() }
    }

    /// For a copied VM: the images belong to the original.
    static func removeAll(instanceDir: URL) throws {
        for name in try FileManager.default.contentsOfDirectory(atPath: instanceDir.path) where parse(name) != nil {
            guard unlink(instanceDir.appending(path: name).path) == 0 || errno == ENOENT else { throw CheckedFile.systemError() }
        }
    }

    private static func parse(_ name: String) -> UUID? {
        guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { return nil }
        let text = String(name.dropFirst(prefix.count).dropLast(suffix.count))
        return FaultDiskImage.parseID(text).flatMap { $0.uuidString.lowercased() == text ? $0 : nil }
    }
}
