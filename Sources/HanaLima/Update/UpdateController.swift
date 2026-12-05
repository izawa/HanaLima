import AppKit
import Foundation
import LimaKit

/// "Check for Updates…" (`AppUpdate`): runs only when the person asks. Checks the latest release,
/// and on request downloads, verifies and stages it. The swap happens once the quit is certain
/// (`AppDelegate.applicationShouldTerminate`), after the blockers are checked once more; a failed
/// swap cancels the quit. The relaunch starts as the app ends.
@MainActor @Observable
final class UpdateController {
    static let shared = UpdateController()

    enum Phase: Equatable {
        case idle
        case checking
        case upToDate(String)
        case localNewer(current: String, latest: String)
        case available(AppUpdate.Release)
        case downloading(AppUpdate.Release, fraction: Double)
        case verifying(AppUpdate.Release)
        case ready(AppUpdate.Release)
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    /// Set by the app at launch; the blockers come from it.
    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The current attempt: a cancelled one ends without touching `phase` or `staged`.
    @ObservationIgnored private var attempt = UUID()
    /// The download's folder (the DMG and its mount point), cleaned up at quit if still there.
    @ObservationIgnored private var workDir: URL?
    /// The staged app and the version it was verified as, checked again and swapped in at quit.
    @ObservationIgnored private var staged: URL?
    @ObservationIgnored private var stagedVersion: AppUpdate.Version?
    /// After the swap: the old app, put in the Trash as the app ends.
    @ObservationIgnored private var replaced: URL?

    var currentVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?" }
    var installed: URL { Bundle.main.bundleURL }

    /// The running app's Developer ID team, read once (it doesn't change while the app runs).
    private static let team = AppUpdate.runningTeam()
    /// The bundle this process was started from (read at launch): the swap replaces only that one,
    /// not a copy another installer put there meanwhile.
    private static let launchedBundle = AppUpdate.fileID(Bundle.main.bundleURL)

    /// Why this copy can't update itself (it can still check and show the release page).
    var installBlocker: String? {
        if Self.team == nil { return String(localized: "このビルドは Developer ID で署名されていないので、自分で入れ替えられません。") }
        switch AppUpdate.installBlocker(bundle: installed) {
        case nil: return nil
        case .notInApplications: return String(localized: "「アプリケーション」フォルダにある HanaLima だけが、自分で入れ替えられます。")
        case .notWritable(let folder):
            return String(localized: "「\(folder)」に書き込む権限がないので、自分で入れ替えられません。管理者のアカウントで入れ替えてください。")
        }
    }

    // MARK: - Check

    func check() {
        switch phase {
        case .checking, .downloading, .verifying, .ready: return  // already under way
        default: break
        }
        phase = .checking
        task = Task {
            do {
                let release = try await AppUpdate.latest(feed: Self.feed)
                guard let current = AppUpdate.Version(currentVersion) else {
                    phase = .failed(String(localized: "このアプリのバージョン（\(currentVersion)）を読めません。"))
                    return
                }
                if release.version > current { phase = .available(release) }
                else if release.version == current { phase = .upToDate(currentVersion) }
                else { phase = .localNewer(current: currentVersion, latest: release.version.description) }
            } catch {
                phase = .failed(Self.reason(String(localized: "GitHub で公開中のバージョンを確かめられませんでした。"), error))
            }
        }
    }

    private static var feed: URL {
        #if DEBUG
        // Tests: a release JSON elsewhere (a file:// URL works).
        if let text = ProcessInfo.processInfo.environment["HANALIMA_UPDATE_FEED"], let url = URL(string: text) { return url }
        #endif
        return AppUpdate.latestURL
    }

    /// A stage's message in the person's language, with the technical detail (English) after it.
    private static func reason(_ stage: String, _ error: Error) -> String {
        "\(stage)\n\(error.localizedDescription)"
    }

    // MARK: - Blockers

    /// What must end before the app is replaced: whatever runs from the app's bundle (HanaLima's
    /// driver: VMs and hosted boots, found by process too, since the VM list may be stale) and
    /// the app's own work in progress.
    var blockers: [String] {
        guard let model else { return [] }
        var out: [String] = []
        let named = model.instances.filter { $0.usesHanaLimaDriver && $0.isRunning }.map(\.name)
        for name in named { out.append(String(localized: "「\(name)」が HanaLima のドライバーで動いています。")) }
        if let session = model.rescueSession, session.isRunning { out.append(String(localized: "「\(session.name)」の救出起動が動いています。")) }
        if let session = model.installSession, session.isRunning { out.append(String(localized: "「\(session.name)」のインストールが動いています。")) }
        if out.isEmpty, !AppUpdate.driverProcesses(in: installed).isEmpty {
            out.append(String(localized: "HanaLima のドライバーが動いています（ターミナルから起動した仮想マシンなど）。"))
        }
        for (name, op) in model.operations.sorted(by: { $0.key < $1.key }) where op.isRunning {
            out.append(String(localized: "「\(name)」で処理をしています。"))
        }
        if model.isDiskBusy || model.isPruningCache { out.append(String(localized: "ディスクかイメージのキャッシュの処理をしています。")) }
        if model.groupRuns.values.contains(where: { !$0.finished }) { out.append(String(localized: "グループの一括操作が動いています。")) }
        if !(AgentHost.current?.unfinishedJobs.isEmpty ?? true) { out.append(String(localized: "AI のジョブが実行中です。")) }
        return out
    }

    /// Hibernated VMs on HanaLima's driver: the new driver may refuse their saved state.
    var hibernatedVMs: [String] {
        guard let model else { return [] }
        return model.instances.filter { $0.usesHanaLimaDriver && model.isHibernated($0.name) }.map(\.name)
    }

    // MARK: - Download, verify, stage

    func downloadAndStage(_ release: AppUpdate.Release) {
        guard installBlocker == nil, let team = Self.team else { return }
        let id = UUID()
        attempt = id
        phase = .downloading(release, fraction: 0)
        let work = AppUpdate.newWorkDir()
        workDir = work
        let installed = self.installed
        task = Task {
            // Each attempt removes its own folder (the DMG, a mount), whichever attempt is current.
            defer {
                AppUpdate.cleanUp(workDir: work)
                if attempt == id { workDir = nil }
            }
            do {
                try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let dmg = work.appending(path: "HanaLima-\(release.version).dmg")
                do { try await fetch(release, to: dmg, attempt: id) } catch {
                    throw Stage(message: String(localized: "DMG をダウンロードできませんでした。"), underlying: error)
                }
                guard attempt == id else { throw CancellationError() }
                phase = .verifying(release)
                // Off the main actor; a cancel stops it at the next step (before mounting, before copying).
                let worker = Task.detached { () throws -> URL in
                    do {
                        try AppUpdate.verifyDownload(dmg, against: release.dmg)
                        try AppUpdate.verifyDMG(dmg, team: team)
                    } catch { throw Stage(message: String(localized: "ダウンロードした DMG が、公開されたものと一致しないか、署名と公証を確かめられません。"), underlying: error) }
                    try Task.checkCancellation()
                    let point: URL, app: URL
                    do { point = try AppUpdate.mount(dmg, in: work) } catch {
                        throw Stage(message: String(localized: "ダウンロードした DMG を開けませんでした。"), underlying: error)
                    }
                    defer { AppUpdate.detach(point) }
                    do { app = try AppUpdate.appInDMG(point) } catch {
                        throw Stage(message: String(localized: "DMG の中に HanaLima が見つかりません。"), underlying: error)
                    }
                    do { try AppUpdate.verifyApp(app, team: team, expected: release.version) } catch {
                        throw Stage(message: String(localized: "DMG の中の HanaLima の署名かバージョンを確かめられません。"), underlying: error)
                    }
                    try Task.checkCancellation()
                    let staged: URL
                    do { staged = try AppUpdate.stage(app, beside: installed) } catch {
                        throw Stage(message: String(localized: "新しい HanaLima を「アプリケーション」フォルダに用意できませんでした。"), underlying: error)
                    }
                    do { try AppUpdate.verifyApp(staged, team: team, expected: release.version) } catch {
                        try? FileManager.default.removeItem(at: staged)
                        throw Stage(message: String(localized: "新しい HanaLima を「アプリケーション」フォルダに用意できませんでした。"), underlying: error)
                    }
                    return staged
                }
                let staged = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                // Cancelled while verifying: this attempt's copy goes with it.
                guard attempt == id else {
                    try? FileManager.default.removeItem(at: staged)
                    return
                }
                self.staged = staged
                stagedVersion = release.version
                phase = .ready(release)
            } catch {
                guard attempt == id else { return }
                if error is CancellationError || (error as? URLError)?.code == .cancelled
                    || ((error as? Stage)?.underlying as? URLError)?.code == .cancelled {
                    phase = .available(release)
                } else if let stage = error as? Stage {
                    phase = .failed(Self.reason(stage.message, stage.underlying))
                } else {
                    phase = .failed(error.localizedDescription)
                }
            }
        }
    }

    /// A failure with the step it happened in (shown in the person's language).
    private struct Stage: Error {
        let message: String
        let underlying: Error
    }

    private func fetch(_ release: AppUpdate.Release, to file: URL, attempt id: UUID) async throws {
        let progress = DownloadDelegate { [weak self] fraction in
            Task { @MainActor in
                guard let self, self.attempt == id, case .downloading = self.phase else { return }
                self.phase = .downloading(release, fraction: fraction)
            }
        }
        let session = AppUpdate.session()
        defer { session.finishTasksAndInvalidate() }
        try await withTaskCancellationHandler {
            let (temp, response) = try await session.download(from: release.dmg.url, delegate: progress)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                throw AppUpdate.Failure("GitHub answered \(http.statusCode).")
            }
            try FileManager.default.moveItem(at: temp, to: file)
        } onCancel: {
            session.invalidateAndCancel()
        }
    }

    /// Stops a download or a verification, or forgets a staged copy.
    func cancel() {
        attempt = UUID()
        task?.cancel()
        task = nil
        if let staged { try? FileManager.default.removeItem(at: staged) }
        staged = nil
        switch phase {
        case .downloading(let r, _), .verifying(let r), .ready(let r): phase = .available(r)
        default: break
        }
    }

    // MARK: - Install at quit

    /// The person chose "Install and Relaunch": quit; the swap waits for the quit to be certain.
    @ObservationIgnored private(set) var installRequested = false

    func installAndRelaunch() {
        guard staged != nil, blockers.isEmpty else { return }
        installRequested = true
        NSApp.terminate(nil)
        installRequested = false  // still here: the quit was cancelled
    }

    /// From `applicationShouldTerminate`, once nothing else holds the quit: swaps the staged app
    /// in. False (the quit is cancelled, the window says why) if something started meanwhile
    /// that the replacement must wait for, or if the swap failed.
    func swapForInstall() -> Bool {
        guard installRequested, let staged else { return true }
        guard blockers.isEmpty else { return false }
        do {
            // The copy may have changed since it was verified: check it again just before. And the
            // installed app must still be the one running.
            if let team = Self.team, let stagedVersion { try AppUpdate.verifyApp(staged, team: team, expected: stagedVersion) }
            else { throw AppUpdate.Failure("The staged copy can't be checked.") }
            let onDisk = NSDictionary(contentsOf: installed.appending(path: "Contents/Info.plist"))
            guard let launched = Self.launchedBundle, AppUpdate.fileID(installed) == launched,
                  onDisk?["CFBundleShortVersionString"] as? String == currentVersion,
                  onDisk?["CFBundleVersion"] as? String == Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else {
                throw AppUpdate.Failure("The installed app has been replaced since HanaLima started.")
            }
            try AppUpdate.swap(staged, with: installed)
        } catch {
            try? FileManager.default.removeItem(at: staged)
            self.staged = nil
            phase = .failed(Self.reason(String(localized: "HanaLima を入れ替えられませんでした。今のバージョンのまま動いています。"), error))
            return false
        }
        self.staged = nil
        replaced = staged  // the old app now
        return true
    }

    /// From `applicationWillTerminate`: after a swap, the old app goes to the Trash and the new
    /// one is opened once this process has ended. Otherwise a staged copy and a download's
    /// folder (a mounted DMG too) are removed.
    func finishAtQuit() {
        if let workDir { AppUpdate.cleanUp(workDir: workDir) }
        if let staged { try? FileManager.default.removeItem(at: staged) }
        guard let replaced else { return }
        // A name the Trash shows (the staging name starts with a dot) and that, if the Trash
        // fails, stays where it can be found (a staging name would be cleaned up at the next launch).
        let old = installed.deletingLastPathComponent().appending(path: "HanaLima (old \(currentVersion)).app")
        let named = (try? FileManager.default.moveItem(at: replaced, to: old)) != nil ? old : replaced
        try? FileManager.default.trashItem(at: named, resultingItemURL: nil)
        Self.relaunch(installed)
    }

    /// Opens `app` once this process has ended (a detached shell; not a background process that
    /// the app stops at quit). Gives up after a minute.
    private static func relaunch(_ app: URL) {
        let p = Process()
        p.executableURL = URL(filePath: "/bin/sh")
        p.arguments = ["-c", #"i=0; while kill -0 "$0" 2>/dev/null; do sleep 0.2; i=$((i+1)); [ $i -gt 300 ] && exit 0; done; exec /usr/bin/open "$1""#,
                       String(ProcessInfo.processInfo.processIdentifier), app.path]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }

    /// At launch: staged copies a HanaLima that has ended left beside this app.
    func removeLeftovers() {
        _ = Self.launchedBundle
        // Off the launch path (a detach can wait on a busy image); a new download is this
        // process's, so it isn't touched.
        Task.detached(priority: .utility) { AppUpdate.removeAbandonedWork() }
        guard AppUpdate.installBlocker(bundle: installed) == nil else { return }
        AppUpdate.removeStaged(beside: installed)
    }
}

/// Reports a download's progress.
private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, Sendable {
    let report: @Sendable (Double) -> Void
    init(report: @escaping @Sendable (Double) -> Void) { self.report = report }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                    totalBytesWritten written: Int64, totalBytesExpectedToWrite expected: Int64) {
        if expected > 0 { report(Double(written) / Double(expected)) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}
