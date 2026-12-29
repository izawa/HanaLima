import LimaKit
import SwiftUI

/// The saved recording of the real parts against the definitions of the board (docs/33, chapter 8).
struct BoardComparisonSheet: View {
    @Environment(\.dismiss) private var dismiss
    let instance: LimaInstance
    @State private var result: Result<[I2CPartComparison], any Error>?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("記録と模擬の部品の比較").font(.headline)
                Text("記録にある要求を、電源を入れた直後の模擬の部品に順に送り、応答を比べます。実物の部品の電源を入れた直後から記録したものを使ってください。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding([.top, .horizontal], 20)
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                Spacer()
                Button("閉じる") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding([.bottom, .horizontal], 20)
        }
        .frame(width: 600, height: 480)
        .task { result = await Self.compare(instance.instanceDir, board: instance.boardID) }
    }

    @ViewBuilder private var content: some View {
        switch result {
        case nil: ProgressView()
        case .failure(let error):
            Label((error as? BoardRecording.Unusable)?.message ?? AppModel.boardMessage(error), systemImage: "exclamationmark.triangle").foregroundStyle(.orange).padding(20)
        case .success(let parts) where parts.isEmpty:
            Text("記録に、「定義した部品」のアドレスへの通信がありません。").foregroundStyle(.secondary)
        case .success(let parts): List { ForEach(parts) { part in section(part) } }
        }
    }

    private func section(_ part: I2CPartComparison) -> some View {
        Section {
            if part.compared == 0 {
                Label("この部品の応答が記録に無いので、\(part.messages) 件の読み書きを比べられません。", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            } else if part.rows.isEmpty {
                Label("\(part.compared) 件の読み書きを比べました。定義を直す必要のある違いはありません。", systemImage: "checkmark.circle").foregroundStyle(.green)
            }
            ForEach(part.rows.map { Row(id: "\(part.address) \($0.id)", row: $0) }) { item in
                LabeledContent {
                    Text(difference(item.row))
                } label: {
                    Text(part.hasCommands ? command(item.row) : request(item.row))
                    Text("\(item.row.count) 回。最初は記録の \(item.row.first.entry) 件目")
                }
            }
            if part.omitted > 0 { Text("ほかにも違いがあります（\(part.omitted) 回）。").foregroundStyle(.secondary) }
            if part.compared > 0, part.compared < part.messages {
                Text("ほかの \(part.messages - part.compared) 件は、部品が応答したか分からないか、直前の要求で応答が違ったので、比べていません。").font(.callout).foregroundStyle(.secondary)
            }
            if !part.expected.isEmpty {
                Text("部品ごとに違ってよい値の違い: \(part.expected.formatted(.list(type: .and)))").font(.callout).foregroundStyle(.secondary)
            }
        } header: {
            Text(verbatim: "\(part.name) \(BoardRowText.hex(part.address))")
        }
    }

    private struct Row: Identifiable {
        let id: String
        let row: I2CPartComparison.Row
    }

    private func request(_ row: I2CPartComparison.Row) -> String {
        let name = row.register.map { " \($0)" } ?? ""
        return switch (row.first.kind, row.request.direction) {
        case (.byte(let register, _, _, _), _): "\(BoardRowText.hex(register))\(name)"
        case (.outcome, .read(let count)): String(localized: "\(BoardRowText.hex(row.first.start) + name) から \(count) バイト読む")
        case (.outcome, .write(let bytes)) where bytes.isEmpty: String(localized: "データを送らずに、アドレスへの応答を確かめる")
        // The first byte is the number of the register.
        case (.outcome, .write(let bytes)) where bytes.count == 1: String(localized: "\(BoardRowText.hex(row.first.start) + name) を読み書きの位置にする")
        case (.outcome, .write(let bytes)): String(localized: "\(BoardRowText.hex(row.first.start) + name) に \(bytes.count - 1) バイト書く")
        }
    }

    /// Of a part without registers.
    private func command(_ row: I2CPartComparison.Row) -> String {
        let name = row.register.map { " \($0)" } ?? ""
        return switch (row.first.kind, row.request.direction) {
        case (.byte(let place, _, _, _), _): String(localized: "応答の \(Int(place) + 1) バイト目\(name)")
        case (.outcome, .read(let count)): String(localized: "\(count) バイト読む")
        case (.outcome, .write(let bytes)) where bytes.isEmpty: String(localized: "データを送らずに、アドレスへの応答を確かめる")
        case (.outcome, .write(let bytes)) where bytes.count == 1: String(localized: "命令 \(BoardRowText.hex(row.first.start) + name) を送る")
        case (.outcome, .write(let bytes)): String(localized: "\(bytes.count) バイトをまとめて書く")
        }
    }

    private func difference(_ row: I2CPartComparison.Row) -> String {
        switch row.first.kind {
        case .byte(_, let real, let simulated, _): String(localized: "記録は \(BoardRowText.hex(real))、模擬は \(BoardRowText.hex(simulated))")
        case .outcome(realSucceeded: true): String(localized: "記録は成功、模擬は失敗")
        case .outcome(realSucceeded: false): String(localized: "記録は失敗、模擬は成功")
        }
    }

    @concurrent private nonisolated static func compare(_ dir: URL, board: UUID?) async -> Result<[I2CPartComparison], any Error> {
        Result {
            guard let board else { throw BoardDefinition.Problem.missing }
            return try BoardRecording.load(BoardRecording.url(instanceDir: dir)).comparisons(with: BoardDefinition.load(instanceDir: dir, id: board))
        }
    }
}
