import Foundation

/// What happened while a scenario ran (docs/35): a file of its own for each run, one JSON object a
/// line, written by the helper as it happens. Without an end it still runs, or its helper was cut off.
public struct ScenarioRecord: Equatable, Sendable, Identifiable {
    /// One of these.
    public struct Line: Codable, Sendable {
        public var start: Start?
        public var connection: Connection?
        public var handover: Handover?
        public var end: End?
        public init(start: Start) { self.start = start }
        public init(connection: Connection) { self.connection = connection }
        public init(handover: Handover) { self.handover = handover }
        public init(end: End) { self.end = end }
    }

    public struct Start: Equatable, Codable, Sendable {
        public var date: Date
        public var scenario: LossScenario
        /// Of the VMs by the UUIDs of their NICs, as they were then: the helper knows only the NICs.
        public var names: [String: String]
        public init(date: Date, scenario: LossScenario, names: [String: String]) { self.date = date; self.scenario = scenario; self.names = names }
    }

    /// A station got a connection or no longer has it, as the air saw it. A station that hears
    /// nothing any more says nothing either: it counts as connected until it tries anew.
    public struct Connection: Equatable, Codable, Sendable {
        /// Seconds since the start. Those at 0 were there before.
        public var time: Double
        public var isConnected: Bool
        public var station: UUID
        public var stationAddress: String
        public var accessPoint: UUID
        public var accessPointAddress: String
        /// In MHz.
        public var frequency: UInt32
        /// What the station receives from the access point at that time, in dBm.
        public var signal: Double
    }

    public struct AccessPoint: Equatable, Codable, Sendable {
        public var nic: UUID
        public var address: String
        /// In MHz.
        public var frequency: UInt32
        public init(nic: UUID, address: String, frequency: UInt32) { self.nic = nic; self.address = address; self.frequency = frequency }
    }

    /// A station's data goes by way of another access point than before. One for each direction.
    public struct Handover: Equatable, Codable, Sendable {
        /// Seconds since the start, when the first data arrived by way of the new one.
        public var time: Double
        /// From the station to the network.
        public var isUp: Bool
        public var station: UUID
        public var stationAddress: String
        public var from: AccessPoint
        public var to: AccessPoint
        /// Seconds since the last data by way of the old one. Also counts the time in which there was
        /// nothing to send. Nil for a move without data to tell from; the helper writes nothing about
        /// such a move, and `time` is that of the connection.
        public var gap: Double?
        public init(time: Double, isUp: Bool, station: UUID, stationAddress: String, from: AccessPoint, to: AccessPoint, gap: Double?) {
            self.time = time; self.isUp = isUp; self.station = station; self.stationAddress = stationAddress
            self.from = from; self.to = to; self.gap = gap
        }
    }

    public enum Event: Equatable, Sendable {
        case connection(Connection)
        case handover(Handover)
    }

    public struct End: Equatable, Codable, Sendable {
        public var time: Double
        public var wasStopped: Bool
        /// The events left out: past the limit, or when they couldn't be written.
        public var omitted = 0
    }

    /// The scenario's.
    public var id: UUID { start.scenario.id }
    public let start: Start
    /// In the order in which they happened.
    public let events: [Event]
    public let end: End?

    /// Of the events in a run. The stations of one NIC get at most as many as are still free, so
    /// half of them, and no VM can use up the others' share.
    public static let eventLimit = 4000
    /// Of the runs of a network; the oldest go.
    public static let runLimit = 20

    /// Leaves out what can't be read, such as a line that was cut off.
    public init?(_ data: Data) {
        let lines = data.split(separator: 10).compactMap { try? JSONDecoder().decode(Line.self, from: $0) }
        guard let start = lines.first?.start else { return nil }
        self.start = start
        end = lines.last?.end
        events = Self.withUnmeasured(lines.compactMap { line in line.connection.map(Event.connection) ?? line.handover.map(Event.handover) }, end)
    }

    /// Adds the moves for which there was no data, once the station's stay is over.
    private static func withUnmeasured(_ events: [Event], _ end: End?) -> [Event] {
        var last: [String: AccessPoint] = [:], all: [Event] = []
        for (i, event) in events.enumerated() {
            all.append(event)
            guard case .connection(let c) = event, c.isConnected else { continue }
            let new = AccessPoint(nic: c.accessPoint, address: c.accessPointAddress, frequency: c.frequency)
            guard let old = last.updateValue(new, forKey: c.stationAddress), old.address != new.address else { continue }
            let after = events[(i + 1)...]
            let next = after.firstIndex { if case .connection(let other) = $0 { other.stationAddress == c.stationAddress } else { false } }
            // Not while the stay goes on, and not when a measurement may be among what was left out.
            guard end.map({ $0.omitted == 0 }) ?? (next != nil) else { continue }
            let measured = after[..<(next ?? events.endIndex)].compactMap { if case .handover(let h) = $0, h.stationAddress == c.stationAddress { h.isUp } else { nil } }
            all += [true, false].filter { !measured.contains($0) }.map {
                .handover(.init(time: c.time, isUp: $0, station: c.station, stationAddress: c.stationAddress, from: old, to: new, gap: nil))
            }
        }
        return all
    }

    public static func directory(of network: UUID) -> URL {
        NetworkPaths.supportDirectory.appending(path: "wireless/runs/\(network.uuidString.lowercased())", directoryHint: .isDirectory)
    }

    /// Those of a network, the newest first.
    public static func all(of network: UUID) -> [ScenarioRecord] {
        files(in: directory(of: network)).compactMap { try? Data(contentsOf: $0) }.compactMap(ScenarioRecord.init).sorted { $0.start.date > $1.start.date }
    }

    /// Another whenever a record has been added or has grown.
    public static func stamp(of network: UUID) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: files(in: directory(of: network)).map { ($0.lastPathComponent, (try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) })
    }

    static func files(in directory: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.pathExtension == "jsonl" }
    }
}

/// Writes the record of one run, on a queue of its own so that the air never waits for the disk.
public final class ScenarioRecorder: @unchecked Sendable {
    private let queue = DispatchQueue(label: "org.izawa.HanaLima.wireless.record")
    private let file: URL
    private let handle: FileHandle
    private let failed: @Sendable (Error) -> Void
    // Only on the queue.
    private var count = 0
    private var counts: [UUID: Int] = [:]
    private var omitted = 0
    private var hasFailed = false

    /// Makes the file with its first line. `failed` hears of the first line that can't be written later.
    public init(_ start: ScenarioRecord.Start, in directory: URL, failed: @escaping @Sendable (Error) -> Void) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        file = directory.appending(path: "\(start.scenario.id.uuidString.lowercased()).jsonl")
        try Self.encoded(.init(start: start)).write(to: file, options: .withoutOverwriting)
        handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        self.failed = failed
    }

    public func append(_ lines: [ScenarioRecord.Line]) {
        queue.async { [self] in
            for var line in lines {
                let nic = line.connection?.station ?? line.handover?.station
                if let nic, counts[nic, default: 0] >= ScenarioRecord.eventLimit - count { omitted += 1; continue }
                line.end?.omitted = omitted
                do {
                    try handle.write(contentsOf: Self.encoded(line))
                    count += 1
                    if let nic { counts[nic, default: 0] += 1 }
                } catch {
                    omitted += 1
                    if !hasFailed { failed(error) }
                    hasFailed = true
                }
            }
        }
    }

    /// For a run that didn't start after all.
    public func discard() { try? FileManager.default.removeItem(at: file) }

    /// Deletes the oldest runs beyond the limit.
    public func deleteOldest() {
        queue.async { [file] in
            func date(_ url: URL) -> Date { (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
            let others = ScenarioRecord.files(in: file.deletingLastPathComponent()).filter { $0.lastPathComponent != file.lastPathComponent }
            for old in others.sorted(by: { date($0) > date($1) }).dropFirst(ScenarioRecord.runLimit - 1) { try? FileManager.default.removeItem(at: old) }
        }
    }

    /// Returns when everything so far has been written.
    public func flush() { queue.sync {} }

    private static func encoded(_ line: ScenarioRecord.Line) throws -> Data { try JSONEncoder().encode(line) + [10] }
}
