import LimaKit
import NetworkKit
import SwiftUI
import WirelessKit

/// The losses of a simulated Wi-Fi network, to change while watching the VMs' consoles.
struct WirelessWindow: View {
    static let id = "wireless"

    @Environment(AppModel.self) private var model
    let id: UUID
    @State private var monitor = WirelessMonitor()
    @State private var isSaving = false
    @State private var showsDetails = false

    var body: some View {
        Group {
            if let network = model.wirelessNetworks.first(where: { $0.id == id }),
               let board = try? WirelessBoard(network, Radios(of: id, among: model.instances), now: monitor.response, asked: monitor.asked) {
                content(network, board)
                    .navigationTitle(network.name)
            } else {
                ContentUnavailableView("この無線 LAN は、もうありません。", systemImage: "wifi.slash")
            }
        }
        .frame(minWidth: 520, minHeight: 360)
        #if DEBUG
        .task {
            guard let dB = DebugSnapshot.env["HANALIMA_SNAPSHOT_WIRELESS_LOSS"].flatMap(Double.init) else { return }
            showsDetails = true
            while monitor.response == nil, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
            // As a drag of every slider does.
            guard let network = model.wirelessNetworks.first(where: { $0.id == id }),
                  let board = try? WirelessBoard(network, Radios(of: id, among: model.instances), now: monitor.response) else { return }
            for step in 0..<40 {
                for station in board.stations(of: network.accessPoint) { monitor.set([station.up.direction, station.down.direction], dB: dB - 39 + Double(step)) }
                try? await Task.sleep(for: .milliseconds(20))
            }
            _ = await monitor.settle()
        }
        #endif
        .task {
            if let tool = AppModel.wirelessTool { await monitor.run(id, tool) }
        }
    }

    private func content(_ network: WirelessNetwork, _ board: WirelessBoard) -> some View {
        Form {
            if let failure = monitor.failure {
                Label("ヘルパーから応答がありません: \(failure)", systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            }
            Section("仮想マシン") {
                if board.vms.isEmpty {
                    Text("つないだ仮想マシンはありません。仮想マシンの「設定 → 無線 LAN」で接続します。").foregroundStyle(.secondary)
                }
                ForEach(board.vms) { vm in
                    LabeledContent {
                        VStack(alignment: .trailing) {
                            if vm.roles.isEmpty { state(vm.state) }
                            ForEach(vm.roles.indices, id: \.self) { role(vm.roles[$0]) }
                            if let address = vm.address { Text(verbatim: address).font(.caption.monospaced()) }
                        }
                    } label: { Text(verbatim: vm.name) }
                }
                if board.vms.contains(where: { $0.state == .noRadio }) {
                    note("起動してから無線の NIC が動くまで数秒かかります。つながらないままなら、この HanaLima から起動し直してください。")
                }
                if board.vms.contains(where: { $0.roles.contains { if case .connected(_, let channel) = $0 { channel.profile == nil } else { false } } }) {
                    note("ヘルパーが動き始める前からつながっている端末の規格は、つなぎ直すまで分かりません。")
                }
                if !board.copies.isEmpty {
                    warning("無線の NIC が同じ仮想マシンがあります: \(board.copies.joined(separator: ", "))。片方を無線 LAN から外して、つなぎ直してください。")
                }
            }
            if !board.links.isEmpty {
                stations(network, board)
                details(board)
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom) { footer(board) }
    }

    @ViewBuilder private func state(_ state: WirelessBoard.VM.State) -> some View {
        switch state {
        case .connected: Text("電波が使えます")
        case .noRadio: Text("無線の NIC が動いていません").foregroundStyle(.orange)
        case .unknown: Text(verbatim: "—")
        case .notRunning(let status): Text(status.label)
        }
    }

    @ViewBuilder private func role(_ role: WirelessBoard.Role) -> some View {
        switch role {
        case .accessPoint(let channel): Text("アクセスポイント（\(WirelessText.channel(channel))）")
        case .connected(let ap?, let channel): Text("\(ap) に接続中（\(WirelessText.channel(channel))）")
        case .connected(nil, let channel): Text("接続中（\(WirelessText.channel(channel))）")
        case .joining(let ap?): Text("\(ap) への接続を試しています").foregroundStyle(.secondary)
        case .joining(nil): Text("接続を試しています").foregroundStyle(.secondary)
        case .disconnected: Text("アクセスポイントに未接続").foregroundStyle(.orange)
        }
    }

    // MARK: - The sliders

    @ViewBuilder private func stations(_ network: WirelessNetwork, _ board: WirelessBoard) -> some View {
        let stations = board.stations(of: network.accessPoint)
        Section("アクセスポイントとの電波") {
            Picker("アクセスポイントの仮想マシン", selection: Binding(get: { stations.isEmpty ? nil : network.accessPoint }, set: { choose($0) })) {
                Text("選んでください").tag(UUID?.none)
                ForEach(board.vms) { Text(verbatim: $0.name).tag(Optional($0.nic)) }
            }
            if stations.isEmpty {
                note("アクセスポイントにした仮想マシンを選ぶと、端末ごとに電波の弱さを変えられます。ゲストの設定は変わりません。")
            }
            ForEach(stations) { StationRow(station: $0, set: monitor.set) }
        }
    }

    private func choose(_ nic: UUID?) {
        Task { await model.changeWirelessNetworks(String(localized: "アクセスポイントを保存できませんでした")) { [id] in try await $0.setAccessPoint(nic, of: id) } }
    }

    // MARK: - Every direction

    private func details(_ board: WirelessBoard) -> some View {
        Section {
            DisclosureGroup("向きごとの値", isExpanded: $showsDetails) {
                Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 6) {
                    GridRow {
                        Text("送信 → 受信").gridColumnAlignment(.leading)
                        Text("減衰（dB）")
                        Text("受信の強さ")
                        Text("周波数")
                        Text("最後の送信速度")
                        Text("フレーム")
                        Text("再送")
                        Text("失敗")
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    ForEach(board.links) { link in
                        GridRow {
                            Text(verbatim: "\(link.from) → \(link.to)").lineLimit(1).truncationMode(.middle)
                            LossField(link: link) { monitor.set([link.direction], dB: $0) }
                            Text(verbatim: "\(WirelessText.decimal(link.signal)) dBm")
                            traffic(link.traffic.first)
                        }
                        .font(.caption.monospacedDigit())
                        ForEach(link.traffic.dropFirst()) { more in
                            GridRow {
                                Color.clear.frame(width: 0, height: 0).gridCellColumns(3)
                                traffic(more)
                            }
                            .font(.caption.monospacedDigit())
                        }
                    }
                }
                note("端末どうしの電波も、ここで変えます。送信速度は電波の速度で、アプリの通信はこれより遅くなります。フレームなどの数は、ヘルパーが動き始めてからの合計です。")
            }
        }
    }

    @ViewBuilder private func traffic(_ traffic: WirelessBoard.Traffic?) -> some View {
        let rate = traffic?.statistics.rate
        Text(verbatim: traffic.map { "\($0.frequency) MHz" } ?? "—")
        Text(verbatim: rate ?? "—").lineLimit(1).truncationMode(.middle).help(rate ?? "")
        Text(verbatim: "\(traffic?.statistics.frames ?? 0)")
        Text(verbatim: "\(traffic?.retries ?? 0)")
        Text(verbatim: "\(traffic?.statistics.failed ?? 0)")
    }

    // MARK: - Saving

    private func footer(_ board: WirelessBoard) -> some View {
        HStack {
            Group {
                if board.isSaved {
                    Text("次に動かすときも、この値で始まります。")
                } else {
                    Text("保存していない変更があります。つないだ仮想マシンをすべて止めて約 10 分たつと、保存した値に戻ります。")
                }
            }
            .font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("値を保存") { save() }
                .disabled(board.isSaved || isSaving || monitor.failure != nil)
        }
        .padding(12)
        .background(.bar)
    }

    private func save() {
        guard let client = model.client else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            // The reason is at the top of the window.
            guard await monitor.settle() else { return }
            await model.changeWirelessNetworks(String(localized: "値を保存できませんでした")) { [id] in try await $0.saveLosses(of: id) { try await client.list() } }
        }
    }

    private func note(_ text: LocalizedStringKey) -> some View { Text(text).font(.caption).foregroundStyle(.secondary) }
    private func warning(_ text: LocalizedStringKey) -> some View {
        Label(text, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
    }
}

enum WirelessText {
    static func decimal(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...1)).grouping(.never)) }

    static func band(_ frequency: UInt32) -> String {
        switch WiFiBand(frequency: frequency) { case .ghz2: "2.4 GHz"; case .ghz5: "5 GHz"; case .ghz6: "6 GHz"; case nil: "\(frequency) MHz" }
    }

    /// As in "5 GHz・802.11ax・80 MHz".
    static func channel(_ channel: WirelessBoard.Channel) -> String {
        let band = band(channel.frequency)
        guard let profile = channel.profile else { return String(localized: "\(band)・規格は不明") }
        return String(localized: "\(band)・\(profile.standard)・\(profile.width) MHz 幅")
    }
}

/// Both ways between a station and the access point.
private struct StationRow: View {
    /// Below this nothing changes any more, and above it nothing arrives.
    private static let range = 30.0...130.0
    let station: WirelessBoard.Station
    let set: ([LossTable.Direction], Double) -> Void

    var body: some View {
        let up = station.up, down = station.down
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(verbatim: station.name)
                Spacer()
                if up.loss == down.loss {
                    Text("減衰 \(WirelessText.decimal(up.loss)) dB（受信 \(WirelessText.decimal(up.signal)) dBm）").monospacedDigit()
                } else {
                    Text("減衰 上り \(WirelessText.decimal(up.loss)) dB・下り \(WirelessText.decimal(down.loss)) dB").monospacedDigit()
                }
            }
            Slider(value: Binding(get: { min(max(up.loss, Self.range.lowerBound), Self.range.upperBound) },
                                  set: { set([up.direction, down.direction], $0.rounded()) }), in: Self.range) {
                Text(verbatim: station.name)
            } minimumValueLabel: { Text("近い") } maximumValueLabel: { Text("遠い") }
                .labelsHidden()
            ForEach(Set((up.traffic + down.traffic).map(\.frequency)).sorted(), id: \.self) { frequency in
                Text("最後の送信速度（\(WirelessText.band(frequency))）: 上り \(rate(up, frequency))・下り \(rate(down, frequency))").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func rate(_ link: WirelessBoard.Link, _ frequency: UInt32) -> String {
        link.traffic.first { $0.frequency == frequency }?.statistics.mbps.map { "\(WirelessText.decimal($0)) Mbit/s" } ?? "—"
    }
}

/// Sends the number on Return or when the field is left, not while it is typed.
private struct LossField: View {
    let link: WirelessBoard.Link
    let set: (Double) -> Void
    @State private var text = ""
    /// What the field said before anyone typed in it.
    @State private var shown = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField("減衰（dB）", text: $text)
            .labelsHidden()
            .multilineTextAlignment(.trailing)
            .textFieldStyle(.roundedBorder)
            .frame(width: 60)
            .focused($isFocused)
            .onSubmit(commit)
            .onChange(of: isFocused) { if !isFocused { commit() } }
            .onChange(of: link.loss, initial: true) { if text == shown { show() } }
    }

    private func commit() {
        if text != shown, let value = try? Double(text, format: .number), LossTable.range.contains(value) {
            set(value)
            shown = text
        } else {
            show()
        }
    }

    private func show() {
        shown = WirelessText.decimal(link.loss)
        text = shown
    }
}
