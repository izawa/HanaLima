import AgentKit
import SwiftUI

/// A script from AI, as the person must see it to allow it: nothing hidden in it, its size next
/// to it, and for one longer than the box a tick that they have read to the end.
struct ScriptReview: View {
    let script: String
    @Binding var isRead: Bool

    /// Rows the box shows, and about how many characters fit in one.
    private static let rows = 10, columns = 64

    /// Next to the button that waits for the tick, which may be scrolled out of sight.
    struct UnreadNote: View {
        var body: some View {
            Text("スクリプトを最後まで読み、チェックを付けると許可できます。").font(.caption).foregroundStyle(.secondary)
        }
    }

    static func needsTick(_ script: String) -> Bool {
        var count = 0
        for line in VisibleText.escaped(script).split(separator: "\n", omittingEmptySubsequences: false) {
            // Full-width characters take two columns, tabs up to eight.
            let width = line.unicodeScalars.reduce(0) { $0 + ($1 == "\t" ? 8 : $1.value < 0x1100 ? 1 : 2) }
            count += max(1, (width + columns - 1) / columns)
            if count > rows { return true }
        }
        return false
    }

    private var lineCount: Int { script.split(separator: "\n", omittingEmptySubsequences: false).count - (script.hasSuffix("\n") ? 1 : 0) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView {
                Text(verbatim: VisibleText.script(script) { String(localized: "‹空行 \($0) 行›") })
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 160)
            Text("\(lineCount) 行、\(script.utf8.count) バイト。見えない文字は ‹U+202E› のように番号で示します。")
                .font(.caption).foregroundStyle(.secondary)
            if Self.needsTick(script) {
                Toggle("スクロールして最後まで読みました", isOn: $isRead).toggleStyle(.checkbox)
            }
        }
    }
}
