import Foundation
import Yams

/// Exporting a stopped VM to one file and importing it as a new VM (docs/22 B).
///
/// The file is a gzip'd tar made by macOS's own `/usr/bin/tar` (zstd would need a tool that isn't
/// part of macOS), holding `manifest.json`, `vz-efi` and `disk` in that order. `lima.yaml` doesn't travel: a received one could share the Mac's
/// folders, run commands on the Mac or provision the guest, so the import writes a new one from
/// the few values in the manifest it has checked.
public enum VMArchive {
    public static let fileExtension = "hanalima"
    public static let formatVersion = 1
    static let manifestName = "manifest.json"
    static let efiName = "vz-efi"
    static let diskName = "disk"
    /// Work folders in the Lima home; Lima skips names that start with "_".
    static let workPrefix = "_hanalima-import-"

    // MARK: Manifest

    public struct Manifest: Codable, Equatable, Sendable {
        public struct Producer: Codable, Equatable, Sendable {
            public var hanalima: String
            public var lima: String
            public var macOS: String

            public init(hanalima: String, lima: String, macOS: String) {
                self.hanalima = hanalima
                self.lima = lima
                self.macOS = macOS
            }
        }

        /// The guest's user as Lima made it on the exporting Mac. Kept on import: another name or
        /// uid makes Lima add a second user, who can't read the first one's home.
        public struct GuestUser: Codable, Equatable, Sendable {
            public var name: String
            public var uid: Int
            public var home: String
            public var shell: String?
            public var comment: String?
        }

        /// Settings the VM had that the file leaves out, for the import sheet to say so.
        public struct Omitted: Codable, Equatable, Sendable {
            public var networks = 0
            public var mounts = 0
            public var portForwards = 0
            public var provision = 0
            public var snapshots = 0

            public var isEmpty: Bool { networks + mounts + portForwards + provision + snapshots == 0 }
        }

        public var formatVersion: Int
        public var exportedAt: Date
        /// The VM's name on the exporting Mac (the suggested name on import).
        public var name: String
        public var producer: Producer
        public var vmType: String
        public var arch: String
        public var cpus: Int
        public var memory: Int64
        /// The disk file's length, and the space it took when exported (what the import needs free).
        public var diskSize: Int64
        /// The disk's size in lima.yaml: more than the length if it was grown and not started since.
        public var diskCapacity: Int64
        public var diskAllocated: Int64
        public var efiSize: Int64
        public var user: GuestUser
        public var containerdSystem: Bool
        public var containerdUser: Bool
        public var display: String?
        /// False for an isolated VM (no NIC 0): the import must not give it one.
        public var usernet: Bool
        /// `ssh.overVsock` as Lima had it (Fedora 43's template turns it off: with SELinux, SSH
        /// over vsock fails there). Nil leaves it to Lima.
        public var sshOverVsock: Bool?
        public var creationImage: String?
        public var observedOS: String?
        public var omitted: Omitted
    }

    public enum Problem: Error, Equatable, Sendable {
        /// Export: what the first version doesn't carry.
        case unsupportedType, unsupportedArch, unsupportedOS, additionalDisks, faultDisk, board, noGuestUser, unsupportedDisk, neverStarted
        case diskMissing, changedWhileExporting, destinationExists
        /// Import.
        case notAnArchive, newerFormat(Int), badManifest(String), wrongContents(String)
        case notEnoughSpace(needed: Int64), tooLarge, nameTaken, nameTooLong, changedSinceRead, damaged, isolationOverridden
        case tar(String)
    }

    /// Why this VM can't be exported whatever its state, from its configuration.
    public static func exportProblem(_ instance: LimaInstance) -> Problem? {
        guard ["vz", "hanalima"].contains(instance.vmType?.lowercased() ?? "") else { return .unsupportedType }
        guard instance.arch == "aarch64" else { return .unsupportedArch }
        guard instance.isLinuxGuest else { return .unsupportedOS }
        if FaultDiskPolicy.export.refused(with: instance.faultDiskID) { return .faultDisk }
        guard !instance.hasBoard else { return .board }
        guard (instance.additionalDisks ?? []).isEmpty else { return .additionalDisks }
        return nil
    }

    /// The manifest for `instance` as it is now (stopped; the caller has checked the rest).
    public static func manifest(for instance: LimaInstance, record: InstanceMetadata?, producer: Manifest.Producer,
                                snapshots: Int) throws -> Manifest {
        if let problem = exportProblem(instance) { throw problem }
        let config = instance.config
        guard let user = config?["user"], let name = user["name"]?.stringValue, let uid = user["uid"]?.intValue,
              let home = user["home"]?.stringValue else { throw Problem.noGuestUser }
        guard let disk = try? ExternalDisk.open(instanceDir: instance.instanceDir).url else { throw Problem.diskMissing }
        let efi = instance.instanceDir.appending(path: efiName)
        guard let diskSize = fileSize(disk), let memory = instance.memory, let cpus = instance.cpus else { throw Problem.diskMissing }
        // The driver makes vz-efi at the first start.
        guard let efiSize = fileSize(efi) else { throw Problem.neverStarted }
        // Only raw disks: an ASIF image's length isn't the disk's size, and holes mean something else in it.
        guard config?["vmOpts"]?["vz"]?["diskImageFormat"]?.stringValue?.lowercased() != "asif", !isASIF(disk) else {
            throw Problem.unsupportedDisk
        }
        let raw = (try? String(contentsOf: instance.configURL, encoding: .utf8)).flatMap { try? JSONValue.parseYAML($0) }
        var omitted = Manifest.Omitted()
        // The simulated Wi-Fi NIC (docs/35) is left behind like the others.
        omitted.networks = (instance.networks ?? []).count + (config?["vmOpts"]?["hanalima"]?["wireless"]?.objectValue == nil ? 0 : 1)
        omitted.mounts = config?["mounts"]?.arrayValue?.count ?? 0
        omitted.portForwards = raw?["portForwards"]?.arrayValue?.count ?? 0
        omitted.provision = raw?["provision"]?.arrayValue?.count ?? 0
        omitted.snapshots = snapshots
        let manifest = Manifest(
            formatVersion: formatVersion, exportedAt: Date.now.wholeSeconds, name: instance.name, producer: producer,
            vmType: instance.vmType?.lowercased() ?? "", arch: "aarch64", cpus: cpus, memory: memory,
            diskSize: diskSize, diskCapacity: max(diskSize, instance.disk ?? 0),
            diskAllocated: StorageReport.allocatedSize(of: disk), efiSize: efiSize,
            user: .init(name: name, uid: uid, home: home, shell: user["shell"]?.stringValue,
                        comment: user["comment"]?.stringValue),
            containerdSystem: config?["containerd"]?["system"]?.boolValue ?? false,
            containerdUser: config?["containerd"]?["user"]?.boolValue ?? false,
            display: config?["video"]?["display"]?.stringValue,
            usernet: instance.usesUsernet, sshOverVsock: config?["ssh"]?["overVsock"]?.boolValue,
            creationImage: record?.creationImage.flatMap { LimaTemplate.isImageName($0) ? $0 : nil }, observedOS: record?.lastObservedOS?.name, omitted: omitted)
        try validate(manifest)
        return manifest
    }

    static let maxManifestBytes = 1 << 20
    static let maxEFIBytes: Int64 = 64 << 20
    static let maxDiskBytes: Int64 = 8 << 40

    /// Checks every value the import uses or shows. Throws `.badManifest` naming the field.
    public static func validate(_ m: Manifest) throws {
        func require(_ ok: Bool, _ field: String) throws { if !ok { throw Problem.badManifest(field) } }
        guard m.formatVersion <= formatVersion else { throw Problem.newerFormat(m.formatVersion) }
        try require(m.formatVersion == formatVersion, "formatVersion")
        try require(CreateOptions.isValidName(m.name), "name")
        try require(["vz", "hanalima"].contains(m.vmType), "vmType")
        try require(m.arch == "aarch64", "arch")
        try require((1...256).contains(m.cpus), "cpus")
        try require(((256 << 20)...(1 << 40)).contains(m.memory), "memory")
        try require(((1 << 20)...maxDiskBytes).contains(m.diskSize), "diskSize")
        try require((m.diskSize...maxDiskBytes).contains(m.diskCapacity), "diskCapacity")
        try require((0...m.diskSize).contains(m.diskAllocated), "diskAllocated")
        try require((1...maxEFIBytes).contains(m.efiSize), "efiSize")
        // Lima's own rule for user names; paths without anything a shell or YAML could read.
        try require(m.user.name.wholeMatch(of: /[a-z_][a-z0-9_-]{0,31}/) != nil, "user.name")
        try require((1...2_000_000_000).contains(m.user.uid), "user.uid")
        try require(isPlainPath(m.user.home), "user.home")
        try require(m.user.shell.map(isPlainPath) ?? true, "user.shell")
        try require(m.user.comment.map { isPlainText($0) && !$0.contains(":") } ?? true, "user.comment")
        try require(m.display.map { $0.wholeMatch(of: /[a-z0-9-]{1,32}/) != nil } ?? true, "display")
        try require(m.usernet || m.vmType == "hanalima", "usernet")
        try require(m.creationImage.map(LimaTemplate.isImageName) ?? true, "creationImage")
        for (field, text) in [("observedOS", m.observedOS),
                              ("producer.hanalima", m.producer.hanalima), ("producer.lima", m.producer.lima),
                              ("producer.macOS", m.producer.macOS)] {
            try require(text.map(isPlainText) ?? true, field)
        }
        let o = m.omitted
        try require([o.networks, o.mounts, o.portForwards, o.provision, o.snapshots].allSatisfy { (0...10_000).contains($0) }, "omitted")
    }

    private static func isPlainPath(_ path: String) -> Bool {
        path.utf8.count <= 255 && path.wholeMatch(of: /(\/[A-Za-z0-9._-]+)+/) != nil
            && !path.split(separator: "/").contains { $0 == "." || $0 == ".." }
    }

    private static func isPlainText(_ text: String) -> Bool {
        text.utf8.count <= 512 && !text.unicodeScalars.contains { $0.properties.generalCategory == .control || $0 == "\u{2028}" || $0 == "\u{2029}" }
    }

    // MARK: lima.yaml

    /// The `lima.yaml` of the imported VM: only what `manifest` (validated) says, nothing shared
    /// with the Mac, no provisioning, no NICs beyond NIC 0.
    public static func limaYAML(_ m: Manifest) throws -> String {
        var user: [String: Any] = ["name": m.user.name, "uid": m.user.uid, "home": m.user.home]
        if let shell = m.user.shell { user["shell"] = shell }
        if let comment = m.user.comment, !comment.isEmpty { user["comment"] = comment }
        var root: [String: Any] = [
            "vmType": m.vmType,
            "os": "Linux",
            "arch": m.arch,
            "cpus": m.cpus,
            "memory": byteSize(m.memory),
            "disk": byteSize(m.diskCapacity),
            // Lima wants an image but never fetches one: the disk is already there.
            "images": [["location": "/var/empty/hanalima-imported-disk", "arch": m.arch]],
            "mounts": [Any](),
            "containerd": ["system": m.containerdSystem, "user": m.containerdUser],
            "user": user,
        ]
        if let display = m.display { root["video"] = ["display": display] }
        if let overVsock = m.sshOverVsock { root["ssh"] = ["overVsock": overVsock] }
        if !m.usernet { root["vmOpts"] = ["hanalima": ["usernet": false]] }
        return "# Imported by HanaLima from \"\(m.name)\".\n" + (try Yams.dump(object: root, sortKeys: true))
    }

    /// "4GiB" where it is exact, as Lima writes sizes; else MiB, else bytes.
    static func byteSize(_ bytes: Int64) -> String {
        if bytes % (1 << 30) == 0 { return "\(bytes >> 30)GiB" }
        if bytes % (1 << 20) == 0 { return "\(bytes >> 20)MiB" }
        return "\(bytes)"
    }

    // MARK: Export

    /// What was at a place when the user chose it: nothing, or that file as it then was.
    public struct Place: Equatable, Sendable {
        private let stamp: Stamp?
        fileprivate var isFile: Bool { stamp != nil }
        public init(_ url: URL) { stamp = Stamp(url) }
    }

    /// Writes `instanceDir`'s VM to `destination` (replacing a file there only at the very end,
    /// and only if the place is still as `chosen` says: nil means as it is now).
    /// `written` gets the size of the file so far. Cancelling leaves nothing behind.
    public static func export(instanceDir: URL, manifest: Manifest, to destination: URL, chosen: Place? = nil,
                              written: @escaping @Sendable (Int64) -> Void) async throws {
        let fm = FileManager.default
        guard let disk = try? ExternalDisk.open(instanceDir: instanceDir).url else { throw Problem.diskMissing }
        let efi = instanceDir.appending(path: efiName)
        // tar stores the name it is given: the disk must be called "disk" where it really is.
        guard disk.lastPathComponent == diskName, let before = Stamp(disk, following: false), let efiBefore = Stamp(efi, following: false) else { throw Problem.diskMissing }
        let staging = fm.temporaryDirectory.appending(path: "hanalima-export-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        try encoder.encode(manifest).write(to: staging.appending(path: manifestName))
        let partial = destination.deletingLastPathComponent()
            .appending(path: ".\(destination.lastPathComponent).\(UUID().uuidString.prefix(8)).partial")
        // Owner only from the first byte: the disk holds whatever the guest holds.
        guard fm.createFile(atPath: partial.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw Problem.diskMissing }
        let chosen = chosen ?? Place(destination)
        Scratch.add([staging, partial])
        defer {
            try? fm.removeItem(at: partial)
            Scratch.remove([staging, partial])
        }
        let monitor = Task.detached {
            while !Task.isCancelled {
                written(fileSize(partial) ?? 0)
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        defer { monitor.cancel() }
        // The manifest may be a little older than this moment (the sheet, the save panel).
        guard before.size == manifest.diskSize, efiBefore.size == manifest.efiSize else { throw Problem.changedWhileExporting }
        // Without -L, a link put there meanwhile goes in as a link, not as what it leads to.
        try await tar(["--options", "gzip:compression-level=1", "--gzip", "-cf", partial.path,
                           "-C", staging.path, manifestName,
                           "-C", instanceDir.path, efiName,
                           "-C", disk.deletingLastPathComponent().path, diskName])
        try Task.checkCancellation()
        guard Stamp(disk, following: false) == before, Stamp(efi, following: false) == efiBefore else { throw Problem.changedWhileExporting }
        // A file the user agreed to replace is replaced only if it is still that file; anything
        // that appeared or changed there since isn't ours to replace. rename keeps the new file's
        // 0600 (replaceItemAt would give it the old file's mode).
        guard Place(destination) == chosen else { throw Problem.destinationExists }
        let moved = chosen.isFile ? rename(partial.path, destination.path)
                                  : renamex_np(partial.path, destination.path, UInt32(RENAME_EXCL))
        guard moved == 0 else {
            if errno == EEXIST { throw Problem.destinationExists }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private struct Stamp: Equatable, Sendable {
        var inode: UInt64, size: Int64, modified: timespec

        init?(_ url: URL, following: Bool = true) {
            var st = stat()
            guard (following ? stat(url.path, &st) : lstat(url.path, &st)) == 0, st.st_mode & S_IFMT == S_IFREG else { return nil }
            inode = st.st_ino
            size = st.st_size
            modified = st.st_mtimespec
        }

        static func == (a: Stamp, b: Stamp) -> Bool {
            a.inode == b.inode && a.size == b.size && a.modified.tv_sec == b.modified.tv_sec && a.modified.tv_nsec == b.modified.tv_nsec
        }
    }

    // MARK: Import

    /// Reads and checks the manifest of `archive` without unpacking the disk.
    public static func readManifest(archive: URL) async throws -> Manifest {
        guard let file = try? FileHandle(forReadingFrom: archive) else { throw Problem.notAnArchive }
        defer { try? file.close() }
        return try await readManifest(file)
    }

    private static func readManifest(_ file: FileHandle) async throws -> Manifest {
        let data: Data
        do {
            data = try await member(manifestName, of: file, limit: maxManifestBytes, field: manifestName)
        } catch Problem.tar {
            throw Problem.notAnArchive
        }
        guard !data.isEmpty else { throw Problem.notAnArchive }
        struct Version: Decodable { var formatVersion: Int }
        guard let version = try? decoder.decode(Version.self, from: data) else { throw Problem.notAnArchive }
        guard version.formatVersion <= formatVersion else { throw Problem.newerFormat(version.formatVersion) }
        guard let manifest = try? decoder.decode(Manifest.self, from: data) else { throw Problem.badManifest(manifestName) }
        try validate(manifest)
        return manifest
    }

    /// One member's bytes, at most `limit` (more is refused). tar reads the open file, so the
    /// members of one import all come from the same file even if the path is replaced meanwhile.
    private static func member(_ name: String, of file: FileHandle, limit: Int, field: String) async throws -> Data {
        nonisolated(unsafe) var data = Data()
        try await tar(["-xOqf", "-", name], input: file) { chunk in
            data.append(chunk)
            if data.count > limit { throw Problem.wrongContents(field) }
        }
        return data
    }

    /// Space the import wants free on the Lima home's volume: the disk as it was, and 1 GiB to
    /// spare. On a volume without sparse files the holes take space too.
    public static func spaceNeeded(_ m: Manifest, sparse: Bool = true) -> Int64 {
        (sparse ? m.diskAllocated : m.diskSize) + m.efiSize + (1 << 30)
    }

    /// Why `name` can't be a new VM's name in `limaHome`, or nil.
    public static func nameProblem(_ name: String, limaHome: URL) -> Problem? {
        let folder = limaHome.appending(path: name, directoryHint: .isDirectory)
        guard CreateOptions.isValidName(name), !FileManager.default.fileExists(atPath: folder.path) else { return .nameTaken }
        // As `InstanceRename.nameProblem`: ssh's socket path must fit in UNIX_PATH_MAX.
        if folder.appending(path: "ssh.sock.1234567890123456").path(percentEncoded: false).utf8.count >= 104 { return .nameTooLong }
        return nil
    }

    /// Unpacks `archive` as the new VM `name` in `limaHome` and returns its folder. `manifest` is
    /// what the person was shown; a file that no longer says the same is refused. Everything is
    /// built in a work folder Lima doesn't list and renamed into place at the end, so a failure
    /// or a cancel leaves no VM. `progress` is 0...1.
    ///
    /// tar only decompresses: HanaLima writes the files itself (`SparseWriter`). Left to tar, a
    /// disk with scattered data came back 2.4 times as large (794 MB → 1.9 GB), and a link among
    /// the members would have to be guarded against.
    public static func importVM(archive: URL, manifest: Manifest, name: String, limaHome: URL, limaVersion: String,
                                progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let fm = FileManager.default
        try validate(manifest)
        // A Mac that has never run a VM has no Lima home yet.
        try PrivateFolder.create(limaHome)
        if let problem = nameProblem(name, limaHome: limaHome) { throw problem }
        let target = limaHome.appending(path: name, directoryHint: .isDirectory)
        let sparse = (try? limaHome.resourceValues(forKeys: [.volumeSupportsSparseFilesKey]))?.volumeSupportsSparseFiles ?? false
        let needed = spaceNeeded(manifest, sparse: sparse)
        guard free(at: limaHome) >= needed else { throw Problem.notEnoughSpace(needed: needed) }

        // Opened twice, the same file both times: one to unpack, one to check as a whole.
        guard let file = try? FileHandle(forReadingFrom: archive), let whole = try? FileHandle(forReadingFrom: archive),
              let a = identity(file), let b = identity(whole), a == b else { throw Problem.notAnArchive }
        defer { try? file.close(); try? whole.close() }
        guard try await readManifest(file) == manifest else { throw Problem.changedSinceRead }
        // tar ends with status 0 on a file with a flipped bit (it stops at the last member, before
        // gzip's checksum); `gzip -t` reads all of it and fails. It runs alongside the unpacking.
        async let intact: Void = run("/usr/bin/gzip", ["-t"], input: whole)

        let work = limaHome.appending(path: "\(workPrefix)\(getpid())-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var done = false
        Scratch.add([work])
        defer {
            if !done { try? fm.removeItem(at: work) }
            Scratch.remove([work])
        }

        let efi = try await member(efiName, of: file, limit: Int(manifest.efiSize), field: efiName)
        guard efi.count == manifest.efiSize else { throw Problem.wrongContents(efiName) }
        try efi.write(to: work.appending(path: efiName))

        let disk = try SparseWriter(work.appending(path: diskName), length: manifest.diskSize,
                                    // What the source held, and a little for rounding: more is a file
                                    // that unpacks to far more than it said.
                                    dataLimit: (sparse ? manifest.diskAllocated : manifest.diskSize) + (64 << 20))
        // Without -q: a second member called "disk" makes the length wrong.
        let reported = Throttle()
        try await tar(["-xOf", "-", diskName], input: file) { chunk in
            try disk.write(chunk)
            if reported.due() { progress(min(0.99, Double(disk.offset) / Double(manifest.diskSize))) }
        }
        try disk.finish()

        try limaYAML(manifest).write(to: work.appending(path: "lima.yaml"), atomically: true, encoding: .utf8)
        // As `limactl create` leaves it; Lima reads its defaults by this version.
        try limaVersion.write(to: work.appending(path: "lima-version"), atomically: true, encoding: .utf8)
        var record = InstanceMetadata(instanceDir: target)
        record.creationImage = manifest.creationImage
        try encoder.encode(record).write(to: InstanceMetadata.url(instanceDir: work))

        do { try await intact } catch Problem.tar { throw Problem.damaged }
        try Task.checkCancellation()
        // Never onto something that appeared meanwhile.
        guard renamex_np(work.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { throw Problem.nameTaken }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        done = true
        progress(1)
        return target
    }

    /// Writes a stream to a file, leaving every all-zero 4 KiB block as a hole.
    ///
    /// Skipping the zeros isn't enough on APFS: a write into a sparse file reserves space around
    /// it (8 MB written 1 MiB apart took 548 MB), and SEEK_HOLE doesn't show that space. Punching
    /// each gap right after the write that ends it gives the space back (8 MB again); punching
    /// before that write, or all gaps at the end, did not.
    final class SparseWriter: @unchecked Sendable {
        static let block = 4096
        private let fd: Int32
        private let length: Int64
        private let dataLimit: Int64
        private var pending = Data()
        private(set) var offset: Int64 = 0
        private var written: Int64 = 0
        /// Where the gap being skipped began, if the last block was zeros.
        private var gap: Int64?
        private static let zeros = [UInt8](repeating: 0, count: block)

        init(_ url: URL, length: Int64, dataLimit: Int64) throws {
            fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            self.length = length
            self.dataLimit = dataLimit
        }

        deinit { close(fd) }

        func write(_ chunk: Data) throws {
            pending.append(chunk)
            guard offset + Int64(pending.count) <= length else { throw Problem.wrongContents(diskName) }
            let whole = pending.count / Self.block * Self.block
            try flush(pending.prefix(whole))
            pending = Data(pending.dropFirst(whole))
        }

        /// The rest, then the length (a file that ends in a hole): throws unless it is exactly `length`.
        func finish() throws {
            try flush(pending)
            pending = Data()
            guard offset == length, ftruncate(fd, length) == 0 else { throw Problem.wrongContents(diskName) }
            if let gap { punch(from: gap, to: length) }
        }

        private func flush(_ data: Data) throws {
            try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                var at = 0
                while at < bytes.count {
                    let count = min(Self.block, bytes.count - at)
                    let start = bytes.baseAddress! + at
                    if memcmp(start, Self.zeros, count) == 0 {
                        if gap == nil { gap = offset }
                    } else {
                        written += Int64(count)
                        guard written <= dataLimit else { throw Problem.tooLarge }
                        guard pwrite(fd, start, count, offset) == count else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                        if let gap { punch(from: gap, to: offset) }
                        gap = nil
                    }
                    at += count
                    offset += Int64(count)
                }
            }
        }

        /// Whole blocks only; a volume that can't punch holes just keeps the space.
        private func punch(from start: Int64, to end: Int64) {
            let end = end / Int64(Self.block) * Int64(Self.block)
            guard end > start else { return }
            var hole = fpunchhole_t(fp_flags: 0, reserved: 0, fp_offset: start, fp_length: end - start)
            _ = fcntl(fd, F_PUNCHHOLE, &hole)
        }
    }

    /// Removes work folders left by an app that was killed mid-import (their pid is gone). Only
    /// folders named exactly as `importVM` names them.
    public static func removeStaleWork(limaHome: URL) {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: limaHome.path)) ?? [] {
            guard let match = name.wholeMatch(of: /_hanalima-import-([0-9]+)-[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}/),
                  let pid = pid_t(match.1), pid != getpid(), kill(pid, 0) != 0, errno == ESRCH else { continue }
            let url = limaHome.appending(path: name)
            var st = stat()
            guard lstat(url.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { continue }
            try? fm.removeItem(at: url)
        }
    }

    // MARK: Quitting

    /// Ends every tar still running and removes what an export or import was writing. Call from
    /// `applicationWillTerminate`: tar would otherwise go on after the app, and leave a hidden
    /// file with the disk's contents beside the destination.
    public static func stopAtQuit() {
        TarRun.terminateAll()
        Scratch.removeAll()
    }

    /// Files and folders in the making.
    private enum Scratch {
        private static let lock = NSLock()
        nonisolated(unsafe) private static var urls: Set<URL> = []

        static func add(_ new: [URL]) { lock.withLock { urls.formUnion(new) } }
        static func remove(_ old: [URL]) { lock.withLock { urls.subtract(old) } }
        static func removeAll() {
            for url in lock.withLock({ urls }) { try? FileManager.default.removeItem(at: url) }
        }
    }

    // MARK: Helpers

    /// Whether a VM without NIC 0 stays without it on this Mac, from `limactl validate --fill`'s
    /// output for its lima.yaml: this Mac's `_config/override.yaml` can change the driver, or
    /// replace the whole `vmOpts.hanalima` table. Lima's own reading, since YAML parsers differ
    /// (`off` is a string to Lima).
    public static func keepsIsolation(filledYAML: String) -> Bool {
        guard let config = try? JSONValue.parseYAML(filledYAML), config["vmType"]?.stringValue == "hanalima" else { return false }
        return config["vmOpts"]?["hanalima"]?["usernet"] == .bool(false)
    }

    /// At most one progress report in half a second.
    private final class Throttle: @unchecked Sendable {
        private var last = ContinuousClock.now - .seconds(1)
        func due() -> Bool {
            let now = ContinuousClock.now
            guard now - last >= .milliseconds(500) else { return false }
            last = now
            return true
        }
    }

    /// Which file an open handle is.
    private static func identity(_ handle: FileHandle) -> [UInt64]? {
        var st = stat()
        return fstat(handle.fileDescriptor, &st) == 0 ? [UInt64(st.st_dev), st.st_ino] : nil
    }

    /// An Apple sparse image (`diskutil image create --format ASIF`) starts with "shdw".
    private static func isASIF(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 4)) == Data("shdw".utf8)
    }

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

    private static func fileSize(_ url: URL) -> Int64? {
        var st = stat()
        return stat(url.path, &st) == 0 ? st.st_size : nil
    }

    private static func free(at url: URL) -> Int64 {
        ExternalDisk.availableSpace(try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey,
                                                                      .volumeAvailableCapacityKey]))
    }

    /// Runs macOS's tar: see `run`.
    private static func tar(_ arguments: [String], input: FileHandle? = nil,
                            output: (@Sendable (Data) throws -> Void)? = nil) async throws {
        try await run("/usr/bin/tar", arguments, input: input, output: output)
    }

    /// Runs one of macOS's own tools with nothing but the system's tools on PATH. Its standard
    /// input is `input` from the start, and each piece of its standard output goes to `output`
    /// (nil discards it); an error thrown there ends it. Cancelling the task ends it. A status
    /// other than 0 throws `.tar` with what it wrote to standard error.
    private static func run(_ tool: String, _ arguments: [String], input: FileHandle? = nil,
                            output: (@Sendable (Data) throws -> Void)? = nil) async throws {
        let run = TarRun(tool, arguments)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                DispatchQueue.global().async { continuation.resume(with: Result { try run.wait(input: input, output: output) }) }
            }
        } onCancel: {
            run.cancel()
        }
    }

    private final class TarRun: @unchecked Sendable {
        private let process = Process()
        private let lock = NSLock()
        private var cancelled = false
        private var started = false
        private static let runningLock = NSLock()
        nonisolated(unsafe) private static var running: [ObjectIdentifier: TarRun] = [:]

        static func terminateAll() {
            for run in runningLock.withLock({ Array(running.values) }) {
                run.cancel()
                run.process.waitUntilExit()
            }
        }

        init(_ tool: String, _ arguments: [String]) {
            process.executableURL = URL(filePath: tool)
            process.arguments = arguments
            process.environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "C"]
        }

        func cancel() {
            lock.withLock {
                cancelled = true
                if started, process.isRunning { process.terminate() }
            }
        }

        func wait(input: FileHandle?, output: (@Sendable (Data) throws -> Void)?) throws {
            let out = Pipe(), err = Pipe()
            try input?.seek(toOffset: 0)
            process.standardInput = input ?? FileHandle.nullDevice
            process.standardOutput = out
            process.standardError = err
            try lock.withLock {
                if cancelled { throw CancellationError() }
                try process.run()
                started = true
            }
            Self.runningLock.withLock { Self.running[ObjectIdentifier(self)] = self }
            defer { Self.runningLock.withLock { Self.running[ObjectIdentifier(self)] = nil } }
            // stderr on its own thread, so a full pipe can't stall tar.
            let errors = DispatchQueue(label: "org.izawa.HanaLima.tar.stderr")
            nonisolated(unsafe) var stderr = Data()
            errors.async {
                while let chunk = try? err.fileHandleForReading.read(upToCount: 4096), !chunk.isEmpty {
                    if stderr.count < 8192 { stderr.append(chunk) }
                }
            }
            var refusal: Error?
            while let chunk = try? out.fileHandleForReading.read(upToCount: 1 << 20), !chunk.isEmpty {
                do { try output?(chunk) } catch { refusal = error; process.terminate(); break }
            }
            try? out.fileHandleForReading.close()
            process.waitUntilExit()
            errors.sync {}
            if lock.withLock({ cancelled }) { throw CancellationError() }
            if let refusal { throw refusal }
            guard process.terminationStatus == 0 else {
                throw Problem.tar(String(decoding: stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
    }
}
