import LimaKit
import SwiftUI

/// The virtual I2C bus and GPIO lines of a VM (docs/30): what the parts measure, what comes to
/// the lines from outside, and everything that passes between them and the guest.
struct BoardTab: View {
    @Environment(AppModel.self) private var model
    let instance: LimaInstance
    @State private var monitor = BoardMonitor()
    @State private var axis = TimeAxis(span: 2e9, least: 2e3, follows: true)
    @State private var speed = I2CWaveform.Speed.standard
    @State private var jumps = 0

    var body: some View {
        let isLive = instance.isRunning && monitor.problem == nil
        VSplitView {
            Form {
                if !instance.isRunning {
                    Text("仮想マシンを起動すると、値を変えたり通信を見たりできます。").foregroundStyle(.secondary)
                } else if let problem = monitor.problem {
                    switch problem {
                    case .notInThisRun: Text("いまの起動では使えません。この HanaLima から仮想マシンを再起動してください。")
                    case .noAnswer: Text("ドライバーから応答がありません。")
                    }
                } else if monitor.status == nil {
                    ProgressView("基板の状態を確認しています…")
                }
                if instance.hasBoard { BoardTapeSection(instance: instance, monitor: monitor, isLive: isLive) }
                if isLive, let status = monitor.status {
                    if model.isPaused(instance.name) {
                        Text("一時停止中は値を変えられません。").foregroundStyle(.secondary)
                    }
                    if let error = monitor.changeError {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                    if let hardware = status.hardware {
                        // A replay answers instead of the real parts.
                        let parts = status.tape.state == .replaying ? [:] : monitor.realParts
                        Section {
                            LabeledContent(hardware.serial) {
                                Label(hardware.state.label, systemImage: hardware.state == .connected ? "checkmark.circle" : "exclamationmark.triangle")
                                    .foregroundStyle(hardware.state == .connected ? .green : .orange)
                            }
                            ForEach(parts.keys.sorted(), id: \.self) { address in
                                LabeledContent {
                                    Text(hardware.partAddresses.contains(address) ? "接続後に応答あり" : "まだ応答がありません")
                                } label: {
                                    Text(verbatim: "\(parts[address] ?? "") \(BoardRowText.hex(address))")
                                }
                            }
                        } header: {
                            Text("USB の基板")
                        } footer: {
                            if parts.keys.contains(where: { !hardware.partAddresses.contains($0) }) {
                                Text("実物の部品は、仮想マシンのプログラムが通信したときに応答します。HanaLima からは呼び出しません。")
                            }
                        }
                    }
                    if !status.sensors.isEmpty, status.tape.state != .replaying {
                        Section("温度センサー") {
                            ForEach(status.sensors, id: \.address) { SensorRow(monitor: monitor, sensor: $0) }
                        }
                        .disabled(model.isPaused(instance.name))
                    }
                    if let parts = status.parts, !parts.isEmpty, status.tape.state != .replaying {
                        Section {
                            ForEach(parts, id: \.address) { PartRows(monitor: monitor, part: $0) }
                        } header: {
                            Text("定義した部品")
                        } footer: {
                            Text("測定の命令がある部品では、ゲストが次に測定したときに新しい値を読めます。")
                        }
                        .disabled(model.isPaused(instance.name))
                    }
                    if !status.lines.isEmpty {
                        Section("GPIO の線") { LineGrid(monitor: monitor, status: status) }
                            .disabled(model.isPaused(instance.name) || status.tape.state == .replaying)
                    }
                    BoardFaultSection(monitor: monitor, status: status, isPaused: model.isPaused(instance.name))
                }
            }
            .formStyle(.grouped)
            .frame(minHeight: 110, idealHeight: 240)
            VStack(spacing: 0) {
                BoardEventBar(monitor: monitor, name: instance.name) {
                    monitor.selection = nil
                    axis.followEnd()
                    jumps += 1
                }
                Divider()
                ScrollView(.vertical) {
                    BoardTimeline(monitor: monitor, axis: axis).frame(height: BoardTimeline.height(lines: monitor.status?.lines.count ?? 0))
                }
                .frame(height: BoardTimeline.height(lines: min(monitor.status?.lines.count ?? 0, 5)))
                BoardTimeBar(monitor: monitor, axis: axis, speed: $speed)
            }
            VStack(spacing: 0) {
                BoardEventTable(monitor: monitor, revision: monitor.revision, selection: monitor.selection, jumps: jumps).frame(minHeight: 110)
                if let selection = monitor.selection, let entry = monitor.log.entry(selection.to), case .i2c(let transfer) = entry.event.kind {
                    Divider()
                    BoardWaveformPane(transfer: transfer, speed: speed, name: instance.name).id(selection.to)
                }
            }
        }
        .task(id: instance.isRunning) {
            if instance.isRunning { await monitor.follow(instance.instanceDir, board: instance.boardID) }
        }
        .onChange(of: monitor.revision) {
            let rows = monitor.log.rows
            if let first = rows.first, let last = rows.last { axis.setBounds(Double(first.time)...Double(max(last.time, first.time + 1))) }
        }
        .onChange(of: monitor.selection) { _, selection in
            if let selection, let entry = monitor.log.entry(selection.to) { axis.show(Double(entry.event.time)) }
        }
    }
}

private struct SensorRow: View {
    let monitor: BoardMonitor
    let sensor: BoardStatus.Sensor
    private static let step = 0.5

    var body: some View {
        let value = Binding(get: { monitor.temperature(sensor) }, set: { monitor.setTemperature($0, at: sensor.address) })
        // A `step` would draw 411 tick marks.
        let coarse = Binding(get: { value.wrappedValue }, set: { value.wrappedValue = ($0 / Self.step).rounded() * Self.step })
        LabeledContent {
            HStack {
                Slider(value: coarse, in: -55...150).accessibilityLabel("温度")
                NumberField(title: Text("温度"), value: value.wrappedValue, format: .number.precision(.fractionLength(1...2)),
                            fit: { min(max($0, -55), 150) }, set: { value.wrappedValue = $0 })
                    .monospacedDigit()
                    .frame(width: 64)
                Text(verbatim: "°C")
            }
        } label: {
            Text(verbatim: "TMP117 \(BoardRowText.hex(sensor.address))")
            if sensor.offset != 0 {
                Text("ゲストが書いた補正値 \(sensor.offset.celsius) を足して、\(sensor.reading.celsius) と読めます。")
            }
        }
    }
}

/// A part from a person's definition, with a slider for each value.
private struct PartRows: View {
    let monitor: BoardMonitor
    let part: BoardStatus.Part

    private struct Row: Identifiable {
        let id: String
        let value: BoardStatus.Part.Value
    }

    var body: some View {
        LabeledContent { EmptyView() } label: { Text(verbatim: "\(part.name) \(BoardRowText.hex(part.address))") }
        // The form takes the rows of all parts together: with IDs that two parts share, it mixes them up.
        ForEach(part.values.map { Row(id: "\(part.address) \($0.name)", value: $0) }) { row in
            let value = row.value
            let binding = Binding(get: { monitor.value(value, of: part.address) },
                                  set: { monitor.setValue(min(max($0, value.min), value.max), of: value.name, at: part.address) })
            // One digit of about a hundredth of the range.
            let step = pow(10, ((log10(value.max - value.min)) - 2).rounded(.down))
            let coarse = Binding(get: { binding.wrappedValue }, set: { binding.wrappedValue = ($0 / step).rounded() * step })
            LabeledContent {
                HStack {
                    Slider(value: coarse, in: value.min...value.max).accessibilityLabel(Text(verbatim: value.name))
                    NumberField(title: Text(verbatim: value.name), value: binding.wrappedValue,
                                format: .number.precision(.fractionLength(0...I2CDecoder.fractionDigits(value.min...value.max))),
                                fit: { min(max($0, value.min), value.max) }, set: { binding.wrappedValue = $0 })
                        .monospacedDigit()
                        .frame(width: 72)
                    Text(verbatim: value.unit).frame(width: 40, alignment: .leading)
                }
            } label: {
                Text(verbatim: value.name).padding(.leading, 12)
            }
        }
    }
}

private struct LineGrid: View {
    let monitor: BoardMonitor
    let status: BoardStatus

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
            GridRow {
                Text("名前")
                Text("方向")
                Text("値")
                Text("外からの値")
                Text("割り込みの条件")
                Text("配線の相手")
            }
            .foregroundStyle(.secondary)
            ForEach(status.lines.indices, id: \.self) { index in
                let line = status.lines[index]
                GridRow {
                    Text(verbatim: line.name)
                    Text(line.direction.label)
                    HStack {
                        Text(verbatim: line.high ? "1" : "0").monospacedDigit().bold(line.high)
                        if line.high != line.source { Text("元の値 \(line.source ? 1 : 0)").foregroundStyle(.orange) }
                    }
                    Toggle("外からの値", isOn: Binding(get: { monitor.isOutsideHigh(index) }, set: { monitor.setOutside($0, of: index) }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .disabled(status.isDriven(index) || status.isReal(index))
                        .help(status.isReal(index) ? String(localized: "USB の基板の端子なので、ここからは変えられません。")
                            : status.isDriven(index) ? String(localized: "出力が値を決めているので、外からは変えられません。") : "")
                    Text(line.trigger.label)
                    HStack {
                        if let peer = line.peer { Text(verbatim: status.lines[peer].name) }
                        if let pin = line.pin { Text(verbatim: pin.label) }
                        if status.isInConflict(index) {
                            Label("出力がぶつかっています", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct BoardEventBar: View {
    @Environment(AppModel.self) private var model
    @Bindable var monitor: BoardMonitor
    let name: String
    let showLatest: () -> Void

    var body: some View {
        HStack {
            Picker("表示する通信", selection: $monitor.filter) {
                Text("すべて").tag(BoardLog.Filter.all)
                Text("失敗した通信").tag(BoardLog.Filter.failures)
                Text("障害が変えたもの").tag(BoardLog.Filter.faults)
                if let status = monitor.status {
                    ForEach(status.sensors.map(\.address) + (status.parts ?? []).map(\.address), id: \.self) { Text(verbatim: BoardRowText.hex($0)).tag(BoardLog.Filter.sensor($0)) }
                    ForEach(status.lines.indices, id: \.self) { Text(verbatim: status.lines[$0].name).tag(BoardLog.Filter.line($0)) }
                }
            }
            .labelsHidden()
            .fixedSize()
            Text("\(shownCount) 件").foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            Toggle("止める", isOn: $monitor.isFrozen)
                .toggleStyle(.button)
                .help("一覧の表示だけを止めます。通信は記録され続けます。")
            Button("最新へ", action: showLatest)
            Button("消去") { monitor.clear() }
            Menu("保存") {
                Button("すべての出来事（JSON Lines）…") { save("jsonl") { try BoardExport.jsonLines($0, status: $1) } }
                Button("GPIO の値（VCD）…") {
                    let levels = monitor.log.levels(lineCount: monitor.status?.lines.count ?? 0)
                    save("vcd") { BoardExport.vcd(levels, names: $1.lines.map(\.name)) }
                }
                .disabled(monitor.status?.lines.isEmpty != false)
            }
            .fixedSize()
            .disabled(shownCount == 0 && monitor.log.rows.isEmpty)
        }
        .padding(8)
        .help("時刻は、起動からの経過時間です。ドライバーが処理した時刻で、ゲストが要求を出した時刻ではありません。")
    }

    private var shownCount: Int {
        _ = monitor.revision
        return monitor.log.shown.count
    }

    private func save(_ type: String, _ make: @escaping @Sendable ([BoardLog.Row], BoardStatus) throws -> Data) {
        guard let status = monitor.status else { return }
        let rows = monitor.log.rows
        model.saveBoardFile("\(name)-board.\(type)") { try make(rows, status) }
    }
}

/// How far apart the two chosen events are, and how busy a real bus would be.
private struct BoardTimeBar: View {
    let monitor: BoardMonitor
    let axis: TimeAxis
    @Binding var speed: I2CWaveform.Speed

    var body: some View {
        HStack {
            if let selection = monitor.selection, let from = monitor.log.entry(selection.from), let to = monitor.log.entry(selection.to), selection.from != selection.to {
                Text("選んだ 2 点の差: \(TimeText.length(abs(Double(to.event.time) - Double(from.event.time))))").monospacedDigit()
            } else {
                Text("2 つの出来事を選ぶと、時間の差が出ます。").foregroundStyle(.secondary)
            }
            Spacer()
            if let use {
                Text("実物のバスなら、見えている区間の \(use.formatted(.percent.precision(.significantDigits(1...2)))) 以上を使用")
                    .monospacedDigit()
                    .foregroundStyle(use > 1 ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .help("1 バイトを 9 クロックとして数えた下限です。通信が見えている時間を超えると、その速さの実物では間に合いません。絞り込みに関係なく、すべての通信を数えます。")
            }
            Picker("実物のバスの速さ", selection: $speed) {
                ForEach(I2CWaveform.Speed.allCases, id: \.self) { Text(verbatim: "\($0.rawValue / 1000) kHz").tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            .help("計算に使う速さです。ゲストの通信の速さは変わりません。")
            Button("縮小", systemImage: "minus.magnifyingglass") { axis.zoom(by: 2) }.labelStyle(.iconOnly)
            Button("拡大", systemImage: "plus.magnifyingglass") { axis.zoom(by: 0.5) }.labelStyle(.iconOnly)
        }
        .controlSize(.small)
        .padding(8)
    }

    private var use: Double? {
        _ = monitor.revision
        return monitor.log.busUse(from: UInt64(max(axis.from, 0)), to: UInt64(max(axis.to, 0)), speed: speed)
    }
}

private struct BoardWaveformPane: View {
    @Environment(AppModel.self) private var model
    let transfer: I2CRecord
    let speed: I2CWaveform.Speed
    let name: String
    @State private var axis = TimeAxis(span: 1, least: 5e3, follows: false)

    var body: some View {
        switch Result(catching: { () throws(I2CWaveform.Impossible) in try I2CWaveform(transfer, speed: speed) }) {
        case .success(let waveform):
            HStack {
                Text("計算した波形").bold()
                Text("測った信号ではありません。実物なら \(TimeText.length(Double(speed.time(clocks: waveform.clocks)))) 以上かかります。").foregroundStyle(.secondary)
                Spacer()
                Button("VCD に保存…") { model.saveBoardFile("\(name)-i2c.vcd") { BoardExport.vcd(waveform) } }
            }
            .controlSize(.small)
            .padding(8)
            BoardWaveform(waveform: waveform, axis: axis)
                .frame(height: BoardWaveform.height)
                .onChange(of: waveform.end, initial: true) {
                    axis.setBounds(0...Double(waveform.end))
                    axis.showAll()
                }
        case .failure(let reason):
            Text("波形は描けません。\(reason.message)").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(8)
        }
    }
}

extension I2CWaveform.Impossible {
    fileprivate var message: String {
        switch self {
        case .cut: String(localized: "長いので、一部を省いて記録しました。")
        case .malformed: String(localized: "理解できない要求を含みます。")
        case .unfinished: String(localized: "通信の続きが来ませんでした。")
        case .emptyRead: String(localized: "長さ 0 の読み取りは、実物の信号では表せません。")
        case .notDone: String(localized: "基板で最後まで実行できなかったか、結果が分からないので、対応する信号がありません。")
        case .refusedOtherwise: String(localized: "模擬の部品が長さを理由に断ったので、対応する信号がありません。")
        }
    }
}

extension USBBoard.State {
    fileprivate var label: String {
        switch self {
        case .connected: String(localized: "接続中")
        case .missing: String(localized: "見つかりません")
        case .unusable: String(localized: "使えません（ほかのプログラムが使用中か、応答なし）")
        case .otherKind: String(localized: "使えません（対応していない種類の基板か、GPIO の線につないだ端子が別の種類の基板のもの）")
        }
    }
}
