import Darwin
import Foundation

/// Where a fetch lands before its item is moved into the folder the person chose: a new private
/// folder inside it (so on the same volume). What scp wrote is looked at first, and nothing that
/// is in the chosen folder can be written over.
struct FetchStage {
    let folder: URL
    let url: URL

    init(in folder: URL) throws {
        self.folder = folder
        // Not hidden: after a crash the person can find what is left of a large file.
        url = folder.appending(path: "HanaLima-fetch-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try PrivateFolder.create(url, withIntermediateDirectories: false)
    }

    /// Moves the one item, which must be named `name`, into the chosen folder.
    func place(_ name: String) throws {
        // The Finder may add its own file to a folder that is open.
        let names = try FileManager.default.contentsOfDirectory(atPath: url.path).filter { $0 != ".DS_Store" || $0 == name }
        guard names == [name] else {
            throw ExternalDisk.Failure(message: String(localized: "指定したものと違う名前のファイルが届いたので、保存しませんでした。"))
        }
        let source = url.appending(path: name).path, target = folder.appending(path: name).path
        guard renamex_np(source, target, UInt32(RENAME_EXCL)) != 0 else { return }
        var error = errno
        if error == ENOTSUP {
            guard let reason = Self.moveByReserving(source, target) else { return }
            error = reason
        }
        throw ExternalDisk.Failure(message: error == EEXIST
            ? String(localized: "保存先に「\(name)」がすでにあります。別の保存先を選ぶか、先に移動してください。")
            : String(localized: "保存先へ移せませんでした: \(String(cString: strerror(error)))"))
    }

    /// For a volume without RENAME_EXCL: takes the name with an empty item of the same kind, which
    /// fails if it is in use, then moves over that. Returns the errno, or nil.
    static func moveByReserving(_ source: String, _ target: String) -> Int32? {
        var info = stat()
        guard lstat(source, &info) == 0 else { return errno }
        if info.st_mode & S_IFMT == S_IFDIR {
            guard mkdir(target, 0o700) == 0 else { return errno }
        } else {
            let fd = open(target, O_CREAT | O_EXCL | O_WRONLY, 0o600)
            guard fd >= 0 else { return errno }
            close(fd)
        }
        guard rename(source, target) != 0 else { return nil }
        let error = errno
        // Only if still empty: a folder by rmdir, a file by its size.
        if info.st_mode & S_IFMT == S_IFDIR { rmdir(target) } else if lstat(target, &info) == 0, info.st_size == 0 { unlink(target) }
        return error
    }

    func discard() { try? FileManager.default.removeItem(at: url) }
}
