import LimaKit
import SwiftUI

/// The Settings section for a VM's virtual board (docs/30). Like the fault disk, it changes the
/// saved configuration at once, so never on top of a draft.
@available(macOS 27, *)
struct BoardSection: View {
    @Environment(AppModel.self) private var model
    let instance: LimaInstance
    let isDirty: Bool
    /// Changes when the tab reads the settings again; the definition is read along with them.
    let loads: Int
    /// Nil without a board.
    @State private var file: Result<(definition: BoardDefinition, isComplete: Bool), any Error>?
    @State private var editing: Editing?
    @State private var confirmsRemoval = false
    @State private var writesFirmware = false
    /// The boards on this Mac, by serial number.
    @State private var connected: [String: USBBoard.Kind] = [:]

    private struct Editing: Identifiable {
        let id = UUID()
        let instance: LimaInstance
        let draft: BoardDraft
        let isNew: Bool
    }

    var body: some View {
        let blocker = isDirty ? String(localized: "設定を保存するか、元に戻してから変更してください。") : model.boardChangeBlocker(instance.name)
        Section("仮想 I2C・GPIO") {
            if instance.hasBoard {
                switch file {
                case .success(let (definition, isComplete)):
                    LabeledContent("構成", value: Self.summary(definition))
                    if !isComplete {
                        note(Text("定義のファイルに、この HanaLima では編集できない内容があります。"))
                    }
                case .failure(let error): Label(AppModel.boardMessage(error), systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                case nil: EmptyView()
                }
                hardware(blocker)
                HStack {
                    Button("編集…") {
                        load()
                        if case .success(let (definition, true)) = file { editing = Editing(instance: instance, draft: BoardDraft(definition), isNew: false) }
                    }
                    .disabled(!isEditable)
                    Button("外す…", role: .destructive) { confirmsRemoval = true }
                }
                .disabled(blocker != nil)
            } else {
                note(Text("Linux の標準のドライバーで使える、模擬の I2C の部品と GPIO の線を付けます。"))
                Button("追加…") { editing = Editing(instance: instance, draft: .first, isNew: true) }
                    .disabled(blocker != nil)
            }
            if let blocker { note(Text(blocker)) }
        }
        .onAppear {
            load()
            #if DEBUG
            if DebugSnapshot.env["HANALIMA_SNAPSHOT_BOARD"] == "firmware" { writesFirmware = true }
            if DebugSnapshot.env["HANALIMA_SNAPSHOT_BOARD"] == "1" {
                editing = Editing(instance: instance, draft: (try? file?.get()).map { BoardDraft($0.definition) } ?? .first, isNew: !instance.hasBoard)
            }
            #endif
        }
        .onChange(of: loads) { load() }
        .task(id: instance.hasBoard) {
            while instance.hasBoard, !Task.isCancelled {
                let found = await Self.findBoards()
                if found != connected { connected = found }
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .sheet(item: $editing) {
            BoardEditorSheet(instance: $0.instance, draft: $0.draft, isNew: $0.isNew, board: model.usbBoards[instance.name].flatMap { connected[$0] })
        }
        .sheet(isPresented: $writesFirmware) { AtomS3WriterSheet() }
        .alert("「\(instance.name)」から仮想 I2C・GPIO を外しますか？", isPresented: $confirmsRemoval) {
            Button("キャンセル", role: .cancel) {}
            Button("外す", role: .destructive) {
                Task { await model.changeBoard(of: instance, .remove) }  // The tab's banner shows a failure.
            }
            .disabled(blocker != nil)
        } message: {
            Text("部品と GPIO の線の定義と、再生用の記録も削除されます。この操作は取り消せません。")
        }
    }

    @concurrent private nonisolated static func findBoards() async -> [String: USBBoard.Kind] { USBBoard.connected().mapValues(\.kind) }

    @ViewBuilder private func hardware(_ blocker: String?) -> some View {
        let chosen = model.usbBoards[instance.name]
        let definition = (try? file?.get())?.definition, real = definition?.real ?? []
        let hasStarted = USBTarget(instanceDir: instance.instanceDir) != nil
        LabeledContent("実物の I2C・GPIO（USB の基板）") {
            Menu {
                Button("なし") { choose(nil) }
                Divider()
                ForEach(connected.sorted { $0.key < $1.key }, id: \.key) { serial, kind in
                    let user = model.usbBoards.first { $0.value == serial && $0.key != instance.name }?.key
                    Button { choose(serial) } label: {
                        if let user { Text("\(kind.name) \(serial)（「\(user)」が使用）") } else { Text(verbatim: "\(kind.name) \(serial)") }
                    }
                    .disabled(user != nil)
                }
            } label: {
                if let chosen { Text(verbatim: [connected[chosen]?.name, chosen].compactMap(\.self).joined(separator: " ")) } else { Text("なし") }
            }
            .fixedSize()
            .disabled(blocker != nil || !hasStarted)
        }
        LabeledContent("基板（RP2040-Zero）のファームウェア") {
            Button("Finder で表示") {
                guard let file = Bundle.main.url(forResource: "HanaLima-RP2040-Zero", withExtension: "uf2", subdirectory: "Firmware") else { return }
                NSWorkspace.shared.activateFileViewerSelecting([file])
            }
        }
        LabeledContent("基板（AtomS3 Lite）のファームウェア") {
            Button("書き込む…") { writesFirmware = true }
        }
        if connected.isEmpty {
            note(Text("RP2040-Zero の BOOT ボタンを押しながら USB で Mac につなぎ、現れたディスク「RPI-RP2」に、「Finder で表示」のファイルをコピーしてください。"))
        }
        if let chosen {
            if let kind = connected[chosen] {
                PinMismatch(gpio: definition?.gpio, board: kind)
            } else {
                Label("この基板は、いま Mac につながっていません。", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
            if let pins = definition?.gpio?.board, let board = connected[chosen], pins != board {
                EmptyView()  // PinMismatch says that nothing gets there.
            } else if let pin = definition?.clockLine {
                note(Text("\(pin.label) を線に使っているので、I2C の通信は基板に届きません。基板を使う仮想マシンは一時停止できません。"))
            } else {
                note(Text("「実物を使う」にした部品と、部品を追加していないアドレスへの通信は、基板の実物の部品に届きます。基板を使う仮想マシンは一時停止できません。"))
                Label("Linux のバージョンによっては、部品の応答を待つプログラムを Ctrl-C や kill で止めると、ゲストのメモリが壊れることがあります。",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
        } else if !real.isEmpty {
            Label("「実物を使う」にした部品があります。USB の基板を選ぶまで、その部品への通信は失敗します。", systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange)
        }
        if !hasStarted {
            note(Text("仮想マシンを一度起動すると、USB の基板を選べます。"))
        }
    }

    private func choose(_ serial: String?) {
        guard !isDirty, model.boardChangeBlocker(instance.name) == nil else { return }
        if let failure = model.assignUSBBoard(serial, to: instance) {
            model.alert = AppModel.AlertMessage(title: String(localized: "USB の基板を変更できませんでした"), message: failure)
        }
    }

    private var isEditable: Bool {
        if case .success(let (_, isComplete)) = file { isComplete } else { false }
    }

    private func load() {
        guard instance.hasBoard else { file = nil; return }
        file = Result {
            guard let id = instance.boardID else { throw BoardDefinition.Problem.missing }
            return try BoardDefinition.read(instanceDir: instance.instanceDir, id: id)
        }
    }

    private func note(_ text: Text) -> some View { text.font(.caption).foregroundStyle(.secondary) }

    private static func summary(_ definition: BoardDefinition) -> String {
        let parts = (definition.i2c?.count ?? 0) + (definition.parts?.count ?? 0), lines = definition.gpio?.lines.count ?? 0, wires = definition.gpio?.wires?.count ?? 0
        return String(localized: "I2C の部品：\(parts)、GPIO の線：\(lines)、配線：\(wires)")
    }
}

/// Says so when the lines' pins aren't those of the VM's board, which the driver doesn't use then.
private struct PinMismatch: View {
    let gpio: BoardDefinition.GPIO?
    let board: USBBoard.Kind

    var body: some View {
        if let pins = gpio?.board, pins != board {
            Label("GPIO の線が \(pins.name) の端子につながっていますが、選んだ基板は \(board.name) です。端子を選び直すまで、この基板は使えません。",
                  systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange)
        }
    }
}

private struct BoardEditorSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let instance: LimaInstance
    @State var draft: BoardDraft
    let isNew: Bool
    /// The VM's USB board, when it is connected.
    let board: USBBoard.Kind?
    @State private var isSaving = false
    @State private var failure: String?
    @State private var isImporting = false

    var body: some View {
        let result = Result { () throws(BoardDefinition.Problem) in try draft.definition() }
        VStack(alignment: .leading, spacing: 12) {
            Text(isNew ? "仮想 I2C・GPIO の追加" : "仮想 I2C・GPIO の編集").font(.headline)
                .padding([.top, .horizontal], 20)
            Form {
                Section {
                    ForEach($draft.sensors) { $sensor in SensorEditorRow(draft: $draft, sensor: $sensor) }
                    Button("センサーを追加", systemImage: "plus") { draft.addSensor() }
                        .disabled(draft.freeAddress == nil)
                } header: {
                    Text("温度センサー（TMP117）")
                } footer: {
                    Text("温度は起動したときの値です。実行中は「基板」タブで変えられます。")
                }
                Section {
                    ForEach($draft.parts) { $part in PartEditorRows(draft: $draft, part: $part) { export(part) } }
                    Menu("部品を追加") {
                        ForEach(Self.bundled, id: \.self) { url in
                            Button { add(url) } label: { Text(verbatim: url.deletingPathExtension().lastPathComponent) }
                        }
                        Divider()
                        Button("YAML のファイルから読み込む…") { isImporting = true }
                    }
                    .fixedSize()
                } header: {
                    Text("定義した部品")
                } footer: {
                    Text("レジスターか命令の表と、測定値を YAML のファイルに書いた部品です。ファイルの中身を写すので、元のファイルを変えたときは読み込み直してください。「実物を使う」にすると、定義を残したまま、そのアドレスへの通信を USB の基板の部品に渡します。基板は、保存したあとに設定タブの「実物の I2C・GPIO（USB の基板）」で選びます。「基板」タブの一覧の「意味」は、実物の部品でも定義から読み取ります。")
                }
                Section {
                    ForEach(Array(draft.lines.enumerated()), id: \.element.id) { LineEditorRow(draft: $draft, number: $0, line: $1) }
                    Button("線を追加", systemImage: "plus") { draft.addLine() }
                        .disabled(draft.lines.count >= BoardDefinition.maxLines)
                    if let board { PinMismatch(gpio: try? result.get().gpio, board: board) }
                } header: {
                    Text("GPIO の線")
                } footer: {
                    Text("配線した 2 本の線は、片方の出力をもう片方で読めます。線を USB の基板の端子につなぐと、実物の部品とやり取りできます。端子は 1 種類の基板から選びます。AtomS3 Lite の G1 を選ぶと、差し込み口を GPIO に使うので、実物の I2C は使えなくなります。基板との接続が切れると、端子の出力は解除されます。並べ替えると、ゲストで使う線の番号が変わります。")
                }
            }
            .formStyle(.grouped)
            .disabled(isSaving)
            HStack {
                if let message = failure ?? problem(in: result) {
                    Label(message, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if isSaving { ProgressView().controlSize(.small) }
                Button("キャンセル", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isSaving)
                Button(isNew ? "追加" : "保存") {
                    if case .success(let definition) = result { save(definition) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(isSaving || problem(in: result) != nil)
            }
            .padding([.bottom, .horizontal], 20)
        }
        .frame(width: 600, height: 600)
        .onChange(of: draft) { failure = nil }
        .interactiveDismissDisabled(isSaving)
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.yaml, .plainText]) {
            switch $0 {
            case .success(let url): add(url)
            case .failure(let error): failure = error.localizedDescription
            }
        }
        #if DEBUG
        .task { if let path = DebugSnapshot.env["HANALIMA_SNAPSHOT_BOARD_IMPORT"] { add(URL(filePath: path)) } }
        #endif
    }

    private static let bundled = Bundle.main.urls(forResourcesWithExtension: "yaml", subdirectory: "I2CParts") ?? []

    private func add(_ url: URL) {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        do {
            draft.add(try I2CPartDefinition.load(url))
        } catch {
            // Here, because an alert of the window would wait for the sheet to close.
            failure = String(localized: "「\(url.lastPathComponent)」を読み込めません。\((error as? I2CPartDefinition.Problem)?.message ?? error.localizedDescription)")
        }
    }

    /// With the address and the values that are in the sheet now.
    private func export(_ part: BoardDraft.Part) {
        do {
            let yaml = try part.yaml()
            let panel = NSSavePanel()
            panel.nameFieldStringValue = part.definition.name.replacing("/", with: "-") + ".yaml"
            panel.allowedContentTypes = [.yaml]
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try Data(yaml.utf8).write(to: url, options: .atomic)
        } catch {
            let message = (error as? BoardDefinition.Problem)?.message ?? (error as? I2CPartDefinition.Problem)?.message ?? error.localizedDescription
            failure = String(localized: "「\(part.definition.name)」を書き出せません。\(message)")
        }
    }

    private func problem(in result: Result<BoardDefinition, BoardDefinition.Problem>) -> String? {
        if case .failure(let problem) = result { problem.message } else { nil }
    }

    private func save(_ definition: BoardDefinition) {
        isSaving = true
        Task {
            failure = await model.changeBoard(of: instance, isNew ? .attach(definition) : .replace(definition))
            isSaving = false
            if failure == nil { dismiss() }
        }
    }
}

private struct SensorEditorRow: View {
    @Binding var draft: BoardDraft
    @Binding var sensor: BoardDraft.Sensor

    var body: some View {
        HStack {
            Text("アドレス")
            Picker("アドレス", selection: $sensor.address) {
                ForEach(BoardDefinition.sensorAddresses.filter { address in
                    address == sensor.address || !draft.isTaken(address)
                }, id: \.self) { Text(verbatim: BoardRowText.hex($0)).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            Toggle("実物を使う", isOn: $sensor.isReal).toggleStyle(.checkbox).padding(.leading, 12)
            Spacer()
            Text("温度")
            TextField("温度", text: $sensor.celsius)
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 72)
            Text(verbatim: "°C").fixedSize()
            Button("センサーを削除", systemImage: "minus.circle") { draft.sensors.removeAll { $0.id == sensor.id } }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
        }
    }
}

private struct PartEditorRows: View {
    @Binding var draft: BoardDraft
    @Binding var part: BoardDraft.Part
    let export: () -> Void

    private struct Row: Identifiable {
        let id: String
        let index: Int
        let value: I2CPartDefinition.Value
    }

    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                Text(verbatim: part.definition.name)
                if let notes = part.definition.notes {
                    Text(verbatim: notes).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            Text("アドレス")
            TextField("アドレス", text: $part.address)
                .labelsHidden()
                .monospacedDigit()
                .frame(width: 64)
            Button("部品を削除", systemImage: "minus.circle") { draft.parts.removeAll { $0.id == part.id } }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
        }
        HStack {
            Toggle("実物を使う", isOn: $part.isReal).toggleStyle(.checkbox).padding(.leading, 12)
            Spacer()
            Button("YAML に書き出す…", action: export)
        }
        // The form takes the rows of all parts together: with IDs that two parts share, it mixes them up.
        ForEach((part.definition.values ?? []).enumerated().map { Row(id: "\(part.id) \($0)", index: $0, value: $1) }) { row in
            let index = row.index, value = row.value
            HStack {
                Text(verbatim: value.name).padding(.leading, 12)
                Spacer()
                TextField(text: $part.initials[index]) { Text(verbatim: value.name) }
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 72)
                Text(verbatim: value.unit).frame(width: 40, alignment: .leading)
            }
        }
    }
}

private struct LineEditorRow: View {
    @Binding var draft: BoardDraft
    let number: Int
    let line: BoardDraft.Line

    var body: some View {
        HStack {
            Text(verbatim: "\(number)").monospacedDigit().foregroundStyle(.secondary).frame(width: 24, alignment: .trailing)
            TextField("名前", text: Binding(get: { line.name }, set: { draft.rename(line.id, to: $0) }))
                .labelsHidden()
                .multilineTextAlignment(.leading)
            Text("配線の相手").foregroundStyle(.secondary)
            Menu {
                Button("なし") { draft.connect(line.id, to: nil) }
                Divider()
                ForEach(draft.lines.filter { $0.id != line.id && ($0.peer == nil && $0.pin == nil || $0.id == line.peer) }) { other in
                    Button { draft.connect(line.id, to: other.id) } label: { Text(verbatim: other.name) }
                }
                ForEach(USBBoard.Kind.allCases, id: \.self) { board in
                    Section("\(board.name) の端子") {
                        ForEach(board.pins, id: \.self) { pin in
                            Button { draft.connect(line.id, to: pin) } label: { pin.choice }
                                .disabled(draft.lines.contains { $0.pin == pin && $0.id != line.id })
                        }
                    }
                }
            } label: {
                if let peer = draft.lines.first(where: { $0.id == line.peer }) {
                    Text(verbatim: peer.name)
                } else if let pin = line.pin {
                    Text(verbatim: pin.label)
                } else {
                    Text("なし")
                }
            }
            .frame(width: 130)
            .accessibilityLabel("配線の相手")
            Group {
                Button("上へ移動", systemImage: "chevron.up") { draft.move(line.id, by: -1) }.disabled(number == 0)
                Button("下へ移動", systemImage: "chevron.down") { draft.move(line.id, by: 1) }.disabled(number == draft.lines.count - 1)
                Button("線を削除", systemImage: "minus.circle") { draft.removeLine(line.id) }
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless)
        }
    }
}
