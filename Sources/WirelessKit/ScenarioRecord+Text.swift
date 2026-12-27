import Foundation
import NetworkKit

extension ScenarioRecord {
    /// The VM that had the NIC when the scenario started, or else the NIC.
    public func name(of nic: UUID) -> String { start.names[nic.uuidString] ?? nic.uuidString.lowercased() }

    /// For a spreadsheet. Names of VMs and addresses need no quoting.
    public var csv: String {
        "seconds,vm,address,event,access_point,access_point_address,mhz,signal_dbm,from_access_point,from_access_point_address,from_mhz,gap_ms\n" + events.map {
            switch $0 {
            case .connection(let c):
                "\(c.time),\(name(of: c.station)),\(c.stationAddress),\(c.isConnected ? "connected" : "disconnected"),"
                    + "\(name(of: c.accessPoint)),\(c.accessPointAddress),\(c.frequency),\(c.signal),,,,\n"
            case .handover(let h):
                "\(h.time),\(name(of: h.station)),\(h.stationAddress),handover \(h.isUp ? "up" : "down"),"
                    + "\(name(of: h.to.nic)),\(h.to.address),\(h.to.frequency),,\(name(of: h.from.nic)),\(h.from.address),\(h.from.frequency),\(h.gap.map { "\(Int(($0 * 1000).rounded()))" } ?? "not measured")\n"
            }
        }.joined() + (end.map { end in
            (end.omitted > 0 ? "\(end.time),,,\(end.omitted) more events not recorded,,,,,,,,\n" : "") + "\(end.time),,,\(end.wasStopped ? "stopped" : "completed"),,,,,,,,\n"
        } ?? "")
    }
}
