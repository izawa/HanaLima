import Foundation

/// What happened while a scenario ran (docs/35): a file of its own for each run, one JSON object a
/// line, written by the helper as it happens. Without an end it still runs, or its helper was cut off.
public struct ScenarioRecord: Equatable, Sendable, Identifiable {
    /// One of the three.
    public struct Line: Codable, Sendable {
        public var start: Start?
        public var connection: Connection?
        public var end: End?
        public init(start: Start) { self.start = start }
        public init(connection: Connection) { self.connection = connection }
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

    public struct End: Equatable, Codable, Sendable {
        public var time: Double
        public var wasStopped: Bool
        /// The changes left out: past the limit, or when they couldn't be written.
        public var omitted = 0
    }

    /// The scenario's.
    public var id: UUID { start.scenario.id }
    public let start: Start
    public internal(set) var connections: [Connection] = []
    public internal(set) var end: End?

    /// Of the changes in a run.
    public static let connectionLimit = 2000
    /// Of the runs of a network; the oldest go.
    public static let runLimit = 20

    /// Leaves out what can't be read, such as a line that was cut off.
    public init?(_ data: Data) {
        let lines = data.split(separator: 10).compactMap { try? JSONDecoder().decode(Line.self, from: $0) }
        guard let start = lines.first?.start else { return nil }
        self.start = start
        connections = lines.compactMap(\.connection)
        end = lines.last?.end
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
                if line.connection != nil, count == ScenarioRecord.connectionLimit { omitted += 1; continue }
                line.end?.omitted = omitted
                do {
                    try handle.write(contentsOf: Self.encoded(line))
                    count += 1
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
