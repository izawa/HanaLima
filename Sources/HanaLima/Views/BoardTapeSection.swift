import LimaKit
import SwiftUI

/// Records what the guest and the board say to each other, and answers from that recording
/// instead of the parts (docs/30, stage 4A).
struct BoardTapeSection: View {
    @Environment(AppModel.self) private var model
    let instance: LimaInstance
    let monitor: BoardMonitor
    let isLive: Bool
    /// When the VM's recording was made or read in; nil without one.
    @State private var recorded: Date?
    @State private var imports = 0
    @State private var confirmsReplacing = false
    @State private var isComparing = false

    var body: some View {
        let tape = isLive ? monitor.status?.tape : nil
        let state = tape?.state ?? .idle
        Section {
            switch state {
            case .idle:
                LabeledContent("保存した記録") {
                    if let recorded { Text(recorded, format: .dateTime) } else { Text("なし") }
                }
                HStack {
                    Button("記録を始める") { if recorded == nil { monitor.send(.record) } else { confirmsReplacing = true } }.disabled(!canSend)
                    Button("再生する") { monitor.send(.replay) }.disabled(!canSend || recorded == nil)
                    Spacer()
                    Button("模擬と比べる…") { isComparing = true }.disabled(recorded == nil)
                    Button("書き出す…") { model.exportBoardRecording(of: instance) }.disabled(recorded == nil)
                    Button("読み込む…") { Task { if await model.importBoardRecording(to: instance) { imports += 1 } } }.disabled(model.isBusy(instance.name))
                }
            case .recording:
                LabeledContent("記録中") { Text("\(tape?.done ?? 0) 件").monospacedDigit() }
                HStack {
                    Button("終えて保存") { monitor.send(.save) }
                    Button("破棄", role: .destructive) { monitor.send(.discard) }
                }
                .disabled(!canSend)
            case .saving: ProgressView("記録を保存しています…")
            case .replaying:
                LabeledContent("再生中") { Text("\(tape?.done ?? 0) / \(tape?.total ?? 0) 件").monospacedDigit() }
                if let mismatch = tape?.mismatch {
                    BoardMismatchView(mismatch: mismatch, lines: monitor.status?.lines.map(\.name) ?? [])
                } else if let tape, tape.done == tape.total {
                    Label("記録の最後まで、同じ要求が来ました。", systemImage: "checkmark.circle").foregroundStyle(.green)
                }
                Button("再生を終える") { monitor.send(.endReplay) }.disabled(!canSend)
            }
            if let message = isLive ? monitor.tapeError ?? tape?.lastEnd?.message : nil {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
        } header: {
            Text("記録と再生")
        } footer: {
            switch state {
            case .idle: Text("ゲストとのやり取りをすべて記録し、あとで部品の代わりに同じ応答を返します。始める前に、線を使っているゲストのプログラムを終えてください。記録には、ゲストが読み書きした値がそのまま入ります。")
            case .recording: Text("ゲストで試験を実行し、終わったら保存してください。仮想マシンを再起動するか停止すると、記録は失われます。")
            case .saving: EmptyView()
            case .replaying: Text("ゲストで記録のときと同じ試験を実行してください。センサーの値と外からの値は記録のとおりになり、ここからは変えられません。")
            }
        }
        .task(id: [state.rawValue, "\(imports)"]) {
            let url = BoardRecording.url(instanceDir: instance.instanceDir)
            recorded = try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        }
        .sheet(isPresented: $isComparing) { BoardComparisonSheet(instance: instance) }
        #if DEBUG
        .onAppear { if DebugSnapshot.env["HANALIMA_SNAPSHOT_BOARD_COMPARE"] == "1" { isComparing = true } }
        #endif
        .confirmationDialog("前の記録を置き換えますか？", isPresented: $confirmsReplacing) {
            Button("記録を始める") { monitor.send(.record) }
        } message: {
            Text("新しい記録を保存すると、前の記録は消えます。残すには、先に書き出してください。")
        }
    }

    private var canSend: Bool { isLive && monitor.status != nil && !monitor.isSendingTapeCommand && !model.isPaused(instance.name) }
}

/// What was asked for, next to what the recording has.
private struct BoardMismatchView: View {
    let mismatch: BoardMismatch
    let lines: [String]

    var body: some View {
        Label {
            if let entry = mismatch.entry {
                Text("記録の \(entry) 件目と違う要求が来たので、再生を止めました。このあとの要求は断ります。")
            } else {
                Text("記録に無い要求が来たので、再生を止めました。このあとの要求は断ります。")
            }
        } icon: {
            Image(systemName: "exclamationmark.triangle")
        }
        .foregroundStyle(.orange)
        switch mismatch.request {
        case .i2c(let message, let expected, let got):
            if mismatch.entry != nil { row("記録の要求", expected.map(text)) }
            row("今回の要求", got.map(text))
            if let byte = got?.differs {
                Text("\(message + 1) 番目のメッセージの、\(byte + 1) バイト目から違います。").foregroundStyle(.secondary)
            } else if mismatch.entry != nil {
                Text("\(message + 1) 番目のメッセージが違います。").foregroundStyle(.secondary)
            }
        case .gpio(let expected, let got):
            if mismatch.entry != nil { row("記録の要求", expected.map { AttributedString(text($0)) }) }
            row("今回の要求", AttributedString(text(got)))
        case .tooEarly(let request):
            row("今回の要求", AttributedString(text(request)))
            Text("記録では、この要求より先に、配線の相手への要求と外からの変化がありました。").foregroundStyle(.secondary)
        }
    }

    private func row(_ title: LocalizedStringKey, _ text: AttributedString?) -> some View {
        LabeledContent(title) { Text(text ?? AttributedString(String(localized: "なし"))).monospaced().textSelection(.enabled) }
    }

    /// The first byte that differs is bold.
    private func text(_ message: BoardMismatch.Message) -> AttributedString {
        let address = BoardRowText.hex(message.address)
        guard !message.isRead else { return AttributedString(String(localized: "\(address) から \(message.length) バイト読む")) }
        var text = AttributedString(String(localized: "\(address) に \(message.length) バイト書く") + ":")
        if message.offset > 0 { text += AttributedString(" …") }
        for (index, byte) in message.bytes.enumerated() {
            var part = AttributedString(String(format: "%02X", byte))
            if message.offset + index == message.differs {
                part.inlinePresentationIntent = .stronglyEmphasized
                part.foregroundColor = .orange
            }
            text += AttributedString(" ") + part
        }
        if message.offset + message.bytes.count < message.length { text += AttributedString(" …") }
        return text
    }

    private func text(_ request: GPIORequest) -> String {
        let name = lines.indices.contains(request.line) ? lines[request.line] : "\(request.line)"
        let value = Int(request.value), byte = UInt8(exactly: request.value)
        return switch request.type {
        case 2: String(localized: "\(name) の方向を読む")
        case 3: String(localized: "\(name) の方向を「\(byte.flatMap(GPIODirection.init)?.label ?? "\(value)")」にする")
        case 4: String(localized: "\(name) の値を読む")
        case 5: String(localized: "\(name) の値を \(value) にする")
        case 6: String(localized: "\(name) の割り込みの条件を「\(byte.flatMap(GPIOTrigger.init)?.label ?? "\(value)")」にする")
        default: "\(name): \(request.type) \(value)"
        }
    }
}

extension BoardTapeStatus.End {
    fileprivate var message: String {
        switch self {
        case .guestRestarted: String(localized: "ゲストが再起動したので、記録か再生を中止しました。")
        case .tooLong: String(localized: "記録が上限（10 万件か 16 MB）を超えたので、中止しました。")
        case .notSaved: BoardTape.Refusal.notSaved.message
        }
    }
}
