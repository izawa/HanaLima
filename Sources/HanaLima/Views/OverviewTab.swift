import AppKit
import LimaKit
import SwiftUI
import WirelessKit

struct OverviewTab: View {
    @Environment(AppModel.self) private var model
    let instance: LimaInstance

    private func nicLabel(_ net: NetworkAttachment) -> String {
        if let path = net.socket, let vn = model.virtualNetwork(forSocket: path) {
            return vn.menuDescription
        }
        if let path = net.socket, model.isDeletedNetworkSocket(path) {
            return String(localized: "削除したネットワーク「\(AppModel.networkName(ofSocket: path))」")
        }
        return net.kindDescription
    }

    /// Address on a HanaLima virtual network: the reservation if any, else the DHCP lease.
    private func nicAddress(_ net: NetworkAttachment) -> String? {
        guard let path = net.socket, let vn = model.virtualNetwork(forSocket: path) else { return nil }
        if let r = model.reservation(of: instance, on: vn) { return String(localized: "\(r.ip)（固定）") }
        return model.address(of: instance, on: vn, mac: net.macAddress)
    }

    /// NIC 0: Lima's user-mode network, or none in the driver's isolation profile.
    private var usernetLabel: String {
        instance.usesUsernet ? String(localized: "192.168.5.0/24 (標準)") : String(localized: "なし（隔離）")
    }

    /// Where to paste a long command: the clipboard reaches only a desktop session, and only
    /// with the driver's clipboard setting.
    private var pasteNote: String {
        guard instance.usesHanaLimaDriver else {
            return String(localized: "画面には Mac のクリップボードから貼り付けできません。長いコマンドは、コンソールタブのシェルに貼り付けてください。")
        }
        if instance.config?["vmOpts"]?["hanalima"]?["clipboard"]?.boolValue == true {
            return String(localized: "Mac のクリップボードを共有しています。デスクトップでは貼り付けられます（ゲストに spice-vdagent が要ります）。テキストのコンソールには貼り付けられないので、長いコマンドはコンソールタブのシェルか「シリアル」に貼り付けてください。")
        }
        return String(localized: "画面には Mac のクリップボードから貼り付けできません。デスクトップのゲストなら、設定タブで共有できます。長いコマンドは、コンソールタブのシェルか「シリアル」に貼り付けてください。")
    }

    var body: some View {
        Form {
            Section("状態") {
                LabeledContent("状態") {
                    HStack(spacing: 6) {
                        StatusDot(color: model.isBusy(instance.name) ? .orange
                                  : model.isPaused(instance.name) ? .yellow : model.isHibernated(instance.name) ? .indigo : instance.status.color)
                        Text(model.statusText(of: instance.name))
                    }
                }
                if let message = instance.message, !message.isEmpty {
                    LabeledContent("メッセージ") { Text(message).textSelection(.enabled) }
                }
                if model.isDisposable(instance.name) {
                    LabeledContent {
                        Text("オン")
                    } label: {
                        Text("使い捨てモード")
                        Text(instance.isRunning ? "停止すると、この起動での変更を捨てます。"
                             : "次の起動は、今のディスクの複製で動きます。変更は停止で捨てます。")
                    }
                }
                let clock = model.clock(instance.name)
                if clock.divisor != 1 {
                    LabeledContent("時計の速さ") { Text(AppModel.clockSpeedText(clock.divisor)) }
                }
                if let start = clock.start {
                    LabeledContent("起動時の日時") { Text(AppModel.clockStartText(start)) }
                }
                AutostartToggle(name: instance.name, title: String(localized: "ログイン時に自動で起動"))
                ProtectionToggle(name: instance.name, isOn: instance.protected == true)
            }

            if model.offersTransfer(instance.name) {
                FileTransferSection(name: instance.name)
            }

            OriginSection(instance: instance)

            if instance.usesVirtualization, instance.hasDisplay {
                Section("画面") {
                    if instance.isRunning {
                        ScreenThumbnail(instance: instance)
                        if instance.usesHanaLimaDriver {
                            Button("画面を開く") { model.openScreen(instance) }
                                .help("仮想マシンの画面ウィンドウを前に出します（閉じていても開き直せます）。")
                        }
                        Text(pasteNote).font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("起動すると、ここに仮想マシンの画面が表示されます。").foregroundStyle(.secondary)
                    }
                }
            }

            if AppModel.offersUSBPassthrough, instance.usesHanaLimaDriver {
                USBSection(instance: instance)
            }

            Section("ハードウェア") {
                LabeledContent("仮想 CPU") { Text(instance.cpus.map { "\($0) コア" } ?? "—") }
                LabeledContent("メモリ") { Text(Formatting.bytes(instance.memory)) }
                LabeledContent("ディスク") {
                    switch model.diskPlacement(of: instance) {
                    case .local:
                        Text(Formatting.bytes(instance.disk))
                    case .external(let url):
                        Text("\(Formatting.bytes(instance.disk))（外部: \(DiskLocationText.describe(url))）")
                    case .missing:
                        Text("\(Formatting.bytes(instance.disk))（外部・見つかりません）").foregroundStyle(.red)
                    case .unrecognized:
                        Text("\(Formatting.bytes(instance.disk))（外部・登録したディスクと違います）").foregroundStyle(.red)
                    }
                }
                if let disks = instance.additionalDisks, !disks.isEmpty {
                    LabeledContent("追加ディスク") { Text(disks.map(\.name).joined(separator: ", ")) }
                }
                LabeledContent("仮想化方式") { Text(instance.vmType?.uppercased() ?? "—") }
                LabeledContent("アーキテクチャ") { Text(instance.arch ?? "—") }
            }

            if instance.isRunning {
                PerformanceSection(instance: instance)
            }

            if instance.isRunning, instance.usesHanaLimaDriver, let network = model.wirelessNetwork(of: instance), let radio = RadioSetting(instance.wirelessOption) {
                WirelessReceptionSection(name: instance.name, network: network, nic: radio.nic)
            }

            Section("ネットワーク") {
                LabeledContent("ユーザーモード") { Text(usernetLabel) }
                if !instance.usesUsernet {
                    Text("隔離中は、ホスト側の名前解決（hostResolver）と containerd（nerdctl）をドライバーが無効にします。lima.yaml の設定はそのままです。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(Array((instance.networks ?? []).enumerated()), id: \.offset) { index, net in
                    LabeledContent("NIC \(index + 1)") {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(nicLabel(net))
                            if let iface = net.interface, !iface.isEmpty {
                                Text("インターフェース: \(iface)").font(.caption).foregroundStyle(.secondary)
                            }
                            if let ip = nicAddress(net) {
                                Text("IP: \(ip)").font(.caption.monospaced()).foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                            if let mac = net.macAddress, !mac.isEmpty {
                                Text("MAC: \(mac)").font(.caption.monospaced()).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if instance.wirelessOption != nil {
                    LabeledContent("無線 LAN") { Text(model.wirelessNetwork(of: instance)?.name ?? String(localized: "定義のない無線 LAN")) }
                }
            }

            Section("接続") {
                LabeledContent("ホスト名") { Text(instance.hostname ?? "—") }
                if let port = instance.sshLocalPort, port != 0 {
                    LabeledContent("SSH") {
                        CopyableText(text: "ssh -F \(instance.sshConfigFile ?? "~/.lima/\(instance.name)/ssh.config") lima-\(instance.name)")
                    }
                    LabeledContent("SSH ポート") { Text(verbatim: "\(instance.sshAddress ?? "127.0.0.1"):\(port)") }
                }
                LabeledContent("シェル") { CopyableText(text: "limactl shell \(instance.name)") }
            }

            Section("その他") {
                LabeledContent("ディレクトリ") {
                    Button(instance.dir) {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: instance.dir)])
                    }
                    .buttonStyle(.link)
                }
                LabeledContent("Lima バージョン") { Text(instance.limaVersion ?? "—") }
            }
        }
        .formStyle(.grouped)
    }
}

/// Monospaced text with a copy button.
struct CopyableText: View {
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Text(text)
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help("コピー")
        }
    }
}

/// The VM's display, captured every few seconds while visible: `limactl screenshot` for Lima's
/// vz, the driver's control socket for HanaLima's (Lima can't capture an external driver's screen).
struct ScreenThumbnail: View {
    @Environment(AppModel.self) private var model
    let instance: LimaInstance
    private var name: String { instance.name }
    @State private var image: NSImage?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: 280)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(.separator))
                    .overlay {
                        // A paused guest doesn't redraw: the picture is the moment it stopped.
                        if model.isPaused(name) {
                            Label("一時停止中", systemImage: "pause.fill")
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(.regularMaterial, in: Capsule())
                        }
                    }
            } else if error == nil {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .task(id: name) {
            while !Task.isCancelled {
                await capture()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private func capture() async {
        guard let client = model.client else { return }
        do {
            let data: Data
            if instance.usesHanaLimaDriver {
                let dir = instance.instanceDir
                data = try await Task.detached { try DriverControl.screenshot(instanceDir: dir) }.value
            } else {
                data = try await client.screenshot(name)
            }
            image = NSImage(data: data)
            error = nil
        } catch {
            // The window opens a little after boot, and can be closed by the user.
            self.error = image == nil
                ? String(localized: "画面を取得できません。仮想マシンの画面ウィンドウが開いていることを確認してください。")
                : String(localized: "画面を更新できません（画面ウィンドウが閉じられた可能性があります）。")
        }
    }
}

/// USB passthrough (docs/19): the USB accessories this VM's driver has attached, and the way
/// to the USB page where the routes are set.
private struct USBSection: View {
    @Environment(AppModel.self) private var model
    let instance: LimaInstance
    @State private var status: DriverControl.Response?

    var body: some View {
        Section("USB 機器") {
            if instance.isRunning, let status {
                let attached = status.usbRouting?.devices.filter { $0.state == .attached } ?? []
                if status.usbTarget != nil, status.usbRouting == nil {
                    Text("前のバージョンの HanaLima で起動しています。次の起動から、振り分けに従って受け取ります。").font(.caption)
                } else if status.usbRouting == nil {
                    Text("いまは USB 機器を受け取っていません。起動の途中のほか、USB のコントローラーの無い構成で休止から再開したときや、USB に対応していない HanaLima やドライバーで起動したときにこうなります。この HanaLima から止めて起動し直すと受け取ります。").font(.caption)
                } else if attached.isEmpty {
                    Text("受け取っている機器はありません。").foregroundStyle(.secondary)
                } else {
                    ForEach(attached, id: \.registryID) { device in
                        Text([device.identity.name, device.identity.ids].compactMap { $0 }.joined(separator: " "))
                    }
                }
                if let error = status.usbRouting?.error {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            }
            if let routes = try? model.usbRoutes.get(), let target = routes.defaultRoute, model.usbTargets[instance.name] == target {
                Text("規則の無い機器は、この仮想マシンが受け取ります。").font(.caption).foregroundStyle(.secondary)
            }
            Button("振り分けを編集…") { model.selection = .usb }
        }
        .task(id: "\(instance.name) \(instance.isRunning)") {
            status = nil
            guard instance.isRunning else { return }
            while !Task.isCancelled {
                status = await model.usbStatus(of: instance)
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }
}

/// Where the VM came from (a template or another VM), its OS (docs/20), its copies, and a note.
private struct OriginSection: View {
    @Environment(AppModel.self) private var model
    let instance: LimaInstance
    @State private var note = ""
    @FocusState private var editingNote: Bool

    var body: some View {
        let record = model.metadata[instance.name]
        let children = model.lineage.children(of: instance.name)
        Section("由来とメモ") {
            if let parent = record?.parent {
                LabeledContent("コピー元") {
                    HStack(spacing: 4) {
                        if let current = model.lineage.parentName(of: instance.name) {
                            Button(current) { model.selection = .instance(current) }.buttonStyle(.link)
                        } else {
                            Text("\(parent.name)（削除済み）").foregroundStyle(.secondary)
                        }
                        if let snapshot = parent.snapshot {
                            Text("のスナップショット「\(snapshot)」").foregroundStyle(.secondary)
                        }
                        Text(parent.copiedAt.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                    }
                }
            } else if let template = record?.template {
                LabeledContent("作成元") {
                    if template.hasPrefix("iso:") {
                        Text("インストーラーの ISO（\(String(template.dropFirst(4)))）")
                    } else {
                        HStack(spacing: 4) {
                            Text(verbatim: "template:\(template)").monospaced()
                            // Older records have no image; a versioned template name says it anyway.
                            if let image = record?.creationImage ?? LimaTemplate(name: template).creationImage {
                                Text("（作成時は \(TemplateCatalog.displayName(ofImage: image))）").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            if !instance.isWindowsGuest {
                GuestOSRow(instance: instance, observed: record?.lastObservedOS)
            }
            if let created = record?.createdAt, record?.parent == nil {
                LabeledContent("作成日時") { Text(created.formatted(date: .abbreviated, time: .shortened)) }
            }
            if !children.isEmpty {
                LabeledContent("この仮想マシンのコピー") {
                    HStack(spacing: 8) {
                        ForEach(children, id: \.self) { child in
                            Button(child) { model.selection = .instance(child) }.buttonStyle(.link)
                        }
                    }
                }
            }
            // Saved as it's typed: switching VMs in the sidebar rebuilds this view without the
            // field ever losing focus, so saving on focus loss or Return would drop the edit.
            TextField("メモ", text: $note, prompt: Text("この仮想マシンの用途や状態"))
                .focused($editingNote)
                .onChange(of: note) { _, new in model.setNote(new, of: instance.name) }
        }
        .onChange(of: instance.name, initial: true) { _, name in
            note = model.metadata[name]?.note ?? ""
        }
        .onChange(of: record?.note) { _, new in
            if !editingNote { note = new ?? "" }
        }
    }
}

/// The guest's OS as last read, with when (docs/20), and a button to read it again (a guest
/// that restarted itself, after an upgrade, doesn't become ready again for Lima).
private struct GuestOSRow: View {
    @Environment(AppModel.self) private var model
    let instance: LimaInstance
    let observed: InstanceMetadata.ObservedOS?

    var body: some View {
        LabeledContent("OS") {
            HStack(spacing: 6) {
                if let observed {
                    Text(verbatim: observed.name)
                    Text("（\(observed.observedAt.formatted(date: .abbreviated, time: .shortened)) に確認）")
                        .foregroundStyle(.secondary)
                } else {
                    Text(instance.isRunning ? "未確認" : "未確認（起動すると確認します）").foregroundStyle(.secondary)
                }
                if model.observingOS.contains(instance.name) {
                    ProgressView().controlSize(.small)
                } else if model.isReady(instance.name), !model.isPaused(instance.name) {
                    Button("確認する") { Task { await model.observeOS(instance.name) } }
                        .buttonStyle(.link)
                        .help("ゲストの中で OS の名前とバージョンを読み直します。")
                }
            }
        }
    }
}

/// Send and fetch buttons (see TransferSheet). A drop on the VM's view also sends.
private struct FileTransferSection: View {
    @Environment(AppModel.self) private var model
    let name: String

    var body: some View {
        let blocker = model.transferBlocker(name)
        Section("ファイル") {
            HStack {
                Button { model.transferRequest = TransferRequest(instance: name, direction: .send) } label: {
                    Label("ゲストへ送る…", systemImage: "square.and.arrow.up")
                }
                Button { model.transferRequest = TransferRequest(instance: name, direction: .fetch) } label: {
                    Label("ゲストから取り出す…", systemImage: "square.and.arrow.down")
                }
            }
            .disabled(blocker != nil)
            Text(blocker ?? String(localized: "Finder からこの画面にドロップしても送れます。"))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
