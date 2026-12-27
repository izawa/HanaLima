import LimaKit
import NetworkKit
import SwiftUI
import WirelessKit

/// The simulated Wi-Fi networks in the list of networks.
struct WirelessListSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var naming: Naming?
    @State private var name = ""
    @State private var deleting: Target?

    private enum Naming { case new, rename(WirelessNetwork) }
    private struct Target { let id: UUID; let name: String }

    var body: some View {
        Section {
            ForEach(model.wirelessNetworks) { row($0) }
            ForEach(model.unreadableWireless, id: \.self) { id in
                HStack {
                    Label("定義を読み取れません（\(id.uuidString)）", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    Spacer()
                    Button("削除…", role: .destructive) { deleting = Target(id: id, name: id.uuidString) }
                }
            }
            Button("無線 LAN を作成…", systemImage: "plus") { ask(.new, name: "") }
                .buttonStyle(.borderless)
        } header: {
            Text("無線 LAN（模擬）")
        } footer: {
            Text("仮想マシンに模擬の無線の NIC を付け、電波の弱さを変えて試せます。Mac や実物の無線 LAN にはつながりません。HanaLima のドライバーの Linux の仮想マシンで、「設定 → 無線 LAN」から接続します。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .alert(isNew ? "無線 LAN を作成" : "無線 LAN の名前を変更", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } }), presenting: naming) { naming in
            TextField("名前", text: $name)
            Button("キャンセル", role: .cancel) {}
            Button(isNew ? "作成" : "変更") { save(naming) }
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
        } message: { _ in
            Text("HanaLima の中で見分けるための名前です。SSID は、アクセスポイントにする仮想マシンの中で決めます。")
        }
        .confirmationDialog("無線 LAN「\(deleting?.name ?? "")」を削除しますか？",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { target in
            Button("削除", role: .destructive) { Task { await model.deleteWirelessNetwork(target.id, name: target.name) } }
        } message: { _ in
            Text("保存した減衰の値と、シナリオの記録も削除されます。この操作は取り消せません。")
        }
        #if DEBUG
        .task {
            guard let name = DebugSnapshot.env["HANALIMA_SNAPSHOT_WIRELESS"] else { return }
            while !Task.isCancelled {
                if let network = model.wirelessNetworks.first(where: { $0.name == name }) { return openWindow(id: WirelessWindow.id, value: network.id) }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        #endif
    }

    private var isNew: Bool { if case .rename = naming { false } else { true } }

    private func row(_ network: WirelessNetwork) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "wifi").frame(width: 20).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 3) {
                Text(network.name).fontWeight(.medium)
                ForEach(Radios(of: network.id, among: model.instances).radios, id: \.vm.name) { radio in
                    HStack(spacing: 6) {
                        StatusDot(color: radio.vm.status.color)
                        Text(radio.vm.name)
                        if radio.nic == network.accessPoint { Text("アクセスポイント") }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            HStack(spacing: 10) {
                WirelessWindowButton(id: network.id)
                Menu("その他の操作", systemImage: "ellipsis.circle") { menu(for: network) }
                    .labelStyle(.iconOnly)
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("その他の操作")
            }
        }
        .padding(.vertical, 4)
        .contextMenu { menu(for: network) }
    }

    @ViewBuilder private func menu(for network: WirelessNetwork) -> some View {
        Button("電波を調整…") { openWindow(id: WirelessWindow.id, value: network.id) }
        Button("名前を変更…") { ask(.rename(network), name: network.name) }
        Button("ログを表示") { NSWorkspace.shared.open(WirelessNetwork.log(of: network.id)) }
        Divider()
        Button("削除…", role: .destructive) { deleting = Target(id: network.id, name: network.name) }
    }

    private func ask(_ naming: Naming, name: String) {
        self.name = name
        self.naming = naming
    }

    private func save(_ naming: Naming) {
        let name = name.trimmingCharacters(in: .whitespaces)
        Task {
            switch naming {
            case .new: await model.changeWirelessNetworks(String(localized: "無線 LAN を作成できませんでした")) { try await $0.create(name) }
            case .rename(let network):
                await model.changeWirelessNetworks(String(localized: "無線 LAN の名前を変更できませんでした")) { try await $0.rename(network.id, to: name) }
            }
        }
    }
}
