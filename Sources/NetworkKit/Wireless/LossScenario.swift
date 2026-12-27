import Foundation

/// Losses that change over time: for each track, points in time with a straight line between them.
/// Two points at the same time are a jump. A track that ends early keeps its last loss until the
/// longest one is over.
public struct LossScenario: Equatable, Codable, Sendable {
    /// Written as `[tenths, dB]`.
    public struct Point: Equatable, Codable, Sendable {
        /// Tenths of a second since the start.
        public var tenths: Int
        public var dB: Double
        public init(tenths: Int, dB: Double) { self.tenths = tenths; self.dB = dB }

        public init(from decoder: any Decoder) throws {
            var pair = try decoder.unkeyedContainer()
            self.init(tenths: try pair.decode(Int.self), dB: try pair.decode(Double.self))
        }

        public func encode(to encoder: any Encoder) throws {
            var pair = encoder.unkeyedContainer()
            try pair.encode(tenths)
            try pair.encode(dB)
        }
    }

    public struct Track: Equatable, Codable, Sendable {
        /// One, or both between two NICs.
        public var directions: [LossTable.Direction]
        public var points: [Point]
        public init(_ directions: [LossTable.Direction], _ points: [Point]) { self.directions = directions; self.points = points }

        fileprivate func loss(at tenths: Double) -> Double {
            // The first point after that time.
            var low = 0, high = points.count
            while low < high {
                let middle = (low + high) / 2
                if Double(points[middle].tenths) <= tenths { low = middle + 1 } else { high = middle }
            }
            guard low > 0, low < points.count else { return points[max(low - 1, 0)].dB }
            let a = points[low - 1], b = points[low]
            return a.dB + (b.dB - a.dB) * (tenths - Double(a.tenths)) / Double(b.tenths - a.tenths)
        }
    }

    /// What is wrong, and where, counting from 1.
    public struct Problem: Error, Equatable, LocalizedError {
        public var track: Int?
        public var point: Int?
        public var message: String
        public init(track: Int? = nil, point: Int? = nil, _ message: String) { self.track = track; self.point = point; self.message = message }

        public var errorDescription: String? {
            ([track.map { "track \($0)" }, point.map { "point \($0)" }].compactMap { $0 }.joined(separator: ", ") + ": " + message)
                .trimmingPrefix(": ").description
        }
    }

    /// Of all tracks together: an hour with a point every second for five of them.
    public static let pointLimit = 20_000

    public let id: UUID
    public let tracks: [Track]

    public init(id: UUID = UUID(), tracks: [Track]) throws(Problem) {
        guard !tracks.isEmpty else { throw Problem("there must be at least one track") }
        guard tracks.reduce(0, { $0 + $1.points.count }) <= Self.pointLimit else { throw Problem("more than \(Self.pointLimit) points") }
        var seen: Set<LossTable.Direction> = []
        for (number, track) in zip(1..., tracks) {
            for direction in track.directions {
                guard direction.from != direction.to else { throw Problem(track: number, "the two VMs must differ") }
                guard seen.insert(direction).inserted else { throw Problem(track: number, "an earlier track has the same direction") }
            }
            guard !track.directions.isEmpty, track.points.first?.tenths == 0 else { throw Problem(track: number, "the first point must be at 0 seconds") }
            for (index, point) in track.points.enumerated() {
                func problem(_ message: String) -> Problem { Problem(track: number, point: index + 1, message) }
                guard LossTable.range.contains(point.dB) else {
                    throw problem("a loss must be from \(Int(LossTable.range.lowerBound)) to \(Int(LossTable.range.upperBound)) dB")
                }
                guard index == 0 || track.points[index - 1].tenths <= point.tenths else { throw problem("earlier than the point before") }
                guard index < 2 || track.points[index - 2].tenths < point.tenths else { throw problem("a third point at the same time") }
            }
        }
        guard tracks.contains(where: { $0.points.last!.tenths > 0 }) else { throw Problem("the scenario lasts no time") }
        self.id = id
        self.tracks = tracks
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: c.decode(UUID.self, forKey: .id), tracks: c.decode([Track].self, forKey: .tracks))
    }

    /// In seconds.
    public var duration: Double { Double(tracks.map { $0.points.last!.tenths }.max()!) / 10 }
}

/// A scenario that has started. Whether it still runs is a matter of the time asked for. Times are the air's, in microseconds.
struct ScenarioRun: Sendable {
    let scenario: LossScenario
    let start: Double
    /// Earlier than planned when it has been stopped.
    var end: Double
    private let tracks: [LossTable.Direction: LossScenario.Track]

    init(_ scenario: LossScenario, at start: Double) {
        self.scenario = scenario
        self.start = start
        end = start + scenario.duration * 1e6
        tracks = Dictionary(uniqueKeysWithValues: scenario.tracks.flatMap { track in track.directions.map { ($0, track) } })
    }

    func isRunning(at time: Double) -> Bool { time >= start && time < end }

    /// Nil when the scenario has no say.
    func loss(_ direction: LossTable.Direction, at time: Double) -> Double? {
        isRunning(at: time) ? tracks[direction]?.loss(at: (time - start) / 1e5) : nil
    }

    func state(at time: Double) -> Air.ScenarioState? {
        guard isRunning(at: time) else { return nil }
        return .init(id: scenario.id, elapsed: (time - start) / 1e6, duration: scenario.duration,
                     losses: tracks.keys.map { .init($0, dB: loss($0, at: time)) })
    }
}
