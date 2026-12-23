import LimaKit
import SwiftUI
import UniformTypeIdentifiers

/// Shared by Settings and the fault tab. The guest's /dev/vdX name can change between boots.
struct FaultDiskDetails: View {
    let instance: LimaInstance
    let id: UUID

    var body: some View {
        let url = FaultDiskImage.url(instanceDir: instance.instanceDir, id: id)
        let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        LabeledContent("サイズ", value: Formatting.bytes(size.map(Int64.init)))
        LabeledContent("ゲストでの名前") {
            CopyableText(text: FaultDiskRequest.guestPath(for: id))
        }
    }
}

struct FaultTab: View {
    @Environment(AppModel.self) private var model
    let instance: LimaInstance
    @State private var sheet: FaultCutSheet?

    var body: some View {
        let name = instance.name
        let files = model.faultCuts(name), records = Set(files.map(\.id))
        let runtime = model.faultDiskStates[name]
        let id = model.faultDiskID(name)
        let events = model.faultEvents(name)
        // A scenario whose driver ended before it did has no end record. Mark its newest event,
        // which is on screen even when the start has scrolled out of the list (newest first).
        // By run and scenario: the driver tells request IDs apart only within one run.
        let ended = Set(events.compactMap { event in event.kind == .scenarioEnded ? event.scenario.map { event.runID + " " + $0.id } : nil })
        let running = runtime?.status.flatMap { status in status.scenario?.result == nil ? status.scenario.map { status.runID + " " + $0.id } : nil }
        // While the VM runs, only the driver's answer tells whether a scenario is still going.
        let known = !instance.isRunning || runtime?.attached == false || (runtime?.status != nil && runtime?.unreachable == false)
        let endUnknown: Set<Int> = {
            guard known else { return [] }
            var seen: Set<String> = [], marked: Set<Int> = []
            for (index, event) in events.enumerated() {
                guard let scenario = event.scenario else { continue }
                let id = event.runID + " " + scenario.id
                guard seen.insert(id).inserted, !ended.contains(id), id != running else { continue }
                marked.insert(index)
            }
            return marked
        }()
        Form {
            if instance.isRunning, runtime?.attached == true || id != nil {
                // While running, show the disk the driver attached; the config may have changed since.
                liveDisk(id: runtime?.status?.badSectors?.diskID ?? id, runtime: runtime, records: records)
            } else if let id {
                Section("障害を入れられるディスク") {
                    FaultDiskDetails(instance: instance, id: id)
                }
            }
            if id != nil || (instance.isRunning && runtime?.attached == true) {
                BadSectorSection(instance: instance)
            }
            FaultCutSection(name: name, files: files, sheet: $sheet)
            FaultImageSection(name: name, images: model.faultImages(name), attached: id != nil)
            Section("記録") {
                if events.isEmpty {
                    Text("まだ記録はありません。").foregroundStyle(.secondary)
                }
                ForEach(events.indices, id: \.self) { index in
                    FaultEventRow(event: events[index], endUnknown: endUnknown.contains(index), records: records, sheet: $sheet)
                }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $sheet) { FaultCutSheetView(name: name, dir: instance.instanceDir, sheet: $0) }
        .onAppear { model.watchFaultDisk(name) }
        .onDisappear { model.watchFaultDisk(nil) }
    }

    @ViewBuilder
    private func liveDisk(id: UUID?, runtime: AppModel.FaultDiskRuntime?, records: Set<UUID>) -> some View {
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
            if let scenario = status.scenario {
                FaultScenarioStatusSection(name: instance.name, scenario: scenario)
            }
            if status.phase == .idle, status.scenario?.result != nil || status.scenario == nil {
                if model.isPaused(instance.name) {
                    Text("仮想マシンを再開すると障害を予約できます。").foregroundStyle(.secondary)
                } else {
                    FaultArmSection(name: instance.name, flushNegotiated: status.flushNegotiated)
                        .id(status.flushNegotiated)
                }
            }
            if let event = status.lastEvent {
                Section("直近の結果") { FaultEventRow(event: event, records: records, sheet: $sheet) }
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
                if let fault = status.armedFault, status.phase != .cut { Text(fault.label) }
                Spacer()
                // A scenario is cancelled as a whole, in its own section.
                if status.phase == .armed || status.phase == .active, status.scenario?.result != nil || status.scenario == nil {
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
            if status.phase == .armed, status.armedFault?.liesOnFlush == true {
                LabeledContent("嘘をついたフラッシュ") { Text("\(status.counts.liedFlushes) 回").monospacedDigit() }
                if let armed = status.armedCache {
                    LabeledContent("予約からの上限による書き戻し") { Text("\(status.pressureFlushes - armed.pressureFlushes) 回").monospacedDigit() }
                }
            }
            // Kept across a clear and a new lying arm, until a write-back succeeds.
            if status.liedSinceSync == true {
                Text("フラッシュに嘘をついたあと、キャッシュ全体の書き戻しがまだ成功していません。嘘のないフラッシュか、キャッシュの上限による書き戻しが成功すると、その時点のキャッシュの内容がファイルに保存されます。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            LabeledContent("キャッシュに残っている書き込み") { Text("\(status.dirtyBytes) バイト") }
            LabeledContent("キャッシュの上限による書き戻し") { Text("\(status.pressureFlushes) 回") }
        }
    }
}

private struct FaultArmSection: View {
    @Environment(AppModel.self) private var model
    let name: String
    let flushNegotiated: Bool
    @State private var delayText = String(DiskFaultSpec.defaultDelayMilliseconds)
    @State private var seedText = "0"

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
            Picker("指定のしかた", selection: scenarioMode) {
                Text("1 件").tag(false)
                Text("シナリオ").tag(true)
            }
            .pickerStyle(.segmented)
            if scenarioMode.wrappedValue {
                FaultScenarioForm(name: name, flushNegotiated: flushNegotiated, blocked: blocked)
            } else {
                singleFault(form: form, spec: spec, blocked: blocked)
            }
        }
        // The kept form changes with the key too (a record written or replaced while the tab is open).
        .onAppear(perform: loadTexts)
        .onChange(of: model.faultArmKey(name), loadTexts)
    }

    private func loadTexts() {
        delayText = String(form.wrappedValue.delayMilliseconds)
        seedText = String(form.wrappedValue.seed)
    }

    private var scenarioMode: Binding<Bool> {
        let key = model.faultArmKey(name)
        return Binding(get: { model.faultScenarioModes.contains(key) },
                       set: { if $0 { model.faultScenarioModes.insert(key) } else { model.faultScenarioModes.remove(key) } })
    }

    @ViewBuilder
    private func singleFault(form: FaultArmForm, spec: DiskFaultSpec?, blocked: Bool) -> some View {
            Picker("種類", selection: self.form.kind) {
                ForEach(FaultArmForm.kinds(flushNegotiated: flushNegotiated), id: \.self) { kind in
                    Text(kind.title).tag(kind)
                }
            }
            if form.kind == .powerCut {
                lieFields(form)
                recordFields(form)
            }
            Picker("発動の条件", selection: self.form.trigger) {
                ForEach(form.triggers(flushNegotiated: flushNegotiated), id: \.self) { trigger in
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
            // A seed that isn't a number keeps the last valid one in the form, so check the text too.
            let badSeed = form.kind == .powerCut && form.liesOnFlush && form.dropped == .some && FaultArmForm.seed(seedText) == nil
            Button(form.trigger == .immediate ? "発動" : "予約") {
                if let spec { model.armFault(name, spec) }
            }
            .disabled(spec == nil || blocked || badSeed)
            if blocked {
                Text("処理中は障害を予約したり発動したりできません。").font(.caption).foregroundStyle(.secondary)
            }
    }
}

extension FaultArmSection {
    @ViewBuilder
    fileprivate func lieFields(_ form: FaultArmForm) -> some View {
        Toggle("フラッシュに嘘をつく", isOn: self.form.liesOnFlush)
        if form.liesOnFlush {
            Picker("電源断で残す書き込み", selection: self.form.dropped) {
                Text("すべて捨てる").tag(FaultArmForm.Dropped.all)
                Text("一部を残す").tag(FaultArmForm.Dropped.some)
                Text("破棄するブロックを指定する").tag(FaultArmForm.Dropped.listed)
            }
            if form.dropped == .some {
                Stepper(value: self.form.keepPercent, in: DiskFaultSpec.LieOnFlush.keepRange.lowerBound + 1...DiskFaultSpec.LieOnFlush.keepRange.upperBound) {
                    LabeledContent("残す割合") { Text("\(form.keepPercent) %").monospacedDigit() }
                }
                TextField("乱数の seed値", text: $seedText)
                    .onChange(of: seedText) { if let seed = FaultArmForm.seed(seedText) { self.form.wrappedValue.seed = seed } }
                if FaultArmForm.seed(seedText) == nil {
                    Text("seed値には 0〜4294967295 の整数（半角）を入力してください。").font(.caption).foregroundStyle(.red)
                }
            }
            if form.dropped == .listed {
                TextField("破棄するブロック", text: self.form.blocksText, prompt: Text(verbatim: "3074, 3075"))
                if let blocks = FaultArmForm.blocks(form.blocksText) {
                    Text("\(FaultSummary.blocksText(Array(blocks.prefix(8)), count: blocks.count))で更新された部分だけを破棄します。ほかの更新は書き戻します。更新のないブロックが 1 つでもあれば、電源断を見送ります。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("4 KiB のブロックの番号を、「,」で区切って半角の整数で入力してください（1〜1,024 個、重複なし）。ディスクの先頭のブロックが 0 です。")
                        .font(.caption).foregroundStyle(form.blocksText.isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                }
            }
            Text("電源断を予約してから発動するまで、ゲストのフラッシュに成功と答え、書き込みをファイルに書き戻しません。一部を残すときは、4 KiB のブロックごとに、seed値とブロックの番号で残すかを決めます。割合と seed値が同じなら、電源断のときにキャッシュにある同じブロックについて、同じ判断になります。予約中でも、次の書き込みでキャッシュが上限（64 MiB）を超えるときは、その書き込みの前にキャッシュ全体がファイルに書き戻されます。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    fileprivate func recordFields(_ form: FaultArmForm) -> some View {
        Toggle("ブロックごとに記録する", isOn: form.alwaysRecords ? .constant(true) : self.form.recordsCut).disabled(form.alwaysRecords)
        Toggle(isOn: self.form.keepsImage) {
            Text("電源断直後のディスクを残す")
            Text("復旧処理が動く前の、このディスクの複製を残します。ゲストのデータが入ります。同じ内容のディスクを、あとから何度でも作れます。")
        }
        if form.recordsCut || form.alwaysRecords, !form.liesOnFlush, form.trigger == .afterFlushes {
            Text("フラッシュに嘘をつかずにフラッシュの回数で発動すると、直前のフラッシュで書き戻しが済むため、候補は 0 件になります。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Faults in order, written as YAML (docs/27 chapter 11). Checked here, then again by the driver.
private struct FaultScenarioForm: View {
    @Environment(AppModel.self) private var model
    let name: String
    let flushNegotiated: Bool
    let blocked: Bool
    @State private var importing = false
    @State private var importError: String?

    private var draft: Binding<String> {
        let key = model.faultArmKey(name)
        return Binding(get: { model.faultScenarioDrafts[key] ?? Self.example },
                       set: { [model, name] text in
                           // A look at the guest files belongs to the text it was started for. Cancel
                           // here, not in onChange, which can run after the look has finished. As
                           // bytes: "é" and "e" with a combining accent are equal strings but different paths.
                           if Data((model.faultScenarioDrafts[key] ?? Self.example).utf8) != Data(text.utf8),
                              model.faultScenarioProbe?.forJob != true {
                               model.cancelFaultScenarioProbe(name)
                           }
                           model.faultScenarioDrafts[key] = text
                       })
    }

    private static let example = """
        steps:
          - kind: ioError
            seconds: 5
          - waitSeconds: 10
          - kind: delay
            delayMilliseconds: 500
            seconds: 20

        """

    var body: some View {
        // Checked on every edit, so a result never describes an older text.
        let result = Result { () throws(FaultScenario.Problem) in try FaultScenarioDraft.parse(yaml: draft.wrappedValue, flushNegotiated: flushNegotiated) }
        let probing = model.faultScenarioProbe?.name == name
        TextEditor(text: draft)
            .font(.body.monospaced())
            .frame(minHeight: 160)
            .accessibilityLabel("シナリオ")
        HStack {
            Button("ファイルから読み込む…") { importing = true }
            Spacer()
            if probing {
                ProgressView().controlSize(.small)
                Text("ゲストのファイルを調べています…").font(.caption).foregroundStyle(.secondary)
                Button("中止") { model.cancelFaultScenarioProbe(name) }
            }
            Button("開始") {
                if case .success(let scenario) = result { model.startFaultScenario(name, scenario) }
            }
            .disabled(blocked || !model.canStartFaultScenario || (try? result.get()) == nil)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.yaml, .plainText]) { load($0) }
        if let importError {
            Text(importError).font(.caption).foregroundStyle(.red)
        }
        switch result {
        case .success(let scenario):
            ForEach(scenario.steps.indices, id: \.self) { index in
                LabeledContent(String(localized: "手順 \(index + 1)"), value: scenario.steps[index].label)
            }
            if scenario.endsInPowerCut {
                Text("最後の手順の電源断で、仮想マシン全体が強制停止されます。開始するときに確かめます。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if scenario.addsBadSectors {
                Text("足した壊れたセクタは、シナリオが終わっても残ります。ゲストのファイルは、開始のときと、確かめて開始するときの 2 回調べます。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .failure(let problem):
            Text(problem.message).font(.caption).foregroundStyle(.red)
        }
        Text("手順を上から順に実行します。障害の手順は、発動して継続時間が過ぎると次へ進みます。30 分以内に発動しなければ、そこで終わります。waitSeconds は障害を入れずに待つ手順です（1〜3,600 秒）。電源断は最後の手順にだけ置けます。")
            .font(.caption).foregroundStyle(.secondary)
        if blocked {
            Text("処理中はシナリオを開始できません。").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func load(_ picked: Result<URL, Error>) {
        importError = nil
        do {
            let url = try picked.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            // The control socket takes 64 KiB a request; a scenario of 64 steps is far smaller.
            // Read one byte past the limit, not the whole file.
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: FaultScenario.byteLimit + 1) ?? Data()
            guard data.count <= FaultScenario.byteLimit, let text = String(data: data, encoding: .utf8) else {
                importError = String(localized: "32 KiB 以下の UTF-8 のテキストファイルを選んでください。")
                return
            }
            draft.wrappedValue = text
        } catch {
            importError = error.localizedDescription
        }
    }
}

/// The scenario running, or the last one this boot.
private struct FaultScenarioStatusSection: View {
    @Environment(AppModel.self) private var model
    let name: String
    let scenario: FaultScenarioStatus

    var body: some View {
        Section("シナリオ") {
            HStack {
                if let result = scenario.result {
                    Text(result.title).fontWeight(.medium)
                } else {
                    Text("手順 \(scenario.step) / \(scenario.total)").fontWeight(.medium).monospacedDigit()
                }
                Spacer()
                if scenario.result == nil {
                    Button("シナリオを中止") { model.cancelFaultScenario(name) }
                }
            }
            if let seconds = scenario.waitRemainingSeconds {
                LabeledContent("待ちの残り時間") { Text("\(seconds) 秒").monospacedDigit() }
            }
            if scenario.result != nil {
                // The step running when it ended, not the number of steps finished.
                LabeledContent("終わった時点の手順") { Text("\(scenario.step) / \(scenario.total)").monospacedDigit() }
            }
            if let failure = scenario.failure {
                Text(failure).font(.caption).foregroundStyle(.secondary)
            }
            if model.isPaused(name), scenario.result == nil {
                Text("一時停止のあいだは次の手順に進みません。").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

extension FaultScenarioDraft.Step {
    var label: String {
        switch self {
        case .ready(let step): return step.label
        case .badSectors(let kind, .ranges(let ranges)):
            return String(localized: "壊れたセクタを足す · \(kind.title) · \(Self.sectors(ranges))")
        case .badSectors(let kind, .file(let file)):
            let place = switch (file.offset, file.length) {
            case (0, nil): file.path
            case (let offset, nil): String(localized: "\(file.path)（\(String(offset)) バイト目から末尾まで）")
            case (let offset, let length?): String(localized: "\(file.path)（\(String(offset)) バイト目から \(String(length)) バイト）")
            }
            return String(localized: "壊れたセクタを足す · \(kind.title) · \(place) · セクタは開始のときに調べる")
        }
    }

    static func sectors(_ unmerged: [SectorRange]) -> String {
        // As the table will keep them: overlapping ranges count once.
        let ranges = SectorRange.merged(unmerged)
        let total = String(ranges.reduce(0) { $0 &+ $1.count })
        guard ranges.count == 1, let range = ranges.first else {
            return String(localized: "\(ranges.count) 個の範囲、\(total) セクタ")
        }
        return String(localized: "セクタ \(String(range.start))〜\(String(range.start &+ (range.count &- 1)))（\(total) 個）")
    }
}

extension FaultScenario.Step {
    var label: String {
        switch self {
        case .addBadSectors(let entry):
            return String(localized: "壊れたセクタを足す · \(entry.kind.title) · \(FaultScenarioDraft.Step.sectors(entry.ranges))")
        case .wait(let seconds): return String(localized: "\(seconds) 秒待つ")
        case .fault(let spec):
            return spec.summary.stepLabel
        }
    }
}

extension FaultScenario.Problem {
    var message: String {
        switch self {
        case .syntax(let detail): String(localized: "YAML を読めません: \(detail)")
        case .stepCount(let count): String(localized: "手順は 1〜64 個にしてください（いまは \(count) 個）。")
        case .invalid(let step, let detail): String(localized: "手順 \(step): \(detail)")
        case .waitRange(let step): String(localized: "手順 \(step): waitSeconds は 1〜3,600 にしてください。")
        case .powerCutNotLast(let step): String(localized: "手順 \(step): 電源断は最後の手順にだけ置けます。")
        case .needsFlush(let step):
            String(localized: "手順 \(step): ゲストがフラッシュを使わないため、電源断とフラッシュ回数の条件は使えません。")
        }
    }
}

private extension FaultScenarioRun.Result {
    var title: String {
        switch self {
        case .finished: String(localized: "すべての手順を終えました")
        case .powerCut: String(localized: "電源断で終わりました")
        case .cancelled: String(localized: "中止しました")
        case .triggerNotMet: String(localized: "30 分以内に発動の条件を満たさず、終わりました")
        case .vmStopped: String(localized: "仮想マシンの停止で終わりました")
        case .reset: String(localized: "ゲストの再起動で終わりました")
        case .failed: String(localized: "手順を始められず、終わりました")
        }
    }
}

extension DiskFaultSpec.Kind {
    var title: String {
        switch self {
        case .ioError: String(localized: "I/O エラー")
        case .hold: String(localized: "応答の停止")
        case .powerCut: String(localized: "電源断")
        case .delay: String(localized: "遅延")
        }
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

/// What a lying power cut kept, and the values to compare two runs by.
struct FaultCutRows: View {
    let cut: FaultDiskCutResult

    var body: some View {
        Text("キャッシュに残っていた書き込み \(cut.candidateBytes) バイト（\(cut.candidateBlocks) ブロック）")
        switch cut.writeBack {
        case .none: Text("書き戻した書き込みはありません。")
        case .succeeded: Text("書き戻した書き込み \(cut.selectedBytes) バイト（\(cut.selectedBlocks) ブロック）")
        case .failed: Text("書き戻しに失敗しました。ファイルに残った量は分かりません。")
        }
        if cut.persistedBytes == nil, cut.writeBack != .failed {
            Text("電源断の前の書き戻しに失敗していたため、ファイルに残った量は分かりません。")
        }
        if let ms = cut.writeBackMilliseconds {
            Text("選んで書き戻すまで \(ms) ms").font(.caption).foregroundStyle(.secondary)
        }
        LabeledContent("候補の比較用の値") { CopyableText(text: cut.candidateDigest) }.font(.caption)
        LabeledContent("書き戻しに選んだものの比較用の値") { CopyableText(text: cut.selectedDigest) }.font(.caption)
    }
}

private struct FaultEventRow: View {
    let event: DiskFaultEvent
    var endUnknown = false
    /// The IDs of the records that are there.
    let records: Set<UUID>
    @Binding var sheet: FaultCutSheet?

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
        case .scenarioStarted: String(localized: "シナリオを開始")
        case .scenarioEnded: String(localized: "シナリオの終了")
        case .cutImage: event.cutInfo?.imageError == nil ? String(localized: "電源断直後のディスクを残した") : String(localized: "電源断直後のディスクを残せませんでした")
        }
    }

    var body: some View {
        let counts = event.counts
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(event.date, format: .dateTime.year().month().day().hour().minute().second())
                    .monospacedDigit().foregroundStyle(.secondary)
                Text(title).fontWeight(.medium)
                if let fault = event.armedFault, event.kind != .powerCut { Text(fault.label) }
            }
            if event.kind == .powerCut, let fault = event.armedFault, fault.liesOnFlush, let choice = fault.choiceLabel {
                Text("\(choice) · 嘘をついたフラッシュ \(counts.liedFlushes) 回")
                if let armed = event.armedCache, let pressure = event.pressureFlushes {
                    Text("予約からの上限による書き戻し \(pressure - armed.pressureFlushes) 回").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let cut = event.cut {
                FaultCutRows(cut: cut)
            }
            if let pressure = event.pressureFlushes {
                if let dropped = event.droppedBytes {
                    Text("破棄した書き込み \(dropped) バイト · キャッシュの上限による書き戻し \(pressure) 回")
                } else {
                    // A failed write-back may have put part of the cache in the file.
                    Text("破棄した書き込みの量は不明 · キャッシュの上限による書き戻し \(pressure) 回")
                }
                if event.armedFault?.liesOnFlush == true {
                    // Lied flushes were answered as successful but not synced.
                    if let number = counts.lastSyncedFlush {
                        Text("最後に実際に同期したフラッシュの要求番号は \(number) です。")
                    } else {
                        Text("この起動で実際に同期したフラッシュはありません。")
                    }
                } else if let number = counts.lastSuccessfulFlush {
                    Text("最後に成功したフラッシュの要求番号は \(number) です。")
                }
            }
            if let info = event.cutInfo {
                if let mismatch = info.mismatch { Text(mismatch.message(event.armedFault?.method)) }
                if let id = info.recordID {
                    if records.contains(id) {
                        Button("詳細を見る") { sheet = .detail(id) }
                    } else {
                        Text("詳細なし").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let error = info.imageError { Text(error).foregroundStyle(.orange) }
                if let error = info.saveError {
                    Text("ブロックごとの詳細を保存できませんでした: \(error)").foregroundStyle(.orange)
                }
            }
            if let scenario = event.scenario {
                if let result = scenario.result {
                    Text("シナリオ: \(result.title)（手順 \(scenario.step) / \(scenario.total)）")
                } else if scenario.step > 0 {
                    Text("シナリオの手順 \(scenario.step) / \(scenario.total)").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("シナリオ（\(scenario.total) 手順）").font(.caption).foregroundStyle(.secondary)
                }
                if endUnknown {
                    Text("このシナリオの終わりを確かめられません（ドライバーが途中で終了したとみられます）。")
                        .font(.caption).foregroundStyle(.secondary)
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
