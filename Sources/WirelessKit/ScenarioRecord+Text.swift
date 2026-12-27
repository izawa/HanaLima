import Foundation
import NetworkKit

extension ScenarioRecord {
    /// The VM that had the NIC when the scenario started, or else the NIC.
    public func name(of nic: UUID) -> String { start.names[nic.uuidString] ?? nic.uuidString.lowercased() }

    /// For a spreadsheet. Names of VMs and addresses need no quoting.
    public var csv: String {
        "seconds,vm,address,event,access_point,access_point_address,mhz,signal_dbm\n" + connections.map {
            "\($0.time),\(name(of: $0.station)),\($0.stationAddress),\($0.isConnected ? "connected" : "disconnected"),"
                + "\(name(of: $0.accessPoint)),\($0.accessPointAddress),\($0.frequency),\($0.signal)\n"
        }.joined() + (end.map { end in
            (end.omitted > 0 ? "\(end.time),,,\(end.omitted) more changes not recorded,,,,\n" : "") + "\(end.time),,,\(end.wasStopped ? "stopped" : "completed"),,,,\n"
        } ?? "")
    }
}
