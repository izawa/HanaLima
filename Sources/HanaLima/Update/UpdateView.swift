import LimaKit
import SwiftUI

/// The "Check for Updates…" window: one check per request, nothing in the background.
struct UpdateView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    private var updater: UpdateController { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            content
        }
        .padding(20)
        .frame(width: 520)
        // The window follows the content's height as the phase changes (checking → found).
        .fixedSize(horizontal: false, vertical: true)
        // Opened from the Window menu rather than the menu item: check then too (a download under
        // way or a staged update stays; `check` leaves those alone).
        .onAppear { updater.check() }
    }

    @ViewBuilder private var content: some View {
        switch updater.phase {
        case .idle, .checking:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("GitHub で公開中のバージョンを確認しています…")
            }
            buttons { Button("閉じる") { close() } }
        case .upToDate(let version):
            header("最新のバージョンです", systemImage: "checkmark.circle.fill", color: .green)
            Text("お使いの HanaLima \(version) は、公開中の最新のバージョンと同じです。")
            buttons { Button("閉じる") { close() }.keyboardShortcut(.defaultAction) }
        case .localNewer(let current, let latest):
            header("公開中のものより新しいバージョンです", systemImage: "hammer.circle.fill", color: .secondary)
            Text("お使いの HanaLima \(current) は、公開中の最新のバージョン \(latest) より新しいビルドです。")
            buttons { Button("閉じる") { close() }.keyboardShortcut(.defaultAction) }
        case .failed(let reason):
            header("確認できませんでした", systemImage: "exclamationmark.triangle.fill", color: .orange)
            Text(reason).textSelection(.enabled)
            buttons {
                Button("閉じる") { close() }
                Button("もう一度確認") { updater.check() }.keyboardShortcut(.defaultAction)
            }
        case .available(let release):
            found(release)
            blockerNotes
            buttons(leading: true) {
                Button("リリースのページを開く") { openURL(release.page) }
                Spacer()
                Button("閉じる") { close() }
                if updater.installBlocker == nil {
                    Button("ダウンロード") { updater.downloadAndStage(release) }.keyboardShortcut(.defaultAction)
                }
            }
        case .downloading(let release, let fraction):
            found(release)
            ProgressView(value: fraction) {
                Text("ダウンロードしています（\(ByteCountFormatter.string(fromByteCount: release.dmg.size, countStyle: .file))）…")
            }
            buttons { Button("中止") { updater.cancel() } }
        case .verifying(let release):
            found(release)
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("署名と公証を確かめ、新しい HanaLima を用意しています…")
            }
            buttons { Button("中止") { updater.cancel() } }
        case .ready(let release):
            found(release)
            Label("SHA-256、Developer ID の署名、Apple の公証を確かめました。", systemImage: "checkmark.seal.fill")
                .foregroundStyle(.green)
            // Read again every 2 seconds: a driver started or stopped in Terminal changes nothing
            // the view observes.
            TimelineView(.periodic(from: .now, by: 2)) { _ in
                VStack(alignment: .leading, spacing: 14) {
                    blockerNotes
                    buttons(leading: true) {
                        Button("中止") { updater.cancel() }
                        Spacer()
                        Button("インストールして再起動") { updater.installAndRelaunch() }
                            .keyboardShortcut(.defaultAction)
                            .disabled(!updater.blockers.isEmpty)
                    }
                }
            }
        }
    }

    private func found(_ release: AppUpdate.Release) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            header("新しいバージョンが見つかりました", systemImage: "arrow.down.circle.fill", color: .accentColor)
            Text("お使いのバージョン \(updater.currentVersion) → 公開中のバージョン \(release.version.description)")
            ScrollView {
                Text(Self.notes(AppUpdate.notes(release.notes, japanese: Bundle.main.preferredLocalizations.first == "ja")))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(10)
            }
            .frame(height: 240)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 6))
        }
    }

    /// What has to end before the swap, what goes on as it is, and why this copy can't update.
    @ViewBuilder private var blockerNotes: some View {
        if let reason = updater.installBlocker {
            Label(reason, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
        } else {
            let blockers = updater.blockers
            if !blockers.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("入れ替える前に、次のものを止めるか終わらせてください。")
                    ForEach(blockers, id: \.self) { Text("・\($0)") }
                }
                .font(.callout).foregroundStyle(.orange)
            }
            let hibernated = updater.hibernatedVMs
            if !hibernated.isEmpty {
                Text("休止中の仮想マシン（\(hibernated.joined(separator: "、"))）は、新しいバージョンのドライバーでは再開できないことがあります。そのときは保存した状態を捨てて起動します（ディスクは残ります）。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Text("Lima の vz と QEMU の仮想マシンは、動かしたままで構いません。古い HanaLima はゴミ箱に移します。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func header(_ title: LocalizedStringKey, systemImage: String, color: Color) -> some View {
        Label(title, systemImage: systemImage).font(.headline).foregroundStyle(color)
    }

    /// Buttons on the right; a `Spacer` inside `content` puts the ones before it on the left.
    private func buttons(leading: Bool = false, @ViewBuilder _ content: () -> some View) -> some View {
        HStack {
            if !leading { Spacer() }
            content()
        }
    }

    private func close() {
        if let window = NSApp.keyWindow, window.identifier?.rawValue.hasPrefix("update") == true { window.close() }
        else { NSApp.keyWindow?.close() }
    }

    /// GitHub's Markdown as SwiftUI renders it: inline marks, lines kept, headings in bold.
    static func notes(_ markdown: String) -> AttributedString {
        let text = markdown.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            let trimmed = line.drop { $0 == "#" }
            return trimmed.count < line.count ? "**\(trimmed.trimmingCharacters(in: .whitespaces))**" : String(line)
        }.joined(separator: "\n")
        return (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(markdown)
    }
}

/// The menu item, in the app menu and the menu bar extra.
struct CheckForUpdatesButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("アップデートを確認…") {
            // A window that opens checks from `onAppear`; one already open checks again here.
            let open = NSApp.windows.contains { $0.isVisible && $0.identifier?.rawValue.hasPrefix("update") == true }
            openWindow(id: "update")
            NSApp.activate()
            if open { UpdateController.shared.check() }
        }
    }
}
