import AppKit
import LimaKit
import SwiftUI

/// "User Guide…": HanaLima has no manual to read through. This window hands the user a request
/// for their own AI assistant, with this build's version and its entry file (`ASSISTANTS.md`).
struct AssistantGuideView: View {
    @State private var copied = false

    /// Built once: the version and the signature don't change while the app runs.
    private static let prompt: String = {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let released = AppUpdate.runningTeam() != nil
        let url = AssistantGuide.entryURL(version: version, released: released).absoluteString
        // A build that reads `main` carries the last release's number: say so, or the assistant
        // goes to that release's tag, which lacks what was added since.
        if AssistantGuide.ref(version: version, released: released) == "main" {
            return String(localized: "HanaLima の開発中のビルド（バージョン \(version) より後）を使っています。\n\(url) を読んで、その指示に従い、main の資料から答えてください。\n\nしたいこと: ")
        }
        return String(localized: "HanaLima \(version) を使っています。\n\(url) を読んで、その指示に従って答えてください。\n\nしたいこと: ")
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("HanaLima には、通読するマニュアルがありません。お使いの AI アシスタントに次の文面を渡し、最後の行にしたいことを書き足してください。AI が、このバージョンの資料を読んで答えます。")
                .fixedSize(horizontal: false, vertical: true)
            Text(Self.prompt)
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Text("Web のページを読める AI アシスタントで使ってください。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                if copied {
                    Text("コピーしました")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Button {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(Self.prompt, forType: .string)
                } label: {
                    Label("文面をコピー", systemImage: "doc.on.doc")
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onDisappear { copied = false }
    }
}

/// The menu item, in the Help menu and the menu bar extra.
struct AssistantGuideButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("利用マニュアル…") {
            openWindow(id: "assistant-guide")
            NSApp.activate()
        }
    }
}
