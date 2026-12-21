import LimaKit
import SwiftUI

/// Shared by Settings and the fault tab. The guest's /dev/vdX name can change between boots.
struct FaultDiskDetails: View {
    let instance: LimaInstance
    let id: UUID

    var body: some View {
        let url = FaultDiskImage.url(instanceDir: instance.instanceDir, id: id)
        let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        LabeledContent("サイズ", value: Formatting.bytes(size.map(Int64.init)))
        LabeledContent("ゲストでの名前") {
            CopyableText(text: "/dev/disk/by-id/virtio-\(FaultDiskRequest.serial(for: id))")
        }
    }
}

struct FaultTab: View {
    @Environment(AppModel.self) private var model
    let instance: LimaInstance

    var body: some View {
        let name = instance.name
        let runtime = model.faultDiskStates[name]
        let id = model.faultDiskID(name)
        let events = model.faultEvents(name)
        Form {
            if instance.isRunning, runtime?.attached == true || id != nil {
                // While running, show the disk the driver attached; the config may have changed since.
                liveDisk(id: runtime?.status?.badSectors?.diskID ?? id, runtime: runtime)
            } else if let id {
                Section("障害を入れられるディスク") {
                    FaultDiskDetails(instance: instance, id: id)
                }
            }
            if id != nil || (instance.isRunning && runtime?.attached == true) {
                BadSectorSection(instance: instance)
            }
            Section("記録") {
                if events.isEmpty {
                    Text("まだ記録はありません。").foregroundStyle(.secondary)
                }
                ForEach(events.indices, id: \.self) { index in
                    FaultEventRow(event: events[index])
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { model.watchFaultDisk(name) }
        .onDisappear { model.watchFaultDisk(nil) }
    }

    @ViewBuilder
    private func liveDisk(id: UUID?, runtime: AppModel.FaultDiskRuntime?) -> some View {
        let status = runtime?.attached == true && runtime?.unreachable == false ? runtime?.status : nil
        Section("障害を入れられるディスク") {
            if let id { FaultDiskDetails(instance: instance, id: id) }
            if runtime?.unreachable == true {
                Text("今はディスクの状態を読み取れません。")
            } else if let runtime, runtime.attached == nil {
                Text("古いドライバーで動いています。この HanaLima から仮想マシンを再起動してください。")
            } else if runtime?.attached == false {
                Text("今回の起動ではディスクが付いていません。")
            } else if let status {
                LabeledContent("ゲストのフラッシュ", value: status.flushNegotiated
                    ? String(localized: "有効") : String(localized: "無効"))
            } else {
                ProgressView("ディスクの状態を確認しています…")
            }
        }
        if let status {
            FaultStatusSection(name: instance.name, status: status)
            if status.phase == .idle {
                if model.isPaused(instance.name) {
                    Text("仮想マシンを再開すると障害を予約できます。").foregroundStyle(.secondary)
                } else {
                    FaultArmSection(name: instance.name, flushNegotiated: status.flushNegotiated)
                        .id(status.flushNegotiated)
                }
            }
            if let event = status.lastEvent {
                Section("直近の結果") { FaultEventRow(event: event) }
            }
        }
    }
}

private struct FaultStatusSection: View {
    @Environment(AppModel.self) private var model
    let name: String
    let status: FaultDiskStatus

    private var phase: String {
        switch status.phase {
        case .idle: String(localized: "障害なし")
        case .armed: String(localized: "予約中")
        case .active: String(localized: "発動中")
        case .cut: String(localized: "電源断")
        }
    }

    var body: some View {
        Section("時間の障害") {
            HStack {
                Text(phase).fontWeight(.medium)
                if let fault = status.fault, status.phase != .cut { Text(fault.label) }
                Spacer()
                if status.phase == .armed || status.phase == .active {
                    // A held guest request may itself be keeping an app operation busy.
                    Button("解除") { model.clearFault(name) }
                }
            }
            if status.phase == .armed {
                switch status.fault?.trigger {
                case .afterWrites: Text("書き込みがあと \(status.remaining) 回成功すると発動します。")
                case .afterFlushes: Text("フラッシュがあと \(status.remaining) 回成功すると発動します。")
                default: EmptyView()
                }
            }
            if let seconds = status.remainingSeconds {
                LabeledContent(status.phase == .armed ? "予約の残り時間" : "障害の残り時間") {
                    Text("\(seconds) 秒").monospacedDigit()
                }
            }
            if status.pending > 0 {
                LabeledContent("待たせている要求") { Text("\(status.pending) 件").monospacedDigit() }
            }
            LabeledContent("フラッシュしていない書き込み") { Text("\(status.dirtyBytes) バイト") }
            LabeledContent("キャッシュの上限による書き戻し") { Text("\(status.pressureFlushes) 回") }
        }
    }
}

private struct FaultArmSection: View {
    @Environment(AppModel.self) private var model
    let name: String
    let flushNegotiated: Bool
    @State private var delayText = String(DiskFaultSpec.defaultDelayMilliseconds)

    private var form: Binding<FaultArmForm> {
        let key = model.faultArmKey(name)
        return Binding(get: { (model.faultArmForms[key] ?? FaultArmForm()).fitted(flushNegotiated: flushNegotiated) },
                       set: { model.faultArmForms[key] = $0 })
    }

    var body: some View {
        let form = form.wrappedValue
        let spec = form.spec(flushNegotiated: flushNegotiated)
        let blocked = model.armableStatus(name) == nil
        Section("障害の指定") {
            Picker("種類", selection: self.form.kind) {
                ForEach(FaultArmForm.kinds(flushNegotiated: flushNegotiated), id: \.self) { kind in
                    Text(kind.title).tag(kind)
                }
            }
            Picker("発動の条件", selection: self.form.trigger) {
                ForEach(FaultArmForm.triggers(flushNegotiated: flushNegotiated), id: \.self) { trigger in
                    Text(trigger.title).tag(trigger)
                }
            }
            if form.trigger != .immediate {
                Stepper(value: self.form.count, in: 1...Int.max) {
                    LabeledContent("成功回数") { Text("\(form.count) 回") }
                }
                Text("ゲストからの要求を数えます。30 分以内に条件を満たさなければ予約は取り消されます。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if form.kind == .delay {
                // The whole text must be a number; a lenient parse would read "12abc" as 12.
                TextField("遅延（ミリ秒）", text: $delayText)
                    .onChange(of: delayText) { self.form.wrappedValue.delayMilliseconds = FaultArmForm.milliseconds(delayText) ?? 0 }
                if !DiskFaultSpec.delayRange.contains(form.delayMilliseconds) {
                    Text("遅延には 1〜10,000 の整数（半角）を入力してください。").font(.caption).foregroundStyle(.red)
                }
                Text("読み込み、書き込み、フラッシュを、要求ごとにこの時間だけ待たせてから処理します（1〜10,000 ミリ秒）。待ち時間は要求ごとなので、並んだ要求の分は積み重なりません。障害が終わると、待っている要求はすぐに処理されます。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if form.kind != .powerCut {
                Stepper(value: self.form.seconds, in: 1...300) {
                    LabeledContent("継続時間") { Text("\(form.seconds) 秒") }
                }
            }
            if !flushNegotiated {
                Text("ゲストがフラッシュを使わないため、電源断とフラッシュ回数の条件は選べません。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button(form.trigger == .immediate ? "発動" : "予約") {
                if let spec { model.armFault(name, spec) }
            }
            .disabled(spec == nil || blocked)
            if blocked {
                Text("処理中は障害を予約したり発動したりできません。").font(.caption).foregroundStyle(.secondary)
            }
        }
        // The kept form changes with the key too (a record written or replaced while the tab is open).
        .onAppear { delayText = String(self.form.wrappedValue.delayMilliseconds) }
        .onChange(of: model.faultArmKey(name)) { delayText = String(self.form.wrappedValue.delayMilliseconds) }
    }
}

private extension DiskFaultSpec.Kind {
    var title: String {
        switch self {
        case .ioError: String(localized: "I/O エラー")
        case .hold: String(localized: "応答の停止")
        case .powerCut: String(localized: "電源断")
        case .delay: String(localized: "遅延")
        }
    }
}

private extension DiskFaultSpec {
    /// The kind, with the amount for a delay.
    var label: String {
        guard kind == .delay, let delayMilliseconds else { return kind.title }
        return String(localized: "遅延 \(delayMilliseconds) ms")
    }
}

private extension FaultArmForm.Trigger {
    var title: String {
        switch self {
        case .immediate: String(localized: "今すぐ発動")
        case .afterWrites: String(localized: "書き込みの成功回数")
        case .afterFlushes: String(localized: "フラッシュの成功回数")
        }
    }
}

private struct FaultEventRow: View {
    let event: DiskFaultEvent

    private var title: String {
        switch event.kind {
        case .armed: String(localized: "予約")
        case .fired: String(localized: "発動")
        case .cleared: String(localized: "解除")
        case .expired: String(localized: "期限切れ")
        case .endedByReset: String(localized: "リセットで終了")
        case .powerCut: String(localized: "電源断")
        case .hostIOError: String(localized: "Mac の I/O エラー")
        case .sectorsAdded: String(localized: "壊れたセクタを追加")
        case .sectorsRemoved: String(localized: "壊れたセクタを削除")
        case .sectorsCleared: String(localized: "壊れたセクタをすべて削除")
        case .sectorsRepaired: String(localized: "書き直しですべて修復")
        case .sectorsSaveFailed: String(localized: "壊れたセクタの表を保存できませんでした")
        case .sectorsFirstHit: String(localized: "壊れたセクタに初めて当たった")
        }
    }

    var body: some View {
        let counts = event.counts
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(event.date, format: .dateTime.year().month().day().hour().minute().second())
                    .monospacedDigit().foregroundStyle(.secondary)
                Text(title).fontWeight(.medium)
                if let fault = event.fault, event.kind != .powerCut { Text(fault.label) }
            }
            if let dropped = event.droppedBytes, let pressure = event.pressureFlushes {
                Text("破棄した書き込み \(dropped) バイト · キャッシュの上限による書き戻し \(pressure) 回")
                if let number = counts.lastSuccessfulFlush {
                    Text("最後に成功したフラッシュの要求番号は \(number) です。")
                }
            }
            if let info = event.badSectors {
                let kind = info.kind?.title ?? String()
                Text("\(kind) \(Int(info.sectors)) セクタ · 表のリビジョン \(Int(info.revision))")
            }
            if let error = event.hostError {
                Text(verbatim: "\(error.operation.rawValue) (errno \(error.errno))")
            }
            if counts.delayed > 0 {
                Text("遅延させた要求 \(counts.delayed) 件").font(.caption).foregroundStyle(.secondary)
            }
            Text("要求 \(counts.requests) 件 · 書き込み成功 \(counts.successfulWrites) 件 · フラッシュ成功 \(counts.successfulFlushes) 件 · エラー \(counts.errors) 件 · 保留 \(counts.held) 件")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
