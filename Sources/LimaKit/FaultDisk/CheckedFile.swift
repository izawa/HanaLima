import CryptoKit
import Darwin
import Foundation

/// Small files kept beside a VM's disk: never through a link, never past a size limit, and never
/// half written.
enum CheckedFile {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    static func systemError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    /// The bytes of a regular file with one link and at most `limit` bytes; nil when there is none.
    static func read(_ url: URL, limit: Int) throws -> Data? { try read(url.path, in: AT_FDCWD, limit: limit) }

    /// `path` from the open folder `folder`.
    static func read(_ path: String, in folder: Int32, limit: Int) throws -> Data? {
        // A FIFO must not block the type check.
        let fd = openat(folder, path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw systemError() }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw systemError() }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
            throw Failure("expected a regular file with one link")
        }
        guard info.st_size <= limit else { throw Failure("file exceeds \(limit >> 20) MiB") }
        let data = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: limit + 1) ?? Data()
        guard data.count == info.st_size else { throw Failure("file size changed while reading") }
        return data
    }

    /// Writes `<name>.<random>.tmp` with O_EXCL, O_NOFOLLOW and 0600, fsyncs it, and renames it to
    /// `url`. Nothing at `url` changes if any step fails; without `replacing`, an existing file is one.
    static func write(_ data: Data, to url: URL, replacing: Bool) throws {
        try write(data, to: url.path, in: AT_FDCWD, replacing: replacing)
    }

    static func write(_ data: Data, to path: String, in folder: Int32, replacing: Bool) throws {
        let temp = "\(path).\(UUID().uuidString.prefix(8).lowercased()).tmp"
        let fd = openat(folder, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw systemError() }
        do {
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            guard fsync(fd) == 0 else { throw systemError() }
            try handle.close()
            guard renameatx_np(folder, temp, folder, path, replacing ? 0 : UInt32(RENAME_EXCL)) == 0 else { throw systemError() }
        } catch {
            unlinkat(folder, temp, 0)
            throw error
        }
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
