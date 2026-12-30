import AppKit
import LimaKit
import NetworkKit
import SwiftUI
import WirelessKit

/// Settings editor: a form for common fields, or the raw lima.yaml. Changes go through
/// `limactl edit`, so Lima validates them; Lima only allows edits while the VM is stopped.
struct ConfigTab: View {
    enum Mode: String, CaseIterable, Identifiable {
        case form = "フォーム"
        case yaml = "YAML"
        var id: String { rawValue }

        var title: String {
            switch self {
            case .form: String(localized: "フォーム")
            case .yaml: "YAML"
            }
        }
    }

    @Environment(AppModel.self) private var model
    let instance: LimaInstance

    @State private var mode: Mode = .form
    @State private var original: InstanceConfig?
    @State private var draft: InstanceConfig?
    @State private var detachedFaultDisks: [AppModel.DetachedFaultDisk] = []
    @State private var yamlOriginal = ""
    @State private var yamlDraft = ""
    @State private var loadError: String?
    /// How often the settings were read.
    @State private var loads = 0

    private var isDirty: Bool {
        switch mode {
        case .form: draft != original
        case .yaml: yamlDraft != yamlOriginal
        }
    }

    private var isLocked: Bool { instance.status != .stopped || model.isBusy(instance.name) }

    private var pendingExpressions: [String] {
        guard let draft, let original else { return [] }
        return draft.setExpressions(comparedTo: original)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if instance.status != .stopped {
                LockedBanner(instance: instance)
            }
            if let loadError {
                ContentUnavailableView("読み込めませんでした", systemImage: "doc.badge.ellipsis",
                                       description: Text(loadError))
            } else {
                switch mode {
                case .form:
                    if let draftBinding = Binding($draft), let original {
                        // Locked per section, not on the Form: a disabled Form can't even scroll.
                        ConfigForm(config: draftBinding, original: original, detachedFaultDisks: detachedFaultDisks, vmType: instance.vmType,
                                   isLocked: isLocked, loads: loads, instance: instance)
                    }
                case .yaml:
                    CodeEditor(text: $yamlDraft, isEditable: !isLocked)
                        .padding(8)
                }
            }
            Divider()
            footer
        }
        .task(id: instance.name) { load() }
        .onChange(of: instance.config) { _, _ in
            // Picks up edits made elsewhere (or our own save) unless the user has pending changes.
            if !isDirty { load() }
        }
        .onChange(of: model.isBusy(instance.name)) { _, busy in
            // Deleting a file or editing under an override may leave the effective config unchanged.
            if !busy, model.operations[instance.name]?.kind == .edit, !isDirty { load() }
        }
    }

    private var header: some View {
        HStack {
            Picker("", selection: $mode) {
                ForEach(Mode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .fixedSize()
            .disabled(isDirty)
            .help(isDirty ? "保存するか元に戻してから切り替えてください" : "")
            Spacer()
            Text(instance.configURL.path)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Button("再読み込み", systemImage: "arrow.clockwise") { load() }
                .disabled(isDirty)
            Button("Finder で表示", systemImage: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([instance.configURL])
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var footer: some View {
        HStack(alignment: .firstTextBaseline) {
            if mode == .form, !pendingExpressions.isEmpty {
                Text((["limactl edit", instance.name] + pendingExpressions.map { "--set '\($0)'" }).joined(separator: " "))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            } else if isDirty {
                Text("未保存の変更があります").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("元に戻す") { revert() }
                .disabled(!isDirty)
            Button("保存") { save() }
                .keyboardShortcut("s")
                .buttonStyle(.borderedProminent)
                .disabled(!isDirty || isLocked || disposableBlocked || guestClockBlocked)
        }
        .padding(12)
    }

    private func load() {
        guard let client = model.client else { return }
        loads += 1
        // After a save, `instance` is the value from before it; the model has already refreshed.
        let current = model.instance(named: instance.name) ?? instance
        do {
            yamlOriginal = try client.configYAML(of: current)
            yamlDraft = yamlOriginal
            let raw = try JSONValue.parseYAML(yamlOriginal)
            let config = InstanceConfig(raw: raw, effective: current.config)
            detachedFaultDisks = model.detachedFaultDisks(current, raw: raw)
            original = config
            draft = config
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    /// An override.yaml wins over the VM's own lima.yaml: saying NIC 0 is off there isn't enough.
    private func warnIfNIC0Stays() {
        guard let saved = try? JSONValue.parseYAML(yamlOriginal), saved["vmOpts"]?["hanalima"]?["usernet"]?.boolValue == false,
              let now = model.instance(named: instance.name), now.usesUsernet else { return }
        model.alert = AppModel.AlertMessage(title: String(localized: "「\(instance.name)」には NIC 0 が付いたままです"),
                                            message: AppModel.isolationNotApplied)
    }

    /// Disposable mode turned on in the draft, but something else (a disk moved meanwhile, a
    /// disk added) rules it out.
    private var disposableBlocked: Bool {
        guard mode == .form, let draft, draft.disposable == true, original?.disposable != true else { return false }
        return model.disposableBlocker(instance.name, config: draft) != nil
    }

    /// As above, for the guest's clock.
    private var guestClockBlocked: Bool {
        guard mode == .form, let draft, draft.clock != original?.clock, let clock = draft.clock, !clock.isTheMacs else { return false }
        if let start = clock.start, start <= .now { return true }
        guard original?.clock?.isTheMacs != false else { return false }
        return model.guestClockBlocker(instance.name) != nil
    }

    private func revert() {
        draft = original
        yamlDraft = yamlOriginal
    }

    private func save() {
        let done: @MainActor (Bool) -> Void = { ok in
            // On success, reload what Lima actually wrote; on failure keep the draft for fixing.
            if ok { load(); warnIfNIC0Stays() }
        }
        switch mode {
        case .form:
            // The VM's settings may have changed while this draft was open.
            guard var proposed = draft else { return }
            proposed.faultDiskID = model.faultDiskID(instance.name)
            if let conflict = FaultDiskPolicy.conflict(in: proposed) {
                model.alert = AppModel.AlertMessage(title: String(localized: "\(instance.name) の設定を保存できません"), message: conflict.reason)
                return
            }
            if model.instance(named: instance.name)?.hasBoard == true, let conflict = BoardRefusal.conflict(vmType: proposed.vmType, disposable: proposed.disposable) {
                model.alert = AppModel.AlertMessage(title: String(localized: "\(instance.name) の設定を保存できません"), message: conflict.reason)
                return
            }
            if let now = model.instance(named: instance.name), now.wirelessOption != nil, now.usesHanaLimaDriver, LimaInstance.leavesHanaLimaDriver(proposed.vmType, replacing: original?.vmType) {
                model.alert = AppModel.AlertMessage(title: String(localized: "\(instance.name) の設定を保存できません"), message: RadioLimit.switchDriver.reason)
                return
            }
            if original?.clock?.isTheMacs == true, !model.clock(instance.name).isTheMacs, LimaInstance.leavesHanaLimaDriver(proposed.vmType, replacing: original?.vmType) {
                model.alert = AppModel.AlertMessage(title: String(localized: "\(instance.name) の設定を保存できません"), message: GuestClockLimit.switchDriver.reason)
                return
            }
            if model.refusesLeavingDriver(instance.name, vmType: proposed.vmType, replacing: original?.vmType, usernet: proposed.usernet) {
                model.alert = AppModel.AlertMessage(title: String(localized: "\(instance.name) の設定を保存できません"), message: AppModel.isolatedDriverReason(pending: model.isIsolationPending(instance.name)))
                return
            }
            model.edit(instance.name, set: pendingExpressions, completion: done)
        case .yaml: model.replaceConfig(instance.name, yaml: yamlDraft, completion: done)
        }
    }
}

private struct LockedBanner: View {
    @Environment(AppModel.self) private var model
    let instance: LimaInstance

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.fill").foregroundStyle(.secondary)
            Text("仮想マシンの実行中は設定を変更できません。")
            Spacer()
            if instance.isRunning {
                Button("停止") { model.stop(instance.name) }
                    .disabled(model.isBusy(instance.name))
            }
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.yellow.opacity(0.12))
    }
}

// MARK: - Form

private struct ConfigForm: View {
    @Environment(AppModel.self) private var model
    @Binding var config: InstanceConfig
    let original: InstanceConfig
    let detachedFaultDisks: [AppModel.DetachedFaultDisk]
    let vmType: String?
    /// Read-only while the VM runs: the controls are disabled, but the form still scrolls.
    var isLocked = false
    let loads: Int
    let instance: LimaInstance

    var body: some View {
        Form {
            Group {
                HardwareSection(config: $config, original: original, vmType: vmType, isolationPending: model.isIsolationPending(instance.name))
            }
            .disabled(isLocked)
            if config.vmType?.lowercased() == "hanalima" {
                DisposableSection(config: $config, wasOn: original.disposable == true, instance: instance)
                    .disabled(isLocked)
                ClipboardSection(config: $config, original: original, instance: instance)
                    .disabled(isLocked)
                GuestClockSection(config: $config, wasSet: original.clock?.isTheMacs == false, instance: instance)
                    .disabled(isLocked)
            }
            if #available(macOS 27, *), instance.usesHanaLimaDriver {
                FaultDiskSection(instance: instance, detached: detachedFaultDisks, isDirty: config != original)
                BoardSection(instance: instance, isDirty: config != original, loads: loads)
                WirelessSection(instance: instance, isDirty: config != original)
            }
            // Acts right away (not part of the draft), and handles its own lock.
            DiskLocationSection(instance: instance)
            Group {
                NetworkSection(networks: $config.networks, usernet: $config.usernet, vmType: vmType)
                MountSection(mounts: $config.mounts)
                PortForwardSection(portForwards: $config.portForwards)
                DiskSection(disks: $config.additionalDisks)
            }
            .disabled(isLocked)
            // Handles the lock itself, so the scripts can still be opened read-only.
            ProvisionSection(provision: $config.provision, isLocked: isLocked, instance: instance)
            // Acts right away and never touches lima.yaml, so it isn't locked while the VM runs.
            AnsibleSection(instance: instance)
        }
        .formStyle(.grouped)
    }
}

private struct HardwareSection: View {
    @Binding var config: InstanceConfig
    let original: InstanceConfig
    let vmType: String?
    let isolationPending: Bool

    var body: some View {
        Section("ハードウェア") {
            Stepper(value: Binding(get: { config.cpus ?? 1 }, set: { config.cpus = $0 }),
                    in: 1...HostInfo.cpuCount) {
                LabeledContent("仮想 CPU") { Text("\(config.cpus ?? 1) コア") }
            }
            Stepper(value: gib(\.memory, fallback: 4), in: 1...HostInfo.memoryGiB) {
                LabeledContent("メモリ", value: "\(ByteSize.gibValue(config.memory) ?? 4) GiB")
            }
            Stepper(value: gib(\.disk, fallback: 100), in: minDisk...max(minDisk, 4096), step: 5) {
                LabeledContent("ディスク", value: "\(ByteSize.gibValue(config.disk) ?? 100) GiB")
            }
            Text("ディスクは拡張のみ可能です（縮小はできません）。")
                .font(.caption).foregroundStyle(.secondary)
            Toggle(isOn: Binding(get: { (config.videoDisplay ?? "none") != "none" },
                                 set: { config.videoDisplay = $0 ? "default" : "none" })) {
                Text("画面（ディスプレイ）")
                Text(isVZ
                     ? "起動すると仮想マシンの画面ウィンドウが開きます。概要タブに画面のサムネイルを表示します。"
                     : "起動すると仮想マシンの画面ウィンドウが開きます（QEMU ではサムネイルは表示できません）。")
            }
            if isVZ, AppModel.hasDriver || config.vmType?.lowercased() == "hanalima" {
                let reasons = [FaultDiskPolicy.switchDriver.refused(with: original.faultDiskID) ? FaultDiskPolicy.switchDriver.reason : nil,
                               original.vmType?.lowercased() == "hanalima" && original.board != nil ? BoardRefusal.switchDriver.reason : nil,
                               original.vmType?.lowercased() == "hanalima" && original.wireless != nil ? RadioLimit.switchDriver.reason : nil,
                               config.clock?.isTheMacs != true ? GuestClockLimit.switchDriver.reason : nil,
                               original.vmType?.lowercased() == "hanalima" && (original.usernet == false || config.usernet == false || isolationPending) ? AppModel.isolatedDriverReason(pending: isolationPending) : nil].compactMap(\.self)
                Picker("仮想化方式", selection: Binding(get: { config.vmType?.lowercased() ?? "vz" },
                                                   set: {
                                                       config.vmType = $0
                                                       // Lima's vz would ignore it and write the disk.
                                                       if $0 != "hanalima" { config.disposable = nil }
                                                   })) {
                    Text("HanaLima のドライバー（VZ）").tag("hanalima")
                    Text("VZ（Lima）").tag("vz")
                }
                .disabled(!reasons.isEmpty)
                ForEach(reasons, id: \.self) {
                    Text($0).font(.caption).foregroundStyle(.secondary)
                }
                Text("どちらも Virtualization.framework で、ディスクと EFI の変数はそのまま引き継ぎます。HanaLima のドライバーでは、画面を閉じて開き直せ、コンソールタブでシリアルコンソールが使え、ターミナルの limactl からも使えます（HanaLima がドライバーを Lima の置き場所に写します）。HanaLima を入れていない Mac では起動できなくなります。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var isVZ: Bool { LimaInstance.usesVirtualization(vmType: vmType) }

    private var minDisk: Int { ByteSize.gibValue(original.disk) ?? 10 }

    private func gib(_ key: WritableKeyPath<InstanceConfig, String?>, fallback: Int) -> Binding<Int> {
        Binding(get: { ByteSize.gibValue(config[keyPath: key]) ?? fallback },
                set: { config[keyPath: key] = ByteSize.gib($0) })
    }
}

/// Disposable mode (docs/22 B): part of the draft like the other settings; turning it on asks
/// first, since it changes what a stop means.
private struct DisposableSection: View {
    @Environment(AppModel.self) private var model
    @Binding var config: InstanceConfig
    /// Saved as on: then nothing rules it out (it is checked again at each start).
    let wasOn: Bool
    let instance: LimaInstance
    @State private var confirming = false

    var body: some View {
        let isOn = config.disposable == true
        let blocker = wasOn ? nil : model.disposableBlocker(instance.name, config: config)
        Section {
            Toggle(isOn: Binding(get: { isOn }, set: { if $0 { confirming = true } else { config.disposable = nil } })) {
                Text("使い捨てモード")
                Text("起動のたびに今のディスクの複製で動かし、停止したら複製を捨てます。今のディスクは変わりません。")
            }
            .disabled(blocker != nil && !isOn)
            if let blocker {
                Text(blocker).font(.caption).foregroundStyle(.secondary)
            } else if isOn {
                Label("書き込みを許した共有フォルダと、VM に渡した USB 機器に書いたものは残ります。変更を残したい回は、起動する前にオフにします。", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .alert("「\(instance.name)」を使い捨てにしますか？", isPresented: $confirming) {
            Button("キャンセル", role: .cancel) {}
            Button("使い捨てにする") { config.disposable = true }
        } message: {
            Text("停止と再起動のたびに、ゲストで変えた起動ディスクと EFI の内容を捨てます。残したいファイルは、止める前に Mac へ取り出してください。\n\n止めても残るもの: 書き込みを許した共有フォルダへの書き込み、VM に渡した USB 機器への書き込み、Mac へ取り出したファイル、ネットワークの先に送ったもの。\n\n使い捨ての仮想マシンでは、休止、救出起動、スナップショットを戻す操作、ディスクの移動は使えません。変更を残したい回は、起動する前にオフにします。\n\n設定を保存すると有効になります。")
        }
    }
}

/// A guest with a clock of its own (docs/36).
private struct GuestClockSection: View {
    @Environment(AppModel.self) private var model
    @Binding var config: InstanceConfig
    /// Saved with a clock of its own: then nothing rules it out.
    let wasSet: Bool
    let instance: LimaInstance

    var body: some View {
        let isSlow = (config.clockDivisor ?? 1) != 1
        let hasStart = !(config.clockStart ?? "").isEmpty
        let blocker = wasSet ? nil : model.guestClockBlocker(instance.name)
        Section {
            Picker(selection: Binding(get: { config.clockDivisor ?? 1 }, set: { config.clockDivisor = $0 })) {
                Text("Mac と同じ").tag(1)
                ForEach(GuestClock.divisors, id: \.self) { Text(AppModel.clockSpeedText($0)).tag($0) }
            } label: {
                Text("時計の速さ")
                Text("ゲストの時計だけを遅くします。計算やディスク、ネットワークの速さは変わらないので、ゲストからは速く見えます。")
            }
            .disabled(blocker != nil && !isSlow)
            Toggle(isOn: Binding(get: { hasStart }, set: { config.clockStart = $0 ? GuestClock.text(GuestClock.before2038) : "" })) {
                Text("起動時の日時を指定する")
                Text("起動するたびに、ゲストの時計が指定した日時から進みます。2038 年問題の確認などに使えます。Mac の時計は変わりません。")
            }
            .disabled(blocker != nil && !hasStart)
            if hasStart {
                let start = config.clock?.start ?? GuestClock.before2038
                DatePicker(selection: Binding(get: { start }, set: { config.clockStart = GuestClock.text($0) }),
                           in: Date.now...GuestClock.latestStart) {
                    Text("日時（UTC）")
                    Text("Mac の現地時刻では \(start.formatted(date: .long, time: .shortened)) です。")
                }
                .environment(\.timeZone, .gmt)
                if start <= .now {
                    Text("過ぎた日時からは起動できません。これから先の日時を選んでください。").font(.caption).foregroundStyle(.red)
                }
            }
            if let blocker {
                Text(blocker).font(.caption).foregroundStyle(.secondary)
            } else {
                if isSlow {
                    Label(hasStart ? "起動と停止にも時間がかかります。"
                          : "起動と停止にも時間がかかります。時刻合わせは止まり、ゲストの日時は Mac より遅れていきます。日時のずれで、HTTPS の証明書の確認に失敗することがあります。", systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if hasStart {
                    Label("時刻合わせは止まります。先の日時では、HTTPS の証明書が期限切れと判定されます。この起動で書いたファイルやログには先の日時が残るので、使い捨てモードか複製した仮想マシンで試してください。ゲストの OS が作られてから 15 年より先の日時では起動できません（Ubuntu 26.04 では 2041 年 9 月ごろまで）。", systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Changes the saved configuration immediately, so never act on top of a draft.
private struct FaultDiskSection: View {
    @Environment(AppModel.self) private var model
    let instance: LimaInstance
    let detached: [AppModel.DetachedFaultDisk]
    let isDirty: Bool
    @State private var sizeGiB = 2
    @State private var pendingDelete: AppModel.DetachedFaultDisk?

    var body: some View {
        let name = instance.name
        let attached = model.faultDiskID(name)
        let blocker = isDirty
            ? String(localized: "設定を保存するか、元に戻してからディスクを変更してください。")
            : model.faultDiskChangeBlocker(name)
        Section("障害を入れられるディスク") {
            if let attached {
                FaultDiskDetails(instance: instance, id: attached)
                Button("外す") { model.detachFaultDisk(name) }
                    .disabled(blocker != nil)
            } else {
                Stepper(value: $sizeGiB, in: 1...4096) {
                    LabeledContent("サイズ", value: "\(sizeGiB) GiB")
                }
                .disabled(blocker != nil)
                Button("作成して付ける") { model.createFaultDisk(name, bytes: Int64(sizeGiB) << 30) }
                    .disabled(blocker != nil)
            }
            ForEach(detached) { disk in
                HStack {
                    VStack(alignment: .leading) {
                        Text("外したディスク（\(Formatting.bytes(disk.bytes))）")
                        Text(verbatim: FaultDiskRequest.serial(for: disk.id))
                            .font(.caption.monospaced()).foregroundStyle(.secondary)
                        if let count = disk.badSectorEntries {
                            Text("壊れたセクタの登録数：\(count)").font(.caption)
                        } else {
                            Text("表を読めません").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button("付ける") { model.attachFaultDisk(name, id: disk.id) }
                        .disabled(attached != nil || blocker != nil)
                    Button("削除…", role: .destructive) { pendingDelete = disk }
                        .disabled(blocker != nil)
                }
            }
            if let blocker {
                Text(blocker).font(.caption).foregroundStyle(.secondary)
            } else if attached != nil, !detached.isEmpty {
                Text("別のディスクを付けるには、先に今のディスクを外してください。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .alert("外したディスクを削除しますか？",
               isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
               presenting: pendingDelete) { disk in
            Button("キャンセル", role: .cancel) {}
            Button("削除", role: .destructive) { model.deleteFaultDisk(name, id: disk.id) }
                .disabled(blocker != nil)
        } message: { disk in
            Text("「\(FaultDiskRequest.serial(for: disk.id))」のデータと壊れたセクタの設定がすべて削除されます。この操作は取り消せません。")
        }
    }
}

/// Clipboard sharing (docs/22 C): a SPICE agent port for the guest's spice-vdagent, from the
/// next start. Allowed on isolated VMs too, with a note (2026-12-05, the user's call).
private struct ClipboardSection: View {
    @Environment(AppModel.self) private var model
    @Binding var config: InstanceConfig
    let original: InstanceConfig
    let instance: LimaInstance

    var body: some View {
        let isOn = config.clipboard == true
        Section {
            // Off goes back to what was saved (an explicit false stays false), so a round trip isn't an edit.
            Toggle(isOn: Binding(get: { isOn }, set: { config.clipboard = $0 ? true : (original.clipboard == nil ? nil : false) })) {
                Text("Mac のクリップボードを共有")
                Text("画面のデスクトップ（GNOME など）で、Mac とゲストのあいだでテキストをコピー・貼り付けできます。ゲストに spice-vdagent が要ります（プロビジョニングの例「デスクトップのゲスト」）。テキストのコンソールでは働きません。次の起動から有効です。")
            }
            if isOn {
                Label("動いているあいだ、ゲストは Mac のクリップボードを読み、書き換えられます。", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.secondary)
                if config.usernet == false {
                    Label("隔離した仮想マシンです。怪しいソフトウェアを試すなら、オフのままにしてください。", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
                if !Self.hasDisplay(config) {
                    Text("画面がオフなので働きません。").font(.caption).foregroundStyle(.secondary)
                }
            }
            if Self.sharesClipboard(config) != Self.sharesClipboard(original), model.isHibernated(instance.name) {
                Text("休止中に変えると、保存した状態から再開できなくなります（捨てて起動することになります）。")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private static func hasDisplay(_ c: InstanceConfig) -> Bool { (c.videoDisplay ?? "none") != "none" }

    /// What the driver attaches (and the hibernation record compares): the port needs a display.
    private static func sharesClipboard(_ c: InstanceConfig) -> Bool { c.clipboard == true && hasDisplay(c) }
}

private struct NetworkSection: View {
    @Environment(AppModel.self) private var model
    @Binding var networks: [NetworkConfig]
    @Binding var usernet: Bool?
    let vmType: String?

    var body: some View {
        Section {
            if vmType?.lowercased() == "hanalima" {
                Toggle(isOn: Binding(get: { usernet != false }, set: { usernet = $0 ? nil : false })) {
                    Text("NIC 0: Lima のユーザーモード NAT")
                    Text(usernet == false
                         ? "外しています（隔離）。仮想マシンから届くのは、下に追加した NIC の先だけです。SSH は vsock を通ります（systemd 256 以降のゲストはそのまま。Alpine や古い systemd のゲストは、usernet を付けて一度起動すると HanaLima が socat を入れて同じ経路を作ります）。"
                         : "Lima と同じ、インターネットと Mac の 127.0.0.1 に届く NIC です。外すと、仮想マシンをホストから切り離せます（HanaLima のドライバーだけの機能）。")
                }
                if usernet == false {
                    Label("隔離中は、起動のたびに HanaLima のドライバーが Lima のホスト側の名前解決（hostResolver）と containerd（nerdctl）を無効にし、eth0 を待たずに起動させます。この lima.yaml の設定は変えません（NIC 0 を戻すとそのまま効きます）。", systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                LabeledContent("NIC 0") { Text("ユーザーモード NAT（常に有効）") }
            }
            ForEach($networks) { $nic in
                let index = networks.firstIndex { $0.id == nic.id } ?? 0
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Picker("NIC \(index + 1)", selection: $nic.kind) {
                            ForEach(kindOptions(including: nic.kind), id: \.self) { kind in
                                Text(label(for: kind)).tag(kind)
                            }
                        }
                        RemoveButton { networks.removeAll { $0.id == nic.id } }
                    }
                    TextField("MAC アドレス", text: $nic.macAddress, prompt: Text("自動"))
                        .font(.callout.monospaced())
                    if let warning = warning(for: nic.kind) {
                        Label(warning, systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
            }
            if let conflict = NetworkConflict.check(
                vm: "", attachments: networks.map(attachment), running: []) {
                Label("socket_vmnet のネットワーク（\(conflict.legacyNetworks.map { "lima:\($0)" }.joined(separator: ", "))）と HanaLima の仮想ネットワーク（\(conflict.virtualNetworks.joined(separator: ", "))）を同時に使います。HanaLima では動作を確認済みですが、macOS の不具合（FB25122122）のため、起動時に確認を表示します。",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
            Menu("NIC を追加", systemImage: "plus") {
                ForEach(kindOptions(including: nil), id: \.self) { kind in
                    Button(label(for: kind)) { networks.append(NetworkConfig(kind: kind)) }
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        } header: {
            Text("ネットワーク")
        } footer: {
            Text(model.networks.socketVMNetInstalled
                 ? "HanaLima の仮想ネットワーク（NAT・ホストオンリー・ブリッジ）と vzNAT は管理者権限なしで使えます。lima:shared / host / bridged は Lima の従来方式（socket_vmnet）です。"
                 : "HanaLima の仮想ネットワーク（NAT・ホストオンリー・ブリッジ）と vzNAT は管理者権限なしで使えます。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func attachment(_ nic: NetworkConfig) -> NetworkConflict.Attachment {
        switch nic.kind {
        case .lima(let name): model.conflictAttachment(lima: name, socket: nil)
        case .socket(let path): model.conflictAttachment(lima: nil, socket: path)
        case .vzNAT: .other
        }
    }

    private func kindOptions(including current: NetworkConfig.Kind?) -> [NetworkConfig.Kind] {
        var options: [NetworkConfig.Kind] = []
        options += model.virtualNetworks.map { .socket($0.socketPath) }
        if LimaInstance.usesVirtualization(vmType: vmType) { options.append(.vzNAT) }
        options += model.networks.networks
            .filter { !$0.needsSocketVMNet || model.networks.socketVMNetInstalled }
            .map { .lima($0.name) }
        if let current, !options.contains(current) { options.append(current) }
        return options
    }

    private func label(for kind: NetworkConfig.Kind) -> String {
        switch kind {
        case .vzNAT: return String(localized: "vzNAT（NAT・高速）")
        case .lima(let name):
            guard let net = model.networks.network(named: name) else { return "lima:\(name)" }
            let detail = switch net.mode {
            case "shared": "NAT \(net.gateway ?? "")"
            case "host": String(localized: "ホストオンリー \(net.gateway ?? "")")
            case "bridged": String(localized: "ブリッジ \(net.interface ?? "")")
            case "user-v2": String(localized: "VM 間ネットワーク \(net.gateway ?? "")")
            default: net.mode
            }
            return String(localized: "lima:\(name)（\(detail.trimmingCharacters(in: .whitespaces))）")
        case .socket(let path):
            if let vn = model.virtualNetwork(forSocket: path) {
                return vn.menuDescription
            }
            if model.isDeletedNetworkSocket(path) {
                return String(localized: "削除したネットワーク「\(AppModel.networkName(ofSocket: path))」")
            }
            return "socket:\(path)"
        }
    }

    private func warning(for kind: NetworkConfig.Kind) -> String? {
        switch kind {
        case .vzNAT where !LimaInstance.usesVirtualization(vmType: vmType):
            return String(localized: "vzNAT は VZ でのみ使えます。")
        case .lima(let name):
            guard let net = model.networks.network(named: name) else {
                return String(localized: "networks.yaml に「\(name)」が定義されていません。")
            }
            if net.needsSocketVMNet && !model.networks.socketVMNetInstalled {
                return String(localized: "socket_vmnet が未インストールのため、このままでは起動に失敗します。HanaLima の仮想ネットワークに切り替えるか、Lima の手順で socket_vmnet を導入してください。")
            }
            return nil
        case .socket(let path):
            if model.isDeletedNetworkSocket(path) {
                return String(localized: "このネットワークは削除されています。この NIC を外してください。")
            }
            if model.virtualNetwork(forSocket: path) == nil, !FileManager.default.fileExists(atPath: path) {
                return String(localized: "ソケット \(path) が見つかりません。")
            }
            return nil
        default:
            return nil
        }
    }
}

private struct MountSection: View {
    @Binding var mounts: [MountConfig]

    var body: some View {
        Section {
            if mounts.isEmpty {
                Text("共有フォルダはありません").foregroundStyle(.secondary)
            }
            ForEach($mounts) { $mount in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        TextField("ホストのフォルダ", text: $mount.location)
                            .font(.callout.monospaced())
                        Button("選択…") {
                            if let path = chooseFolder() { mount.location = path }
                        }
                        RemoveButton { mounts.removeAll { $0.id == mount.id } }
                    }
                    TextField("ゲスト側のパス", text: $mount.mountPoint, prompt: Text("ホストと同じパス"))
                        .font(.callout.monospaced())
                    Toggle("ゲストからの書き込みを許可", isOn: $mount.writable)
                }
            }
            Button("共有フォルダを追加", systemImage: "plus") {
                if let path = chooseFolder() { mounts.append(MountConfig(location: path)) }
            }
            .buttonStyle(.borderless)
        } header: {
            Text("共有フォルダ")
        }
    }

    private func chooseFolder() -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "選択")
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        // Keep paths under the home directory portable, as Lima's own templates do.
        let home = NSHomeDirectory()
        if url.path == home { return "~" }
        if url.path.hasPrefix(home + "/") { return "~" + url.path.dropFirst(home.count) }
        return url.path
    }
}

private struct PortForwardSection: View {
    @Binding var portForwards: [PortForwardConfig]

    var body: some View {
        Section {
            if portForwards.isEmpty {
                Text("明示的なポートフォワードはありません（ゲストで待ち受けたポートは自動で転送されます）")
                    .foregroundStyle(.secondary)
            }
            ForEach($portForwards) { $rule in
                HStack {
                    if rule.isAdvanced {
                        Text(rule.summary)
                            .font(.callout.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help("この規則は YAML モードで編集してください")
                    } else {
                        TextField("ホスト IP", text: $rule.hostIP, prompt: Text("127.0.0.1"))
                            .frame(width: 110)
                        Text(":")
                        TextField("ホスト", value: $rule.hostPort, format: .number.grouping(.never),
                                  prompt: Text("同じ"))
                            .frame(width: 70)
                        Image(systemName: "arrow.right").foregroundStyle(.secondary)
                        TextField("ゲスト", value: $rule.guestPort, format: .number.grouping(.never))
                            .frame(width: 70)
                        Picker("", selection: $rule.proto) {
                            Text("既定").tag(String?.none)
                            Text("TCP").tag(String?.some("tcp"))
                            Text("UDP").tag(String?.some("udp"))
                            Text("TCP+UDP").tag(String?.some("any"))
                        }
                        .frame(width: 110)
                    }
                    Spacer()
                    RemoveButton { portForwards.removeAll { $0.id == rule.id } }
                }
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
            }
            Button("ポートフォワードを追加", systemImage: "plus") {
                portForwards.append(PortForwardConfig(guestPort: 80, hostPort: 8080))
            }
            .buttonStyle(.borderless)
        } header: {
            Text("ポートフォワード（ホスト → ゲスト）")
        }
    }
}

private struct DiskSection: View {
    @Environment(AppModel.self) private var model
    @Binding var disks: [AdditionalDiskConfig]
    @State private var showCreate = false

    var body: some View {
        Section {
            if disks.isEmpty {
                Text("追加ディスクはありません").foregroundStyle(.secondary)
            }
            ForEach(disks) { disk in
                HStack {
                    Image(systemName: "externaldrive")
                    Text(disk.name)
                    if let info = model.disks.first(where: { $0.name == disk.name }) {
                        Text(Formatting.bytes(info.size)).foregroundStyle(.secondary)
                        if let mp = info.mountPoint, !mp.isEmpty {
                            Text(mp).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                    } else {
                        Label("見つかりません", systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    Spacer()
                    RemoveButton(help: String(localized: "取り外す")) { disks.removeAll { $0.id == disk.id } }
                }
            }
            Menu("ディスクを接続", systemImage: "plus") {
                let available = model.disks.filter { d in
                    d.attachedInstance == nil && !disks.contains { $0.name == d.name }
                }
                ForEach(available) { d in
                    Button("\(d.name)（\(Formatting.bytes(d.size))）") {
                        disks.append(AdditionalDiskConfig(name: d.name))
                    }
                }
                if !available.isEmpty { Divider() }
                Button("新しいディスクを作成…") { showCreate = true }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        } header: {
            Text("追加ディスク")
        } footer: {
            Text("ゲストでは /mnt/lima-<ディスク名> に自動でマウントされます。取り外してもディスクのデータは残ります。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .sheet(isPresented: $showCreate) {
            CreateDiskSheet { name in disks.append(AdditionalDiskConfig(name: name)) }
        }
    }
}

struct RemoveButton: View {
    var help = String(localized: "削除")
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .help(help)
    }
}
