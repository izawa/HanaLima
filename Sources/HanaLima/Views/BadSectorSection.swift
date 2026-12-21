import LimaKit
import SwiftUI

struct BadSectorSection: View {
    @Environment(AppModel.self) private var model
    let instance: LimaInstance
    @State private var adding: AppModel.BadSectorDisk?
    @State private var clearing: AppModel.BadSectorDisk?

    var body: some View {
        let runtime = model.faultDiskStates[instance.name]
        let state = model.badSectorState(instance.name)
        let disk = model.badSectorDisk
        let loaded = disk?.matches(instance, status: runtime?.status) == true
        let editable = loaded && model.badSectorLoadError == nil
        let canRemove = editable && BadSectorAccess.canRemove(state)
        Section("壊れたセクタ") {
            if let disk, loaded {
                let stats = disk.runID == nil ? nil : runtime?.status?.badSectors?.stats
                if disk.table.entries.isEmpty {
                    Text("壊れたセクタは登録されていません。").foregroundStyle(.secondary)
                }
                ForEach(disk.table.entries) { entry in
                    HStack {
                        BadSectorRow(entry: entry, hits: stats.map { $0.hits[entry.id.uuidString, default: 0] })
                        Spacer()
                        Button("削除", role: .destructive) { model.editBadSectors(disk, .remove(entry.id)) }
                            .disabled(!canRemove)
                    }
                }
            }
            HStack {
                Button("追加…") { adding = disk }
                    .disabled(!editable || !BadSectorAccess.canAdd(state))
                Button("すべて削除…", role: .destructive) { clearing = disk }
                    .disabled(!canRemove || disk?.table.entries.isEmpty != false)
            }
            if let reason = reason(runtime, state: state) {
                Text(reason).font(.caption).foregroundStyle(.secondary)
            } else if !loaded {
                ProgressView("ディスクの状態を確認しています…")
            }
            Text("セクタ番号は、障害を入れられるディスクの先頭を 0 として 512 バイト単位で数えます。時間の障害を「解除」しても、壊れたセクタの設定は残ります。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .sheet(item: $adding) { disk in
            AddBadSectorSheet(disk: disk)
        }
        .alert("壊れたセクタの設定をすべて削除しますか？",
               isPresented: Binding(get: { clearing != nil }, set: { if !$0 { clearing = nil } }),
               presenting: clearing) { disk in
            Button("キャンセル", role: .cancel) {}
            Button("すべて削除", role: .destructive) { model.editBadSectors(disk, .removeAll) }
                .disabled(!canRemove)
        }
    }

    private func reason(_ runtime: AppModel.FaultDiskRuntime?, state: BadSectorAccess.VMState) -> String? {
        if instance.isRunning, let runtime, !runtime.unreachable {
            if runtime.attached == false { return String(localized: "今回の起動ではディスクが付いていません。") }
            if runtime.attached == nil || (runtime.status != nil && runtime.status?.badSectors == nil) {
                return AppModel.badSectorDriverRequired
            }
        }
        return model.badSectorLoadError ?? state.reason
    }
}

private extension BadSectorAccess.VMState {
    var reason: String? {
        switch self {
        case .stopped, .running: nil
        case .paused: String(localized: "一時停止中は削除だけできます。追加するには仮想マシンを再開してください。")
        case .busy: String(localized: "処理中は壊れたセクタの設定を変更できません。")
        case .unreachable: String(localized: "ドライバーと通信できないため、壊れたセクタの設定を変更できません。")
        }
    }
}

extension BadSectorEntry.Kind {
    var title: String {
        switch self {
        case .unreadable: String(localized: "読めない")
        case .writeLost: String(localized: "書いても残らない")
        case .repairOnWrite: String(localized: "書き直すと直る")
        }
    }
}

private struct BadSectorRow: View {
    let entry: BadSectorEntry
    let hits: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(entry.kind.title).fontWeight(.medium)
            if let label = entry.label { Text(verbatim: label).textSelection(.enabled) }
            if let first = entry.ranges.first {
                Text("開始セクタ \(first.start.formatted()) · 残り \(entry.sectors.formatted()) セクタ · 範囲数 \(entry.ranges.count)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let hits {
                Text("今回の起動で当たった回数：\(hits)").font(.caption).foregroundStyle(.secondary)
            }
        }
        .monospacedDigit()
    }
}

private struct AddBadSectorSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let disk: AppModel.BadSectorDisk
    @State private var kind = BadSectorEntry.Kind.unreadable
    @State private var start = ""
    @State private var count = "1"

    private var range: SectorRange? {
        guard let first = UInt64(start), let length = UInt64(count), length > 0 else { return nil }
        return SectorRange(start: first, count: length)
    }

    private func problem(_ entry: BadSectorEntry?) -> String? {
        let state = model.badSectorState(disk.name)
        guard BadSectorAccess.canAdd(state) else { return state.reason }
        guard let vm = model.instance(named: disk.name), disk.matches(vm, status: model.faultDiskStates[disk.name]?.status),
              model.badSectorDisk?.sameDisk(as: disk) == true else {
            return String(localized: "仮想マシンの状態が変わりました。設定を確認してください。")
        }
        if let error = model.badSectorLoadError { return error }
        guard let entry else {
            return String(localized: "開始セクタには 0 以上の整数を、セクタ数には 1 以上の整数を入力してください。")
        }
        var copy = disk.table
        do {
            try copy.add(entry, capacitySectors: disk.capacitySectors)
            return nil
        } catch let failure as BadSectorTable.Failure {
            switch failure.description {
            case "invalid sector range": return String(localized: "ディスクの範囲の外です。")
            case "overlapping bad-sector entries": return String(localized: "登録済みの範囲と重なっています。")
            case "too many ranges after possible repairs":
                return String(localized: "「書き直すと直る」の範囲が多すぎます。合わせて約 8 MiB（16,384 セクタ）までにしてください。")
            default: return failure.description
            }
        } catch {
            return String(describing: error)
        }
    }

    var body: some View {
        let entry = range.map { BadSectorEntry(kind: kind, ranges: [$0]) }
        let reason = problem(entry)
        VStack(alignment: .leading, spacing: 16) {
            Text("壊れたセクタを追加").font(.headline)
            Form {
                Picker("壊れ方", selection: $kind) {
                    ForEach(BadSectorEntry.Kind.allCases, id: \.self) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                TextField("開始セクタ", text: $start)
                TextField("セクタ数", text: $count)
                if let range, range.isValid(capacitySectors: disk.capacitySectors) {
                    LabeledContent("終了セクタ") { Text("\(Int(range.end - 1))") }
                    LabeledContent("サイズ") { Text("\(Int(range.count) * FaultDiskRequest.sectorSize) バイト") }
                }
            }
            if kind == .repairOnWrite {
                Text("「書き直すと直る」は、合わせて約 8 MiB（16,384 セクタ）まで登録できます。書き込みが成功すると、そのセクタの設定は削除されます。フラッシュの前に電源が切れると、設定は戻らず、書き込んだデータは失われます。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let reason { Text(reason).foregroundStyle(.secondary) }
            HStack {
                Spacer()
                Button("キャンセル") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("追加") {
                    if let entry {
                        dismiss()
                        model.editBadSectors(disk, .add(entry))
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(entry == nil || reason != nil)
            }
        }
        .padding(20)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }
}
