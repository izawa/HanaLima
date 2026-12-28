import Foundation
import MCPKit
import NetworkKit
import WirelessKit

/// What the `wireless` tool was asked (docs/14 §12).
public struct WirelessCommand: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        /// Without `dB`, the network's default.
        case loss(from: String, to: String, dB: Double?, oneWay: Bool)
        case run(ScenarioDraft)
        case stop(UUID)
    }

    /// A name or an ID.
    public var network: String
    public var action: Action

    /// Jobs are saved with what was asked: less than a scenario from a file may have.
    static let scenarioByteLimit = 256 << 10

    public init(_ arguments: DeviceArguments) throws {
        typealias Failure = DeviceArguments.Failure
        guard let input = arguments.input.objectValue else { throw Failure.invalid("arguments must be an object") }
        func text(_ key: String) throws -> String {
            guard let value = input[key]?.stringValue, !value.isEmpty else { throw Failure.invalid("\(key) (a string) is required") }
            return value
        }
        func only(_ allowed: String...) throws {
            if let other = input.keys.sorted().first(where: { !(["key", "network", "action"] + allowed).contains($0) }) {
                throw Failure.invalid("\(other) isn't an argument of this action")
            }
        }
        network = try text("network")
        switch input["action"]?.stringValue {
        case "loss":
            try only("from", "to", "dB", "oneWay")
            let dB: Double?
            switch input["dB"] {
            case .number(let value)?: dB = value
            case .null?: dB = nil
            default: throw Failure.invalid("dB must be a number, or null for the network's default")
            }
            let oneWay: Bool
            switch input["oneWay"] {
            case .bool(let value)?: oneWay = value
            case nil: oneWay = false
            default: throw Failure.invalid("oneWay must be true or false")
            }
            action = .loss(from: try text("from"), to: try text("to"), dB: dB, oneWay: oneWay)
        case "run":
            try only("scenario")
            let yaml = try text("scenario")
            guard yaml.utf8.count <= Self.scenarioByteLimit else { throw Failure.invalid("scenario: longer than 256 KiB") }
            do { action = .run(try ScenarioDraft(yaml: yaml)) } catch { throw Failure.invalid("scenario: \(error.localizedDescription)") }
        case "stop":
            try only("run")
            guard let run = UUID(uuidString: try text("run")) else { throw Failure.invalid("run must be the ID of a run (inspect wireless, query runs)") }
            action = .stop(run)
        default: throw Failure.invalid("action must be loss, run or stop")
        }
    }
}

/// How a `wireless` job words the end of a run.
public enum WirelessRunReport {
    public static func result(_ record: ScenarioRecord, network: String) -> JobTargetResult {
        let (outcome, how) = switch record.end {
        case let end? where end.wasStopped: ("failed", "stopped after \(WirelessInspection.number(end.time)) s")
        case let end?: ("done", "completed after \(WirelessInspection.number(end.time)) s")
        case nil: ("failed", "cutOff: the network's helper ended before the scenario did")
        }
        let moves = WirelessInspection.Moves(record)
        return JobTargetResult(target: network, outcome: outcome, message: "\(how); moves=\(moves.count) maxUp_ms=\(moves.up) maxDown_ms=\(moves.down)"
            + (record.end.map { $0.omitted > 0 ? " (\($0.omitted) events weren't recorded: there may be more)" : "" } ?? "") + "; "
            + "events: inspect wireless, query \(record.id.uuidString.lowercased())")
    }
}
