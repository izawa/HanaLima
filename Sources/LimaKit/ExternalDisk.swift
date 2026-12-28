import Foundation

/// Where an instance's main disk lives.
public enum DiskPlacement: Equatable, Sendable {
    /// `~/.lima/<name>/disk` is the file itself.
    case local
    /// `disk` is a symbolic link to a file elsewhere (e.g. an external drive), which is there.
    case external(URL)
    /// `disk` is a link whose target can't be found: the drive is probably not connected.
    case missing(URL)
    /// Something is at the link's target, but not the disk that was moved there: the drive is
    /// another one or was changed (see `ExternalDisk.key`), or what's there isn't a plain file.
    case unrecognized(URL)

    /// The disk is there and is the instance's.
    public var isUsable: Bool {
        switch self {
        case .local, .external: true
        case .missing, .unrecognized: false
        }
    }

    /// The external file, whether or not it's reachable.
    public var externalURL: URL? {
        switch self {
        case .local: nil
        case .external(let url), .missing(let url), .unrecognized(let url): url
        }
    }
}

/// Moves an instance's disk to another volume and back.
///
/// Lima keeps everything in `~/.lima/<name>`, and listing only counts real directories there, so
/// the folder must stay. The disk image is the only large file; it moves out and a symbolic link
/// takes its place. Lima follows the link for start, edit (including resizing) and QEMU
/// snapshots; `limactl delete` removes only the link (see docs/05).
///
/// Copies keep the image sparse (see `copySparse`): across volumes, `cp`, `ditto` and `mv` fill
/// in the holes, so a 230 MB disk with a 10 GB size would take 10 GB.
public enum ExternalDisk {
    public static let folderName = "HanaLima Disks"
    static let markerName = "hanalima.json"
    static let partialName = "disk.partial"
    /// In the instance folder: the random key that the marker on the drive must also hold. A drive
    /// with the same name and folders isn't taken for the one the disk was moved to. Its own file,
    /// so that an earlier HanaLima, which rewrites the VM's record without what it doesn't know,
    /// keeps it. `limactl clone` copies it with the link (see `owner(sharingWith:)`).
    static let keyName = "hanalima-disk.key"

    public static func diskURL(instanceDir: URL) -> URL { instanceDir.appending(path: "disk") }

    /// Reads the link and what it leads to. A disk whose instance has no key (moved by an earlier
    /// HanaLima, or linked by hand) counts as external; `claim` gives it one.
    public static func placement(instanceDir: URL) -> DiskPlacement {
        guard let url = linkTarget(instanceDir: instanceDir) else { return .local }
        do {
            _ = try openExternal(url, instanceDir: instanceDir)
            return .external(url)
        } catch let error as POSIXError where error.code == .ENOENT {
            return .missing(url)
        } catch {
            return .unrecognized(url)
        }
    }

    private static func linkTarget(instanceDir: URL) -> URL? {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: diskURL(instanceDir: instanceDir).path))
            .map { URL(filePath: $0, relativeTo: instanceDir).standardizedFileURL }
    }

    /// An instance's disk held open, with the folder it is in.
    struct Opened {
        var url: URL
        var folder: OpenFolder
        var file: OpenFile
    }

    /// The disk of `instanceDir`, wherever it is. The one link followed is the instance's own.
    static func open(instanceDir: URL) throws -> Opened {
        if let url = linkTarget(instanceDir: instanceDir) {
            do { return try openExternal(url, instanceDir: instanceDir) } catch let error as POSIXError where error.code == .ENOENT {
                throw Failure(message: String(localized: "外部のディスクが見つかりません。"))
            } catch {
                throw Failure(message: unrecognizedMessage(url))
            }
        }
        let folder = try OpenFolder(instanceDir)
        do { return try Opened(url: diskURL(instanceDir: instanceDir), folder: folder, file: folder.file("disk")) } catch {
            throw Failure(message: String(localized: "ディスクが見つかりません。"))
        }
    }

    public static func unrecognizedMessage(_ disk: URL) -> String {
        String(localized: "\(disk.path) を開けないか、この仮想マシンのディスクとして登録したものと違います。同じ名前の別のドライブがつながっているか、ドライブの中身が変えられた可能性があります。")
    }

    private static func openExternal(_ url: URL, instanceDir: URL, checkingKey: Bool = true) throws -> Opened {
        let folder = try OpenFolder(url.deletingLastPathComponent())
        let file = try folder.file(url.lastPathComponent)
        try checkVolume(of: url, folder: folder)
        if checkingKey, let key = key(instanceDir: instanceDir) {
            guard marker(in: folder)?.key == key else { throw CheckedFile.Failure("not the disk that was moved here") }
        }
        return Opened(url: url, folder: folder, file: file)
    }

    /// A link higher up, on the drive, can lead off it.
    private static func checkVolume(of url: URL, folder: OpenFolder) throws {
        var volume = stat()
        let parts = url.pathComponents
        if parts.count > 3, parts[1] == "Volumes", lstat("/Volumes/\(parts[2])", &volume) == 0,
           volume.st_mode & S_IFMT == S_IFDIR, volume.st_dev != folder.info.st_dev {
            throw CheckedFile.Failure("not on its volume")
        }
    }

    /// Why `instanceDir`'s VM can't start on its disk, in English: for the driver, which also
    /// starts VMs the app didn't check (a terminal, start at login).
    public static func startProblem(instanceDir: URL) -> String? {
        if let owner = owner(sharingWith: instanceDir) { return "the disk is shared with \(owner.lastPathComponent)" }
        return switch placement(instanceDir: instanceDir) {
        case .local, .external: nil
        case .missing(let url): "the disk isn't at \(url.path); is its drive connected?"
        case .unrecognized(let url): "\(url.path) can't be opened or isn't the disk that was moved there; check it in HanaLima (the VM's settings)"
        }
    }

    // MARK: Marker and key

    /// `hanalima.json` next to a moved disk.
    private struct Marker: Codable {
        var instance: String?
        var instanceDir: String
        var movedAt: String?
        var note: String?
        /// Nil in one written by an earlier HanaLima.
        var key: String?

        init(name: String, instanceDir: URL, key: String) {
            instance = name
            self.instanceDir = instanceDir.path
            movedAt = ISO8601DateFormatter().string(from: .now)
            note = "Disk of the Lima instance above, moved here by HanaLima. ~/.lima/\(name)/disk links to it."
            self.key = key
        }

        var owner: URL { URL(filePath: instanceDir, directoryHint: .isDirectory) }

        func write(in folder: OpenFolder) throws {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try folder.write(encoder.encode(self), to: markerName, replacing: true)
        }
    }

    private static func marker(in folder: OpenFolder) -> Marker? {
        (try? folder.read(markerName, limit: 64 << 10)).flatMap { try? JSONDecoder().decode(Marker.self, from: $0) }
    }

    /// Nil when there is none. One that can't be read matches no marker.
    public static func key(instanceDir: URL) -> String? {
        do {
            return try CheckedFile.read(instanceDir.appending(path: keyName), limit: 256).map { String(decoding: $0, as: UTF8.self) }
        } catch { return "" }
    }

    private static func setKey(_ key: String?, instanceDir: URL) throws {
        let url = instanceDir.appending(path: keyName)
        if let key { try CheckedFile.write(Data(key.utf8), to: url, replacing: true) } else { unlink(url.path) }
    }

    /// Another instance whose moved disk this instance's link also points to, which happens when
    /// `limactl clone` copies the link (not the disk). Starting either would write the other's
    /// disk, and deleting the copy must leave the disk alone. The owner is the instance the
    /// marker names, while it still links there; a marker naming an instance that is gone or
    /// links elsewhere (renamed, deleted) is taken over by `claim`.
    public static func owner(sharingWith instanceDir: URL) -> URL? {
        guard let target = linkTarget(instanceDir: instanceDir),
              let named = markedOwner(of: target), !samePath(named, instanceDir), links(named, to: target) else { return nil }
        return named
    }

    /// Settles whose the moved disk of `instanceDir` is, when nothing contradicts it:
    /// - the marker names an instance that no longer links to the disk (renamed or deleted outside
    ///   HanaLima): it names this one from now on. Without this, two clones of a renamed VM would
    ///   both look like owners;
    /// - the disk was moved by an earlier HanaLima: it gets its key.
    public static func claim(instanceDir: URL, name: String) {
        guard case .external(let target) = placement(instanceDir: instanceDir),
              let disk = try? openExternal(target, instanceDir: instanceDir), let marker = marker(in: disk.folder) else { return }
        let isNamed = samePath(marker.owner, instanceDir)
        guard isNamed || !links(marker.owner, to: target) else { return }
        try? register(disk, instanceDir: instanceDir, name: name, marker: marker, rewriting: !isNamed)
    }

    /// The user says that what is at the link is `instanceDir`'s disk after all.
    public static func accept(instanceDir: URL, name: String) throws {
        guard let target = linkTarget(instanceDir: instanceDir) else { return }
        // What a registered disk is deleted by, and what HanaLima calls every one it moves.
        guard target.lastPathComponent == "disk" else {
            throw Failure(message: String(localized: "登録できるのは、「disk」という名前のファイルだけです（\(target.path)）。"))
        }
        let disk: Opened
        do { disk = try openExternal(target, instanceDir: instanceDir, checkingKey: false) } catch {
            throw Failure(message: String(localized: "\(target.path) は、通常のファイルとして開けません。"))
        }
        let marker = marker(in: disk.folder)
        if let owner = marker?.owner, !samePath(owner, instanceDir), links(owner, to: target) {
            throw Failure(message: String(localized: "このディスクは「\(owner.lastPathComponent)」のものです。"))
        }
        try register(disk, instanceDir: instanceDir, name: name, marker: marker, rewriting: true)
    }

    private static func register(_ disk: Opened, instanceDir: URL, name: String, marker: Marker?, rewriting: Bool) throws {
        // Only what HanaLima writes as one: the drive may hold anything.
        let key = marker?.key.flatMap(UUID.init(uuidString:))?.uuidString ?? UUID().uuidString
        // The marker first: a key without its marker would refuse the disk.
        if rewriting || marker?.key != key { try Marker(name: name, instanceDir: instanceDir, key: key).write(in: disk.folder) }
        if self.key(instanceDir: instanceDir) != key { try setKey(key, instanceDir: instanceDir) }
    }

    private static func links(_ instanceDir: URL, to target: URL) -> Bool {
        linkTarget(instanceDir: instanceDir).map { samePath($0, target) } == true
    }

    /// Closes the folder of `instanceDir`'s moved disk to other accounts (made before these
    /// folders were private); only one whose marker names the instance.
    public static func closeToOthers(instanceDir: URL) {
        guard case .external(let target) = placement(instanceDir: instanceDir),
              let named = markedOwner(of: target), samePath(named, instanceDir) else { return }
        PrivateFolder.close(target.deletingLastPathComponent())
    }

    /// The instance folder the marker next to `disk` names.
    static func markedOwner(of disk: URL) -> URL? {
        (try? OpenFolder(disk.deletingLastPathComponent())).flatMap(marker(in:))?.owner
    }

    public static func samePath(_ a: URL, _ b: URL) -> Bool {
        let path = { (u: URL) -> Substring in
            let p = u.standardizedFileURL.path(percentEncoded: false)
            return p.count > 1 && p.hasSuffix("/") ? p.dropLast() : Substring(p)
        }
        return path(a) == path(b)
    }

    /// `<folder>/HanaLima Disks/<name>/disk`, or `<folder>/<name>/disk` when the chosen folder is
    /// already such a folder ("HanaLima Disks", "HanaLimaDisks", "hanalima-disks"…).
    public static func target(in folder: URL, name: String) -> URL {
        let base = isDisksFolder(folder) ? folder : folder.appending(path: folderName, directoryHint: .isDirectory)
        return base.appending(path: name, directoryHint: .isDirectory).appending(path: "disk")
    }

    static func isDisksFolder(_ folder: URL) -> Bool {
        let letters = folder.lastPathComponent.lowercased().filter { $0.isLetter }
        return letters == "hanalimadisks"
    }

    // MARK: Checking a destination

    public struct DestinationCheck: Sendable, Equatable {
        public enum Problem: Sendable, Equatable {
            /// Same volume as the instance: moving frees nothing.
            case sameVolume
            /// Not APFS: a sparse image would take its full size (exFAT and the like).
            case notAPFS(String)
            case notEnoughSpace
            /// `HanaLima Disks/<name>` already exists there.
            case alreadyExists
            case notWritable
        }

        public var target: URL
        public var volumeName: String
        public var fileSystem: String
        public var available: Int64
        public var required: Int64
        public var problems: [Problem]
        /// "Ignore ownership on this volume", the default for external drives: every account on
        /// the Mac can read and change the disk there, whatever its mode.
        public var ignoresOwnership = false

        public var isOK: Bool { problems.isEmpty }
    }

    /// Checks `folder` as a destination for an instance's disk. `required` is the space the copy
    /// needs (the disk's allocated size); pass 0 before the disk exists (at creation).
    public static func check(folder: URL, instanceDir: URL, name: String, required: Int64) -> DestinationCheck {
        let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeTypeNameKey, .volumeIdentifierKey,
                                         .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
                                         .volumeIsReadOnlyKey]
        let volume = try? folder.resourceValues(forKeys: keys)
        let home = try? instanceDir.deletingLastPathComponent().resourceValues(forKeys: [.volumeIdentifierKey])
        let target = target(in: folder, name: name)
        let fileSystem = volume?.volumeTypeName ?? ""
        let available = availableSpace(volume)
        var problems: [DestinationCheck.Problem] = []
        if let a = volume?.volumeIdentifier as? NSObject, let b = home?.volumeIdentifier as? NSObject, a.isEqual(b) {
            problems.append(.sameVolume)
        }
        if fileSystem.lowercased() != "apfs" { problems.append(.notAPFS(fileSystem)) }
        if volume?.volumeIsReadOnly == true || !FileManager.default.isWritableFile(atPath: folder.path) {
            problems.append(.notWritable)
        }
        // A little headroom: the disk keeps growing as the VM writes.
        if available < required + 1 << 30 { problems.append(.notEnoughSpace) }
        if FileManager.default.fileExists(atPath: target.deletingLastPathComponent().path) { problems.append(.alreadyExists) }
        return DestinationCheck(target: target, volumeName: volume?.volumeName ?? folder.lastPathComponent,
                                fileSystem: fileSystem, available: available, required: required, problems: problems,
                                ignoresOwnership: ignoresOwnership(folder))
    }

    private static func ignoresOwnership(_ folder: URL) -> Bool {
        var info = statfs()
        return statfs(folder.path, &info) == 0 && info.f_flags & UInt32(MNT_IGNORE_OWNERSHIP) != 0
    }

    /// "Important usage" capacity is what the Finder offers, but volumes other than the startup
    /// disk (external drives, disk images) may not report it; fall back to the plain capacity.
    public static func availableSpace(_ volume: URLResourceValues?) -> Int64 {
        if let important = volume?.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
        return Int64(volume?.volumeAvailableCapacity ?? 0)
    }

    // MARK: Moving

    public struct Failure: Error, LocalizedError, Sendable {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// Copies the disk to `target`, then swaps the original for a link in one rename. On failure
    /// or cancellation the original stays as it was and the partial copy is removed.
    public static func moveOut(instanceDir: URL, name: String, to target: URL,
                               progress: @escaping @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default
        let disk = diskURL(instanceDir: instanceDir)
        guard placement(instanceDir: instanceDir) == .local, fm.fileExists(atPath: disk.path) else {
            throw Failure(message: String(localized: "移動できるディスクがありません。"))
        }
        let source = try open(instanceDir: instanceDir)
        let folder = target.deletingLastPathComponent()
        guard !fm.fileExists(atPath: folder.path) else {
            throw Failure(message: String(localized: "移動先に「\(folder.path)」が既にあります。"))
        }
        try PrivateFolder.create(folder)
        let opened = try OpenFolder(folder)
        var copy: OpenFile?
        let key = UUID().uuidString
        do {
            try Marker(name: name, instanceDir: instanceDir, key: key).write(in: opened)
            copy = try await copySparse(from: source.file, to: partialName, in: opened, progress: progress)
            try opened.rename(partialName, to: target.lastPathComponent, replacing: false)
            try setKey(key, instanceDir: instanceDir)
            try confirm(target, is: copy!, in: opened, for: instanceDir)
            // Swap the file for the link atomically: no moment without a disk at the path.
            try swapInLink(at: disk, to: target, in: instanceDir)
        } catch {
            if placement(instanceDir: instanceDir) == .local {
                discard(copy, key: key, in: opened, at: folder)
                try? setKey(nil, instanceDir: instanceDir)
            }
            throw error
        }
    }

    /// Copies the external disk back into the instance folder, replaces the link with it, then
    /// removes the external folder. The external copy stays until the local one is in place.
    public static func moveBack(instanceDir: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let source = try openLinked(instanceDir: instanceDir)
        let folder = try OpenFolder(instanceDir)
        folder.remove(partialName)  // a cut-short earlier one
        var copy: OpenFile?
        do {
            copy = try await copySparse(from: source.file, to: partialName, in: folder, progress: progress)
            guard try folder.file(partialName).isSame(as: copy!) else { throw CheckedFile.Failure("the copy was replaced") }
            do { try folder.rename(partialName, to: "disk", replacing: true) } catch {
                throw Failure(message: String(localized: "ディスクを戻せませんでした: \(error.localizedDescription)"))
            }
        } catch {
            if let copy { folder.remove(partialName, ifSameAs: copy) }
            throw error
        }
        removeExternalFolder(of: source.url, for: instanceDir, key: key(instanceDir: instanceDir))
        try? setKey(nil, instanceDir: instanceDir)
    }

    private static func openLinked(instanceDir: URL) throws -> Opened {
        guard linkTarget(instanceDir: instanceDir) != nil else { throw Failure(message: String(localized: "外部のディスクが見つかりません。")) }
        return try open(instanceDir: instanceDir)
    }

    /// Gives an instance that shares another's moved disk its own: an APFS clone next to it on
    /// the same drive (instant, and no space until either side writes), then the link swapped
    /// to it. `name` names the new folder.
    public static func separate(instanceDir: URL, name: String,
                                progress: @escaping @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default
        let source = try openLinked(instanceDir: instanceDir)
        let shared = source.url, sharedKey = key(instanceDir: instanceDir)
        let target = shared.deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: name, directoryHint: .isDirectory).appending(path: "disk")
        let folder = target.deletingLastPathComponent()
        guard !fm.fileExists(atPath: folder.path) else {
            throw Failure(message: String(localized: "「\(folder.path)」が既にあります。"))
        }
        try PrivateFolder.create(folder)
        let opened = try OpenFolder(folder)
        var copy: OpenFile?
        let key = UUID().uuidString
        do {
            try Marker(name: name, instanceDir: instanceDir, key: key).write(in: opened)
            do {
                try opened.clone(source.file, as: partialName)
                copy = try opened.file(partialName)
            } catch {
                opened.remove(partialName)
                copy = try await copySparse(from: source.file, to: partialName, in: opened, progress: progress)
            }
            try opened.rename(partialName, to: target.lastPathComponent, replacing: false)
            try setKey(key, instanceDir: instanceDir)
            try confirm(target, is: copy!, in: opened, for: instanceDir)
            try swapInLink(at: diskURL(instanceDir: instanceDir), to: target, in: instanceDir)
        } catch {
            if links(instanceDir, to: shared) {
                discard(copy, key: key, in: opened, at: folder)
                try? setKey(sharedKey, instanceDir: instanceDir)
            }
            throw error
        }
        progress(1)
    }

    /// Whether `target` is `copy`, just made in `folder`, and opens as the disk of `instanceDir`: a
    /// copy takes minutes, in which the file can be replaced, the folder renamed or the drive swapped.
    private static func confirm(_ target: URL, is copy: OpenFile, in folder: OpenFolder, for instanceDir: URL) throws {
        guard let there = try? openExternal(target, instanceDir: instanceDir), there.file.isSame(as: copy),
              there.folder.info.st_dev == folder.info.st_dev, there.folder.info.st_ino == folder.info.st_ino else {
            throw Failure(message: String(localized: "コピーしているあいだに、保存先が変わりました。保存先のフォルダが、同じドライブの上の本物のフォルダ（シンボリックリンクでないもの）であることを確かめてください。"))
        }
    }

    /// Undoes a copy into `folder`, made for it: anything else that got there stays, and so does the
    /// marker while the copy does (it is how what remains is found).
    private static func discard(_ copy: OpenFile?, key: String, in opened: OpenFolder, at folder: URL) {
        if let copy { for name in [partialName, "disk"] where !opened.remove(name, ifSameAs: copy) { return } }
        else if !opened.lacks(partialName) { return }  // of a copy that failed and couldn't be removed
        if marker(in: opened)?.key == key { opened.remove(markerName) }
        removeEmpty(folder)
    }

    /// Removes the emptied `folder`, and then the "HanaLima Disks" HanaLima made if nothing is left in it.
    private static func removeEmpty(_ folder: URL) {
        rmdir(folder.path)
        let parent = folder.deletingLastPathComponent()
        if isDisksFolder(parent),
           let rest = try? FileManager.default.contentsOfDirectory(atPath: parent.path),
           rest.allSatisfy({ $0 == ".DS_Store" }) {
            try? FileManager.default.removeItem(at: parent)
        }
    }

    /// Replaces `disk` (a file or link) with a link to `target` in one rename.
    private static func swapInLink(at disk: URL, to target: URL, in instanceDir: URL) throws {
        let fm = FileManager.default
        let link = instanceDir.appending(path: "disk.hanalima-link")
        try? fm.removeItem(at: link)
        try fm.createSymbolicLink(at: link, withDestinationURL: target)
        guard rename(link.path, disk.path) == 0 else {
            try? fm.removeItem(at: link)
            throw Failure(message: String(localized: "ディスクをリンクに置き換えられませんでした: \(String(cString: strerror(errno)))"))
        }
    }

    /// Deletes the moved disk of `instanceDir`, but only next to a marker that names it and has its
    /// `key` (read before the instance is deleted): a disk another instance owns, or on another
    /// drive, is never removed.
    @discardableResult
    public static func removeExternalFolder(of disk: URL, for instanceDir: URL, key: String?) -> Bool {
        let folder = disk.deletingLastPathComponent()
        guard let opened = try? OpenFolder(folder), let marker = marker(in: opened),
              samePath(marker.owner, instanceDir), marker.key == key else { return false }
        return removeFolder(folder, opened: opened)
    }

    /// Deletes what HanaLima keeps in `folder`, then the folder if nothing else is in it: a disk the
    /// user linked by hand and registered can be among other files. False when the disk or a partial copy is still there.
    @discardableResult
    static func removeFolder(_ folder: URL, opened: OpenFolder) -> Bool {
        // Each step only after the one before worked, the marker last: it is how what remains is found.
        guard DiskSnapshot.removeAll(in: opened) else { return false }
        for name in ["disk", partialName, DiskSnapshot.restoringName, ".DS_Store"] { opened.remove(name) }
        guard opened.lacks("disk"), opened.lacks(partialName) else { return false }
        opened.remove(markerName)
        removeEmpty(folder)
        return true
    }

    /// Copies only the data extents (`fcopyfile` with `COPYFILE_DATA_SPARSE`, which walks the file
    /// with SEEK_DATA/SEEK_HOLE), so the copy takes exactly the space the original does.
    /// `rsync --sparse` checks whole blocks for zeros and wrote a VM disk back almost twice as
    /// large; `cp`, `ditto` and `mv` across volumes fill every hole. Progress comes from the space
    /// the copy has taken so far. A copy that fails is removed.
    @discardableResult
    static func copySparse(from source: OpenFile, to name: String, in folder: OpenFolder,
                           progress: @escaping @Sendable (Double) -> Void) async throws -> OpenFile {
        let copy = try folder.newFile(name)
        do {
            let total = Double(max(1, source.allocated))
            let monitor = Task.detached {
                while !Task.isCancelled {
                    progress(min(0.99, Double(copy.allocated) / total))
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
            defer { monitor.cancel() }
            let control = CopyControl()
            let failure: Int32? = await withTaskCancellationHandler {
                await Task.detached { control.copy(source.fd, copy.fd) == 0 ? nil : errno }.value
            } onCancel: {
                control.cancel()
            }
            if control.isCancelled || Task.isCancelled { throw CancellationError() }
            if let failure { throw Failure(message: String(localized: "コピーに失敗しました: \(String(cString: strerror(failure)))")) }
            // copyfile stops at the last data extent, so a trailing hole is missing: extend the copy
            // to the original length (the extension is a hole and takes no space).
            try copy.extend(to: source.length)
            guard source.length == copy.length else {
                throw Failure(message: String(localized: "コピーしたディスクのサイズが元と一致しません。"))
            }
        } catch {
            folder.remove(name, ifSameAs: copy)
            throw error
        }
        progress(1)
        return copy
    }
}

/// Lets a cancellation stop `copyfile` between chunks (its status callback answers QUIT).
final class CopyControl: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }

    func copy(_ source: Int32, _ destination: Int32) -> Int32 {
        // Sparse copying needs the source at its start.
        lseek(source, 0, SEEK_SET)
        guard let state = copyfile_state_alloc() else { return -1 }
        defer { copyfile_state_free(state) }
        let callback: copyfile_callback_t = { _, _, _, _, _, context in
            guard let context else { return COPYFILE_CONTINUE }
            return Unmanaged<CopyControl>.fromOpaque(context).takeUnretainedValue().isCancelled
                ? COPYFILE_QUIT : COPYFILE_CONTINUE
        }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(self).toOpaque())
        return fcopyfile(source, destination, state, copyfile_flags_t(COPYFILE_DATA | COPYFILE_DATA_SPARSE))
    }
}
