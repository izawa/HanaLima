import LimaKit
import SwiftUI

/// Writes HanaLima's firmware to an AtomS3 Lite (docs/32 chapter 6).
struct AtomS3WriterSheet: View {
    /// The app doesn't quit meanwhile.
    private(set) static var isWriting = false

    @Environment(\.dismiss) private var dismiss
    @State private var targets: [AtomS3Writer.Target] = []
    @State private var phase = Phase.choosing
    /// Only the user can tell which device it is: USB names them all alike.
    @State private var isSure = false

    private enum Phase {
        case choosing, writing(Double), done(String), failed(AtomS3Writer.Failure)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("AtomS3 Lite へのファームウェアの書き込み").font(.headline)
            Group {
                switch phase {
                case .choosing: choice
                case .writing(let part):
                    Text("書き込んでいます。終わるまで USB ケーブルを抜かないでください。")
                    ProgressView(value: part)
                case .done(let serial):
                    Label("書き込みが完了し、基板が起動しました。", systemImage: "checkmark.circle").foregroundStyle(.green)
                    Text("「実物の I2C・GPIO（USB の基板）」で、AtomS3 Lite \(serial) を選べます。仮想マシンが動いているときは、停止してから選んでください。")
                case .failed(let failure):
                    Label(failure.message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            HStack {
                Spacer()
                switch phase {
                case .choosing:
                    Button("キャンセル", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("書き込む") { if let target { write(to: target) } }
                        .disabled(!canWrite)
                case .writing: Button("閉じる") {}.disabled(true)
                case .failed:
                    Button("閉じる", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("やり直す") { (phase, isSure) = (.choosing, false) }.keyboardShortcut(.defaultAction)
                case .done: Button("閉じる") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 480, height: 320)
        .interactiveDismissDisabled(isWriting)
        .task {
            while !Task.isCancelled {
                if case .choosing = phase {
                    let found = await Self.findTargets()
                    if found != targets { (targets, isSure) = (found, false) }
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var isWriting: Bool { if case .writing = phase { true } else { false } }

    /// Never one of several.
    private var target: AtomS3Writer.Target? { targets.count == 1 ? targets[0] : nil }
    private var canWrite: Bool {
        switch target {
        case .board: true
        case .chip: isSure
        case nil: false
        }
    }

    @ViewBuilder private var choice: some View {
        if let target {
            switch target {
            case .board(let serial):
                Text("AtomS3 Lite \(serial) のファームウェアを、このアプリに入っているものに書き換えます。ボタンを押す必要はありません。")
                Text("まだファームウェアを書き込んでいない AtomS3 Lite に書き込むときは、USB で Mac につないでください。").font(.callout).foregroundStyle(.secondary)
            case .chip(let address):
                Text("リセットボタンを、内部の緑の LED が点くまで長押ししてください。")
                Text("いまのプログラムは消えます。HanaLima は、元のプログラムを保存しません。")
                Toggle("つないだ機器は AtomS3 Lite で、緑の LED が点くまで長押ししました", isOn: $isSure)
                Text("AtomS3 Lite とほかの機器は、自動では見分けられません。見つかった機器: \(address)").font(.callout).foregroundStyle(.secondary)
            }
        } else if targets.isEmpty {
            Text("AtomS3 Lite を USB で Mac につないでください。")
            Text("つないでも表示が変わらないときは、リセットボタンを、内部の緑の LED が点くまで長押ししてください。").font(.callout).foregroundStyle(.secondary)
        } else {
            Label(AtomS3Writer.Failure.severalDevices.message, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
        }
    }

    private func write(to target: AtomS3Writer.Target) {
        (phase, Self.isWriting) = (.writing(0), true)
        Task {
            defer { Self.isWriting = false }
            let result = await Self.write(to: target) { part in
                Task { @MainActor in if case .writing(let last) = phase, last < part { phase = .writing(part) } }
            }
            phase = switch result {
            case .success(let serial): .done(serial)
            case .failure(let failure): .failed(failure)
            }
            if case .failure(let failure) = result { NSLog("HanaLima: AtomS3 Lite: %@", "\(failure)") }
        }
    }

    @concurrent private nonisolated static func findTargets() async -> [AtomS3Writer.Target] { AtomS3Writer().targets() }

    @concurrent private nonisolated static func write(to target: AtomS3Writer.Target, progress: @escaping @Sendable (Double) -> Void) async -> Result<String, AtomS3Writer.Failure> {
        Result { () throws(AtomS3Writer.Failure) in
            guard let image = Bundle.main.url(forResource: "HanaLima-AtomS3-Lite", withExtension: "bin", subdirectory: "Firmware").flatMap({ try? Data(contentsOf: $0) })
            else { throw .lost("no firmware in the app") }
            return try AtomS3Writer().write(image, to: target, progress: progress)
        }
    }
}

extension AtomS3Writer.Failure {
    var message: String {
        switch self {
        case .inUse: String(localized: "この基板は、仮想マシンかほかのアプリが使っています。停止してから、やり直してください。")
        case .severalDevices: String(localized: "書き込み先を 1 台に決められません。書き込む AtomS3 Lite だけを残し、ほかの ESP32 の機器と基板を外してください。")
        case .notWaiting: String(localized: "書き込める状態になっていません。リセットボタンを、内部の緑の LED が点くまで長押ししてから、やり直してください。")
        case .notAnAtomS3Lite: String(localized: "つないだ機器は AtomS3 Lite ではないので、書き込みませんでした。元のプログラムは残っています。")
        case .protected: String(localized: "つないだ機器は、ほかのプログラムを書き込めないように設定されています。書き込みませんでした。")
        case .lost: String(localized: "書き込みを始められませんでした。USB ケーブルを挿し直してから、やり直してください。")
        case .interrupted: String(localized: "書き込みが途中で止まりました。USB ケーブルを挿し直し、リセットボタンを内部の緑の LED が点くまで長押ししてから、やり直してください。")
        case .notStarted: String(localized: "書き込みは完了しましたが、基板の起動を確かめられませんでした。USB ケーブルを挿し直してください。")
        }
    }
}
