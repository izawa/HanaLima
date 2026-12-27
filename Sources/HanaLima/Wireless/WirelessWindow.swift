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
    @State private var showsScenario = false
    /// While a scenario is being started or stopped.
    @State private var isSwitching = false
    /// Here, because the main window may be closed.
    @State private var alert: AppModel.AlertMessage?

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
        .alert(item: $alert) { Alert(title: Text($0.title), message: Text($0.message)) }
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
        #if DEBUG
        .task {
            guard let path = DebugSnapshot.env["HANALIMA_SNAPSHOT_WIRELESS_SCENARIO"] else { return }
            showsScenario = true
            guard let yaml = try? String(contentsOfFile: path, encoding: .utf8) else { return }
            model.wirelessScenarioDrafts[id] = yaml
            guard DebugSnapshot.env["HANALIMA_SNAPSHOT_WIRELESS_RUN"] == "1" else { return }
            while monitor.response == nil, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
            startScenario(yaml)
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
            if board.vms.isEmpty {
                Text("つないだ仮想マシンはありません。仮想マシンの「設定 → 無線 LAN」で接続します。").foregroundStyle(.secondary)
            }
            if let scenario = board.scenario {
                WirelessScenarioStatus(scenario: scenario, isStopping: isSwitching) { stopScenario(scenario.id) }
            }
            ForEach(board.accessPoints) { WirelessClientsSection(accessPoint: $0, clients: board.clients(of: $0)) }
            idle(board)
            if !board.links.isEmpty {
                stations(network, board)
                scenario(network, board)
                details(board)
            }
            WirelessRecordSection(id: id, running: board.scenario?.id)
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom) { footer(board) }
    }

    /// Without a trace of whom the others could see: that is in each VM's Overview tab.
    @ViewBuilder private func idle(_ board: WirelessBoard) -> some View {
        let idle = board.idle
        if !idle.isEmpty {
            Section(board.accessPoints.isEmpty ? "仮想マシン" : "つながっていない仮想マシン") {
                ForEach(idle) { vm in
                    LabeledContent { WirelessState(vm: vm, clients: board.clients) } label: { Text(verbatim: vm.name) }
                }
                if idle.contains(where: { $0.state == .noRadio }) {
                    note("起動してから無線の NIC が動くまで数秒かかります。つながらないままなら、この HanaLima から起動し直してください。")
                }
                if !board.copies.isEmpty {
                    warning("無線の NIC が同じ仮想マシンがあります: \(board.copies.joined(separator: ", "))。片方を無線 LAN から外して、つなぎ直してください。")
                }
            }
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
            ForEach(stations) { StationRow(station: $0, frequencies: board.accessPoints.filter { $0.nic == network.accessPoint }.map(\.channel.frequency), set: monitor.set).disabled(isLocked(board)) }
            note("減衰は 2.4 GHz での値です。5 GHz の電波は、同じ減衰でも約 7 dB 弱く届きます。")
        }
    }

    private func choose(_ nic: UUID?) {
        Task { alert = await model.wirelessFailure(String(localized: "アクセスポイントを保存できませんでした")) { [id] in try await $0.setAccessPoint(nic, of: id) } }
    }

    // MARK: - Over time

    /// Only the scenario changes the losses now, or may do so.
    private func isLocked(_ board: WirelessBoard) -> Bool { monitor.response == nil || board.scenario != nil || isSwitching }

    private func scenario(_ network: WirelessNetwork, _ board: WirelessBoard) -> some View {
        Section {
            DisclosureGroup("時間とともに変える（シナリオ）", isExpanded: $showsScenario) {
                WirelessScenarioSection(id: id, radios: Radios(of: id, among: model.instances), example: example(network, board),
                                        isBlocked: isLocked(board) || isSaving || monitor.failure != nil, start: startScenario, monitor: monitor)
            }
        }
    }

    /// For the VMs there are, to change and try.
    private func example(_ network: WirelessNetwork, _ board: WirelessBoard) -> String {
        let link = board.stations(of: network.accessPoint ?? board.accessPoints.first?.nic).first?.down ?? board.links[0]
        // From one access point to another, and back.
        if let other = board.accessPoints.lazy.compactMap({ ap in board.links.first { $0.direction.from == ap.nic && ap.nic != link.direction.from && $0.direction.to == link.direction.to } }).first?.from,
           board.accessPoints.contains(where: { $0.nic == link.direction.from }) {
            return """
                tracks:
                  - between: [\(link.from), \(link.to)]
                    loss: [[0, 50], [10, 98], [60, 98], [70, 50], [120, 50]]
                  - between: [\(other), \(link.to)]
                    loss: [[0, 98], [10, 50], [60, 50], [70, 98], [120, 98]]

                """
        }
        return """
            tracks:
              - between: [\(link.from), \(link.to)]
                loss:
                  - [0, 50]
                  - [30, 110]
                  - [40, 110]
                  - [60, 50]

            """
    }

    private func startScenario(_ yaml: String) {
        guard let client = model.client else { return }
        isSwitching = true
        Task {
            defer { isSwitching = false }
            // The reason is at the top of the window.
            guard await monitor.settle() else { return }
            alert = await model.wirelessFailure(String(localized: "シナリオを開始できませんでした")) { [id] in
                let radios = Radios(of: id, among: try await client.list())
                let scenario = try ScenarioDraft(yaml: yaml).resolved(radios)
                try await $0.run(scenario, names: radios.names, in: id)
                await MainActor.run { model.wirelessScenarioRuns[id] = (scenario.id, yaml) }
            }
            await monitor.refresh()
        }
    }

    private func stopScenario(_ scenario: UUID) {
        isSwitching = true
        Task {
            defer { isSwitching = false }
            alert = await model.wirelessFailure(String(localized: "シナリオを中止できませんでした")) { [id] in
                // It may have ended by itself just now.
                do { try await $0.stopScenario(scenario, in: id) } catch WirelessRefusal.noScenario {}
            }
            await monitor.refresh()
        }
    }

    // MARK: - Every direction

    private func details(_ board: WirelessBoard) -> some View {
        Section {
            DisclosureGroup("向きごとの値", isExpanded: $showsDetails) {
                Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 6) {
                    GridRow {
                        Text("送信 → 受信").gridColumnAlignment(.leading)
                        Text("減衰（dB）")
                        Text("周波数")
                        Text("受信の強さ")
                        Text("最後の送信速度")
                        Text("フレーム")
                        Text("再送")
                        Text("失敗")
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    ForEach(board.links) { link in
                        GridRow {
                            Text(verbatim: "\(link.from) → \(link.to)").lineLimit(1).truncationMode(.middle)
                            LossField(link: link) { monitor.set([link.direction], dB: $0) }.disabled(isLocked(board))
                            traffic(link, link.traffic.first)
                        }
                        .font(.caption.monospacedDigit())
                        ForEach(link.traffic.dropFirst()) { more in
                            GridRow {
                                Color.clear.frame(width: 0, height: 0).gridCellColumns(2)
                                traffic(link, more)
                            }
                            .font(.caption.monospacedDigit())
                        }
                    }
                }
                note("端末どうしの電波も、ここで変えます。送信速度は電波の速度で、アプリの通信はこれより遅くなります。フレームなどの数は、ヘルパーが動き始めてからの合計です。")
            }
        }
    }

    @ViewBuilder private func traffic(_ link: WirelessBoard.Link, _ traffic: WirelessBoard.Traffic?) -> some View {
        let rate = traffic?.statistics.rate
        Text(verbatim: traffic.map { "\($0.frequency) MHz" } ?? "—")
        Text(verbatim: traffic.map { "\(WirelessText.decimal(link.signal(at: $0.frequency))) dBm" } ?? "—")
        Text(verbatim: rate ?? "—").lineLimit(1).truncationMode(.middle).help(rate ?? "")
        Text(verbatim: "\(traffic?.statistics.frames ?? 0)")
        Text(verbatim: "\(traffic?.retries ?? 0)")
        Text(verbatim: "\(traffic?.statistics.failed ?? 0)")
    }

    // MARK: - Saving

    private func footer(_ board: WirelessBoard) -> some View {
        HStack {
            Group {
                if board.scenario != nil {
                    Text("シナリオの実行中は、値を変更も保存もできません。終わると、始める前の値に戻ります。")
                } else if board.isSaved {
                    Text("次に動かすときも、この値で始まります。")
                } else {
                    Text("保存していない変更があります。つないだ仮想マシンをすべて止めて約 10 分たつと、保存した値に戻ります。")
                }
            }
            .font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("値を保存") { save() }
                .disabled(board.isSaved || isSaving || isLocked(board) || monitor.failure != nil)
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
            alert = await model.wirelessFailure(String(localized: "値を保存できませんでした")) { [id] in try await $0.saveLosses(of: id) { try await client.list() } }
        }
    }

    private func note(_ text: LocalizedStringKey) -> some View { Text(text).font(.caption).foregroundStyle(.secondary) }
    private func warning(_ text: LocalizedStringKey) -> some View {
        Label(text, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
    }
}

enum WirelessText {
    static func decimal(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...1)).grouping(.never)) }

    /// A time in a scenario: "12.5 秒" in one of less than a minute, "25:07" or "1:25:07" in a longer one.
    static func clock(_ seconds: Double, of duration: Double) -> String {
        guard duration >= 60 else { return String(localized: "\(seconds.formatted(.number.precision(.fractionLength(1)))) 秒") }
        return Duration.seconds(Int(seconds)).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }

    static func progress(_ scenario: Air.ScenarioState) -> String {
        guard scenario.duration >= 60 else { return String(localized: "\(Int(scenario.elapsed)) 秒 / \(decimal(scenario.duration)) 秒") }
        return "\(clock(scenario.elapsed, of: scenario.duration)) / \(clock(scenario.duration.rounded(.up), of: scenario.duration))"
    }

    static func band(_ frequency: UInt32) -> String {
        switch WiFiBand(frequency: frequency) { case .ghz2: "2.4 GHz"; case .ghz5: "5 GHz"; case .ghz6: "6 GHz"; case nil: "\(frequency) MHz" }
    }

    /// As in "5 GHz・802.11ax・80 MHz".
    static func channel(_ channel: WirelessBoard.Channel) -> String {
        let band = band(channel.frequency)
        guard let profile = channel.profile else { return String(localized: "\(band)・規格は不明") }
        return String(localized: "\(band)・\(self.profile(profile))")
    }

    /// As in "802.11ax・80 MHz".
    static func profile(_ profile: PHYProfile) -> String { String(localized: "\(profile.standard)・\(profile.width) MHz 幅") }
}

/// Both ways between a station and the access point.
private struct StationRow: View {
    /// Below this nothing changes any more, and above it nothing arrives.
    private static let range = 30.0...130.0
    let station: WirelessBoard.Station
    /// Of the access point.
    let frequencies: [UInt32]
    let set: ([LossTable.Direction], Double) -> Void

    var body: some View {
        let up = station.up, down = station.down
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(verbatim: station.name)
                Spacer()
                if up.loss == down.loss {
                    let signals = frequencies.map { "\(WirelessText.band($0)) \(WirelessText.decimal(up.signal(at: $0))) dBm" }
                    if signals.isEmpty {
                        Text("減衰 \(WirelessText.decimal(up.loss)) dB").monospacedDigit()
                    } else {
                        Text("減衰 \(WirelessText.decimal(up.loss)) dB（受信 \(signals.joined(separator: " / "))）").monospacedDigit()
                    }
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
                Text("最後の送信速度（\("\(frequency) MHz")）: 上り \(rate(up, frequency))・下り \(rate(down, frequency))").font(.caption).foregroundStyle(.secondary)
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
