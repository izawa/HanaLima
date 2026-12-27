import Foundation
import NetworkKit
import Yams

/// A loss scenario as written in YAML, with the VMs' names (docs/35). `resolved` makes the one to run.
///
///     tracks:
///       - between: [ap, phone]     # or from: ap, to: phone for one way
///         loss:                    # [seconds, dB at 2.4 GHz], a straight line from one to the next
///           - [0, 50]
///           - [30, 110]
///         variation: 3             # optional: up to 3 dB more or less, at random,
///         interval: 0.5            # with a new value every 0.5 seconds
///     seed: 1                      # optional: another gives another variation
public struct ScenarioDraft: Equatable, Sendable {
    public typealias Problem = LossScenario.Problem

    public struct Track: Equatable, Sendable {
        public var from: String
        public var to: String
        public var isOneWay: Bool
        public var points: [LossScenario.Point]
        public var variation = 0.0
        public var interval = LossScenario.defaultInterval
    }

    public static let byteLimit = 1 << 20

    public let tracks: [Track]
    public let seed: UInt32

    /// Reads only what is written; `resolved` checks whether it makes sense.
    public init(yaml: String) throws(Problem) {
        guard yaml.utf8.count <= Self.byteLimit else { throw Problem(.tooLong) }
        // A few nested aliases multiply what has to be read.
        guard !yaml.contains(where: { $0 == "&" || $0 == "*" }) else { throw Problem(.alias) }
        let root: Node?
        do { root = try Yams.compose(yaml: yaml) } catch { throw Problem(.syntax("\(error)")) }
        let values = try Self.values(of: root ?? "", only: ["tracks", "seed"], track: nil)
        guard case .sequence(let list) = values["tracks"] else { throw Problem(.noTracks) }
        if let node = values["seed"] {
            guard let text = node.scalar?.string, text.wholeMatch(of: /0|[1-9][0-9]*/) != nil, let seed = UInt32(text) else {
                throw Problem(.seed(node.scalar?.string ?? "?"))
            }
            self.seed = seed
        } else { seed = 0 }
        var tracks: [Track] = []
        for (number, node) in zip(1..., list) { tracks.append(try Self.track(node, number)) }
        self.tracks = tracks
    }

    private static func track(_ node: Node, _ number: Int) throws(Problem) -> Track {
        let values = try values(of: node, only: ["between", "from", "to", "loss", "variation", "interval"], track: number)
        var track: Track
        switch (values["between"], values["from"], values["to"]) {
        case (.sequence(let pair)?, nil, nil):
            guard pair.count == 2, let a = pair[0].scalar?.string, let b = pair[1].scalar?.string else { throw Problem(track: number, .vms) }
            track = Track(from: a, to: b, isOneWay: false, points: [])
        case (nil, .scalar(let from)?, .scalar(let to)?):
            track = Track(from: from.string, to: to.string, isOneWay: true, points: [])
        default: throw Problem(track: number, .vms)
        }
        guard case .sequence(let points)? = values["loss"] else { throw Problem(track: number, .noPoints) }
        for (index, point) in zip(1..., points) {
            // From the text: YAML takes 010 for eight and 1:30 for ninety.
            guard case .sequence(let pair) = point, pair.count == 2, let time = pair[0].scalar?.string, let loss = pair[1].scalar?.string else {
                throw Problem(track: number, point: index, .pointForm)
            }
            guard let tenths = tenths(time) else { throw Problem(track: number, point: index, .time(time)) }
            guard let dB = decibels(loss) else { throw Problem(track: number, point: index, .loss(loss)) }
            track.points.append(.init(tenths: tenths, dB: dB))
        }
        if let node = values["variation"] {
            guard let dB = node.scalar.flatMap({ decibels($0.string) }), LossScenario.variationRange.contains(dB) else {
                throw Problem(track: number, .variation(node.scalar?.string ?? "?"))
            }
            track.variation = dB
        }
        if let node = values["interval"] {
            guard let interval = node.scalar.flatMap({ tenths($0.string) }), LossScenario.intervalRange.contains(interval) else {
                throw Problem(track: number, .interval(node.scalar?.string ?? "?"))
            }
            guard values["variation"] != nil else { throw Problem(track: number, .intervalAlone) }
            track.interval = interval
        }
        return track
    }

    private static func tenths(_ seconds: String) -> Int? {
        seconds.wholeMatch(of: /(0|[1-9][0-9]{0,8})(?:\.([0-9]))?/).map { Int($0.1)! * 10 + ($0.2.flatMap { Int($0) } ?? 0) }
    }

    private static func decibels(_ text: String) -> Double? { text.wholeMatch(of: /(0|[1-9][0-9]{0,2})(\.[0-9]{1,3})?/).flatMap { Double($0.0) } }

    private static func values(of node: Node, only keys: Set<String>, track: Int?) throws(Problem) -> [String: Node] {
        guard case .mapping(let mapping) = node else { throw Problem(track: track, track == nil ? .noTracks : .notKeys(keys.sorted())) }
        var values: [String: Node] = [:]
        for (key, value) in mapping {
            guard let name = key.scalar?.string, keys.contains(name) else { throw Problem(track: track, .unknownKey(key.scalar?.string ?? "?")) }
            values[name] = value
        }
        return values
    }

    public func resolved(_ radios: Radios) throws -> LossScenario {
        try LossScenario(tracks: tracks.map { track in
            let there = LossTable.Direction(from: try radios.nic(of: track.from), to: try radios.nic(of: track.to))
            return .init(track.isOneWay ? [there] : [there, there.reversed], track.points, variation: track.variation, interval: track.interval)
        }, seed: seed)
    }
}
