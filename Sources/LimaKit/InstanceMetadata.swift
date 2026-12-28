import Foundation

/// What HanaLima remembers about a VM, in `~/.lima/<name>/hanalima-vm.json`.
///
/// It lives in the instance folder so it follows `limactl rename` and goes away with
/// `limactl delete`. A copy records only its parent (an id plus the name at the time), never its
/// children: copies are independent of each other (APFS clones, not backing chains), so the
/// lineage is information, and any depth costs one small file per VM. Children and ancestors are
/// worked out from all the VMs' records when needed.
public struct InstanceMetadata: Codable, Equatable, Sendable {
    public struct Parent: Codable, Equatable, Sendable {
        public var id: UUID
        /// The parent's name when the copy was made (shown if the parent is gone or renamed).
        public var name: String
        public var copiedAt: Date
        /// The snapshot of the parent the copy was made from, if any (its name then).
        public var snapshot: String?

        public init(id: UUID, name: String, copiedAt: Date, snapshot: String? = nil) {
            self.id = id
            self.name = name
            self.copiedAt = copiedAt.wholeSeconds
            self.snapshot = snapshot
        }
    }

    public var id: UUID
    /// The folder this record was written for. A different folder means the VM was renamed, or
    /// copied by `limactl clone` (which copies every file), outside HanaLima.
    public var instanceDir: String
    public var createdAt: Date?
    public var parent: Parent?
    /// The Lima template it was created from, when HanaLima created it (`iso:<file>` for an
    /// installer ISO).
    public var template: String?
    public var note: String
    /// Set while the OS is still to be installed from an ISO (docs/07): the disk is blank, so
    /// Lima must not start it yet. Cleared when the install is done.
    public var pendingInstall: PendingInstall?
    /// The isolation preset's first boot: the VM was created with usernet so the guest could
    /// fetch socat (the vsock SSH relay); once it has stopped, HanaLima removes usernet and
    /// clears this.
    public var pendingIsolation: Bool?
    /// The playbook last chosen for this VM (docs/08). Lives outside the VM's folder, so only its path.
    public var ansible: AnsibleRecord?
    /// The sidebar group the VM is in, by name (docs/12). The name rather than an id so the
    /// groups can be rebuilt from the records if `groups.json` is lost; it follows the folder
    /// through `limactl rename`, and a copy stays in its source's group.
    public var group: String?
    /// Set while HanaLima renames the VM and it was registered to start at login: Lima's
    /// registration names the VM, so it is removed before the rename and made again under the
    /// new name afterwards. The flag moves with the folder, so a rename cut short by a quit is
    /// finished at the next launch.
    public var autostartAfterRename: Bool?
    /// The versioned image the template resolved to when HanaLima created the VM
    /// ("ubuntu-24.04"), docs/20. Never changed afterwards.
    public var creationImage: String?
    /// The OS last read in the guest (docs/20). Gone from copies (a new record) and cleared when
    /// a snapshot is restored (the disk goes back in time).
    public var lastObservedOS: ObservedOS?

    public struct ObservedOS: Codable, Equatable, Sendable {
        /// As shown: "Ubuntu 26.04 LTS", "macOS 27.0.1".
        public var name: String
        /// By the Mac's clock.
        public var observedAt: Date

        public init(name: String, observedAt: Date = .now) {
            self.name = name
            self.observedAt = observedAt.wholeSeconds
        }
    }

    public struct AnsibleRecord: Codable, Equatable, Sendable {
        public var playbook: String
        /// Extra `ansible-playbook` arguments as typed (split like a shell for simple cases).
        public var extraArguments: String
        public var lastRunAt: Date?
        public var lastExitStatus: Int32?

        public init(playbook: URL, extraArguments: String = "", lastRunAt: Date? = nil, lastExitStatus: Int32? = nil) {
            self.playbook = playbook.path(percentEncoded: false)
            self.extraArguments = extraArguments
            self.lastRunAt = lastRunAt
            self.lastExitStatus = lastExitStatus
        }

        public var playbookURL: URL { URL(filePath: playbook) }
    }

    public struct PendingInstall: Codable, Equatable, Sendable {
        public var iso: String
        public var createdAt: Date

        public init(iso: URL, createdAt: Date = .now) {
            self.iso = iso.path(percentEncoded: false)
            self.createdAt = createdAt.wholeSeconds
        }

        public var isoURL: URL { URL(filePath: iso) }
    }

    public init(id: UUID = UUID(), instanceDir: URL, createdAt: Date? = .now, parent: Parent? = nil, note: String = "") {
        self.id = id
        self.instanceDir = instanceDir.path(percentEncoded: false)
        self.createdAt = createdAt?.wholeSeconds
        self.parent = parent
        self.note = note
    }

    public static let fileName = "hanalima-vm.json"

    public static func url(instanceDir: URL) -> URL { instanceDir.appending(path: fileName) }

    public static func load(instanceDir: URL) -> InstanceMetadata? {
        guard let data = try? Data(contentsOf: url(instanceDir: instanceDir)) else { return nil }
        return try? decoder.decode(InstanceMetadata.self, from: data)
    }

    public func save() throws {
        let dir = URL(filePath: instanceDir, directoryHint: .isDirectory)
        try Self.encoder.encode(self).write(to: Self.url(instanceDir: dir), options: .atomic)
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

    /// Reads every VM's record and repairs what changed outside HanaLima, writing the fixes:
    /// - no record (made before HanaLima kept one, or by `limactl create`): a new id, no parent;
    /// - a record written for another folder whose VM still has it there: a `limactl clone` copy,
    ///   which gets a new id with that VM as its parent;
    /// - a record written for another folder that no VM has any more: a rename; the folder is
    ///   updated and the id kept.
    /// VMs named in `busy` (a command is working on them) are read but not repaired or returned:
    /// a record in its own folder still holds its id, so a CLI clone of a VM that is starting
    /// becomes its copy instead of taking the id as a rename.
    /// A new record is written only when nothing was added to or removed from the folder for `quiet`
    /// seconds, and is kept in `unwritten` until then: a `limactl delete` in the terminal removes the
    /// files one by one, and fails to remove the folder if a record appears in it meanwhile.
    /// Returns the records by instance name.
    public static func reconcile(_ instances: [(name: String, dir: URL)], busy: Set<String> = [],
                                 unwritten: inout [String: Unwritten], quiet: TimeInterval = 3) -> [String: InstanceMetadata] {
        let waiting = unwritten
        unwritten = waiting.filter { busy.contains($0.key) }
        let loaded = instances.map { (name: $0.name, dir: $0.dir, meta: load(instanceDir: $0.dir)) }
        func isHome(_ meta: InstanceMetadata, _ dir: URL) -> Bool {
            ExternalDisk.samePath(URL(filePath: meta.instanceDir, directoryHint: .isDirectory), dir)
        }
        var result: [String: InstanceMetadata] = [:]
        // Records sitting in the folder they were written for are authoritative.
        var holder: [UUID: String] = [:]
        for entry in loaded {
            if let meta = entry.meta, isHome(meta, entry.dir), holder[meta.id] == nil {
                holder[meta.id] = entry.name
                if !busy.contains(entry.name) { result[entry.name] = meta }
            }
        }
        for entry in loaded where result[entry.name] == nil && !busy.contains(entry.name) {
            var meta: InstanceMetadata
            if let old = entry.meta, let original = holder[old.id] {
                // Copied by limactl clone (the original still holds the id), or another stray
                // copy of a renamed VM: a copy of the VM that holds the id.
                meta = InstanceMetadata(instanceDir: entry.dir, createdAt: .now,
                                        parent: Parent(id: old.id, name: original, copiedAt: .now))
                meta.group = old.group  // a copy stays in its source's group
                meta.pendingIsolation = old.pendingIsolation  // it has NIC 0 like its source
            } else if var old = entry.meta {
                // Renamed (or its original is gone): keep the id.
                old.instanceDir = entry.dir.path(percentEncoded: false)
                meta = old
            } else {
                let folder = status(of: entry.dir)
                let known = waiting[entry.name].flatMap { $0.folder == folder?.st_ino ? $0.record : nil }
                meta = known ?? InstanceMetadata(instanceDir: entry.dir, createdAt: nil)
                if let folder, folder.secondsSinceChange <= quiet { unwritten[entry.name] = Unwritten(record: meta, folder: folder.st_ino) }
            }
            holder[meta.id] = entry.name
            if unwritten[entry.name] == nil { try? meta.save() }
            result[entry.name] = meta
        }
        return result
    }

    /// A new record that waits to be written, and the inode of the VM's folder: a VM made anew
    /// under the same name must not get it.
    public struct Unwritten: Sendable {
        var record: InstanceMetadata
        var folder: ino_t
    }

    private static func status(of dir: URL) -> stat? {
        var info = stat()
        return stat(dir.path(percentEncoded: false), &info) == 0 ? info : nil
    }
}

private extension stat {
    var secondsSinceChange: TimeInterval {
        Date.now.timeIntervalSince1970 - Double(st_mtimespec.tv_sec) - Double(st_mtimespec.tv_nsec) / 1e9
    }
}

/// The lineage among VMs, from their records.
public struct InstanceLineage: Sendable {
    public let records: [String: InstanceMetadata]

    public init(_ records: [String: InstanceMetadata]) { self.records = records }

    /// The parent's current name, or nil when it has been deleted (show `parent.name` then).
    public func parentName(of name: String) -> String? {
        guard let parent = records[name]?.parent else { return nil }
        return records.first { $0.value.id == parent.id }?.key
    }

    /// The direct copies of `name`, by name.
    public func children(of name: String) -> [String] {
        guard let id = records[name]?.id else { return [] }
        return records.filter { $0.value.parent?.id == id }.keys.sorted()
    }
}

extension Date {
    /// The record stores ISO 8601 without fractions; round so a saved record equals the one in memory.
    var wholeSeconds: Date { Date(timeIntervalSince1970: timeIntervalSince1970.rounded(.down)) }
}
