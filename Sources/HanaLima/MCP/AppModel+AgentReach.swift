import AgentKit
import Foundation
import LimaKit

extension AppModel {
    /// What a VM MCP made has gained since (`AgentReach`); nil: MCP didn't make it.
    /// MCP operates it without asking only while this is empty.
    func agentGains(of inst: LimaInstance, id: UUID) -> [AgentReach.Gain]? {
        let state = agentHost.agentState
        guard let made = state.ownedVMs[id] else { return nil }
        return AgentReach.gains(of: inst, made: made.reach, networks: virtualNetworks, ownsWireless: state.ownsWireless)
    }

    static func text(_ gain: AgentReach.Gain) -> String {
        switch gain {
        case .share(let path, true): String(localized: "Mac のフォルダを共有しています（\(path)、書き込み可）")
        case .share(let path, false): String(localized: "Mac のフォルダを共有しています（\(path)、読み取り専用）")
        case .unreadable: String(localized: "設定を読めないので、確かめられません")
        case .network(let name): String(localized: "AI が付けていない NIC があります（\(name)）")
        case .nic0: String(localized: "AI が外した NIC 0 が付いています")
        case .wireless: String(localized: "AI が作っていない無線 LAN につながっています")
        }
    }
}
