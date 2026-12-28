import Darwin
import Foundation

/// Folders that hold VM disks outside the instance folder (Lima makes that one 0700, and the disk
/// in it 0644): only the user may enter them, or every account on the Mac could read the disks.
enum PrivateFolder {
    /// Creates `url`, and the folders above it that are missing, for the user only.
    static func create(_ url: URL, withIntermediateDirectories: Bool = true) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: withIntermediateDirectories,
                                                attributes: [.posixPermissions: 0o700])
    }

    /// Takes other accounts' access to `url` away (folders made before they were private). Not
    /// through a link at `url`.
    static func close(_ url: URL) {
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { return }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o077 != 0 else { return }
        _ = fchmod(fd, 0o700)
    }
}
