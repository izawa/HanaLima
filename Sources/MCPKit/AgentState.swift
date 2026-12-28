import Foundation

/// What the MCP server keeps across launches (docs/14 §6.3, §7.1): the jobs and the ledger of
/// what MCP made, in one file (`~/.hanalima/agent-state.json`, 0600) so no two files can
/// disagree. Written whole on every change, by rename.
@MainActor
public final class AgentState {
    public struct LedgerVM: Codable, Equatable, Sendable {
        /// Kept with a rename in the app; a VM found under another name isn't MCP's any more.
        public var name: String
        public var job: String
        /// What it was made from (the planner's fingerprint); nil in files written before.
        public var fingerprint: String?
        /// Its first boot with NIC 0 is done and NIC 0 removed (bootstrapUsernet builds).
        public var bootstrapped: Bool?
        /// The planner's `Made.settings` right after it was made.
        public var settings: String?
        /// What it was declared to reach (`AgentReach`); nil in files written before.
        public var reach: Reach?
    }
    public struct Reach: Codable, Equatable, Sendable {
        /// NIC 0 after the first boot.
        public var usernet: Bool
        /// The networks of its NICs, by name.
        public var networks: [String]
        public init(usernet: Bool, networks: [String]) { self.usernet = usernet; self.networks = networks }
    }
    public struct LedgerNetwork: Codable, Equatable, Sendable {
        public var job: String
    }
    struct File: Codable {
        var version = 1
        var nextJobID: Int
        var jobs: [Job]
        /// Record id (InstanceMetadata.id) -> entry: a CLI clone gets a new id, so it is the user's.
        var vms: [UUID: LedgerVM]
        var networks: [String: LedgerNetwork]
        /// Groups a build made (optional: files written before groups were recorded).
        var groups: [String: LedgerNetwork]?
        /// Simulated Wi-Fi networks, by ID: their names can change (optional likewise).
        var wireless: [UUID: LedgerNetwork]?
    }

    public let jobs: JobStore
    private var vms: [UUID: LedgerVM]
    private var networks: [String: LedgerNetwork]
    private var groups: [String: LedgerNetwork]
    private var wireless: [UUID: LedgerNetwork]
    private let url: URL?
    private var observers: [@MainActor () -> Void] = []
    /// The last error writing the file; the tools refuse to change anything while it is set.
    public private(set) var saveError: String?

    /// `url` nil keeps everything in memory (tests).
    public init(url: URL?) {
        self.url = url
        let file = url.flatMap { try? JSONDecoder.iso.decode(File.self, from: Data(contentsOf: $0)) }
        jobs = JobStore(restoring: file?.jobs ?? [], nextID: file?.nextJobID ?? 1)
        vms = file?.vms ?? [:]
        networks = file?.networks ?? [:]
        groups = file?.groups ?? [:]
        wireless = file?.wireless ?? [:]
        jobs.onChange = { [weak self] in self?.changed() }
    }

    /// Called after every change of a job or the ledger.
    public func observe(_ action: @escaping @MainActor () -> Void) { observers.append(action) }

    public func ownsVM(_ id: UUID) -> Bool { vms[id] != nil }
    public func ownsNetwork(_ name: String) -> Bool { networks[name] != nil }
    /// The job that made it, which tells it from a network made later under the same name.
    public func networkJob(_ name: String) -> String? { networks[name]?.job }
    public var ownedVMs: [UUID: LedgerVM] { vms }

    public func recordVM(_ id: UUID, name: String, job: String, fingerprint: String? = nil, settings: String? = nil, reach: Reach? = nil) {
        vms[id] = LedgerVM(name: name, job: job, fingerprint: fingerprint, settings: settings, reach: reach); changed()
    }
    /// Renamed in the app, which keeps it MCP's.
    public func renameVM(_ id: UUID, to name: String) {
        guard vms[id] != nil else { return }
        vms[id]?.name = name; changed()
    }
    public func forgetVM(_ id: UUID) { vms[id] = nil; changed() }
    public func markBootstrapped(_ id: UUID) {
        guard vms[id] != nil, vms[id]?.bootstrapped != true else { return }
        vms[id]?.bootstrapped = true; changed()
    }
    public func recordNetwork(_ name: String, job: String) { networks[name] = LedgerNetwork(job: job); changed() }
    public func forgetNetwork(_ name: String) { networks[name] = nil; changed() }
    public func ownsGroup(_ name: String) -> Bool { groups[name] != nil }
    public func recordGroup(_ name: String, job: String) { groups[name] = LedgerNetwork(job: job); changed() }
    public func forgetGroup(_ name: String) { groups[name] = nil; changed() }

    public func ownsWireless(_ id: UUID) -> Bool { wireless[id] != nil }
    public var ownedWireless: Set<UUID> { Set(wireless.keys) }
    public func recordWireless(_ id: UUID, job: String) { wireless[id] = LedgerNetwork(job: job); changed() }
    public func forgetWireless(_ id: UUID) { wireless[id] = nil; changed() }

    private func changed() {
        save()
        for observer in observers { observer() }
    }

    private func save() {
        guard let url else { return }
        let file = File(nextJobID: jobs.nextID, jobs: jobs.jobs, vms: vms, networks: networks, groups: groups, wireless: wireless)
        do {
            let data = try JSONEncoder.iso.encode(file)
            let temp = url.appendingPathExtension("tmp")
            try data.write(to: temp)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temp.path)
            guard rename(temp.path, url.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            saveError = nil
        } catch {
            saveError = "\(error)"
        }
    }
}

private extension JSONDecoder {
    static let iso: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
}

private extension JSONEncoder {
    static let iso: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = .sortedKeys; return e }()
}
