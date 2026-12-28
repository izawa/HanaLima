import Foundation
import LimaKit

/// A send or fetch sheet to open, from the overview tab, the context menu or a drop.
struct TransferRequest: Identifiable {
    let id = UUID()
    let instance: String
    let direction: FileTransfer.Direction
    /// For a send: the dropped file or folder.
    var source: URL? = nil
    /// A fetch an MCP client asked for (docs/14): the guest path is its, the folder the person's.
    var agentPlan: VMJobs.Plan? = nil
}

/// One copy, checked and confirmed in the sheet.
struct TransferPlan {
    let instance: String
    let direction: FileTransfer.Direction
    /// Send: the Mac item. Fetch: the Mac folder it goes into.
    let hostURL: URL
    /// Send: the guest folder. Fetch: the guest item.
    let guestPath: String
    /// The item's name where it ends up.
    let name: String

    /// Where the item ends up, for the sheets.
    var destination: String {
        switch direction {
        case .send: FileTransfer.guestDestination(folder: guestPath, name: name)
        case .fetch: hostURL.appendingPathComponent(name).path
        }
    }
}

extension AppModel {
    /// Windows guests have no `sh` or POSIX paths: the transfer actions aren't shown for them.
    func offersTransfer(_ name: String) -> Bool {
        instance(named: name)?.isWindowsGuest != true
    }

    /// Where the VM's shared folders appear in the guest (the effective config expands them).
    func shareMountPoints(_ name: String) -> [String] {
        (instance(named: name)?.config?["mounts"]?.arrayValue ?? []).compactMap {
            $0["mountPoint"]?.stringValue ?? $0["location"]?.stringValue
        }
    }

    /// The Mac folders a guest running now can write to (see `FileTransfer.reaches`).
    var foldersGuestsCanWrite: [URL] {
        instances.filter { $0.status != .stopped }.flatMap { $0.config?["mounts"]?.arrayValue ?? [] }
            .filter { $0["writable"]?.boolValue == true }
            .compactMap { $0["location"]?.stringValue.map { URL(filePath: ($0 as NSString).expandingTildeInPath) } }
    }

    /// Why files can't be sent to or fetched from `name` now (nil when they can).
    func transferBlocker(_ name: String) -> String? {
        guard let instance = instance(named: name) else { return "" }
        if !offersTransfer(name) {
            return String(localized: "Windows のゲストとはファイルを送受信できません。")
        }
        if !instance.isRunning { return String(localized: "起動するとファイルを送受信できます。") }
        if isPaused(name) { return String(localized: "一時停止中はファイルを送受信できません。") }
        if isBusy(name) { return String(localized: "処理中はファイルを送受信できません。") }
        if !isReady(name) { return String(localized: "起動が終わるとファイルを送受信できます。") }
        return nil
    }

    /// Opens the send sheet, or says why it can't (for a drop, where nothing is disabled).
    func requestSend(to name: String, sources: [URL]) {
        if let blocker = transferBlocker(name) {
            alert = AlertMessage(title: String(localized: "「\(name)」へ送れません"), message: blocker)
        } else if sources.count != 1 {
            alert = AlertMessage(title: String(localized: "1 つずつ送ってください"),
                                 message: String(localized: "一度に送れるのは、ファイルかフォルダを 1 つだけです。"))
        } else {
            transferRequest = TransferRequest(instance: name, direction: .send, source: sources[0])
        }
    }

    /// Starts the copy as an operation (so start/stop wait) and returns its output for the sheet.
    /// `recursive` false copies one file only; `finished` follows limactl's exit.
    func startTransfer(_ plan: TransferPlan, recursive: Bool = true,
                       finished: (@MainActor (ScriptRun.State) -> Void)? = nil) -> ScriptRun? {
        guard let client, transferBlocker(plan.instance) == nil else { return nil }
        let run: ScriptRun
        let copy: (lines: AsyncThrowingStream<OutputLine, Error>, interrupt: @Sendable () -> Void)
        let copying = String(localized: "コピーしています。scp は進み具合を表示しません。")
        switch plan.direction {
        case .send:
            run = ScriptRun(title: String(localized: "「\(plan.name)」を送る"), instance: plan.instance,
                            subtitle: String(localized: "「\(plan.instance)」の \(plan.destination) へ送ります"),
                            cancelNote: String(localized: "ゲストに途中までのファイルが残っていることがあります"),
                            quiet: .init(running: copying,
                                         success: String(localized: "「\(plan.instance)」の \(plan.destination) に送りました。")))
            copy = client.copy(source: plan.hostURL.path, target: FileTransfer.guestOperand(instance: plan.instance, path: plan.guestPath))
        case .fetch:
            let destination = plan.hostURL.appendingPathComponent(plan.name)
            run = ScriptRun(title: String(localized: "「\(plan.name)」を取り出す"), instance: plan.instance,
                            subtitle: String(localized: "「\(plan.instance)」から \(destination.path) へ取り出します"),
                            revealURL: destination,
                            quiet: .init(running: copying,
                                         success: String(localized: "\(destination.path) に取り出しました。")))
            do {
                copy = try client.fetch(from: plan.instance, path: plan.guestPath, into: plan.hostURL, name: plan.name, recursive: recursive)
            } catch {
                alert = AlertMessage(title: String(localized: "取り出しを始められませんでした"), message: error.localizedDescription)
                return nil
            }
        }
        let name = plan.instance
        operations[name] = Operation(kind: .transfer)
        // The operation lasts until limactl has exited, also after "cancel" (see ScriptRun).
        run.start(copy.lines, interrupt: copy.interrupt) { [weak self] state in
            finished?(state)
            guard let self, self.operations[name]?.kind == .transfer else { return }
            self.operations[name] = nil
        }
        return run
    }
}
