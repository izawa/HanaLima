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
        /// How far the loss strays from the line at most, either way, in dB.
        public var variation: Double
        /// In tenths of a second: how long it takes from one random value to the next, in a straight line.
        public var interval: Int
        public init(_ directions: [LossTable.Direction], _ points: [Point], variation: Double = 0, interval: Int = LossScenario.defaultInterval) {
            self.directions = directions; self.points = points; self.variation = variation; self.interval = interval
        }

        /// A matter of the time alone, so that frames may ask in any order. `seed` is the track's.
        fileprivate func loss(at tenths: Double, seed: UInt64) -> Double {
            guard variation > 0 else { return line(at: tenths) }
            let position = tenths / Double(interval), index = Int(position), part = position - Double(index)
            func random(_ index: Int) -> Double { Double(SplitMix64.number(index, seed: seed) >> 11) / Double(1 << 52) - 1 }
            let loss = line(at: tenths) + variation * (random(index) * (1 - part) + random(index + 1) * part)
            return min(max(loss, LossTable.range.lowerBound), LossTable.range.upperBound)
        }

        private func line(at tenths: Double) -> Double {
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

    /// What is wrong, and where, counting from 1. The description is the command's; the app has words of its own.
    public struct Problem: Error, Equatable, LocalizedError {
        public enum Reason: Equatable, Sendable {
            case syntax(String), tooLong, alias, noTracks, notKeys([String]), unknownKey(String)
            /// Neither two VMs nor one way between them.
            case vms
            case noPoints, pointForm, time(String), loss(String), range, tooManyPoints
            case sameVM, repeated, firstPoint, order, third, noDuration
            case seed(String), variation(String), interval(String), intervalAlone
        }

        public var track: Int?
        public var point: Int?
        public var reason: Reason
        public init(track: Int? = nil, point: Int? = nil, _ reason: Reason) { self.track = track; self.point = point; self.reason = reason }

        public var errorDescription: String? {
            let message = switch reason {
            case .syntax(let detail): "can't read the YAML: \(detail)"
            case .tooLong: "longer than 1 MiB"
            case .alias: "& and * are not allowed, also in comments"
            case .noTracks: "tracks must be a list of at least one"
            case .notKeys(let keys): "expected \(keys.joined(separator: ", "))"
            case .unknownKey(let key): "unknown key \(key)"
            case .vms: "write either between: [VM, VM] or from: VM and to: VM"
            case .noPoints: "loss must be a list of [seconds, dB]"
            case .pointForm: "write [seconds, dB]"
            case .time(let text): "write the seconds as a number like 12 or 12.5, not \(text)"
            case .loss(let text): "write the loss as a number like 80 or 80.5, not \(text)"
            case .range: "a loss must be from \(Int(LossTable.range.lowerBound)) to \(Int(LossTable.range.upperBound)) dB"
            case .tooManyPoints: "more than \(LossScenario.pointLimit) points"
            case .sameVM: "the two VMs must differ"
            case .repeated: "an earlier track has the same direction"
            case .firstPoint: "the first point must be at 0 seconds"
            case .order: "earlier than the point before"
            case .third: "a third point at the same time"
            case .noDuration: "the scenario lasts no time"
            case .seed(let text): "seed must be a whole number from 0 to \(UInt32.max), not \(text)"
            case .variation(let text): "variation must be from \(Int(LossScenario.variationRange.lowerBound)) to \(Int(LossScenario.variationRange.upperBound)) dB, not \(text)"
            case .interval(let text): "interval must be from 0.1 to 60 seconds in steps of 0.1, not \(text)"
            case .intervalAlone: "interval needs a variation"
            }
            let place = [track.map { "track \($0)" }, point.map { "point \($0)" }].compactMap { $0 }.joined(separator: ", ")
            return place.isEmpty ? message : "\(place): \(message)"
        }
    }

    /// Of all tracks together: an hour with a point every second for five of them.
    public static let pointLimit = 20_000
    public static let variationRange = 0.0...20.0
    /// In tenths of a second.
    public static let intervalRange = 1...600, defaultInterval = 5

    public let id: UUID
    public let tracks: [Track]
    /// The same seed gives the same variation again.
    public let seed: UInt32

    public init(id: UUID = UUID(), tracks: [Track], seed: UInt32 = 0) throws(Problem) {
        guard !tracks.isEmpty else { throw Problem(.noTracks) }
        guard tracks.reduce(0, { $0 + $1.points.count }) <= Self.pointLimit else { throw Problem(.tooManyPoints) }
        var seen: Set<LossTable.Direction> = []
        for (number, track) in zip(1..., tracks) {
            for direction in track.directions {
                guard direction.from != direction.to else { throw Problem(track: number, .sameVM) }
                guard seen.insert(direction).inserted else { throw Problem(track: number, .repeated) }
            }
            guard Self.variationRange.contains(track.variation) else { throw Problem(track: number, .variation("\(track.variation)")) }
            guard Self.intervalRange.contains(track.interval) else { throw Problem(track: number, .interval("\(Double(track.interval) / 10)")) }
            guard !track.directions.isEmpty, track.points.first?.tenths == 0 else { throw Problem(track: number, .firstPoint) }
            for (index, point) in track.points.enumerated() {
                func problem(_ reason: Problem.Reason) -> Problem { Problem(track: number, point: index + 1, reason) }
                guard LossTable.range.contains(point.dB) else {
                    throw problem(.range)
                }
                guard index == 0 || track.points[index - 1].tenths <= point.tenths else { throw problem(.order) }
                guard index < 2 || track.points[index - 2].tenths < point.tenths else { throw problem(.third) }
            }
        }
        guard tracks.contains(where: { $0.points.last!.tenths > 0 }) else { throw Problem(.noDuration) }
        self.id = id
        self.tracks = tracks
        self.seed = seed
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: c.decode(UUID.self, forKey: .id), tracks: c.decode([Track].self, forKey: .tracks), seed: c.decode(UInt32.self, forKey: .seed))
    }

    /// In seconds.
    public var duration: Double { Double(tracks.map { $0.points.last!.tenths }.max()!) / 10 }
}

/// A scenario that has started. Whether it still runs is a matter of the time asked for. Times are the air's, in microseconds.
struct ScenarioRun: Sendable {
    let scenario: LossScenario
    let start: Double
    /// Earlier than planned when it has been stopped.
    private(set) var end: Double
    private(set) var wasStopped = false
    /// Whether its end has been recorded.
    var isRecorded = false
    private let tracks: [LossTable.Direction: (track: LossScenario.Track, seed: UInt64)]

    init(_ scenario: LossScenario, at start: Double) {
        self.scenario = scenario
        self.start = start
        end = start + scenario.duration * 1e6
        // By the track's place in the list, not by its VMs: the file says all that matters.
        tracks = Dictionary(uniqueKeysWithValues: scenario.tracks.enumerated().flatMap { index, track in
            let seed = SplitMix64.number(index, seed: UInt64(scenario.seed))
            return track.directions.map { ($0, (track: track, seed: seed)) }
        })
    }

    func isRunning(at time: Double) -> Bool { time >= start && time < end }

    mutating func stop(at time: Double) {
        guard isRunning(at: time) else { return }
        end = time
        wasStopped = true
    }

    /// Seconds since the start, to the millisecond.
    func elapsed(at time: Double) -> Double { ((time - start) / 1e3).rounded() / 1e3 }

    /// Nil when the scenario has no say.
    func loss(_ direction: LossTable.Direction, at time: Double) -> Double? {
        guard isRunning(at: time), let (track, seed) = tracks[direction] else { return nil }
        return track.loss(at: (time - start) / 1e5, seed: seed)
    }

    func state(at time: Double) -> Air.ScenarioState? {
        guard isRunning(at: time) else { return nil }
        return .init(id: scenario.id, elapsed: (time - start) / 1e6, duration: scenario.duration,
                     losses: tracks.keys.map { .init($0, dB: loss($0, at: time)) })
    }
}
