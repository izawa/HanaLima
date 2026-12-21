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
        // Not while a scenario looks at guest files: a manual look or an edit would race it.
        let editable = loaded && model.badSectorLoadError == nil && model.faultScenarioProbe?.name != instance.name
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

private struct PickError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private extension AddBadSectorSheet {
    @ViewBuilder
    func fileFields(blocker: String?, picked: (offset: UInt64, length: UInt64, ranges: [SectorRange])?) -> some View {
        HStack {
            TextField("ゲストのパス", text: $path, prompt: Text(verbatim: "/mnt/data/file.bin"))
            Button("調べる") { look() }
                .disabled(blocker != nil || working || path.isEmpty)
        }
        if let blocker {
            Text(blocker).font(.caption).foregroundStyle(.secondary)
        } else if working {
            ProgressView().controlSize(.small)
        } else if let fileError {
            Text(fileError).font(.caption).foregroundStyle(.secondary)
        }
        if let file {
            LabeledContent("大きさ") { Text("\(Int(file.size)) バイト") }
            LabeledContent("置き場所") {
                if let partition = file.partition {
                    Text("パーティション \(partition)（開始セクタ \(Int(file.partitionStart))）")
                } else {
                    Text("ディスク全体")
                }
            }
            HStack {
                TextField("位置（バイト）", text: $offset)
                TextField("長さ（バイト）", text: $length)
                Button("ファイル全体") {
                    offset = "0"
                    length = String(file.size)
                }
            }
            if let picked {
                let total = picked.ranges.reduce(0) { $0 + $1.count }
                LabeledContent("ディスクのセクタ") {
                    Text("\(Int(total)) セクタ · 範囲数 \(picked.ranges.count)")
                }
                ScrollView {
                    VStack(alignment: .trailing, spacing: 2) {
                        ForEach(Array(picked.ranges.enumerated()), id: \.offset) { _, range in
                            Text("\(Int(range.start)) 〜 \(Int(range.end - 1))（\(Int(range.count)) セクタ）").monospacedDigit()
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .frame(maxHeight: 120)
            }
            ExtentList(extents: file.extents)
        }
    }

    func look() {
        working = true
        fileError = nil
        file = nil
        let target = path
        task = Task {
            defer { working = false }
            do {
                let found = try await model.probeGuestFile(disk, path: target)
                if path == target { file = found }
            } catch {
                if path == target { fileError = error.localizedDescription }
            }
        }
    }

    func addFromFile(_ seen: GuestFileExtents, offset: UInt64, length: UInt64) {
        working = true
        let target = path
        task = Task {
            defer { working = false }
            do {
                try await model.addGuestFileSectors(disk, kind: kind, path: target, seen: seen, offset: offset, length: length)
                dismiss()
            } catch is CancellationError {
            } catch {
                file = nil
                fileError = error.localizedDescription
            }
        }
    }
}

/// The file's extents as filefrag reported them, so the person sees the holes and the parts
/// that can't be picked.
private struct ExtentList: View {
    let extents: [GuestFileExtents.Extent]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("ファイルの配置").font(.caption).fontWeight(.medium)
            ForEach(Array(extents.prefix(8).enumerated()), id: \.offset) { _, extent in
                Text(line(extent)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if extents.count > 8 {
                Text("ほかに \(extents.count - 8) 個").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func line(_ extent: GuestFileExtents.Extent) -> String {
        let place = String(localized: "ファイルのセクタ \(Int(extent.logical)) から \(Int(extent.count)) 個")
        switch extent.problem {
        case nil: return place + String(localized: " → ディスクのセクタ \(Int(extent.physical))")
        case .notPlaced: return place + String(localized: " → 置き場所が未定")
        case .unwritten: return place + String(localized: " → 未書き込み")
        case .notOwn: return place + String(localized: " → 共有・圧縮・暗号化など")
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
    @State private var source = Source.sectors
    @State private var start = ""
    @State private var count = "1"
    @State private var path = ""
    @State private var offset = "0"
    @State private var length = "4096"
    @State private var file: GuestFileExtents?
    @State private var fileError: String?
    @State private var working = false
    @State private var task: Task<Void, Never>?

    private enum Source: Hashable { case sectors, file }

    private var range: SectorRange? {
        guard let first = UInt64(start), let length = UInt64(count), length > 0 else { return nil }
        return SectorRange(start: first, count: length)
    }

    /// The picked part of the file and the disk sectors under it, or why it can't be picked.
    private var pick: Result<(offset: UInt64, length: UInt64, ranges: [SectorRange]), Error>? {
        guard let file else { return nil }
        guard let first = UInt64(offset), let bytes = UInt64(length), bytes > 0 else {
            return .failure(PickError(String(localized: "位置には 0 以上の整数を、長さには 1 以上の整数を入力してください。")))
        }
        return Result { (first, bytes, try AppModel.ranges(file, offset: first, length: bytes)) }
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
        let picked = try? pick?.get()
        let entry = source == .sectors ? range.map { BadSectorEntry(kind: kind, ranges: [$0]) }
            : picked.map { BadSectorEntry(kind: kind, ranges: $0.ranges) }
        // In file mode a failed pick shows its own reason, not the sector-number one.
        let reason = source == .file && entry == nil ? nil : problem(entry)
        let blocker = model.guestFileBlocker(disk)
        VStack(alignment: .leading, spacing: 16) {
            Text("壊れたセクタを追加").font(.headline)
            Form {
                Picker("壊れ方", selection: $kind) {
                    ForEach(BadSectorEntry.Kind.allCases, id: \.self) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                Picker("指定のしかた", selection: $source) {
                    Text("セクタの番号").tag(Source.sectors)
                    Text("ゲストのファイル").tag(Source.file)
                }
                .pickerStyle(.segmented)
                if source == .sectors {
                    TextField("開始セクタ", text: $start)
                    TextField("セクタ数", text: $count)
                    if let range, range.isValid(capacitySectors: disk.capacitySectors) {
                        LabeledContent("終了セクタ") { Text("\(Int(range.end - 1))") }
                        LabeledContent("サイズ") { Text("\(Int(range.count) * FaultDiskRequest.sectorSize) バイト") }
                    }
                } else {
                    fileFields(blocker: blocker, picked: picked)
                }
            }
            if source == .file {
                Text("ゲストのログインユーザーのまま、障害を入れられるディスクの ext4 のファイルを調べます。登録するのはディスクのセクタなので、ファイルを消したり書き直したりすると、同じセクタを使う別のファイルに障害が出ることがあります。ゲストのページキャッシュに残っている内容は読めてしまうので、確かめるときは直接 I/O で読むか、キャッシュを捨ててください。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if kind == .repairOnWrite {
                Text("「書き直すと直る」は、合わせて約 8 MiB（16,384 セクタ）まで登録できます。書き込みが成功すると、そのセクタの設定は削除されます。フラッシュの前に電源が切れると、設定は戻らず、書き込んだデータは失われます。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let reason { Text(reason).foregroundStyle(.secondary) }
            if source == .file, case .failure(let error)? = pick { Text(error.localizedDescription).foregroundStyle(.secondary) }
            HStack {
                Spacer()
                Button("キャンセル") {
                    task?.cancel()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("追加") {
                    guard entry != nil else { return }
                    if source == .sectors, let entry {
                        dismiss()
                        model.editBadSectors(disk, .add(entry))
                    } else if let file, let picked {
                        addFromFile(file, offset: picked.offset, length: picked.length)
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(entry == nil || reason != nil || working || (source == .file && blocker != nil))
            }
        }
        .padding(20)
        .frame(width: 520)
        .onChange(of: path) { file = nil; fileError = nil }
        .onDisappear { task?.cancel() }
        .fixedSize(horizontal: false, vertical: true)
    }
}
