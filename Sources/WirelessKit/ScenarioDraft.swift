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
public struct ScenarioDraft: Equatable, Sendable {
    public typealias Problem = LossScenario.Problem

    public struct Track: Equatable, Sendable {
        public var from: String
        public var to: String
        public var isOneWay: Bool
        public var points: [LossScenario.Point]
    }

    static let byteLimit = 1 << 20

    public let tracks: [Track]

    /// Reads only what is written; `resolved` checks whether it makes sense.
    public init(yaml: String) throws(Problem) {
        guard yaml.utf8.count <= Self.byteLimit else { throw Problem("longer than 1 MiB") }
        // A few nested aliases multiply what has to be read.
        guard !yaml.contains(where: { $0 == "&" || $0 == "*" }) else { throw Problem("& and * are not allowed, also in comments") }
        let root: Node?
        do { root = try Yams.compose(yaml: yaml) } catch { throw Problem("\(error)") }
        guard let root else { throw Problem("the file is empty") }
        guard case .sequence(let list) = try Self.values(of: root, only: ["tracks"], track: nil)["tracks"] else { throw Problem("tracks must be a list") }
        var tracks: [Track] = []
        for (number, node) in zip(1..., list) { tracks.append(try Self.track(node, number)) }
        self.tracks = tracks
    }

    private static func track(_ node: Node, _ number: Int) throws(Problem) -> Track {
        let values = try values(of: node, only: ["between", "from", "to", "loss"], track: number)
        var track: Track
        switch (values["between"], values["from"], values["to"]) {
        case (.sequence(let pair)?, nil, nil):
            guard pair.count == 2, let a = pair[0].scalar?.string, let b = pair[1].scalar?.string else { throw Problem(track: number, "between must name two VMs") }
            track = Track(from: a, to: b, isOneWay: false, points: [])
        case (nil, .scalar(let from)?, .scalar(let to)?):
            track = Track(from: from.string, to: to.string, isOneWay: true, points: [])
        default: throw Problem(track: number, "write either between: [VM, VM] or from: VM and to: VM")
        }
        guard case .sequence(let points)? = values["loss"] else { throw Problem(track: number, "loss must be a list of [seconds, dB]") }
        for (index, point) in zip(1..., points) {
            // From the text: YAML takes 010 for eight and 1:30 for ninety.
            guard case .sequence(let pair) = point, pair.count == 2, let time = pair[0].scalar?.string, let loss = pair[1].scalar?.string else {
                throw Problem(track: number, point: index, "write [seconds, dB]")
            }
            guard let time = time.wholeMatch(of: /(0|[1-9][0-9]{0,8})(?:\.([0-9]))?/) else {
                throw Problem(track: number, point: index, "write the seconds as a number like 12 or 12.5, not \(time)")
            }
            guard loss.wholeMatch(of: /(0|[1-9][0-9]{0,2})(\.[0-9]{1,3})?/) != nil, let dB = Double(loss) else {
                throw Problem(track: number, point: index, "write the loss as a number like 80 or 80.5, not \(loss)")
            }
            track.points.append(.init(tenths: Int(time.1)! * 10 + (time.2.flatMap { Int($0) } ?? 0), dB: dB))
        }
        return track
    }

    private static func values(of node: Node, only keys: Set<String>, track: Int?) throws(Problem) -> [String: Node] {
        guard case .mapping(let mapping) = node else { throw Problem(track: track, "expected \(keys.sorted().joined(separator: ", "))") }
        var values: [String: Node] = [:]
        for (key, value) in mapping {
            guard let name = key.scalar?.string, keys.contains(name) else { throw Problem(track: track, "unknown key \(key.scalar?.string ?? "")") }
            values[name] = value
        }
        return values
    }

    public func resolved(_ radios: Radios) throws -> LossScenario {
        try LossScenario(tracks: tracks.map { track in
            let there = LossTable.Direction(from: try radios.nic(of: track.from), to: try radios.nic(of: track.to))
            return .init(track.isOneWay ? [there] : [there, there.reversed], track.points)
        })
    }
}
