import Foundation
import LimaKit
import MCPKit
import NetworkKit
import WirelessKit

/// What a VM made through MCP reaches now that MCP didn't give it (docs/14 §6.1). MCP operates
/// the VMs it made without asking, because all they reach is what their declaration said; one the
/// person has since given a shared folder or another network reaches what is theirs.
public enum AgentReach {
    public enum Gain: Equatable, Hashable, Sendable {
        case share(String, writable: Bool)
        /// The config can't be read.
        case unreadable
        case network(String)
        case nic0
        case wireless
    }

    /// `made`: as declared, nil in ledgers written before that was kept; then a NIC on any
    /// guest-only network passes (MCP makes no other), and NIC 0 too.
    public static func gains(of inst: LimaInstance, made: AgentState.Reach?, networks: [VirtualNetwork],
                             ownsWireless: (UUID) -> Bool) -> [Gain] {
        var gains: [Gain] = shares(inst)
        for nic in inst.networks ?? [] {
            let network = networks.first { $0.socketPath == nic.socket }
            if let network, network.isGuestOnly, made?.networks.contains(network.name) != false { continue }
            gains.append(.network(network?.name ?? nic.kindDescription))
        }
        if made?.usernet == false, inst.usesUsernet { gains.append(.nic0) }
        if let option = inst.wirelessOption, RadioSetting(option).map({ ownsWireless($0.network) }) != true { gains.append(.wireless) }
        return gains
    }

    private static func shares(_ inst: LimaInstance) -> [Gain] {
        guard !inst.hasNoShares else { return [] }
        guard let mounts = inst.config?["mounts"]?.arrayValue else { return [.unreadable] }
        return mounts.map { .share($0["location"]?.stringValue ?? "?", writable: $0["writable"]?.boolValue == true) }
    }
}
