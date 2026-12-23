import LimaKit
import SwiftUI

/// A sheet of the 障害 tab about recorded power cuts.
enum FaultCutSheet: Identifiable, Hashable {
    case detail(UUID)
    case compare(UUID, UUID)
    var id: Self { self }
}

/// The records of a VM, also those whose event has left the log (docs/28).
struct FaultCutSection: View {
    @Environment(AppModel.self) private var model
    let name: String
    let files: [FaultCutStore.File]
    @Binding var sheet: FaultCutSheet?
    /// In the order picked: A, then B.
    @State private var picked: [UUID] = []

    var body: some View {
        let picked = picked.filter { id in files.contains { $0.id == id } }
        Section("電源断の詳細") {
            if files.isEmpty {
                Text("「ブロックごとに記録する」をオンにした電源断の詳細が、ここに並びます。").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(files) { file in
                HStack {
                    Toggle(isOn: Binding(get: { picked.contains(file.id) },
                                         set: { self.picked = $0 ? picked + [file.id] : picked.filter { $0 != file.id } })) {
                        HStack {
                            Text(file.modified, format: .dateTime.year().month().day().hour().minute().second()).monospacedDigit()
                            Text(file.shortID).font(.caption.monospaced()).foregroundStyle(.secondary)
                            if file.origin == .imported { Text("取り込み").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                    .toggleStyle(.checkbox)
                    .disabled(picked.count == 2 && !picked.contains(file.id))
                    Spacer()
                    Button("詳細を見る") { sheet = .detail(file.id) }
                }
            }
            HStack {
                if !files.isEmpty {
                    Text("\(files.count) 件 · \(Formatting.bytes(Int64(files.reduce(0) { $0 + $1.bytes })))").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("取り込む…") { model.importFaultCut(name) }
                Button("比較する") { sheet = .compare(picked[0], picked[1]) }.disabled(picked.count != 2)
            }
            if !files.isEmpty {
                Text("2 件を選ぶと比較できます。詳細には、書き込みのあった場所と保存判定だけが入り、データの中身は入りません。仮想マシンを削除すると、詳細も消えます。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Disks kept after power cuts, for running a recovery again from the same bytes (docs/28 chapter 7).
struct FaultImageSection: View {
    @Environment(AppModel.self) private var model
    let name: String
    let images: [FaultCutImage.File]
    /// Whether a new disk takes the place of another.
    let attached: Bool
    @State private var creating: FaultCutImage.File?
    @State private var deleting: FaultCutImage.File?

    var body: some View {
        if !images.isEmpty {
            let blocker = model.faultDiskChangeBlocker(name)
            Section("電源断直後のディスク") {
                ForEach(images) { image in
                    HStack {
                        Text(image.modified, format: .dateTime.year().month().day().hour().minute().second()).monospacedDigit()
                        Text(image.id.uuidString.lowercased().prefix(8)).font(.caption.monospaced()).foregroundStyle(.secondary)
                        Text(Formatting.bytes(image.allocatedBytes)).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("この状態から試験用ディスクを作る…") { creating = image }.disabled(blocker != nil)
                        Button("削除…", role: .destructive) { deleting = image }
                    }
                }
                if let blocker { Text(blocker).font(.caption).foregroundStyle(.secondary) }
                Text("ID は電源断の詳細と同じです。容量には、元のディスクと共有している分も入ります。ゲストのデータが入っています。仮想マシンを削除すると、これらも消えます。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .alert("この状態から試験用ディスクを作りますか？", isPresented: Binding(get: { creating != nil }, set: { if !$0 { creating = nil } }),
                   presenting: creating) { image in
                Button("キャンセル", role: .cancel) {}
                Button("作成して付ける") { model.createFaultDisk(name, from: image.id) }
            } message: { _ in
                Text(attached
                    ? "電源断直後と同じ内容の、新しいディスクが付きます。今のディスクは外れ、設定タブに残ります。壊れたセクタは引き継ぎません。ゲストでの名前が変わります。"
                    : "電源断直後と同じ内容の、新しいディスクが付きます。壊れたセクタは引き継ぎません。ゲストでの名前は、付けたあとに表示します。")
            }
            .confirmationDialog("このディスクを削除しますか？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                presenting: deleting) { image in
                Button("削除", role: .destructive) { model.deleteFaultImage(name, image.id) }
            } message: { _ in
                Text("元に戻せません。このディスクから作った試験用ディスクは残ります。")
            }
        }
    }
}

struct FaultCutSheetView: View {
    @Environment(\.dismiss) private var dismiss
    let name: String
    let dir: URL
    let sheet: FaultCutSheet

    var body: some View {
        VStack(spacing: 0) {
            switch sheet {
            case .detail(let id): FaultCutDetailView(name: name, dir: dir, id: id)
            case .compare(let a, let b): FaultCutCompareView(dir: dir, a: a, b: b)
            }
            Divider()
            HStack {
                Spacer()
                Button("閉じる") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding()
        }
        .frame(width: 720, height: 620)
    }
}

private struct FaultCutDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let name: String
    let dir: URL
    let id: UUID
    @State private var loaded: FaultCutStore.Loaded?
    @State private var runs: [FaultCutComparison.Run] = []
    @State private var inHistory = true
    @State private var error: String?
    @State private var deleting = false
    @State private var keepsImage = false

    var body: some View {
        Form {
            if let loaded {
                summary(loaded)
                Section("ブロックごとの判定") {
                    if runs.isEmpty { Text("候補なし").foregroundStyle(.secondary) }
                    ForEach(runs, id: \.first) { FaultCutRunRow(run: $0, a: loaded.record) }
                }
            } else if let error {
                Text(error).foregroundStyle(.red)
            } else {
                ProgressView()
            }
        }
        .formStyle(.grouped)
        .task {
            do {
                let found = try await AppModel.loadFaultCut(dir, id)
                inHistory = await AppModel.faultCutInHistory(dir, id, found)
                runs = FaultCutComparison(found.record.entries, []).runs
                loaded = found
            } catch { self.error = model.diskErrorMessage(error) }
        }
        let blocker = loaded.map { model.faultReplayBlocker(name, id, $0) }
        if let blocker, let blocker { Text(blocker).font(.caption).foregroundStyle(.secondary).padding(.top) }
        HStack {
            Button("削除…", role: .destructive) { deleting = true }
            Button("詳細を書き出す…") { model.exportFaultCut(name, id) }.disabled(loaded == nil)
            Spacer()
            Toggle("電源断直後のディスクを残す", isOn: $keepsImage).toggleStyle(.checkbox).disabled(blocker != .some(nil))
            Button("この記録で再試験する…") {
                guard let loaded else { return }
                dismiss()
                model.armFault(name, loaded.record.replay(as: id, keepImage: keepsImage), seen: loaded)
            }
            .disabled(blocker != .some(nil))
        }
        .padding([.horizontal, .top])
        .confirmationDialog("この詳細を削除しますか？", isPresented: $deleting) {
            Button("削除", role: .destructive) {
                model.deleteFaultCut(name, id)
                dismiss()
            }
        } message: {
            Text("元に戻せません。この詳細での比較と再試験はできなくなります。")
        }
    }

    @ViewBuilder
    private func summary(_ loaded: FaultCutStore.Loaded) -> some View {
        let record = loaded.record
        Section("電源断の詳細") {
            LabeledContent("日時") { Text(record.date, format: .dateTime.year().month().day().hour().minute().second()) }
            LabeledContent("出所", value: loaded.origin == .imported ? String(localized: "取り込み") : String(localized: "この仮想マシンでの実行"))
            if !inHistory { Text("履歴との対応を確認できません。").font(.caption).foregroundStyle(.secondary) }
            LabeledContent("記録の ID") { CopyableText(text: id.uuidString.lowercased()) }
            LabeledContent("ディスク") { CopyableText(text: record.diskID.uuidString.lowercased()) }
            if let label = record.label { LabeledContent("指定", value: label) }
            LabeledContent("予約した時点の未保存の書き込み") { Text("\(record.situation.armedDirtyBytes) バイト") }
            LabeledContent("予約からの上限による書き戻し") { Text("\(record.situation.pressureFlushes) 回") }
            LabeledContent("嘘をついたフラッシュ") { Text("\(record.situation.liedFlushes) 回") }
            if let source = record.sourceSituation, source.differs(from: record.situation) {
                Text("再試験の元の記録とは、予約した時点の未保存の書き込み（元は \(source.armedDirtyBytes) バイト）、上限による書き戻し（元は \(source.pressureFlushes) 回）、壊れたセクタの表の更新番号（元は \(String(source.badSectorRevision))、今回は \(String(record.situation.badSectorRevision))）のどれかが違います。")
                    .font(.caption).foregroundStyle(.orange)
            }
            if let mismatch = record.mismatch { Text(mismatch.message(record.summary?.method)) }
            if let result = record.result {
                FaultCutRows(cut: result)
                if let dropped = record.droppedBytes { Text("破棄した書き込み \(dropped) バイト") }
            }
        }
    }
}

private struct FaultCutCompareView: View {
    @Environment(AppModel.self) private var model
    let dir: URL
    let a: UUID
    let b: UUID
    @State private var records: (a: FaultCutRecord, b: FaultCutRecord)?
    @State private var comparison: FaultCutComparison?
    @State private var error: String?

    var body: some View {
        Form {
            if let comparison, let records {
                Section("比較") {
                    LabeledContent("試験 A") { heading(records.a, a) }
                    LabeledContent("試験 B") { heading(records.b, b) }
                    LabeledContent("候補の一致度") {
                        Text(comparison.unionSectors == 0 ? String(localized: "候補なし") : Self.ratio(comparison.sharedSectors, comparison.unionSectors))
                    }
                    LabeledContent("共通する候補での判定の一致率") {
                        Text(comparison.comparesDecisions ? Self.ratio(comparison.agreeingSectors, comparison.sharedSectors) : String(localized: "比較できません"))
                    }
                    if records.a.diskID != records.b.diskID {
                        Text("別のディスクの記録です。番号が同じでも、同じデータとは限りません。").foregroundStyle(.orange)
                    }
                    if [records.a, records.b].contains(where: { $0.result != nil && $0.result?.persistedBytes == nil }) {
                        Text("書き戻しに失敗した記録があります。書き戻しに選んだものは比べられますが、ファイルに残ったかは分かりません。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                let same = comparison.runs.filter(\.isSame), different = comparison.runs.filter { !$0.isSame }
                Section("違いのあるブロック") {
                    if different.isEmpty { Text("違いはありません。").foregroundStyle(.secondary) }
                    ForEach(different, id: \.first) { FaultCutRunRow(run: $0, a: records.a, b: records.b) }
                }
                if !same.isEmpty {
                    Section("同じブロック") {
                        ForEach(same, id: \.first) { FaultCutRunRow(run: $0, a: records.a, b: records.b) }
                    }
                }
            } else if let error {
                Text(error).foregroundStyle(.red)
            } else {
                ProgressView()
            }
        }
        .formStyle(.grouped)
        .task {
            do {
                let pair = (a: try await AppModel.loadFaultCut(dir, a).record, b: try await AppModel.loadFaultCut(dir, b).record)
                guard pair.a.capacitySectors == pair.b.capacitySectors else {
                    error = String(localized: "ディスクの容量が違うため、比較できません。")
                    return
                }
                comparison = try pair.a.compared(to: pair.b)
                records = pair
            } catch { self.error = model.diskErrorMessage(error) }
        }
    }

    private func heading(_ record: FaultCutRecord, _ id: UUID) -> some View {
        VStack(alignment: .trailing) {
            Text(record.date, format: .dateTime.year().month().day().hour().minute().second())
            Text(id.uuidString.lowercased().prefix(8)).font(.caption.monospaced()).foregroundStyle(.secondary)
        }
    }

    private static func ratio(_ part: Int, _ whole: Int) -> String {
        let percent = (Double(part) / Double(whole)).formatted(.percent.precision(.fractionLength(0...1)))
        return String(localized: "\(percent)（\(part) / \(whole) セクタ）")
    }
}

/// Blocks next to each other with the same sectors and decision, open to the single sectors.
private struct FaultCutRunRow: View {
    let run: FaultCutComparison.Run
    let a: FaultCutRecord
    var b: FaultCutRecord?

    var body: some View {
        DisclosureGroup {
            ForEach(0..<run.blocks, id: \.self) { index in
                let block = run.first + Int64(index)
                LabeledContent(String(localized: "ブロック \(String(block))")) {
                    if b == nil {
                        Text(sectors(block, run.a))
                    } else {
                        VStack(alignment: .trailing) {
                            Text("A: \(sectors(block, run.a))")
                            Text("B: \(sectors(block, run.b))")
                        }
                    }
                }
                .font(.caption).monospacedDigit()
            }
        } label: {
            LabeledContent {
                if let b {
                    Text("A: \(decision(run.a, a)) · B: \(decision(run.b, b))")
                } else {
                    Text(decision(run.a, a))
                }
            } label: {
                Text(run.blocks == 1 ? String(run.first) : "\(String(run.first))〜\(String(run.last))").monospacedDigit()
            }
        }
    }

    private func decision(_ side: FaultCutComparison.Run.Side?, _ record: FaultCutRecord) -> String {
        guard let side else { return String(localized: "候補にない") }
        let known = record.result?.persistedBytes != nil
        let what = switch side.keep {
        case nil: String(localized: "判定なし")
        case true?: known ? String(localized: "書き戻した") : String(localized: "書き戻しに選んだ")
        case false?: known ? String(localized: "破棄した") : String(localized: "破棄に選んだ")
        }
        return side.dirtyMask == 255 ? what : String(localized: "\(what)（\(side.dirtyMask.nonzeroBitCount) セクタ）")
    }

    private func sectors(_ block: Int64, _ side: FaultCutComparison.Run.Side?) -> String {
        guard let mask = side?.dirtyMask else { return "—" }
        let first = block * Int64(FaultCutEntry.sectorsPerBlock)
        let numbers = mask == 255 ? "\(first)〜\(first + 7)"
            : (0..<Int64(8)).filter { mask & (1 << $0) != 0 }.map { String(first + $0) }.joined(separator: ", ")
        return String(localized: "セクタ \(numbers)")
    }
}

extension FaultCutStore.File {
    var shortID: String { String(id.uuidString.lowercased().prefix(8)) }
}

private extension FaultCutRecord {
    /// The condition in the words of a scenario's step.
    var label: String? { summary?.stepLabel }
    var summary: FaultSummary? { (try? condition.spec())?.summary }
}

extension FaultCutMismatch {
    /// `method`: how the cut would have chosen.
    func message(_ method: FaultCutMethod?) -> String {
        let detail = switch method {
        case .replay: String(localized: "記録にあって今回ない更新が \(missingSectors) セクタ、記録になくて今回ある更新が \(addedSectors) セクタありました。")
        case .fileBlocks: String(localized: "指定したファイルのブロックのうち、更新のないものが \(missingBlocks) 個、一部のセクタだけが更新されたものが \(changedBlocks) 個ありました。")
        default: String(localized: "指定したブロックのうち、更新のないものが \(missingBlocks) 個ありました。")
        }
        return String(localized: "電源断を見送りました。") + detail
    }
}

extension FaultSummary {
    /// "3074（セクタ 24592〜24599）" for each block, and how many more there are.
    static func blocksText(_ blocks: [Int64], count: Int) -> String {
        let each = blocks.map { String(localized: "ブロック \(String($0))（セクタ \(String($0 * 8))〜\(String($0 * 8 + 7))）") }
        let more = count > blocks.count ? [String(localized: "ほか \(count - blocks.count) 個")] : []
        return (each + more).formatted(.list(type: .and, width: .narrow))
    }

    /// The kind, with the amount for a delay and how a power cut chooses what to keep.
    var label: String {
        if base.kind == .delay, let delay = base.delayMilliseconds { return String(localized: "遅延 \(delay) ms") }
        guard let choice = choiceLabel else { return base.kind.title }
        return "\(base.kind.title) · \(choice)"
    }

    /// Nil for a plain power cut and for other faults.
    var choiceLabel: String? {
        let choice: String? = switch method {
        case .discardAll?: liesOnFlush ? String(localized: "すべて捨てる") : nil
        case .percentage(let percent, let seed)?: String(localized: "\(percent) % を残す（seed値 \(String(seed))）")
        case .fileBlocks(let percent, let seed, let name, let count)?:
            String(localized: "\(percent) % を残す（seed値 \(String(seed))、\(name) の \(count) ブロックはファイル内の位置で判定）")
        case .discardBlocks(_, let count)?: String(localized: "指定した \(count) ブロックを捨てる")
        case .replay?: String(localized: "記録から再試験")
        case nil: nil
        }
        return choice.map { liesOnFlush ? String(localized: "フラッシュに嘘をつく · \($0)") : $0 }
    }

    /// With the trigger and the duration, for a list of steps.
    var stepLabel: String {
        let trigger = switch base.trigger {
        case .immediate: String(localized: "すぐに発動")
        case .afterWrites(let n): String(localized: "書き込み \(n) 回で発動")
        case .afterFlushes(let n): String(localized: "フラッシュ \(n) 回で発動")
        }
        guard base.kind != .powerCut, let seconds = base.seconds else { return "\(label) · \(trigger)" }
        return String(localized: "\(label) · \(trigger) · \(seconds) 秒")
    }
}
