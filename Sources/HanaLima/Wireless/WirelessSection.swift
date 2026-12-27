import LimaKit
import NetworkKit
import SwiftUI
import WirelessKit

/// The Settings section for a VM's simulated Wi-Fi NIC (docs/35). Like the board, it changes the
/// saved configuration at once, so never on top of a draft.
struct WirelessSection: View {
    @Environment(AppModel.self) private var model
    let instance: LimaInstance
    let isDirty: Bool

    var body: some View {
        let blocker = isDirty ? String(localized: "設定を保存するか、元に戻してから変更してください。") : model.radioChangeBlocker(instance.name)
        let isAttached = instance.wirelessOption != nil, current = model.wirelessNetwork(of: instance)
        Section("無線 LAN（模擬）") {
            LabeledContent("接続先") {
                Menu {
                    Button("なし") { choose(nil) }.disabled(!isAttached)
                    Divider()
                    ForEach(model.wirelessNetworks) { network in
                        Button { choose(network.id) } label: { Text(verbatim: network.name) }.disabled(network.id == current?.id)
                    }
                } label: {
                    if let current { Text(verbatim: current.name) } else if isAttached { Text("定義のない無線 LAN") } else { Text("なし") }
                }
                .fixedSize()
                .disabled(blocker != nil)
            }
            if let current { WirelessWindowButton(id: current.id) }
            Group {
                if isAttached {
                    Text("ゲストには、無線の NIC（wlan0）として見えます。アクセスポイントと端末の設定は、下の「プロビジョニング」の例から追加できます（Ubuntu 26.04）。")
                } else if model.wirelessNetworks.isEmpty {
                    Text("サイドバーの「ネットワーク」で無線 LAN を作ると、ここで選べます。")
                }
                if let blocker { Text(blocker) }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func choose(_ network: UUID?) {
        Task { await model.setRadio(of: instance.name, to: network) }  // The tab's banner shows a failure.
    }
}

struct WirelessWindowButton: View {
    @Environment(\.openWindow) private var openWindow
    let id: UUID

    var body: some View {
        Button("電波を調整…") { openWindow(id: WirelessWindow.id, value: id) }
    }
}
