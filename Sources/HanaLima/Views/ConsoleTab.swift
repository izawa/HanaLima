import AppKit
import LimaKit
import SwiftTerm
import SwiftUI

/// A `limactl shell` session in an embedded terminal, or the guest's serial console (`nc -U`
/// on the driver's `serialv.sock`). Sessions are cached per instance so switching tabs or
/// instances doesn't kill the shell.
@MainActor
@Observable
final class TerminalSession: NSObject, LocalProcessTerminalViewDelegate {
    let terminal: LocalProcessTerminalView
    private(set) var isRunning = false
    /// Shell-style exit code of the last session.
    private(set) var exitCode: Int32?
    private(set) var title = ""
    /// Set while waiting to retry a connection that failed right away.
    private(set) var retryAttempt: Int?

    /// A failure within this many seconds of connecting counts as "SSH not ready yet".
    private static let quickFailure: TimeInterval = 10
    private static let maxRetries = 10
    private static let retryDelay: Duration = .seconds(3)

    @ObservationIgnored private var client: LimaClient?
    @ObservationIgnored private var instance = ""
    /// Set for a serial session: the console socket (raw terminal, no local echo).
    @ObservationIgnored private var serialSocket: String?
    @ObservationIgnored private var startedAt = Date.distantPast
    @ObservationIgnored private var attempts = 0
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    /// Set by `terminate`: an exit we asked for is never retried.
    @ObservationIgnored private var stoppedOnPurpose = false
    /// Holds a session asked to end (a closed tab, a stopped VM) until its child is reaped.
    @ObservationIgnored private var keptUntilExit: TerminalSession?
    /// The child of the current launch (0: none).
    @ObservationIgnored private var pid: pid_t = 0
    /// Asked before an automatic retry; false once the VM has stopped.
    @ObservationIgnored var shouldRetry: @MainActor () -> Bool = { false }

    override init() {
        terminal = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        super.init()
        terminal.processDelegate = self
        terminal.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    }

    /// Connects now. Resets the automatic-retry budget (this is also the "再接続" action).
    func start(client: LimaClient, instance: String, serialSocket: String? = nil) {
        retryTask?.cancel()
        retryAttempt = nil
        attempts = 0
        self.serialSocket = serialSocket
        launch(client: client, instance: instance)
    }

    /// The terminal's pty in raw mode (keys go straight to the guest), then nc on the socket.
    private static let serialScript = "stty raw -echo 2>/dev/null; exec /usr/bin/nc -U \"$1\""

    private func launch(client: LimaClient, instance: String) {
        guard !isRunning else { return }
        self.client = client
        self.instance = instance
        let (executable, args) = serialSocket.map { ("/bin/sh", ["-c", Self.serialScript, "hanalima-serial", $0]) }
            ?? client.shellCommand(instance)
        var env = client.environment
        env["TERM"] = "xterm-256color"
        env["LANG"] = env["LANG"] ?? "ja_JP.UTF-8"
        exitCode = nil
        stoppedOnPurpose = false
        isRunning = true
        startedAt = .now
        attempts += 1
        let previous = terminal.process?.shellPid ?? 0
        terminal.startProcess(executable: executable, args: args,
                              environment: env.map { "\($0.key)=\($0.value)" })
        // SwiftTerm returns quietly when it can't open a pty, leaving the old pid in place. A
        // child that exits at once may already read as not running, but has a new pid.
        let started = terminal.process?.shellPid ?? 0
        guard started != 0, terminal.process?.running == true || started != previous else {
            pid = 0
            isRunning = false
            exitCode = -1  // tried: the console doesn't connect it again on its own
            feed(String(localized: "\r\n[HanaLima] 端末を開けませんでした。\r\n"))
            return
        }
        pid = started
        // SwiftTerm leaves the pty open across exec: without this, every later tab's child
        // would hold this one's pty until it exits.
        if let fd = terminal.process?.childfd, fd >= 0 { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
    }

    func terminate() {
        retryTask?.cancel()
        retryAttempt = nil
        stoppedOnPurpose = true
        // Not SwiftTerm's terminate(): it stops watching the child, which then is never reaped
        // (a zombie) and never reports its exit.
        guard isRunning, pid != 0 else { return }
        keptUntilExit = self
        kill(pid, SIGTERM)
    }

    private func handleExit(_ code: Int32?) {
        isRunning = false
        keptUntilExit = nil
        pid = 0
        exitCode = code
        // ssh exits with 255 when it can't connect, e.g. while the guest's sshd is still booting.
        let failedFast = code != 0 && Date.now.timeIntervalSince(startedAt) < Self.quickFailure
        guard failedFast, !stoppedOnPurpose, attempts <= Self.maxRetries, shouldRetry(), let client else { return }
        retryAttempt = attempts
        feed(String(localized: "\r\n[HanaLima] 接続できませんでした。3 秒後に再試行します（\(attempts)/\(Self.maxRetries)）…\r\n"))
        let instance = instance
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: Self.retryDelay)
            guard let self, !Task.isCancelled, self.shouldRetry() else { return }
            self.retryAttempt = nil
            self.launch(client: client, instance: instance)
        }
    }

    private func feed(_ text: String) {
        terminal.feed(text: text)
    }

    nonisolated func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    nonisolated func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        Task { @MainActor in self.title = title }
    }

    nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    nonisolated func processTerminated(source: TerminalView, exitCode: Int32?) {
        // SwiftTerm reports the raw waitpid status.
        let code = exitCode.map { ExitStatus.decode(waitStatus: $0) }
        Task { @MainActor in self.handleExit(code) }
    }
}

/// One VM's console: its shell tabs and the serial console (there is one hvc0).
@MainActor
@Observable
final class VMConsole {
    private(set) var tabs = ConsoleTabList()
    /// Lima's host agent for the boot these shells belong to.
    @ObservationIgnored fileprivate var hostAgentPID: Int?

    init(hostAgentPID: Int?) { self.hostAgentPID = hostAgentPID }
    @ObservationIgnored private var shells: [Int: TerminalSession] = [:]
    @ObservationIgnored private(set) lazy var serial = TerminalSession()

    func shell(_ number: Int) -> TerminalSession {
        if let s = shells[number] { return s }
        let s = TerminalSession()
        shells[number] = s
        return s
    }

    var selectedShell: TerminalSession { shell(tabs.selected) }

    /// A new tab, selected; nil at the limit.
    func addShell() -> TerminalSession? {
        tabs.add().map(shell)
    }

    func closeShell(_ number: Int) {
        guard tabs.canClose else { return }
        tabs.close(number)
        shells.removeValue(forKey: number)?.terminate()
    }

    func select(_ number: Int) { tabs.select(number) }

    fileprivate var hasRunningShell: Bool { shells.values.contains(where: \.isRunning) || serial.isRunning }

    fileprivate func terminateAll() {
        shells.values.forEach { $0.terminate() }
        serial.terminate()
    }
}

/// Consoles by VM name, so switching tabs or VMs doesn't end the shells.
@MainActor
final class TerminalSessions {
    static let shared = TerminalSessions()
    private var consoles: [String: VMConsole] = [:]

    func console(for instance: LimaInstance) -> VMConsole {
        if let c = consoles[instance.name] { return c }
        let c = VMConsole(hostAgentPID: instance.hostAgentPID)
        consoles[instance.name] = c
        return c
    }

    /// Ends the consoles of VMs that stopped, restarted (a new host agent) or are gone, so the
    /// next visit opens a fresh shell (a rename, which needs a stopped VM, so never moves one).
    func keepOnly(running instances: [LimaInstance]) {
        let agents = Dictionary(instances.filter(\.isRunning).map { ($0.name, $0.hostAgentPID) },
                                uniquingKeysWith: { a, _ in a })
        for (name, console) in consoles {
            guard let agent = agents[name] else { consoles.removeValue(forKey: name)?.terminateAll(); continue }
            guard agent != console.hostAgentPID, agent != nil else { continue }
            // A new boot: its shells have ended with the old one. One still running means this
            // listing is the older of two overlapping refreshes; leave it alone.
            if console.hostAgentPID == nil { console.hostAgentPID = agent }
            else if !console.hasRunningShell { consoles.removeValue(forKey: name)?.terminateAll() }
        }
    }
}

struct ConsoleTab: View {
    enum Kind: String, CaseIterable, Identifiable {
        case shell, serial
        var id: String { rawValue }
    }

    @Environment(AppModel.self) private var model
    let instance: LimaInstance
    @State private var kind: Kind = .shell

    /// The guest's console socket: HanaLima's driver (and Lima's QEMU) serve one; Lima's vz doesn't.
    private var serialSocket: String? {
        let path = instance.instanceDir.appending(path: DriverControl.serialSocketName).path
        return FileManager.default.fileExists(atPath: path) ? path : nil
    }

    var body: some View {
        if instance.isRunning, model.isPaused(instance.name) {
            // A paused guest answers nothing; an open session resumes with the VM.
            ContentUnavailableView {
                Label("一時停止中です", systemImage: "pause.fill")
            } description: {
                Text("再開すると、コンソールを使えます。")
            } actions: {
                Button("再開") { model.resume(instance.name) }.disabled(model.isBusy(instance.name))
            }
        } else if instance.isRunning, let client = model.client {
            let serial = kind == .serial ? serialSocket : nil
            let console = TerminalSessions.shared.console(for: instance)
            let session = serial == nil ? console.selectedShell : console.serial
            let ready = model.isReady(instance.name)
            if serial == nil && !ready && !session.isRunning && session.exitCode == nil {
                // Lima lists the VM as Running as soon as it boots, but SSH comes up later.
                ContentUnavailableView {
                    Label("起動処理中です", systemImage: "hourglass")
                } description: {
                    Text("SSH の準備ができると自動で接続します。")
                } actions: {
                    Button("今すぐ接続") { connect(session, client) }
                }
                .onChange(of: ready) { _, isReady in
                    if isReady { connect(session, client) }
                }
            } else {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Image(systemName: serial == nil ? "terminal" : "cable.connector.horizontal")
                        Text(status(of: session, serial: serial != nil)).lineLimit(1)
                        Spacer()
                        if serialSocket != nil {
                            Picker("", selection: $kind) {
                                Text("シェル").tag(Kind.shell)
                                Text("シリアル").tag(Kind.serial)
                            }
                            .pickerStyle(.segmented).labelsHidden().fixedSize()
                            .help("シリアル: ゲストのコンソール（hvc0）。設定タブの「コンソールに自動ログイン」の例を入れた仮想マシンならログインできます。")
                        }
                        if session.isRunning {
                            Button("切断") { session.terminate() }
                        } else if session.retryAttempt != nil {
                            ProgressView().controlSize(.small)
                            Button("中止") { session.terminate() }
                        } else {
                            Button("再接続") { connect(session, client) }
                        }
                    }
                    .font(.callout)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    Divider()
                    if serial == nil {
                        ShellTabStrip(console: console, canAdd: ready) {
                            if let new = console.addShell() { connect(new, client) }
                        }
                        Divider()
                    }
                    TerminalHost(terminal: session.terminal)
                        .padding(4)
                        .background(Color(nsColor: .textBackgroundColor))
                }
                .task(id: ObjectIdentifier(session)) {
                    if !session.isRunning && session.exitCode == nil && session.retryAttempt == nil {
                        connect(session, client)
                    }
                }
            }
        } else {
            ContentUnavailableView {
                Label("仮想マシンは停止しています", systemImage: "terminal")
            } description: {
                Text("起動するとここでシェルを使えます。")
            } actions: {
                Button("起動") { model.start(instance.name) }
                    .disabled(model.isBusy(instance.name))
            }
        }
    }

    private func connect(_ session: TerminalSession, _ client: LimaClient) {
        let name = instance.name
        session.shouldRetry = { [weak model] in model?.instance(named: name)?.isRunning == true }
        session.start(client: client, instance: name, serialSocket: kind == .serial ? serialSocket : nil)
    }

    private func status(of session: TerminalSession, serial: Bool) -> String {
        if session.isRunning {
            if serial { return String(localized: "シリアルコンソール（hvc0）") }
            return session.title.isEmpty ? "limactl shell \(instance.name)" : session.title
        }
        if let attempt = session.retryAttempt {
            return String(localized: "接続を再試行しています（\(attempt) 回目の失敗）…")
        }
        return String(localized: "シェルは終了しました（終了コード \(session.exitCode.map(String.init) ?? "—")）")
    }
}

/// The shell tabs of one VM, with a button for a new one (⌘T).
private struct ShellTabStrip: View {
    let console: VMConsole
    /// False until the VM is ready for SSH.
    let canAdd: Bool
    let add: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            // Every tab stays in sight: names shrink to numbers when the window is narrow, and
            // only a very narrow one scrolls (an overlay scroller may not show without a trackpad).
            ViewThatFits(in: .horizontal) {
                row(compact: false)
                row(compact: true)
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) { row(compact: true) }
                        .onChange(of: console.tabs.selected) { _, number in
                            withAnimation { proxy.scrollTo(number) }
                        }
                        .onAppear { proxy.scrollTo(console.tabs.selected) }
                }
            }
            Spacer(minLength: 0)
            if console.tabs.canAdd {
                Button(action: add) { Image(systemName: "plus") }
                    .buttonStyle(.borderless)
                    .keyboardShortcut("t")
                    .disabled(!canAdd)
                    .help("新しいシェルのタブ（⌘T）")
            } else {
                Divider().frame(height: 14)
                // A disabled button shows no tooltip, so the limit is said in text.
                Text("タブは \(ConsoleTabList.limit) つまでです")
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .help("1 台の仮想マシンで開けるシェルのタブは \(ConsoleTabList.limit) つまでです。もっと要るときは、タブの中で tmux などを使ってください。")
            }
        }
        .font(.callout)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    private func row(compact: Bool) -> some View {
        HStack(spacing: 2) {
            ForEach(console.tabs.numbers, id: \.self) { number in
                tab(number, compact: compact).id(number)
            }
        }
    }

    private func tab(_ number: Int, compact: Bool) -> some View {
        let running = console.shell(number).isRunning
        let selected = number == console.tabs.selected
        return HStack(spacing: 4) {
            Button { console.select(number) } label: { compact ? Text(verbatim: "\(number)") : Text("シェル \(number)") }
                .accessibilityLabel(Text("シェル \(number)"))
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            if console.tabs.canClose {
                Button { console.closeShell(number) } label: { Image(systemName: "xmark").font(.caption2) }
                    .buttonStyle(.borderless)
                    .help("タブを閉じる")
            }
        }
        .foregroundStyle(running ? .primary : .secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(selected ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 5))
        .help(tooltip(number, compact: compact, running: running))
    }

    /// One tooltip for the whole tab: an inner one would lose to the outer.
    private func tooltip(_ number: Int, compact: Bool, running: Bool) -> String {
        switch (compact, running) {
        case (true, true): String(localized: "シェル \(number)")
        case (true, false): String(localized: "シェル \(number)（切断しています）")
        case (false, true): ""
        case (false, false): String(localized: "切断しています")
        }
    }
}

/// Hosts a cached terminal view; the view itself outlives this representable.
private struct TerminalHost: NSViewRepresentable {
    let terminal: LocalProcessTerminalView

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        attach(to: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        // The same container hosts the shell and the serial terminal in turn: switching back
        // finds the other one still on top, so check that this terminal is the only subview.
        if container.subviews != [terminal] { attach(to: container) }
    }

    private func attach(to container: NSView) {
        for view in container.subviews where view !== terminal { view.removeFromSuperview() }
        terminal.removeFromSuperview()
        terminal.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(terminal)
        NSLayoutConstraint.activate([
            terminal.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            terminal.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            terminal.topAnchor.constraint(equalTo: container.topAnchor),
            terminal.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        DispatchQueue.main.async { container.window?.makeFirstResponder(terminal) }
    }
}
