import LimaKit
import SwiftUI

extension BoardFault {
    var summary: String {
        switch target {
        case .i2c(_, .fail, _, _): String(localized: "通信を失敗させる")
        case .i2c(_, .replace(let bytes), _, _): String(localized: "読み取り値を \(BoardRowText.hex(bytes)) に置き換える")
        case .i2c(_, .xor(let mask), _, _): String(localized: "読み取り値のビットを反転する（\(BoardRowText.hex(mask))）")
        case .gpio(_, .stuck(let high)): String(localized: "入力を \(high ? 1 : 0) に固定する")
        case .gpio(_, .invert): String(localized: "入力を反転する")
        case .gpio(_, .chatter(let times, let milliseconds)): String(localized: "変化のたびに \(times) 往復する（\(milliseconds) ms 間隔）")
        }
    }

    func target(_ name: (Int) -> String) -> String {
        switch target {
        case .i2c(let address, _, _, _): BoardRowText.hex(address)
        case .gpio(let line, _): name(line)
        }
    }
}

extension BoardFault.Refusal {
    var message: String {
        switch self {
        case .armed: String(localized: "すでに障害が入っています。先に解除してください。")
        case .invalid: String(localized: "指定が、この仮想マシンの部品か線に合いません。")
        case .gone: String(localized: "その障害は、もう入っていません。")
        case .tapeInUse: String(localized: "記録か再生のあいだは、障害を入れられません。先に終えてください。")
        }
    }
}

extension BoardFaultStatus {
    /// Where it stands.
    func progress(_ lines: [BoardStatus.Line]) -> String {
        switch fault.target {
        case .gpio(let line, _):
            return lines.indices.contains(line) && lines[line].direction == .input ? String(localized: "解除するまで続きます。")
                : String(localized: "ゲストがこの線を入力にすると始まります。")
        case .i2c(_, _, let from, let count):
            if seen + 1 < from { return String(localized: "\(from) 回目の通信から始まります。いま \(seen) 回です。") }
            guard let count else { return String(localized: "\(struck) 回起きました。解除するまで続きます。") }
            return isFinished ? String(localized: "\(struck) 回起きて、終わりました。") : String(localized: "\(count) 回のうち、\(struck) 回起きました。")
        }
    }
}

/// Puts a fault between the guest and the board, one on each bus (docs/30, stage 4B).
struct BoardFaultSection: View {
    let monitor: BoardMonitor
    let status: BoardStatus
    let isPaused: Bool
    @State private var sheet: Bus?

    enum Bus: String, Identifiable {
        case i2c = "I2C", gpio = "GPIO"
        var id: Self { self }
    }

    var body: some View {
        Section {
            if !status.faultableParts.isEmpty || status.faults.contains(where: \.fault.isI2C) { row(.i2c) }
            if status.hardware?.state == .connected, status.hardware?.partAddresses.isEmpty == true, !status.lines.contains(where: { $0.pin?.isClock == true }) {
                Text("実物の部品には、仮想マシンから一度通信すると障害を入れられます。").foregroundStyle(.secondary)
            }
            if !status.lines.isEmpty { row(.gpio) }
            if let error = monitor.faultError { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
        } header: {
            Text("障害")
        } footer: {
            Text(status.tape.state == .idle ? "ゲストに届く値だけを変えます。部品の中の値と、配線の相手の値は変わりません。仮想マシンを停止すると消えます。"
                 : "記録か再生のあいだは、障害を入れられません。")
        }
        .disabled(isPaused || monitor.isSendingFault)
        .sheet(item: $sheet) { BoardFaultSheet(bus: $0, status: status) { monitor.arm($0, in: $1) } }
    }

    private func row(_ bus: Bus) -> some View {
        let current = status.faults.first { $0.fault.isI2C == (bus == .i2c) }
        return LabeledContent {
            HStack {
                if let current { Button(current.isFinished ? "消す" : "解除") { monitor.clear(current.fault, in: status.runID) } }
                if current?.isFinished ?? true {
                    Button("障害を入れる…") { sheet = bus }.disabled(status.tape.state != .idle || (bus == .i2c && status.faultableParts.isEmpty))
                }
            }
        } label: {
            Text(verbatim: bus.rawValue)
            if let current {
                Text(verbatim: "\(current.fault.target { status.lines.indices.contains($0) ? status.lines[$0].name : "\($0)" }): \(current.fault.summary)")
                    .foregroundStyle(current.isFinished ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                Text(current.progress(status.lines))
            } else {
                Text("入っていません。")
            }
        }
    }
}

private struct BoardFaultSheet: View {
    @Environment(\.dismiss) private var dismiss
    let bus: BoardFaultSection.Bus
    /// As it was when the sheet opened: what the person chooses from, and the run it goes to.
    @State private var status: BoardStatus
    let arm: (BoardFault.Target, UUID) -> Void

    private enum Kind: CaseIterable {
        case replace, xor, fail, stuck, invert, chatter

        var isI2C: Bool { [.replace, .xor, .fail].contains(self) }
        var title: String {
            switch self {
            case .replace: String(localized: "読み取り値を置き換える")
            case .xor: String(localized: "読み取り値のビットを反転する")
            case .fail: String(localized: "通信を失敗させる")
            case .stuck: String(localized: "入力を固定する")
            case .invert: String(localized: "入力を反転する")
            case .chatter: String(localized: "変化のたびに行き来する（チャタリング）")
            }
        }
    }

    @State private var kind: Kind
    @State private var address: UInt8
    @State private var line = 0
    @State private var replacement = "2D 00"
    @State private var mask = "80 00"
    // As text: a number field keeps the number before when what is typed isn't one.
    @State private var from = "1"
    @State private var isLimited = false
    @State private var count = "1"
    @State private var isHigh = true
    @State private var times = "3"
    @State private var milliseconds = "20"

    init(bus: BoardFaultSection.Bus, status: BoardStatus, arm: @escaping (BoardFault.Target, UUID) -> Void) {
        self.bus = bus
        _status = State(initialValue: status)
        self.arm = arm
        _kind = State(initialValue: bus == .i2c ? .replace : .stuck)
        _address = State(initialValue: status.faultableParts.first ?? 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    if bus == .i2c {
                        Picker("部品", selection: $address) {
                            ForEach(status.faultableParts, id: \.self) { part in
                                if isSensor(part) {
                                    Text(verbatim: "TMP117 \(BoardRowText.hex(part))").tag(part)
                                } else if let defined = status.parts?.first(where: { $0.address == part }) {
                                    Text(verbatim: "\(defined.name) \(BoardRowText.hex(part))").tag(part)
                                } else {
                                    Text("実物の部品 \(BoardRowText.hex(part))").tag(part)
                                }
                            }
                        }
                    } else {
                        Picker("線", selection: $line) {
                            ForEach(status.lines.indices, id: \.self) { Text(verbatim: status.lines[$0].name).tag($0) }
                        }
                    }
                    Picker("種類", selection: $kind) {
                        ForEach(Kind.allCases.filter { $0.isI2C == (bus == .i2c) }, id: \.self) { Text($0.title).tag($0) }
                    }
                    switch kind {
                    case .replace: bytesField("ゲストに見せる値（16 進）", $replacement)
                    case .xor: bytesField("反転するビット（16 進）", $mask)
                    case .stuck:
                        Picker("値", selection: $isHigh) {
                            Text(verbatim: "0").tag(false)
                            Text(verbatim: "1").tag(true)
                        }
                        .pickerStyle(.segmented)
                    case .chatter:
                        number("往復の回数", $times, in: BoardFault.chatterTimes)
                        number("間隔（ms）", $milliseconds, in: BoardFault.chatterMilliseconds)
                    case .fail, .invert: EmptyView()
                    }
                } footer: { Text(explanation) }
                if bus == .i2c {
                    Section {
                        number("始める通信（回目）", $from, in: 1...Int.max)
                        Toggle("回数を限る", isOn: $isLimited)
                        if isLimited { number("起こす回数", $count, in: 1...Int.max) }
                    } footer: {
                        Text("障害を入れてから数えます。書いてから読む、のようなひとまとまりの通信を 1 回と数えます。")
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("キャンセル", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("入れる") {
                    if let target {
                        arm(target, status.runID)
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(target == nil)
            }
            .padding()
        }
        .frame(width: 480, height: bus == .i2c ? 470 : 300)
    }

    private func bytesField(_ title: LocalizedStringKey, _ text: Binding<String>) -> some View {
        LabeledContent(title) {
            TextField(title, text: text).labelsHidden().monospaced().multilineTextAlignment(.trailing).frame(width: 200)
        }
    }

    private func number(_ title: LocalizedStringKey, _ text: Binding<String>, in range: ClosedRange<Int>) -> some View {
        LabeledContent(title) {
            TextField(title, text: text).labelsHidden().monospacedDigit().multilineTextAlignment(.trailing).frame(width: 80)
            Stepper(title, value: Binding(get: { Int(text.wrappedValue) ?? range.lowerBound }, set: { text.wrappedValue = "\($0)" }), in: range).labelsHidden()
        }
    }

    /// Nil while something is missing or out of range.
    private var target: BoardFault.Target? {
        func i2c(_ kind: BoardFault.I2CKind) -> BoardFault.Target? {
            guard let from = Int(from) else { return nil }
            guard isLimited else { return .i2c(address: address, kind, from: from, count: nil) }
            return Int(count).map { .i2c(address: address, kind, from: from, count: $0) }
        }
        let target: BoardFault.Target? = switch kind {
        case .fail: i2c(.fail)
        case .replace: bytes.flatMap { i2c(.replace($0)) }
        case .xor: bytes.flatMap { i2c(.xor($0)) }
        case .stuck: .gpio(line: line, .stuck(isHigh))
        case .invert: .gpio(line: line, .invert)
        case .chatter: Int(times).flatMap { times in Int(milliseconds).map { .gpio(line: line, .chatter(times: times, milliseconds: $0)) } }
        }
        return target.flatMap { BoardFault($0).fits(parts: status.faultableParts, sensors: status.sensors.map(\.address), lineCount: status.lines.count) ? $0 : nil }
    }

    /// Simulated: its bytes are a TMP117's.
    private func isSensor(_ part: UInt8) -> Bool { status.sensors.contains { $0.address == part } }

    private var bytes: Data? { BoardFault.bytes(hex: kind == .xor ? mask : replacement) }

    private var explanation: String {
        switch kind {
        case .replace, .xor:
            let limit = BoardFault.maxBytes(isSensor: isSensor(address))
            guard let bytes, (1...limit).contains(bytes.count) else {
                return String(localized: "1〜\(limit) バイトを、「0C 80」のように入力してください。")
            }
            let scope = String(localized: "この部品からちょうど \(bytes.count) バイトを読んで成功した通信が対象です。どのレジスターを読んだかは区別しません。")
            guard kind == .replace, isSensor(address), let celsius = BoardFault.celsius(bytes) else { return scope }
            return scope + String(localized: "温度を読むプログラムには、\(celsius.celsius) と見えます。")
        case .fail: return String(localized: "この部品への通信を、部品に届けずに失敗させます。同じ通信の中で、それより前の読み書きは実行します。")
        case .stuck, .invert: return String(localized: "この線を入力として使っているあいだだけ変わります。入れた時点と解除した時点で値が変われば、ゲストに割り込みが届きます。")
        case .chatter: return String(localized: "押しボタンの接点のように、値が変わるたびに何度か行き来してから落ち着きます。")
        }
    }
}
