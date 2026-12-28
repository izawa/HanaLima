import Foundation
import NetworkKit
import WirelessKit

/// A simulated Wi-Fi network (docs/35) as tab-separated rows for MCP's `inspect` (docs/14 §12).
/// Reads only. What a guest puts on the air as text, such as an SSID, stays out.
public struct WirelessInspection: Sendable {
    /// What `query` asks about the networks in `ids`.
    public enum Part: Equatable, Sendable {
        case state, links, runs
        /// One run, by its ID.
        case run(UUID)

        public init?(_ query: String) {
            switch query {
            case "": self = .state
            case "links": self = .links
            case "runs": self = .runs
            default:
                guard let id = UUID(uuidString: query) else { return nil }
                self = .run(id)
            }
        }
        /// Whether the answer needs the runs' files.
        public var needsRecords: Bool { self != .state && self != .links }
    }

    let network: WirelessNetwork
    let radios: Radios
    /// The helper's answer; nil when none came.
    let now: WirelessControl.Response?
    /// The newest first.
    let records: [ScenarioRecord]

    public init(_ network: WirelessNetwork, _ radios: Radios, now: WirelessControl.Response? = nil, records: [ScenarioRecord] = []) {
        self.network = network; self.radios = radios; self.now = now; self.records = records
    }

    /// The network that `reference`, a name or an ID, means.
    public static func find(_ reference: String, among networks: [WirelessNetwork]) throws(WirelessRefusal) -> WirelessNetwork {
        if let id = UUID(uuidString: reference), let network = networks.first(where: { $0.id == id }) { return network }
        let found = networks.filter { $0.name == reference }
        guard let network = found.first else { throw .noNetwork(reference) }
        guard found.count == 1 else { throw .ambiguousName(reference) }
        return network
    }

    // MARK: - The list, without `ids`

    public static let header = "network\tid\tmadeBy\tdefault_dB\tvms"
    public func row(isMCPs: Bool) -> String {
        let vms = radios.radios.map(\.vm.name)
        return [network.name, Self.id(network.id), isMCPs ? "mcp" : "user", Self.number(network.defaultLoss), vms.isEmpty ? "-" : vms.joined(separator: ",")].joined(separator: "\t")
    }

    // MARK: - One network

    /// `page` cuts the rows to what was asked for and says where the next ones begin.
    public func details(_ part: Part, page: ([String]) -> [String], newest: Int) -> String {
        var lines = ["# wireless \(network.name)\t\(Self.id(network.id))"]
        guard let board = try? WirelessBoard(network, radios, now: now) else { return (lines + ["error\tits losses can't be read"]).joined(separator: "\n") }
        switch part {
        case .state: lines += state(board, page)
        case .links: lines += links(board, page)
        case .runs: lines += ["runs\t\(records.count)", "run\tstarted\tstate\tseconds\tmoves\tmaxUp_ms\tmaxDown_ms\tomitted"] + page(records.map(run))
        case .run(let id):
            guard let record = records.first(where: { $0.id == id }) else { return (lines + ["error\tno such run (query runs lists them)"]).joined(separator: "\n") }
            lines += events(record, page, newest)
        }
        return lines.joined(separator: "\n")
    }

    private var helper: String { "helper\t" + (now == nil ? "no answer: what is on the air is unknown" : "answers") }

    private func scenario(_ board: WirelessBoard) -> String {
        "scenario\t" + (board.scenario.map { "\(Self.id($0.id))\t\(Self.number($0.elapsed))/\(Self.number($0.duration)) s" } ?? (now == nil ? "unknown" : "none running"))
    }

    private func state(_ board: WirelessBoard, _ page: ([String]) -> [String]) -> [String] {
        let names = Dictionary(board.accessPoints.map { ($0.address, $0.name ?? "?") }) { a, _ in a }
        let rows = board.vms.flatMap { vm -> [String] in
            let radio = switch vm.state {
            case .connected: "up"
            case .noRadio: "none"
            case .unknown: "unknown"
            case .notRunning(let status): "vm \(status.rawValue)"
            }
            let known = vm.state == .connected
            let bands = known ? board.accessPoints.filter { $0.name == vm.name }.map { ["ap", "-"] + Self.cells($0.channel) + ["-"] } : []
            let joined = known ? board.clients.filter { $0.name == vm.name }.map { client -> [String] in
                let ap = names[client.accessPoint] ?? "?"
                switch client.state {
                case .connected:
                    let signal = board.receptions(of: vm.nic).first { $0.accessPoint.address == client.accessPoint }?.signal
                    return ["connected", ap] + Self.cells(client.channel) + [signal.map(Self.number) ?? "-"]
                case .joining: return ["connecting", ap, "-", "-", "-", "-"]
                case .disconnected: return ["notConnected", "-", "-", "-", "-", "-"]
                }
            } : []
            let cells = bands + joined
            return (cells.isEmpty ? [Array(repeating: "-", count: 6)] : cells).map { ([vm.name, radio] + $0).joined(separator: "\t") }
        }
        var lines = [helper, scenario(board), "vm\tradio\twifi\tap\tMHz\tstandard\twidth_MHz\tdBm"] + page(rows)
        if board.vms.contains(where: { $0.state == .noRadio }) {
            lines.append("note\tradio none: the VM runs without its radio (attached after it started, or an older driver): stop and start it from this HanaLima")
        }
        return lines + copies(board)
    }

    private func links(_ board: WirelessBoard, _ page: ([String]) -> [String]) -> [String] {
        let moved = Set((board.scenario?.losses ?? []).map(\.direction))
        let rows = board.links.flatMap { link -> [String] in
            let start = [link.from, link.to, Self.number(link.loss), moved.contains(link.direction) ? "scenario" : link.isSaved ? "yes" : "no"]
            guard !link.traffic.isEmpty else { return [(start + Array(repeating: "-", count: 6)).joined(separator: "\t")] }
            return link.traffic.map { t in
                (start + ["\(t.frequency)", Self.number(link.signal(at: t.frequency)), t.statistics.mbps.map(Self.number) ?? "-",
                          "\(t.statistics.frames)", "\(t.retries)", "\(t.statistics.failed)"]).joined(separator: "\t")
            }
        }
        return [helper, scenario(board), "from\tto\tloss_dB\tsaved\tMHz\tdBm\tMbps\tframes\tretries\tfailed"] + page(rows) + copies(board)
    }

    private func copies(_ board: WirelessBoard) -> [String] {
        board.copies.isEmpty ? [] : ["note\tthese VMs share one radio (cloned in a terminal), so only one of them can run: \(board.copies.joined(separator: ","))"]
    }

    // MARK: - Runs of scenarios

    /// How many moves a run had, and the longest time without data around one in each direction.
    struct Moves {
        let count: Int, up: String, down: String

        init(_ record: ScenarioRecord) {
            let moves = record.events.compactMap { if case .handover(let h) = $0 { h } else { nil } }
            // A move is there once for each direction, but the last one of a stay may still lack one.
            count = Dictionary(grouping: moves, by: \.stationAddress).values.map { max($0.count(where: \.isUp), $0.count { !$0.isUp }) }.reduce(0, +)
            func longest(up: Bool) -> String { moves.filter { $0.isUp == up }.compactMap(\.gap).max().map(WirelessInspection.milliseconds) ?? "-" }
            (self.up, down) = (longest(up: true), longest(up: false))
        }
    }

    private func run(_ record: ScenarioRecord) -> String {
        let moves = Moves(record)
        return [Self.id(record.id), MapInspection.timestamp(record.start.date), state(record), Self.number(seconds(record)), "\(moves.count)",
                moves.up, moves.down, record.end.map { "\($0.omitted)" } ?? "-"].joined(separator: "\t")
    }

    private func isRunning(_ record: ScenarioRecord) -> Bool { record.end == nil && now?.scenario?.id == record.id }

    /// How long it took, has taken or was to take.
    private func seconds(_ record: ScenarioRecord) -> Double {
        record.end?.time ?? (isRunning(record) ? now?.scenario?.elapsed : nil) ?? record.start.scenario.duration
    }

    private func state(_ record: ScenarioRecord) -> String {
        if let end = record.end { return end.wasStopped ? "stopped" : "completed" }
        // Without an end it runs, unless its helper was cut off.
        return isRunning(record) ? "running" : now == nil ? "unknown" : "cutOff"
    }

    private func events(_ record: ScenarioRecord, _ page: ([String]) -> [String], _ newest: Int) -> [String] {
        let rows = record.events.map { event in
            switch event {
            case .connection(let c):
                [Self.number(c.time), record.name(of: c.station), c.isConnected ? (c.time == 0 ? "wasConnected" : "connected") : "disconnected",
                 record.name(of: c.accessPoint), "\(c.frequency)", Self.number(c.signal), "-"].joined(separator: "\t")
            case .handover(let h):
                [Self.number(h.time), record.name(of: h.station), h.isUp ? "movedUp" : "movedDown",
                 record.name(of: h.to.nic), "\(h.to.frequency)", "-", h.gap.map(Self.milliseconds) ?? "-"].joined(separator: "\t")
            }
        }
        var lines = ["run\tstarted\tstate\tseconds\tmoves\tmaxUp_ms\tmaxDown_ms\tomitted", run(record), "seconds\tvm\tevent\tap\tMHz\tdBm\tgap_ms"]
        // Rows still get in between while it runs, or may, so a place to go on from wouldn't hold.
        guard record.end == nil, now == nil || isRunning(record) else { return lines + page(rows) }
        lines += rows.suffix(newest)
        if rows.count > newest { lines.append("note\tno end yet: only the newest \(newest) of \(rows.count) events") }
        return lines
    }

    // MARK: -

    private static func cells(_ c: WirelessBoard.Channel) -> [String] { ["\(c.frequency)", c.profile?.standard ?? "unknown", c.profile.map { "\($0.width)" } ?? "-"] }
    private static func id(_ id: UUID) -> String { id.uuidString.lowercased() }
    private static func milliseconds(_ seconds: Double) -> String { "\(Int((seconds * 1000).rounded()))" }
    public static func number(_ value: Double) -> String {
        let tenths = (value * 10).rounded() / 10
        return tenths == tenths.rounded() ? "\(Int(tenths))" : "\(tenths)"
    }
}
