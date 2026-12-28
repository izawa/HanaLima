import Foundation
import NetworkKit
import WirelessKit

/// The state of a network as text.
enum Report {
    /// Without what a terminal would obey: a scenario file or a VM's name may come from someone else.
    static func printable(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { c in
            let isCommand = switch c.properties.generalCategory { case .control: c != "\n"; case .format: true; default: false }
            return isCommand ? "\u{FFFD}" : c
        }))
    }

    static func text(_ name: String, _ id: UUID, _ board: WirelessBoard) -> String {
        var out = "\(name)  \(id.uuidString.lowercased())\ndefault loss \(decimal(board.defaultLoss)) dB\n"
        if let s = board.scenario {
            out += "scenario running: \(Int(s.elapsed)) of \(decimal(s.duration)) s; the losses are those of this moment\n"
        }
        out += "\n"
        out += table([["VM", "STATE", "ADDRESS"]] + board.vms.map { vm in
            let state = switch vm.state {
            case .connected: "connected"
            case .noRadio: "no radio"
            case .unknown: "unknown"
            case .notRunning(let status): status.rawValue.lowercased()
            }
            return [vm.name, state, vm.address ?? "-"]
        })
        let names = Dictionary(board.accessPoints.map { ($0.address, $0.name ?? "?") }) { a, _ in a }
        let connections = board.accessPoints.map { [$0.name ?? "?", "access point", "-"] + cells($0.channel) } + board.clients.map { client in
            let ap = names[client.accessPoint] ?? client.accessPoint
            let state = switch client.state {
            case .connected: ["connected", ap] + cells(client.channel)
            case .joining: ["connecting", ap, "-", "-", "-"]
            case .disconnected: ["not connected", "-", "-", "-", "-"]
            }
            return [client.name ?? "?"] + state
        }
        if !connections.isEmpty { out += "\n" + table([["VM", "WI-FI", "ACCESS POINT", "MHz", "STANDARD", "WIDTH MHz"]] + connections) }
        if board.vms.contains(where: { $0.state == .noRadio }) {
            out += "no radio: the VM runs without one. Its driver may be older than this command; start it with the driver in the same app.\n"
        }
        if !board.links.isEmpty {
            out += "\n" + table([["FROM", "TO", "LOSS dB", "MHz", "SIGNAL dBm", "LAST RATE", "RATE Mbit/s", "FRAMES", "RETRIES", "FAILED"]] + board.links.flatMap { link in
                let row = [link.from, link.to, decimal(link.loss) + (link.isSaved || board.scenario != nil ? "" : "*")]
                guard !link.traffic.isEmpty else { return [row + Array(repeating: "-", count: 7)] }
                return link.traffic.map { t in
                    let s = t.statistics
                    return row + ["\(t.frequency)", decimal(link.signal(at: t.frequency)), s.rate ?? "-", s.mbps.map(decimal) ?? "-", "\(s.frames)", "\(t.retries)", "\(s.failed)"]
                }
            })
            out += "The loss is the one at 2.4 GHz. At 5 GHz a signal arrives about 7 dB weaker.\n"
            out += "The rate is what the radio sends at; an application gets less.\n"
        }
        if !board.isSaved, board.scenario == nil { out += "* not saved: it goes back when the network's helper ends (\"save\" keeps it)\n" }
        return out
    }

    static func text(_ record: ScenarioRecord, number: Int, of count: Int) -> String {
        let rows = record.events.map { event in
            switch event {
            case .connection(let c):
                [String(format: "%.1f", c.time), record.name(of: c.station), c.isConnected ? (c.time == 0 ? "was connected" : "connected") : "disconnected",
                 record.name(of: c.accessPoint), "\(c.frequency)", decimal(c.signal), "-"]
            case .handover(let h):
                [String(format: "%.1f", h.time), record.name(of: h.station), h.isUp ? "handover up" : "handover down",
                 record.name(of: h.to.nic), "\(h.to.frequency)", "-", h.gap.map { "\(Int(($0 * 1000).rounded()))" } ?? "not measured"]
            }
        }
        let end = record.end.map { "\($0.wasStopped ? "stopped" : "completed") after \(decimal($0.time)) s" } ?? "no end recorded: it still runs, or its helper was cut off"
        return "run \(number) of \(count), started \(record.start.date.formatted(.iso8601)), \(end)\n\n"
            + (rows.isEmpty ? "No station got or lost a connection.\n" : table([["SECONDS", "VM", "EVENT", "ACCESS POINT", "MHz", "SIGNAL dBm", "GAP ms"]] + rows))
            + (record.end.map { $0.omitted > 0 ? "\($0.omitted) more events were not recorded.\n" : "" } ?? "")
            + "A station that hears nothing any more is noticed only when it tries to connect again.\n"
            + (record.events.contains { if case .handover = $0 { true } else { false } }
                ? "The gap is the time without data around a move to another access point. It includes the time in which there was nothing to send.\n" : "")
    }

    private static func cells(_ c: WirelessBoard.Channel) -> [String] { ["\(c.frequency)", c.profile?.standard ?? "unknown", c.profile.map { "\($0.width)" } ?? "-"] }

    static func decimal(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
    }

    static func table(_ rows: [[String]]) -> String {
        let widths = rows[0].indices.map { column in rows.map { $0[column].count }.max()! }
        return rows.map { row in
            var line = zip(row, widths).map { $0 + String(repeating: " ", count: $1 - $0.count) }.joined(separator: "  ")
            while line.last == " " { line.removeLast() }
            return line + "\n"
        }.joined()
    }
}
