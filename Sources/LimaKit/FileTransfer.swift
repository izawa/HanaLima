import Foundation

/// Sending one file or folder to a running guest and fetching one back, with `limactl copy`
/// (docs/22 A). Works over Lima's SSH, so also for isolated VMs (no shares, no NIC 0: SSH is
/// on vsock). The checks here run before the copy; the copy itself is in `LimaClient.copy`.
public enum FileTransfer {
    public enum Direction: Sendable, Equatable {
        case send, fetch
    }

    /// The guest folder a send goes into by default: the guest user's home.
    public static let defaultGuestFolder = "~/"

    /// Guest paths must be absolute or start at the guest's home. scp put a relative path
    /// somewhere other than the home (Lima 2.3, 2026-12-04).
    public static func isValidGuestPath(_ path: String) -> Bool {
        path.hasPrefix("/") || path == "~" || path.hasPrefix("~/")
    }

    /// scp expands patterns and backslash escapes in a guest source path, so a fetch could copy
    /// other items than the one checked. Checked by scalar: "*" followed by a combining mark
    /// is one Character but still a "*" to scp.
    public static func hasPatternCharacters(_ path: String) -> Bool {
        path.unicodeScalars.contains { "*?[\\".unicodeScalars.contains($0) }
    }

    /// Whether the guest path (made real in the guest) is in a shared folder, or with
    /// `orContains` has one inside it. Such transfers are refused: a share's files are on the
    /// Mac already, and copying across one can write onto the source or into the copy itself.
    public static func touchesShare(_ path: String, mountPoints: [String], orContains: Bool) -> Bool {
        let path = trimmed(path)
        return mountPoints.map(trimmed).contains { mount in
            isWithin(path, mount) || (orContains && isWithin(mount, path))
        }
    }

    /// Compared as bytes: a "/" followed by a combining mark is one Character to Swift but
    /// still a separator in the guest.
    private static func isWithin(_ path: String, _ folder: String) -> Bool {
        let p = Array(path.utf8), f = Array(folder.utf8)
        return p == f || folder == "/" || (p.count > f.count && p.starts(with: f) && p[f.count] == UInt8(ascii: "/"))
    }

    private static func trimmed(_ path: String) -> String {
        var bytes = Array(path.utf8)
        while bytes.count > 1, bytes.last == UInt8(ascii: "/") { bytes.removeLast() }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// limactl reads a Mac path with a colon as `<instance>:<path>`.
    public static func isValidHostPath(_ path: String) -> Bool {
        !path.unicodeScalars.contains(":")
    }

    /// The last component of a guest path ("/var/log/nginx/" → "nginx"), or nil for "/", "~"
    /// and "~/" (there is no single item to fetch).
    /// Split at "/" bytes, as the guest does (see `isWithin`).
    public static func guestName(_ path: String) -> String? {
        let trimmed = trimmed(path)
        guard trimmed != "/", trimmed != "~",
              let name = trimmed.utf8.split(separator: UInt8(ascii: "/")).last.map({ String(decoding: $0, as: UTF8.self) }),
              name != ".", name != ".." else { return nil }
        return name
    }

    /// Where an item named `name` ends up when sent into the guest folder `folder`.
    public static func guestDestination(folder: String, name: String) -> String {
        folder.hasSuffix("/") ? folder + name : folder + "/" + name
    }

    /// `limactl copy` arguments. scp, not the default rsync: rsync failed on a guest source
    /// path with spaces. `-r` lets one call take either a file or a folder.
    /// Without `recursive`, scp refuses a folder (MCP's fetch_file takes one file only).
    static func copyArguments(source: String, target: String, recursive: Bool = true) -> [String] {
        ["copy", "--backend=scp"] + (recursive ? ["-r"] : []) + [source, target]
    }

    /// The `instance:path` operand for the guest side. limactl hands the path to scp in an
    /// `scp://` URI without encoding it, and scp decodes "%2A" to "*" and "+" to a space: with
    /// `/tmp/a+b` it read and wrote `/tmp/a b` (Lima 2.3.2, 2026-12-28).
    public static func guestOperand(instance: String, path: String) -> String {
        var encoded = String.UnicodeScalarView()
        for scalar in path.unicodeScalars {
            switch scalar {
            case "%": encoded.append(contentsOf: "%25".unicodeScalars)
            case "+": encoded.append(contentsOf: "%2B".unicodeScalars)
            default: encoded.append(scalar)
            }
        }
        return "\(instance):\(String(encoded))"
    }

    /// Whether `folder` on the Mac is one of `shares`, the folders a running guest can write to, or
    /// in one: that guest could put a link in a copy's way and have it write any file of the user's.
    /// Folders are compared by identity, so case and links in the paths don't matter.
    public static func isInside(_ shares: [URL], folder: URL) -> Bool {
        !Set(shares.compactMap { FolderID.chain(of: $0).first }).isDisjoint(with: FolderID.passed(resolving: folder))
    }

    /// Whether sending `item` would read from one of `shares`: `item` is in one, holds one, or
    /// leads into one through a link. That guest could swap a file for a link while scp runs, and
    /// have it send any file of the user's.
    public static func reaches(_ shares: [URL], from item: URL) -> Bool {
        let shared = shares.map { FolderID.chain(of: $0) }.filter { !$0.isEmpty }
        guard !shared.isEmpty else { return false }
        let roots = Set(shared.map { $0[0] })
        func touches(_ url: URL) -> Bool {
            let chain = FolderID.chain(of: url)
            // Also when it leads nowhere now: a link in a share can be pointed elsewhere.
            if !roots.isDisjoint(with: FolderID.passed(resolving: url)) { return true }
            return chain.first.map { own in shared.contains { $0.contains(own) } } ?? false
        }
        var pending = [item], seen = Set<FolderID>()
        while let next = pending.popLast() {
            guard !Task.isCancelled else { return true }
            // Before `seen`: another link may lead to the same place through a share.
            if touches(next) { return true }
            guard let id = FolderID.chain(of: next).first, seen.insert(id).inserted else { continue }
            // Below a folder only links lead elsewhere.
            guard let walker = FileManager.default.enumerator(at: next.resolvingSymlinksInPath(), includingPropertiesForKeys: [.isSymbolicLinkKey]) else { continue }
            for case let url as URL in walker
            where (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { pending.append(url) }
        }
        return false
    }

    private struct FolderID: Hashable {
        let device: dev_t, inode: ino_t

        /// By bytes, as the kernel splits: "/" and a combining mark after it are one Character.
        private static func names(_ path: String) -> [String] {
            path.utf8.split(separator: UInt8(ascii: "/")).map { String(decoding: $0, as: UTF8.self) }
        }

        /// Every folder that decides where `url` leads: those above it, and those above each link on
        /// the way, since who can write there can change the link.
        static func passed(resolving url: URL) -> Set<FolderID> {
            var ids = Set<FolderID>(), at = "/", links = 0
            var rest = names(url.path)
            while !rest.isEmpty {
                let name = rest.removeFirst()
                if name == "." { continue }
                if name == ".." { at = (at as NSString).deletingLastPathComponent; continue }
                let path = (at as NSString).appendingPathComponent(name)
                guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path), links < 64 else { at = path; continue }
                links += 1
                ids.formUnion(chain(of: URL(filePath: at)))
                if target.hasPrefix("/") { at = "/" }
                rest = names(target) + rest
            }
            // What isn't there can be made by whoever writes to the nearest folder that is.
            while at != "/", access(at, F_OK) != 0 { at = (at as NSString).deletingLastPathComponent }
            return ids.union(chain(of: URL(filePath: at)))
        }

        /// `url` (links resolved), then every folder above it; empty if it isn't there.
        static func chain(of url: URL) -> [FolderID] {
            guard let real = realpath(url.path, nil) else { return [] }
            defer { free(real) }
            var path = String(cString: real), chain: [FolderID] = []
            while true {
                var info = stat()
                guard stat(path, &info) == 0 else { return [] }
                chain.append(FolderID(device: info.st_dev, inode: info.st_ino))
                if path == "/" { return chain }
                path = (path as NSString).deletingLastPathComponent
            }
        }
    }

    /// What the guest side looks like before a copy.
    public enum GuestState: String, Sendable, Equatable {
        /// Send: the folder exists and has nothing named like the item.
        case free
        /// Send: something with that name is there (scp overwrites a file, merges a folder).
        case exists
        /// Send: that name is a symbolic link (scp would write to what it points to).
        case link
        /// Send: the folder isn't there (scp would copy a folder under the folder's name).
        case folderMissing
        /// Fetch: the item is there.
        case found
        /// Fetch: the item isn't there.
        case missing
    }

    /// The guest's answer: the state, and the real path (links resolved) of the send's folder
    /// or the fetched item, for the share check.
    public struct GuestProbe: Sendable, Equatable {
        public let state: GuestState
        public let realPath: String?
    }

    /// A script for `sh -s` in the guest that prints the state and then the real path. The
    /// paths are single-quoted literals, and "~" is expanded to `$HOME` here. `itemName` is
    /// the sent item's name; nil probes a fetch's source.
    static func probeScript(path: String, itemName: String?) -> String {
        let head = """
        p=\(ShellWord.quoted(path))
        case "$p" in "~") p="$HOME" ;; "~/"*) p="$HOME/${p#"~/"}" ;; esac

        """
        guard let itemName else {
            return head + """
            if [ ! -e "$p" ] && [ ! -L "$p" ]; then echo missing; exit 0; fi
            echo found; readlink -f "$p" || exit 1
            """
        }
        return head + """
        [ -d "$p" ] || { echo folderMissing; exit 0; }
        t="$p/"\(ShellWord.quoted(itemName))
        if [ -L "$t" ]; then s=link; elif [ -e "$t" ]; then s=exists; else s=free; fi
        echo "$s"; readlink -f "$p" || exit 1
        """
    }

    /// nil unless the output is exactly the state and (when found) one absolute path: a real
    /// path with a line break in it can't be told apart, so it is refused.
    static func probe(stdout lines: [String]) -> GuestProbe? {
        guard let state = lines.first.flatMap(GuestState.init(rawValue:)) else { return nil }
        if [.folderMissing, .missing].contains(state) {
            return lines.count == 1 ? GuestProbe(state: state, realPath: nil) : nil
        }
        guard lines.count == 2, lines[1].hasPrefix("/") else { return nil }
        return GuestProbe(state: state, realPath: lines[1])
    }

    /// Reads the probe's output, which the guest decides: no more than the two lines it should
    /// be, and not for longer than `deadline`.
    static func probe(_ output: AsyncThrowingStream<OutputLine, Error>, deadline: Duration = .seconds(20)) async throws -> GuestProbe {
        let failure = ExternalDisk.Failure(message: String(localized: "ゲストの応答を読み取れませんでした。"))
        return try await withThrowingTaskGroup(of: GuestProbe?.self) { group in
            group.addTask {
                var lines: [String] = [], bytes = 0
                for try await line in output {
                    bytes += line.text.utf8.count + 1
                    if case .stdout(let s) = line { lines.append(s) }
                    guard lines.count <= 2, bytes <= 8192 else { throw failure }
                }
                return probe(stdout: lines)
            }
            group.addTask { try await Task.sleep(for: deadline); return nil }
            defer { group.cancelAll() }
            guard let answer = try await group.next() ?? nil else { throw failure }
            return answer
        }
    }

    /// Whether something (a dangling link included) is at `url` on the Mac.
    public static func hostItemExists(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    /// Symbolic links in what a send copies: the item itself, or those inside a folder, as
    /// "path → target" with the path relative to the folder (at most `limit`). scp copies what
    /// a link points to, not the link, so these are shown before a send.
    public static func symlinks(in folder: URL, limit: Int = 20) -> (paths: [String], more: Bool) {
        if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: folder.path) {
            return (["\(folder.lastPathComponent) → \(target)"], false)
        }
        let isFolder = (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        guard isFolder, let walker = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey], options: []) else { return ([], false) }
        let base = folder.standardizedFileURL.path
        var found: [String] = []
        for case let url as URL in walker {
            if Task.isCancelled { return (found, false) }
            guard (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true else { continue }
            if found.count == limit { return (found, true) }
            let path = url.standardizedFileURL.path
            let relative = path.hasPrefix(base + "/") ? String(path.dropFirst(base.count + 1)) : path
            let target = (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) ?? "?"
            found.append("\(relative) → \(target)")
        }
        return (found, false)
    }
}
