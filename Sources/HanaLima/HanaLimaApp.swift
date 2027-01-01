import AppKit
import LimaKit
import SwiftUI

@main
struct HanaLimaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()
    @AppStorage(AppSettings.showMenuBarExtra) private var showMenuBarExtra = true

    init() {
        let model = AppModel()
        _model = State(initialValue: model)
        model.agentHost.launch()
        UpdateController.shared.model = model
        UpdateController.shared.removeLeftovers()
    }

    var body: some Scene {
        // A single window, so the menu bar can bring it back instead of opening another.
        Window("HanaLima", id: "main") {
            ContentView()
                .environment(model)
                .task { await model.bootstrap() }
        }
        .defaultSize(width: 1100, height: 720)
        .defaultLaunchBehavior(AppSettings.opensWindowAtLaunch ? .automatic : .suppressed)
        .restorationBehavior(AppSettings.launchedByMCP ? .disabled : .automatic)
        .commands {
            CommandGroup(after: .appInfo) {
                CheckForUpdatesButton()
            }
            CommandGroup(after: .newItem) {
                Button("新規仮想マシン…") { model.createRequested = true }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                    .disabled(model.client == nil)
                Divider()
                Button("仮想マシンを読み込む…") { model.chooseImportFile() }
                    .disabled(model.client == nil)
                Button("仮想マシンを書き出す…") {
                    if let name = model.selection?.instanceName { model.exportRequest = ExportRequest(name: name) }
                }
                .disabled(model.selection?.instanceName.map { model.exportBlocker($0) != nil } ?? true)
            }
            CommandGroup(after: .toolbar) {
                Button("再読み込み") { Task { await model.refresh() } }
                    .keyboardShortcut("r")
            }
            CommandGroup(replacing: .help) {
                AssistantGuideButton()
            }
        }

        // The installer's screen (Virtualization.framework) lives in its own window.
        Window("インストール", id: "installer") {
            InstallerWindowView()
                .environment(model)
        }
        .restorationBehavior(AppSettings.launchedByMCP ? .disabled : .automatic)
        .windowResizability(.contentSize)

        // "Check for Updates…": opened only from the menus.
        Window("アップデート", id: "update") {
            UpdateView()
                .environment(model)
        }
        .restorationBehavior(.disabled)
        .windowResizability(.contentSize)

        // "User Guide…": the request to hand to the user's own AI assistant.
        Window("利用マニュアル", id: "assistant-guide") {
            AssistantGuideView()
        }
        .restorationBehavior(.disabled)
        .windowResizability(.contentSize)

        // The losses between the VMs of a simulated Wi-Fi network, beside the main window's consoles.
        WindowGroup("無線 LAN", id: WirelessWindow.id, for: UUID.self) { $network in
            if let network { WirelessWindow(id: network).environment(model) }
        }
        .commandsRemoved()
        .restorationBehavior(.disabled)
        .defaultSize(width: 780, height: 680)

        // The rescue boot's screen (the VM run by HanaLima, see RescueSession).
        Window("救出起動", id: "rescue") {
            RescueWindowView()
                .environment(model)
        }
        .restorationBehavior(AppSettings.launchedByMCP ? .disabled : .automatic)
        .windowResizability(.contentSize)

        MenuBarExtra(isInserted: $showMenuBarExtra) {
            MenuBarContent()
                .environment(model)
        } label: {
            MenuBarLabel()
                .environment(model)
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

enum AppSettings {
    static let showMenuBarExtra = "showMenuBarExtra"
    /// `ansible-playbook` chosen by the user (empty: look in the usual places).
    static let ansiblePathKey = "ansiblePath"
    static var ansiblePath: String? {
        let s = UserDefaults.standard.string(forKey: ansiblePathKey) ?? ""
        return s.isEmpty ? nil : s
    }

    /// UserDefaults has no value until the user changes the setting; the default is on.
    static var isMenuBarExtraShown: Bool {
        UserDefaults.standard.object(forKey: showMenuBarExtra) as? Bool ?? true
    }

    /// Accept tool calls from MCP clients through `hanalima-mcp` (docs/14). Off by default.
    /// The helper reads this key too (CFPreferences, domain org.izawa.HanaLima) to decide
    /// whether launching the app would help.
    static let acceptAIOperationsKey = "acceptAIOperations"
    static var acceptsAIOperations: Bool {
        #if DEBUG
        // Lets a development build be tried without changing the installed app's setting.
        if ProcessInfo.processInfo.environment["HANALIMA_MCP_ACCEPT"] == "1" { return true }
        #endif
        return UserDefaults.standard.bool(forKey: acceptAIOperationsKey)
    }

    /// Set by `hanalima-mcp` when it launches the app (`open -g --env`): stay in the background.
    static var launchedByMCP: Bool { ProcessInfo.processInfo.environment["HANALIMA_MCP_LAUNCH"] == "1" }

    /// A launch by the MCP helper stays out of sight, but only while the menu bar item is shown:
    /// that item is what opens the window later (for an approval), and without it the user
    /// would have no way in.
    static var opensWindowAtLaunch: Bool { !(launchedByMCP && isMenuBarExtraShown) }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched as a bare SwiftPM executable (`swift run`) rather than an .app bundle.
        NSApp.setActivationPolicy(.regular)
        // Launched by the MCP helper: don't take the user's focus.
        if !AppSettings.launchedByMCP { NSApp.activate() }
        #if DEBUG
        DebugSnapshot.scheduleIfRequested()
        #endif
    }

    /// An MCP job still running would be cut short (it can't resume; docs/14 §7.1): ask first.
    /// The limactl it started may run on to its end; the job is marked interrupted.
    @MainActor
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // A matter of seconds, and without it the board would have to be written again.
        guard !AtomS3WriterSheet.isWriting else {
            NSSound.beep()
            return .terminateCancel
        }
        guard askAboutJobs() else { return .terminateCancel }
        // The quit is certain now: an update swaps the app in, or cancels the quit (the update
        // window shows why).
        return UpdateController.shared.swapForInstall() ? .terminateNow : .terminateCancel
    }

    /// True to go on quitting: no AI job is running, or the person chose to stop them.
    @MainActor private func askAboutJobs() -> Bool {
        guard let jobs = AgentHost.current?.unfinishedJobs, !jobs.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = String(localized: "AI のジョブが実行中です")
        alert.informativeText = String(localized: "終了すると、次のジョブは中断されます: \(jobs.map(\.summary).joined(separator: "、"))。途中の作業（起動中の仮想マシンなど）は続くことがありますが、ジョブとしては再開しません。")
        alert.addButton(withTitle: String(localized: "終了しない"))
        alert.addButton(withTitle: String(localized: "終了する"))
        return alert.runModal() == .alertSecondButtonReturn
    }

    func applicationWillTerminate(_ notification: Notification) {
        ProcessRunner.terminateBackgroundProcesses()
        VMArchive.stopAtQuit()
        UpdateController.shared.finishAtQuit()
    }

    /// With the menu bar item shown, closing the window leaves HanaLima running there.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !AppSettings.isMenuBarExtraShown
    }
}
