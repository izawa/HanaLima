import Foundation
import LimaKit
import SwiftUI

/// A script run in a guest right now, with its output streamed to a sheet (as opposed to Lima's
/// provisioning, which runs at every boot). Also the engine for host commands aimed at a VM.
@MainActor
@Observable
final class ScriptRun: Identifiable {
    enum State: Equatable {
        case running
        case finished(exit: Int32)
        case cancelled
        case failed(String)
    }

    let id = UUID()
    let title: String
    let instance: String
    /// Show stderr in red (off for tools like ansible-playbook that write their log to stderr).
    let highlightsStderr: Bool
    /// The line under the title (default: "run in <instance>").
    let subtitle: String?
    /// Added to "cancelled", e.g. that a copy may have left a partial file.
    let cancelNote: String?
    /// Offered as "Show in Finder" after a success.
    let revealURL: URL?
    /// For a command that prints nothing (scp): what the empty output says while it runs and
    /// after a success. Such a run gets a smaller sheet.
    let quiet: Quiet?
    struct Quiet {
        let running: String
        let success: String
    }
    private(set) var lines: [OutputLine] = []
    private(set) var state: State = .running
    private(set) var startedAt = Date.now
    private(set) var finishedAt: Date?
    private var task: Task<Void, Never>?
    /// Stops the process but keeps reading until it has exited (see `start`).
    private var interrupt: (@Sendable () -> Void)?
    /// Set once the user asked to stop a run started with `interrupt`.
    private(set) var isStopping = false
    static let maxLines = 5000
    /// How long to wait for an interrupted process before interrupting it again.
    static let stopDeadline: Duration = .seconds(15)

    init(title: String, instance: String, highlightsStderr: Bool = true,
         subtitle: String? = nil, cancelNote: String? = nil, revealURL: URL? = nil, quiet: Quiet? = nil) {
        self.title = title
        self.instance = instance
        self.highlightsStderr = highlightsStderr
        self.subtitle = subtitle
        self.cancelNote = cancelNote
        self.revealURL = revealURL
        self.quiet = quiet
    }

    var isRunning: Bool { state == .running }

    /// Reads `stream` into `lines`. With `interrupt`, "cancel" calls it and the run ends when
    /// the process does, so `completion` means it is gone.
    func start(_ stream: AsyncThrowingStream<OutputLine, Error>, interrupt: (@Sendable () -> Void)? = nil,
               completion: @escaping @MainActor (State) -> Void) {
        self.interrupt = interrupt
        task = Task {
            var result: State = .finished(exit: 0)
            do {
                for try await line in stream {
                    lines.append(line)
                    if lines.count > Self.maxLines { lines.removeFirst(lines.count - Self.maxLines) }
                }
            } catch let error as CommandError {
                result = .finished(exit: error.status)
            } catch is CancellationError {
                result = .cancelled
            } catch {
                result = Task.isCancelled ? .cancelled : .failed(error.localizedDescription)
            }
            if Task.isCancelled || isStopping { result = .cancelled }
            state = result
            finishedAt = .now
            completion(result)
        }
    }

    func cancel() {
        guard isRunning, !isStopping else { return }
        guard let interrupt else { task?.cancel(); return }
        isStopping = true
        interrupt()
        // The run (and the operation it holds) lasts until the process is gone; a process
        // still there after the deadline gets SIGINT again.
        Task { [weak self] in
            try? await Task.sleep(for: Self.stopDeadline)
            if self?.isRunning == true { interrupt() }
        }
    }

    var text: String { lines.map(\.text).joined(separator: "\n") }
}

extension AppModel {
    /// Runs `script` in `name` now (root for `asRoot`) and shows its output. The VM must be
    /// ready (SSH up). Counts as an operation while it runs, so start/stop wait.
    func runScript(_ script: String, in name: String, asRoot: Bool, title: String) {
        guard let client, isReady(name), !isBusy(name), !isPaused(name) else { return }
        let run = ScriptRun(title: title, instance: name)
        operations[name] = Operation(kind: .runScript)
        scriptRun = run
        run.start(client.runScript(in: name, script: script, asRoot: asRoot)) { [weak self] _ in
            guard let self, self.operations[name]?.kind == .runScript else { return }
            self.operations[name] = nil
        }
    }

    /// Provisioning entries run now, in order, as Lima's boot would (see `ProvisionScripts`).
    func runProvisionNow(_ entries: [ProvisionConfig], in name: String, title: String) {
        runScript(ProvisionScripts.combined(entries, instanceName: name), in: name, asRoot: false, title: title)
    }
}

/// The streamed output of a `ScriptRun`.
struct ScriptRunSheet: View {
    @Environment(\.dismiss) private var dismiss
    let run: ScriptRun

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(run.title).font(.headline).lineLimit(1)
                    Text(run.subtitle ?? String(localized: "「\(run.instance)」で実行")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                status
            }
            .padding(12)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(run.lines.enumerated()), id: \.offset) { _, line in
                            Text(line.text)
                                .foregroundStyle(isError(line) ? Color.red : Color.primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(10)
                }
                .background(Color(nsColor: .textBackgroundColor))
                .overlay {
                    if run.lines.isEmpty, let note = quietNote {
                        Text(note).foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
                    }
                }
                .onChange(of: run.lines.count) { _, _ in proxy.scrollTo("end") }
            }
            Divider()
            HStack {
                // Ticks on its own: a quiet run has no output to redraw the sheet.
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(timing).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if run.isRunning {
                    Button("中止") { run.cancel() }.disabled(run.isStopping)
                        .help(run.cancelNote == nil
                              ? String(localized: "接続を切ります。ゲストで実行中のコマンドは、終わるまで動き続けることがあります。")
                              : String(localized: "コピーを止めます。止まるまで数秒かかることがあります。"))
                } else {
                    if let url = run.revealURL, run.state == .finished(exit: 0) {
                        Button("Finder で表示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                    Button("閉じる") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(12)
        }
        .frame(width: 720, height: run.quiet == nil ? 480 : 280)
    }

    /// The empty output's note for a quiet run (nothing once it was cancelled or failed: the
    /// header says so).
    private var quietNote: String? {
        guard let quiet = run.quiet else { return nil }
        switch run.state {
        case .running: return run.isStopping ? nil : quiet.running
        case .finished(exit: 0): return quiet.success
        default: return nil
        }
    }

    private func isError(_ line: OutputLine) -> Bool {
        if case .stderr = line { return run.highlightsStderr }
        return false
    }

    @ViewBuilder private var status: some View {
        switch run.state {
        case .running:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(run.isStopping ? String(localized: "中止しています…") : String(localized: "実行中"))
            }
        case .finished(let exit) where exit == 0:
            Label("成功", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .finished(let exit):
            Label("失敗（終了コード \(exit)）", systemImage: "xmark.octagon.fill").foregroundStyle(.red)
        case .cancelled:
            Label(run.cancelNote.map { String(localized: "中止しました（\($0)）") } ?? String(localized: "中止しました"),
                  systemImage: "stop.circle").foregroundStyle(.secondary).lineLimit(2)
        case .failed(let message):
            Label(message, systemImage: "xmark.octagon.fill").foregroundStyle(.red).lineLimit(2)
        }
    }

    private var timing: String {
        let end = run.finishedAt ?? .now
        let seconds = Int(end.timeIntervalSince(run.startedAt))
        return run.isRunning ? String(localized: "\(seconds) 秒経過") : String(localized: "\(seconds) 秒で終了")
    }
}
