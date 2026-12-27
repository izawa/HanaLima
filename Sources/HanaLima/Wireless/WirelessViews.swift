import NetworkKit
import SwiftUI
import WirelessKit

/// The stations of one access point in one band: the network as the access point sees it.
struct WirelessClientsSection: View {
    let accessPoint: WirelessBoard.AccessPoint
    let clients: [WirelessBoard.Client]

    var body: some View {
        Section {
            if clients.isEmpty { Text("つながっている端末はありません").foregroundStyle(.secondary) }
            ForEach(clients) { client in
                LabeledContent {
                    if let profile = client.channel.profile { Text(verbatim: WirelessText.profile(profile)) } else { Text("規格は不明") }
                } label: {
                    Text(verbatim: client.name ?? client.address)
                }
                .help(client.address)
            }
            if clients.contains(where: { $0.channel.profile == nil }) {
                Text("ヘルパーが動き始める前からつながっている端末の規格は、つなぎ直すまで分かりません。").font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            HStack {
                Label { Text(verbatim: accessPoint.name ?? accessPoint.address) } icon: { Image(systemName: "wifi.router") }
                Spacer()
                Text(verbatim: WirelessText.channel(accessPoint.channel)).foregroundStyle(.secondary)
            }
            .help(accessPoint.address)
        }
    }
}

/// Of a VM that isn't connected to an access point on the air.
struct WirelessState: View {
    let vm: WirelessBoard.VM
    /// Of the whole network.
    let clients: [WirelessBoard.Client]

    var body: some View {
        let own = clients.filter { $0.nic == vm.nic }
        switch vm.state {
        case .noRadio: Text("無線の NIC が動いていません").foregroundStyle(.orange)
        case .unknown: Text(verbatim: "—")
        case .notRunning(let status): Text(status.label)
        // Its access point's VM is paused, perhaps. It doesn't know yet.
        case .connected where own.contains { $0.state == .connected }: Text("接続先のアクセスポイントの電波が止まっています").foregroundStyle(.orange)
        case .connected where own.contains { $0.state == .joining }: Text("アクセスポイントへの接続を試しています").foregroundStyle(.secondary)
        case .connected: Text("アクセスポイントに未接続").foregroundStyle(own.isEmpty ? Color.secondary : .orange)
        }
    }
}

/// In the Overview tab: the network as this VM sees it, but the stations when it is an access point.
/// The helper works all of it out; the guest isn't asked.
struct WirelessReceptionSection: View {
    @Environment(AppModel.self) private var model
    let name: String
    let network: WirelessNetwork
    let nic: UUID
    @State private var monitor = WirelessMonitor()

    var body: some View {
        let board = try? WirelessBoard(network, Radios(of: network.id, among: model.instances), now: monitor.response)
        let own = board?.accessPoints.filter { $0.nic == nic } ?? []
        Group {
            ForEach(own) { WirelessClientsSection(accessPoint: $0, clients: board?.clients(of: $0) ?? []) }
            if own.isEmpty {
                Section("無線 LAN: \(network.name)") {
                    if let board, let vm = board.vms.first(where: { $0.name == name }) { station(vm, board) } else { Text(verbatim: "—").foregroundStyle(.secondary) }
                }
            }
        }
        .task(id: network.id) {
            if let tool = AppModel.wirelessTool { await monitor.run(network.id, tool) }
        }
    }

    @ViewBuilder private func station(_ vm: WirelessBoard.VM, _ board: WirelessBoard) -> some View {
        let connected = board.accessPoints.flatMap(board.clients(of:)).filter { $0.nic == nic }
        let receptions = vm.state == .connected ? board.receptions(of: nic) : []
        ForEach(connected) { client in
            let reception = receptions.first { $0.accessPoint.address == client.accessPoint }
            row(name: reception?.accessPoint.name ?? board.accessPoints.first { $0.address == client.accessPoint }?.name ?? client.accessPoint,
                channel: client.channel, signal: reception?.signal, isConnected: true)
        }
        // Also when one of two connections has lost its access point.
        if connected.isEmpty || connected.count < board.clients.count(where: { $0.nic == nic && $0.state == .connected }) { WirelessState(vm: vm, clients: board.clients) }
        let others = receptions.filter { other in !connected.contains { $0.accessPoint == other.accessPoint.address } }
        if !others.isEmpty {
            Text("ほかに届いている電波").font(.caption).foregroundStyle(.secondary)
            ForEach(others) { row(name: $0.accessPoint.name ?? $0.accessPoint.address, channel: $0.accessPoint.channel, signal: $0.signal, isConnected: false) }
        }
    }

    private func row(name: String, channel: WirelessBoard.Channel, signal: Double?, isConnected: Bool) -> some View {
        LabeledContent {
            VStack(alignment: .trailing) {
                Text(verbatim: WirelessText.channel(channel))
                if let signal { Text("受信 \(WirelessText.decimal(signal)) dBm").font(.caption) }
            }
        } label: {
            Text(verbatim: name)
            if isConnected { Text("接続中") }
        }
    }
}
