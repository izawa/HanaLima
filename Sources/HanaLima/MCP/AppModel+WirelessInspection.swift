import AgentKit
import Foundation
import LimaKit
import NetworkKit
import WirelessKit

extension AppModel {
    /// Topic `wireless`: the definitions as they are on disk, which `hanalima-wireless` changes too,
    /// and for the networks in `ids` the answer of the helper, which launchd starts if need be.
    func wirelessInspection(_ asked: InspectTool.Arguments) async throws -> String {
        let part = try asked.wirelessPart
        return await Self.wirelessInspection(asked, part, vms: instances, owned: agentHost.agentState.ownedWireless)
    }

    @concurrent private nonisolated static func wirelessInspection(_ asked: InspectTool.Arguments, _ part: WirelessInspection.Part, vms: [LimaInstance], owned: Set<UUID>) async -> String {
        guard let (networks, unreadable) = try? WirelessNetwork.all() else { return "# wireless\nerror\tthe networks can't be read" }
        func page(_ rows: [String]) -> [String] { InspectTool.page(rows, limit: asked.limit, offset: asked.offset) { $0 } }
        guard !asked.ids.isEmpty else {
            let rows = networks.map { WirelessInspection($0, Radios(of: $0.id, among: vms)).row(isMCPs: owned.contains($0.id)) }
            return (["# wireless \(networks.count)", WirelessInspection.header] + page(rows)
                + unreadable.map { "unreadable\t\($0.uuidString.lowercased())" }).joined(separator: "\n")
        }
        return asked.ids.map { reference in
            do {
                let network = try WirelessInspection.find(reference, among: networks)
                return WirelessInspection(network, Radios(of: network.id, among: vms), now: try? WirelessControl.send(.init(), to: network.id, timeout: 3),
                                          records: part.needsRecords ? ScenarioRecord.all(of: network.id) : [])
                    .details(part, page: page, newest: asked.limit)
            } catch WirelessRefusal.ambiguousName {
                return "# wireless \(reference)\nerror\tseveral networks have this name; use an ID"
            } catch {
                return "# wireless \(reference)\nerror\tnot found"
            }
        }.joined(separator: "\n")
    }
}
