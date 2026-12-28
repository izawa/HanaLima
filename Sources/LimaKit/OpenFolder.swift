import Darwin
import Foundation

/// A folder held open. What is in it is opened, made and renamed by name from the descriptor and
/// never through a link: on a drive another computer or account can write, a name may lead
/// anywhere, and may lead somewhere else the next time it is looked up.
final class OpenFolder: @unchecked Sendable {
    let fd: Int32

    private init(fd: Int32) { self.fd = fd }
    deinit { close(fd) }

    /// Links above `url` itself are followed (the user chose the place).
    convenience init(_ url: URL) throws {
        try self.init(fd: Self.check(open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)))
    }

    private static func check(_ result: Int32) throws -> Int32 {
        guard result >= 0 else { throw CheckedFile.systemError() }
        return result
    }

    func folder(_ name: String) throws -> OpenFolder {
        try OpenFolder(fd: Self.check(openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)))
    }

    /// `folder(name)`, made for the user only when it isn't there.
    func makeFolder(_ name: String) throws -> OpenFolder {
        guard mkdirat(fd, name, 0o700) == 0 || errno == EEXIST else { throw CheckedFile.systemError() }
        return try folder(name)
    }

    /// A regular file with one link: a hard link can be another file of the user's.
    func file(_ name: String) throws -> OpenFile {
        // A FIFO must not block.
        let file = try OpenFile(fd: Self.check(openat(fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)))
        guard file.info.st_mode & S_IFMT == S_IFREG, file.info.st_nlink == 1 else {
            throw CheckedFile.Failure("expected a regular file with one link")
        }
        return file
    }

    /// An empty file at `name`, where nothing may be.
    func newFile(_ name: String) throws -> OpenFile {
        try OpenFile(fd: Self.check(openat(fd, name, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)))
    }

    /// An APFS clone of `source` at `name`, where nothing may be.
    func clone(_ source: OpenFile, as name: String) throws {
        guard fclonefileat(source.fd, fd, name, 0) == 0 else { throw CheckedFile.systemError() }
    }

    func rename(_ name: String, to other: String, replacing: Bool) throws {
        guard renameatx_np(fd, name, fd, other, replacing ? 0 : UInt32(RENAME_EXCL)) == 0 else { throw CheckedFile.systemError() }
    }

    /// Removes `name` if it is `file`, readable or not; false when that failed.
    @discardableResult
    func remove(_ name: String, ifSameAs file: OpenFile) -> Bool {
        var there = stat()
        guard fstatat(fd, name, &there, AT_SYMLINK_NOFOLLOW) == 0 else { return errno == ENOENT }
        guard there.st_dev == file.info.st_dev, there.st_ino == file.info.st_ino else { return true }
        return unlinkat(fd, name, 0) == 0
    }

    /// Whether `name` is surely not there.
    func lacks(_ name: String) -> Bool {
        var info = stat()
        return fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) != 0 && errno == ENOENT
    }

    /// What is in it.
    func names() throws -> [String] {
        let copy = try Self.check(openat(fd, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC))  // closedir closes it
        guard let dir = fdopendir(copy) else { defer { close(copy) }; throw CheckedFile.systemError() }
        defer { closedir(dir) }
        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(dir) else {
                if errno != 0 { throw CheckedFile.systemError() }
                break
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name != ".", name != ".." { names.append(name) }
        }
        return names
    }

    /// Removes the file or link `name`, if there is one.
    func remove(_ name: String) { unlinkat(fd, name, 0) }

    func read(_ name: String, limit: Int) throws -> Data? { try CheckedFile.read(name, in: fd, limit: limit) }
    func write(_ data: Data, to name: String, replacing: Bool) throws { try CheckedFile.write(data, to: name, in: fd, replacing: replacing) }

    var info: stat { Self.info(fd) }

    fileprivate static func info(_ fd: Int32) -> stat {
        var info = stat()
        fstat(fd, &info)
        return info
    }
}

/// A file held open: copies are made from what was checked, whatever its name means by then.
final class OpenFile: @unchecked Sendable {
    let fd: Int32
    fileprivate init(fd: Int32) { self.fd = fd }
    deinit { close(fd) }

    var info: stat { OpenFolder.info(fd) }
    var length: Int64 { info.st_size }
    func isSame(as other: OpenFile) -> Bool { info.st_dev == other.info.st_dev && info.st_ino == other.info.st_ino }
    /// The space it takes.
    var allocated: Int64 { Int64(info.st_blocks) * 512 }

    /// Makes it at least `length` long; the extension is a hole.
    func extend(to length: Int64) throws {
        guard self.length < length else { return }
        guard ftruncate(fd, length) == 0 else { throw CheckedFile.systemError() }
    }
}
