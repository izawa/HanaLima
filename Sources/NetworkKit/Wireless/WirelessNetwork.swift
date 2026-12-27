import Foundation

/// A simulated Wi-Fi network (docs/35). Each has a file of its own instead of a place in
/// `networks.json`, which older apps couldn't read any more.
public struct WirelessNetwork: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    /// The losses the air starts with.
    public var defaultLoss: Double
    public var losses: [LossTable.Change]
    /// The NIC of the VM that a person named as the access point, for the app's sliders. Nothing depends on it.
    public var accessPoint: UUID?

    public init(id: UUID = UUID(), name: String, defaultLoss: Double = 50, losses: [LossTable.Change] = []) {
        self.id = id; self.name = name; self.defaultLoss = defaultLoss; self.losses = losses
    }

    public func lossTable() throws(LossTable.OutOfRange) -> LossTable {
        var table = try LossTable(defaultLoss: defaultLoss)
        try table.apply(losses)
        return table
    }

    public static func load(_ id: UUID) throws -> WirelessNetwork {
        let network = try JSONDecoder().decode(WirelessNetwork.self, from: Data(contentsOf: definition(of: id)))
        _ = try network.lossTable()
        guard network.id == id else { throw NetdControl.Failure(message: "\(definition(of: id).path) is another network's definition") }
        return network
    }

    /// All networks by name, and those whose files can't be read.
    public static func all() throws -> (networks: [WirelessNetwork], unreadable: [UUID]) {
        let directory = definition(of: UUID()).deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: directory.path) else { return ([], []) }
        var networks: [WirelessNetwork] = [], unreadable: [UUID] = []
        for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) where file.pathExtension == "json" {
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { continue }
            if let network = try? load(id) { networks.append(network) } else { unreadable.append(id) }
        }
        return (networks.sorted { ($0.name, $0.id.uuidString) < ($1.name, $1.id.uuidString) }, unreadable)
    }

    public func save() throws {
        _ = try lossTable()
        let url = Self.definition(of: id), encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    /// Keeps others from changing networks, and who uses them, until the result is closed. Asks again and
    /// again instead of blocking in flock: who has it may be waiting for limactl, and needs a thread to go on.
    public static func lock() async throws -> FileHandle {
        let path = definition(of: UUID()).deletingLastPathComponent().appending(path: ".lock")
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(path.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            try await Task.sleep(for: .milliseconds(20))
        }
        return file
    }

    // MARK: - Files and launchd

    public static let labelPrefix = "org.izawa.HanaLima.wireless."

    public static func definition(of id: UUID) -> URL {
        NetworkPaths.supportDirectory.appending(path: "wireless/\(id.uuidString.lowercased()).json")
    }
    /// The start of the UUID: the whole one would make the path longer than a socket's may be (103 bytes).
    private static func shortName(_ id: UUID) -> String { String(id.uuidString.lowercased().filter { $0 != "-" }.prefix(12)) }
    /// Where the VMs' drivers connect.
    public static func socket(of id: UUID) -> URL { NetworkPaths.supportDirectory.appending(path: "wireless/\(shortName(id)).sock") }
    public static func control(of id: UUID) -> URL { NetworkPaths.supportDirectory.appending(path: "wireless/\(shortName(id)).ctl.sock") }

    /// Copies of the helper for these networks. Not where the other networks' are: an app that doesn't
    /// know Wi-Fi networks (0.30 and older) deletes those that it doesn't see used.
    static var helperDirectory: URL { NetworkPaths.supportDirectory.appending(path: "wireless/bin", directoryHint: .isDirectory) }

    public static func log(of id: UUID) -> URL { agent(of: id).log }

    /// The helper's registration. Not under the prefix of the other networks, whose list the app compares with `networks.json`.
    static func agent(of id: UUID) -> LaunchAgentManager.Agent {
        .init(label: labelPrefix + id.uuidString.lowercased(), arguments: ["--wireless", id.uuidString],
              sockets: ["Listener": socket(of: id), "Control": control(of: id)],
              log: NetworkPaths.logDirectory.appending(path: "wireless-\(shortName(id)).log"))
    }
}

/// What a VM's driver and the helper say to each other: messages with their length in front
/// (4 bytes, big-endian). The first each way is JSON; after that, hwsim's messages as they are.
public enum WirelessRelay {
    public static let version = 1
    /// Larger than any message of hwsim's, whose frames are at most 11454 bytes.
    public static let longestMessage = 65536

    public struct Hello: Codable, Sendable {
        public var version: Int
        public var nic: UUID
        public init(version: Int = WirelessRelay.version, nic: UUID) { self.version = version; self.nic = nic }
    }

    public struct Answer: Codable, Sendable {
        /// Why the helper doesn't take the NIC; nil when it does.
        public var refusal: String?
        public init(refusal: String? = nil) { self.refusal = refusal }
    }

    /// Connects a NIC to its network's helper, which launchd starts if need be. The caller closes the
    /// socket, whose writes fail after 5 seconds with a helper that has stopped reading.
    public static func connect(nic: UUID, to socket: URL) throws -> Int32 {
        let fd = try NetdControl.connect(to: socket.path)
        do {
            NetdControl.setTimeouts(read: 10, write: 5, of: fd)
            guard write(framed(Array(try JSONEncoder().encode(Hello(nic: nic)))), to: fd), let answer = read(from: fd) else {
                throw NetdControl.Failure(message: "the helper closed the connection")
            }
            if let refusal = try JSONDecoder().decode(Answer.self, from: Data(answer)).refusal { throw NetdControl.Failure(message: refusal) }
            NetdControl.setTimeouts(read: 0, write: 5, of: fd)
            return fd
        } catch {
            close(fd)
            throw error
        }
    }

    public static func framed(_ message: [UInt8]) -> [UInt8] {
        withUnsafeBytes(of: UInt32(message.count).bigEndian) { Array($0) } + message
    }

    /// The next message from `fd`; nil when the other side has gone or sends nonsense.
    public static func read(from fd: Int32) -> [UInt8]? {
        func bytes(_ count: Int) -> [UInt8]? {
            var out = [UInt8](repeating: 0, count: count), done = 0
            while done < count {
                let n = out.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress! + done, count - done) }
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { return nil }
                done += n
            }
            return out
        }
        guard let header = bytes(4) else { return nil }
        let length = header.reduce(0) { $0 << 8 | Int($1) }
        guard length > 0, length <= longestMessage else { return nil }
        return bytes(length)
    }

    /// False when the other side has gone.
    public static func write(_ bytes: [UInt8], to fd: Int32) -> Bool {
        var done = 0
        while done < bytes.count {
            let n = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress! + done, bytes.count - done) }
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { return false }
            done += n
        }
        return true
    }
}

/// Messages on their way to a guest, in order. When the guest doesn't keep up, frames are left
/// out as on a real radio, but not the answers to its own frames: it would wait for them.
public struct RelayQueue: Sendable {
    static let frameLimit = 1024
    /// Far more than a guest's driver leaves open. A guest that sends without ever taking an answer reaches it.
    static let resultLimit = 8192

    private var items: [[UInt8]] = []
    private var frames = 0
    public private(set) var droppedFrames: UInt64 = 0

    public init() {}

    public var isEmpty: Bool { items.isEmpty }

    /// False when even the answers have piled up: the guest is no longer working.
    public mutating func append(_ message: [UInt8]) -> Bool {
        if HwsimMessage.isResult(message) {
            guard items.count - frames < Self.resultLimit else { return false }
        } else {
            guard frames < Self.frameLimit else { droppedFrames += 1; return true }
            frames += 1
        }
        items.append(message)
        return true
    }

    /// Hands over messages from the front as long as `take` accepts them.
    public mutating func drain(_ take: ([UInt8]) -> Bool) {
        var used = 0
        while used < items.count, take(items[used]) {
            if !HwsimMessage.isResult(items[used]) { frames -= 1 }
            used += 1
        }
        items.removeFirst(used)
    }

    /// Messages to write in one go, as they go over the socket: all, or until there are `limit` bytes.
    public mutating func takeFramed(limit: Int = 1 << 18) -> [UInt8] {
        var bytes: [UInt8] = []
        drain { message in
            guard bytes.count < limit else { return false }
            bytes += WirelessRelay.framed(message)
            return true
        }
        return bytes
    }

    public mutating func removeAll() { items = []; frames = 0 }
}

/// One JSON line each way on a wireless network's control socket.
public enum WirelessControl {
    public struct Request: Codable, Sendable {
        /// Changes to the running air, all or none; the definition's file stays as it is. Nil only asks.
        public var changes: [LossTable.Change]?
        /// To run from now on. Refused while another one runs, as are changes.
        public var scenario: LossScenario?
        /// For the scenario's record: the VMs by the UUIDs of their NICs.
        public var names: [String: String]?
        /// The scenario to stop, if it still runs.
        public var stops: UUID?
        public init(changes: [LossTable.Change]? = nil, scenario: LossScenario? = nil, names: [String: String]? = nil, stops: UUID? = nil) {
            self.changes = changes; self.scenario = scenario; self.names = names; self.stops = stops
        }
    }

    /// The bytes of a request that the helper reads.
    public static let requestLimit = 1 << 20

    public struct Response: Codable, Sendable {
        public struct NIC: Codable, Sendable {
            public var id: UUID
            /// The addresses its guest has sent from, the one used last at the end.
            public var addresses: [String]
        }
        public struct Link: Codable, Sendable {
            public var link: Air.Link
            public var statistics: Air.LinkStatistics
        }
        public var error: String?
        public var defaultLoss: Double = 0
        public var losses: [LossTable.Change] = []
        public var connected: [NIC] = []
        public var links: [Link] = []
        public var accessPoints: [Air.AccessPoint] = []
        public var stations: [Air.Station] = []
        /// Its losses hold instead of `losses` while it runs.
        public var scenario: Air.ScenarioState?

        public init(error: String) { self.error = error }
        /// `now` is in microseconds, as for the air's frames.
        public init(_ air: Air, now: Double) {
            defaultLoss = air.losses.defaultLoss
            losses = air.losses.losses.map { .init($0.key, dB: $0.value) }
            connected = air.addresses.map { NIC(id: $0.key, addresses: $0.value.map(\.description)) }
            links = air.statistics.map { Link(link: $0.key, statistics: $0.value) }
            accessPoints = air.accessPoints(at: now)
            stations = air.stations(at: now)
            scenario = air.scenario(at: now)
        }
    }

    public static func send(_ request: Request, to id: UUID, timeout: TimeInterval = 10) throws -> Response {
        let line = try JSONEncoder().encode(request)
        guard line.count < requestLimit else { throw NetdControl.Failure(message: "too much for one request") }
        let reply = try NetdControl.exchange(line, socketPath: WirelessNetwork.control(of: id).path, timeout: timeout)
        let response = try JSONDecoder().decode(Response.self, from: reply)
        if let error = response.error { throw NetdControl.Failure(message: error) }
        return response
    }
}
