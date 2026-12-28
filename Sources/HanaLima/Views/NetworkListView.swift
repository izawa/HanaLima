import AppKit
import LimaKit
import NetworkKit
import SwiftUI

/// Virtual network editor: HanaLima networks plus the built-in ones for reference.
struct NetworkListView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: String?
    @State private var editing: VirtualNetwork?
    @State private var isCreating = false
    @State private var deleting: VirtualNetwork?
    @State private var showsMap = false

    private var selected: VirtualNetwork? { model.virtualNetworks.first { $0.name == selection } }

    var body: some View {
        Group {
            if showsMap { NetworkMapView() } else { list }
        }
        .navigationTitle("ネットワーク")
        .navigationSubtitle("\(model.virtualNetworks.count) 個の仮想ネットワーク")
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Picker("表示", selection: $showsMap) {
                    Label("一覧", systemImage: "list.bullet").tag(false)
                    Label("構成図", systemImage: "point.3.connected.trianglepath.dotted").tag(true)
                }
                .pickerStyle(.segmented)
                .help("一覧と構成図を切り替える")
            }
            // The sheets hang off the list, so its buttons go with it.
            ToolbarItemGroup(placement: .primaryAction) {
                if !showsMap {
                    Button { isCreating = true } label: { Label("新規ネットワーク", systemImage: "plus") }
                        .help("新規ネットワーク")
                    Button { editing = selected } label: { Label("編集", systemImage: "slider.horizontal.3") }
                        .help("編集")
                        .disabled(selected == nil)
                    Button(role: .destructive) { deleting = selected } label: { Label("削除", systemImage: "trash") }
                        .help("削除")
                        .disabled(selected == nil)
                }
            }
        }
        #if DEBUG
        .onAppear { if DebugSnapshot.env["HANALIMA_SNAPSHOT_MAP"] != nil { showsMap = true } }
        #endif
    }

    private var list: some View {
        List(selection: $selection) {
            Section {
                if model.virtualNetworks.isEmpty {
                    Text("仮想ネットワークはまだありません。＋ で作成できます。")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.virtualNetworks) { network in
                    NetworkRow(network: network)
                        .tag(network.name)
                        .contextMenu { menu(for: network) }
                }
            } header: {
                Text("HanaLima 仮想ネットワーク")
            } footer: {
                Text("macOS の vmnet を使い、ブリッジも含めて管理者権限なしで動作します。仮想マシンの「設定 → ネットワーク」で NIC を追加して接続します。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if AppModel.hasWireless { WirelessListSection() }

            Section {
                BuiltinRow(name: String(localized: "ユーザーモード NAT"), detail: String(localized: "192.168.5.0/24・全 VM に常に存在・ホストからゲスト IP へは届かない"),
                           icon: "network")
                BuiltinRow(name: "vzNAT", detail: String(localized: "VZ 専用の NAT・サブネット指定不可（通常 192.168.64.0/24）"),
                           icon: "network")
                // lima:shared/host/bridged only when socket_vmnet is installed (Lima's own setup).
                ForEach(model.networks.networks.filter { !$0.needsSocketVMNet || model.networks.socketVMNetInstalled }) { net in
                    BuiltinRow(name: "lima:\(net.name)",
                               detail: limaDetail(net),
                               icon: net.mode == "bridged" ? "cable.connector" : "network")
                }
            } header: {
                Text("組み込みのネットワーク（参考）")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.networks.socketVMNetInstalled
                         ? "lima:shared・host・bridged は Lima の従来方式（socket_vmnet、root で動作）です。新しく作るなら、root の要らない HanaLima の仮想ネットワークをどうぞ。"
                         : "lima:shared・host・bridged（Lima の従来方式）は、Lima の手順で socket_vmnet を入れると使えます。HanaLima の仮想ネットワークなら不要です。")
                        .foregroundStyle(.secondary)
                        .lineLimit(2...4)
                        .fixedSize(horizontal: false, vertical: true)
                    Link("Lima のドキュメント（vmnet）", destination: URL(string: "https://lima-vm.io/docs/config/network/vmnet/")!)
                        .foregroundStyle(.tint)
                }
                .font(.caption)
            }
        }
        .sheet(isPresented: $isCreating) { NetworkEditorSheet(original: nil) }
        .sheet(item: $editing) { NetworkEditorSheet(original: $0) }
        .confirmationDialog("ネットワーク「\(deleting?.name ?? "")」を削除しますか？",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("削除", role: .destructive) {
                if let n = deleting { Task { await model.deleteVirtualNetwork(n.name) } }
            }
        } message: {
            if let n = deleting, !model.instances(using: n).isEmpty {
                Text("次の仮想マシンがこのネットワークを使っています: \(model.instances(using: n).map(\.name).joined(separator: ", "))。削除すると、実行中のものはこのネットワークで通信できなくなり、次の起動前にこの NIC を外すことになります（起動するときに外すかどうかを尋ねます）。")
            } else {
                Text("この操作は取り消せません。")
            }
        }
        .task {
            await model.refreshNetworkStates()
            #if DEBUG
            if DebugSnapshot.env["HANALIMA_SNAPSHOT_NEWNET"] != nil { isCreating = true }
            if let name = DebugSnapshot.env["HANALIMA_SNAPSHOT_EDITNET"] {
                editing = model.virtualNetworks.first { $0.name == name }
            }
            #endif
        }
    }

    @ViewBuilder
    private func menu(for network: VirtualNetwork) -> some View {
        Button("編集…") { editing = network }
        Button("ログを表示") {
            NSWorkspace.shared.open(NetworkPaths.log(for: network.name))
        }
        Divider()
        Button("削除…", role: .destructive) { deleting = network }
    }

    private func limaDetail(_ net: LimaNetworks.Network) -> String {
        switch net.mode {
        case "shared": String(localized: "socket_vmnet の NAT・\(net.gateway ?? "")")
        case "host": String(localized: "socket_vmnet のホストオンリー・\(net.gateway ?? "")")
        case "bridged": String(localized: "socket_vmnet のブリッジ・\(net.interface ?? "")")
        case "user-v2": String(localized: "VM 間ネットワーク（root 不要）・\(net.gateway ?? "")")
        default: net.mode
        }
    }
}

private struct NetworkRow: View {
    @Environment(AppModel.self) private var model
    let network: VirtualNetwork

    private var failureText: String {
        let detail = LaunchAgentManager().lastError(of: network.name) ?? String(localized: "詳細はログを確認してください")
        if detail.contains("vmnet_network_create: 1001") {
            return String(localized: "macOS がこのサブネットを使用中として扱っているため、ネットワークを作成できません。サブネットを変更するか、Mac を再起動してください。（\(detail)）")
        }
        return detail
    }

    var body: some View {
        let users = model.instances(using: network)
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: network.isBridged ? "cable.connector" : network.isGuestOnly ? "point.3.connected.trianglepath.dotted" : network.mode == .shared ? "globe" : "house")
                .frame(width: 20)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(network.name).fontWeight(.medium)
                    Text(network.kindLabel)
                        .font(.caption)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                }
                Group {
                    if network.isBridged {
                        Text("\(network.bridgedInterface) の LAN に接続・IP は LAN の DHCP から")
                    } else if network.mode == .guestOnlyL2 {
                        Text("Mac は参加しない・HanaLima は DHCP と DNS を配らない")
                    } else if network.isGuestOnly, !network.router.isEmpty {
                        Text("\(network.subnet?.description ?? "—")・VM 同士のみ・ルーター \(network.router)")
                    } else if network.isGuestOnly {
                        Text("\(network.subnet?.description ?? "—")・VM 同士のみ（Mac は参加しない）")
                    } else {
                        Text("\(network.subnet?.description ?? "—")・ゲートウェイ \(network.gateway)")
                    }
                }
                .font(.callout.monospaced())
                .foregroundStyle(.secondary)
                ForEach(users) { inst in
                    HStack(spacing: 6) {
                        StatusDot(color: inst.status.color)
                        Text(inst.name)
                        if let r = model.reservation(of: inst, on: network) {
                            Text("\(r.ip)（固定）").monospaced()
                        } else if let ip = model.address(of: inst, on: network) {
                            Text(ip).monospaced()
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                if network.hasDNSAliases {
                    ForEach(network.dnsAliases, id: \.self) { alias in
                        let lease = DHCPLeases.current(mac: alias.mac, on: network.name, leases: model.dhcpLeases)
                        Text("別名 \(alias.name) → \(lease?.ip ?? String(localized: "リースなし"))")
                            .font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                }
                if !network.comment.isEmpty {
                    Text(network.comment).font(.caption).foregroundStyle(.secondary)
                }
                if case .failed = model.networkStates[network.name] {
                    Label(failureText, systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            }
            Spacer()
            StateBadge(state: model.networkStates[network.name],
                       clients: model.networkStatuses[network.name]?.clients.count ?? 0)
        }
        .padding(.vertical, 4)
    }
}

private struct StateBadge: View {
    let state: LaunchAgentManager.State?
    let clients: Int

    var body: some View {
        HStack(spacing: 6) {
            StatusDot(color: color)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }

    private var label: String {
        switch state {
        case .running: clients > 0 ? String(localized: "稼働中（\(clients) 台接続）") : String(localized: "稼働中")
        case .failed: String(localized: "エラー")
        case .waiting: String(localized: "待機中")
        case .notLoaded: String(localized: "未登録")
        case nil: "—"
        }
    }

    private var color: Color {
        switch state {
        case .running: .green
        case .failed: .red
        case .waiting: .secondary
        case .notLoaded: .orange
        case nil: .gray
        }
    }
}

private struct BuiltinRow: View {
    let name: String
    let detail: String
    let icon: String
    var warning: String?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).frame(width: 20).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let warning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .selectionDisabled()
    }
}

struct NetworkEditorSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// nil when creating.
    let original: VirtualNetwork?

    @State private var draft = VirtualNetwork(name: "")
    @State private var isSaving = false
    /// Shown in the sheet: an alert from the main window would sit behind it.
    @State private var saveError: String?
    @State private var interfaces: [HostInterface] = []

    private var isNew: Bool { original == nil }

    /// VMs attached to this network that don't have a reservation yet.
    private var reservationCandidates: [(name: String, mac: String)] {
        guard let original else { return [] }
        let reserved = Set(draft.reservations.compactMap { DHCPReservation.normalizedMAC($0.mac) })
        return model.instances(using: original).compactMap { inst in
            guard let mac = model.macAddress(of: inst, on: original), !reserved.contains(mac) else { return nil }
            return (inst.name, mac)
        }
    }

    /// First address from .10 up that isn't the gateway, reserved, or currently leased.
    private var nextFreeAddress: String {
        guard let subnet = draft.subnet else { return "" }
        let taken = Set(draft.reservations.map(\.ip) + model.dhcpLeases.map(\.ip) + [draft.gateway])
        var candidate = subnet.network.value + 10
        while candidate < subnet.broadcast.value {
            let ip = IPv4(candidate).description
            if !taken.contains(ip) { return ip }
            candidate += 1
        }
        return ""
    }

    private var reservationSection: some View {
        Section {
            if draft.reservations.isEmpty {
                Text("固定 IP はありません").foregroundStyle(.secondary)
            }
            ForEach(Array(draft.reservations.indices), id: \.self) { i in
                HStack {
                    TextField("MAC アドレス", text: $draft.reservations[i].mac, prompt: Text("52:55:55:xx:xx:xx"))
                        .font(.callout.monospaced())
                        .frame(width: 170)
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    TextField("IP アドレス", text: $draft.reservations[i].ip)
                        .font(.callout.monospaced())
                        .frame(width: 130)
                    TextField("メモ", text: $draft.reservations[i].comment, prompt: Text("VM 名など"))
                    RemoveButton { draft.reservations.remove(at: i) }
                }
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
            }
            Menu("固定 IP を追加", systemImage: "plus") {
                ForEach(reservationCandidates, id: \.mac) { c in
                    Button("\(c.name)（\(c.mac)）") {
                        draft.reservations.append(DHCPReservation(mac: c.mac, ip: nextFreeAddress, comment: c.name))
                    }
                }
                if !reservationCandidates.isEmpty { Divider() }
                Button("MAC アドレスを手動で入力") {
                    draft.reservations.append(DHCPReservation(mac: "", ip: nextFreeAddress))
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        } header: {
            Text("固定 IP（DHCP 予約）")
        } footer: {
            Text("指定した MAC アドレスの NIC に常に同じ IP を割り当てます。VM の一覧には、このネットワークに接続している VM が表示されます。反映には VM の再起動が必要です。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    /// NICs to offer for a DNS alias: the reserved ones and the ones leasing on this network now.
    private var aliasCandidates: [(label: String, mac: String)] {
        var seen = Set<String>()
        var out: [(label: String, mac: String)] = []
        for r in draft.reservations {
            guard let mac = DHCPReservation.normalizedMAC(r.mac), seen.insert(mac).inserted else { continue }
            out.append((r.comment.isEmpty ? r.ip : r.comment, mac))
        }
        if let original {
            for lease in model.dhcpLeases where lease.network == original.name && (lease.expires ?? .distantFuture) > .now {
                guard let mac = DHCPLeases.mac(of: lease), seen.insert(mac).inserted else { continue }
                out.append((lease.limaInstance ?? (lease.name.isEmpty ? lease.ip : lease.name), mac))
            }
        }
        return out
    }

    private var aliasSection: some View {
        Section {
            if draft.dnsAliases.isEmpty {
                Text("別名はありません").foregroundStyle(.secondary)
            }
            ForEach(Array(draft.dnsAliases.indices), id: \.self) { i in
                HStack {
                    TextField("名前", text: $draft.dnsAliases[i].name, prompt: Text(verbatim: "api.example.test"))
                        .font(.callout.monospaced())
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    TextField("MAC アドレス", text: $draft.dnsAliases[i].mac, prompt: Text("52:55:55:xx:xx:xx"))
                        .font(.callout.monospaced())
                        .frame(width: 170)
                    Menu {
                        ForEach(aliasCandidates, id: \.mac) { c in
                            Button("\(c.label)（\(c.mac)）") { draft.dnsAliases[i].mac = c.mac }
                        }
                    } label: {
                        Image(systemName: "list.bullet")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .disabled(aliasCandidates.isEmpty)
                    .help("この MAC アドレスを選ぶ")
                    Text(currentAddress(of: draft.dnsAliases[i].mac))
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                        .frame(width: 110, alignment: .leading)
                    RemoveButton { draft.dnsAliases.remove(at: i) }
                }
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
            }
            Menu("別名を追加", systemImage: "plus") {
                ForEach(aliasCandidates, id: \.mac) { c in
                    Button("\(c.label)（\(c.mac)）") { draft.dnsAliases.append(DNSAlias(name: "", mac: c.mac)) }
                }
                if !aliasCandidates.isEmpty { Divider() }
                Button("MAC アドレスを手動で入力") { draft.dnsAliases.append(DNSAlias(name: "", mac: "")) }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(draft.dnsAliases.count >= VirtualNetwork.maxDNSAliases)
        } header: {
            Text("DNS の別名")
        } footer: {
            Text("このネットワークの DNS（DHCP サーバーのアドレス）に聞いた VM や機器に、その MAC アドレスがいま借りているアドレスを答えます。借りていないときはアドレスなしと答え、ほかのサーバーに聞き直させる答えは返しません。「.hanalima」を付けた名前でも引けます。別名だけの変更は、ヘルパーを止めずに反映します。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// The address `mac` leases on this network now, for the alias rows.
    private func currentAddress(of mac: String) -> String {
        guard let original, let lease = DHCPLeases.current(mac: mac, on: original.name, leases: model.dhcpLeases) else {
            return String(localized: "リースなし")
        }
        return lease.ip
    }

    private var addressSection: some View {
        Section("アドレス") {
            TextField(draft.isGuestOnly ? "DHCP サーバーのアドレス" : "ゲートウェイ（ホスト側）", text: $draft.gateway)
                .font(.body.monospaced())
            Picker("プレフィックス長", selection: $draft.prefixLength) {
                ForEach(VirtualNetwork.prefixLengths, id: \.self) { len in
                    Text("/\(len)（\(IPv4.mask(prefixLength: len).description)）").tag(len)
                }
            }
            if draft.isGuestOnly {
                TextField("ルーター（任意）", text: $draft.router, prompt: Text("ほかの VM の経路になる VM のアドレス"))
                    .font(.body.monospaced())
                // A prefix length out of range (a hand-edited file) could overflow the prompts.
                if let subnet = draft.subnet, VirtualNetwork.prefixLengths.contains(draft.prefixLength) {
                    LabeledContent("DHCP で配る範囲") {
                        HStack {
                            TextField("開始", text: $draft.dhcpStart, prompt: Text(verbatim: IPv4(subnet.network.value + 1).description))
                            Text(verbatim: "〜")
                            TextField("終了", text: $draft.dhcpEnd, prompt: Text(verbatim: IPv4(subnet.broadcast.value - 1).description))
                        }
                        .labelsHidden()
                        .font(.body.monospaced())
                    }
                    Text("固定 IP（DHCP 予約）のない VM に配る範囲です。両方とも空欄ならサブネット全体から配ります。固定 IP は範囲の外にも指定できます。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let subnet = draft.subnet {
                LabeledContent("サブネット", value: subnet.description)
                LabeledContent("DHCP") {
                    if draft.hasDHCPRange {
                        Text(draft.router.isEmpty
                             ? "範囲の中から VM に自動で割り当てます。DNS はこのサーバー（VM の名前と DNS の別名だけに答えます）。経路は配りません。"
                             : "範囲の中から VM に自動で割り当てます。既定の経路としてルーターを、DNS としてこのサーバーとルーターを配ります。")
                    } else if draft.isGuestOnly {
                        Text(draft.router.isEmpty
                             ? "このアドレス以外を VM に自動で割り当てます。DNS はこのサーバー（VM の名前と DNS の別名だけに答えます）。経路は配りません。"
                             : "このアドレスとルーター以外を VM に自動で割り当てます。既定の経路としてルーターを、DNS としてこのサーバーとルーターを配ります。")
                    } else {
                        Text("ゲートウェイ以外のアドレスを VM に自動で割り当てます")
                    }
                }
            }
        }
    }

    private var others: [VirtualNetwork] { model.virtualNetworks.filter { $0.name != original?.name } }
    private var errors: [VirtualNetwork.ValidationError] { draft.validate(against: others) }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("名前", text: $draft.name, prompt: Text("dev"))
                        .disabled(!isNew)
                    if !isNew {
                        Text("名前は VM の設定から参照されるため変更できません。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Picker("種類", selection: $draft.mode) {
                        Text("NAT（外部に接続できる）").tag(VirtualNetwork.Mode.shared)
                        Text("ホストオンリー（ホストと VM のみ）").tag(VirtualNetwork.Mode.host)
                        Text("ブリッジ（LAN に直接接続）").tag(VirtualNetwork.Mode.bridged)
                        Text("ゲスト専用（VM 同士のみ・Mac は参加しない）").tag(VirtualNetwork.Mode.guestOnly)
                        Text("ゲスト専用・L2（DHCP と DNS を配らない）").tag(VirtualNetwork.Mode.guestOnlyL2)
                    }
                    if draft.mode == .guestOnlyL2 {
                        Text("ゲスト専用と同じく、HanaLima のヘルパーが VM のあいだでフレームを中継しますが、DHCP にも DNS にも答えません。アドレスは、このネットワークにつないだ VM の DHCP サーバーか、VM に渡した USB の Ethernet アダプターの先の実機（ルーターなど）が配ります。ゲストで手で設定してもかまいません。パケットの記録と障害はゲスト専用と同じく使えます。")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if draft.isGuestOnly {
                        Text("vmnet を使わず、HanaLima のヘルパーが VM のあいだでフレームを中継します。Mac にはインターフェースが生えず、DHCP は経路を配りません（下の「ルーター」に VM を指定したときだけ、その VM を経路にします）。VM から外に出る経路は、この NIC にはありません（Lima の標準の NIC 0 は別。VM を丸ごと切り離すなら、HanaLima のドライバーの隔離プロファイルと組み合わせます）。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    TextField("説明", text: $draft.comment, prompt: Text("任意"))
                }
                if draft.isBridged {
                    bridgeSection
                } else if draft.hasOwnAddressing {
                    addressSection
                    reservationSection
                    if draft.servesGuestDHCP { aliasSection }
                }
                if !errors.isEmpty && !(isNew && draft.name.isEmpty) {
                    Section {
                        ForEach(Array(errors.enumerated()), id: \.offset) { _, e in
                            Label(e.localizedDescription, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.red).font(.callout)
                        }
                    }
                }
                if let saveError {
                    Section {
                        Label {
                            Text("保存できませんでした（変更前の設定に戻しました）: \(saveError)")
                                .textSelection(.enabled)
                        } icon: {
                            Image(systemName: "xmark.octagon.fill")
                        }
                        .font(.callout).foregroundStyle(.red)
                    }
                }
                if let original, DNSAliasReload.changesOnlyAliases(from: original, to: draft), !model.staleHelpers.contains(original.name) {
                    Section {
                        Label("DNS の別名だけを変えたので、ヘルパーを止めずに読み直させます。仮想マシンの再起動は要りません。",
                              systemImage: "info.circle")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                } else if let original, draft != original {
                    let users = model.instances(using: original)
                    let running = users.filter(\.isRunning).map(\.name)
                    let stopped = users.filter { !$0.isRunning }.map(\.name)
                    if !running.isEmpty {
                        Section {
                            Label("保存するとネットワークが作り直されます。実行中の仮想マシン（\(running.joined(separator: ", "))）は、再起動するまでこのネットワークで通信できなくなります。保存したあと、再起動を案内します。",
                                  systemImage: "exclamationmark.triangle")
                                .font(.callout).foregroundStyle(.orange)
                        }
                    } else if !stopped.isEmpty {
                        Section {
                            Label("このネットワークを使う仮想マシン（\(stopped.joined(separator: ", "))）は、次の起動から新しい設定を使います。",
                                  systemImage: "info.circle")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if isSaving {
                    ProgressView().controlSize(.small)
                    Text("ネットワークを作り直しています…").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("キャンセル", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "作成" : "保存") {
                    isSaving = true
                    saveError = nil
                    Task {
                        saveError = await model.saveVirtualNetwork(draft, replacing: original)
                        isSaving = false
                        if saveError == nil { dismiss() }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!errors.isEmpty || isSaving || draft == original)
            }
            .padding()
        }
        .frame(width: 620, height: 640)
        .onAppear {
            draft = original ?? VirtualNetwork(
                name: "", gateway: VirtualNetwork.suggestedGateway(avoiding: model.virtualNetworks))
            #if DEBUG
            if isNew, let mode = DebugSnapshot.env["HANALIMA_SNAPSHOT_NEWNET"].flatMap(VirtualNetwork.Mode.init) {
                draft.name = "lan"
                draft.mode = mode
            }
            #endif
        }
        .task { interfaces = await HostInterfaces.bridgeable() }
    }

    /// Interfaces vmnet can bridge to, plus the saved one if it's currently missing (e.g. unplugged).
    private var interfaceChoices: [HostInterface] {
        var list = interfaces
        if !draft.bridgedInterface.isEmpty, !list.contains(where: { $0.device == draft.bridgedInterface }) {
            list.append(.init(device: draft.bridgedInterface, displayName: String(localized: "\(draft.bridgedInterface)（現在は見つかりません）")))
        }
        return list
    }

    private var bridgeSection: some View {
        Section {
            Picker("接続先", selection: $draft.bridgedInterface) {
                ForEach(interfaceChoices, id: \.device) { i in
                    Text(i.displayName == i.device ? i.device : String(localized: "\(i.displayName)（\(i.device)）")).tag(i.device)
                }
            }
            LabeledContent("IP アドレス") { Text("LAN の DHCP サーバーから取得します") }
        } header: {
            Text("ブリッジ")
        } footer: {
            Text("VM は Mac と同じ LAN に、別の機器として参加します。固定 IP は LAN のルーターか VM の中で設定してください。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
