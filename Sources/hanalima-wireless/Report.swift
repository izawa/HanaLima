import Foundation
import WirelessKit

/// The state of a network as text.
enum Report {
    static func text(_ name: String, _ id: UUID, _ board: WirelessBoard) -> String {
        var out = "\(name)  \(id.uuidString.lowercased())\ndefault loss \(decimal(board.defaultLoss)) dB\n\n"
        out += table([["VM", "STATE", "ADDRESS"]] + board.vms.map { vm in
            let state = switch vm.state {
            case .connected: "connected"
            case .noRadio: "no radio"
            case .unknown: "unknown"
            case .notRunning(let status): status.rawValue.lowercased()
            }
            return [vm.name, state, vm.address ?? "-"]
        })
        if board.vms.contains(where: { $0.state == .noRadio }) {
            out += "no radio: the VM runs without one. Its driver may be older than this command; start it with the driver in the same app.\n"
        }
        if !board.links.isEmpty {
            out += "\n" + table([["FROM", "TO", "LOSS dB", "SIGNAL dBm", "LAST RATE", "RATE Mbit/s", "FRAMES", "RETRIES", "FAILED"]] + board.links.map { link in
                let row = [link.from, link.to, decimal(link.loss) + (link.isSaved ? "" : "*"), decimal(link.signal)]
                guard let s = link.statistics else { return row + Array(repeating: "-", count: 5) }
                return row + [s.rate ?? "-", s.mbps.map(decimal) ?? "-", "\(s.frames)", "\(link.retries)", "\(s.failed)"]
            })
            out += "The rate is what the radio sends at; an application gets less.\n"
        }
        if !board.isSaved { out += "* not saved: it goes back when the network's helper ends (\"save\" keeps it)\n" }
        return out
    }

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
