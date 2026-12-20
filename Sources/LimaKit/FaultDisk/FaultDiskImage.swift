import Darwin
import Foundation

/// The fault disk's raw file in the instance folder, `hanalima-fault-<uuid>.raw` (docs/27).
public enum FaultDiskImage {
    public struct Entry: Equatable, Sendable, Identifiable {
        public let id: UUID
        public let bytes: Int64
        public init(id: UUID, bytes: Int64) {
            self.id = id
            self.bytes = bytes
        }
    }

    public static func parseID(_ text: String?) -> UUID? {
        guard let text, let id = UUID(uuidString: text), id.uuidString.lowercased() == text.lowercased() else { return nil }
        return id
    }

    static func configuredID(in config: JSONValue) -> UUID? {
        parseID(config["vmOpts"]?["hanalima"]?["faultDisk"]?.stringValue)
    }

    /// An override can hide a disk that lima.yaml will use again when the override is removed.
    public static func referencedIDs(raw: JSONValue, effective: JSONValue) -> Set<UUID> {
        Set([raw, effective].compactMap(configuredID(in:)))
    }

    public static func url(instanceDir: URL, id: UUID) -> URL {
        instanceDir.appending(path: "hanalima-fault-\(id.uuidString.lowercased()).raw")
    }

    public static func create(instanceDir: URL, bytes: Int64) throws -> UUID {
        guard bytes > 0, bytes.isMultiple(of: Int64(FaultDiskRequest.sectorSize)) else { throw POSIXError(.EINVAL) }
        let id = UUID()
        let path = url(instanceDir: instanceDir, id: id).path
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        guard ftruncate(fd, bytes) == 0 else {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            unlink(path)
            throw error
        }
        return id
    }

    public static func list(instanceDir: URL) -> [Entry] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: instanceDir.path)) ?? []
        let prefix = "hanalima-fault-"
        return names.sorted().compactMap { name in
            guard name.hasPrefix(prefix), name.hasSuffix(".raw"),
                  let id = parseID(String(name.dropFirst(prefix.count).dropLast(4))) else { return nil }
            let file = url(instanceDir: instanceDir, id: id)
            guard file.lastPathComponent == name else { return nil }
            var info = stat()
            guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            return Entry(id: id, bytes: info.st_size)
        }
    }

    public static func delete(instanceDir: URL, id: UUID) throws {
        // Require the actual directory entry's spelling even on case-insensitive volumes.
        guard list(instanceDir: instanceDir).contains(where: { $0.id == id }) else { throw POSIXError(.ENOENT) }
        guard unlink(url(instanceDir: instanceDir, id: id).path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
