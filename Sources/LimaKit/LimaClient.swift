import Foundation
import Synchronization

/// Front end for the `limactl` CLI. Every operation maps to a command a user could type.
public struct LimaClient: Sendable {
    public let limactlURL: URL
    public let runner: ProcessRunner

    /// Directories prepended to PATH: apps launched from Finder don't inherit the shell's PATH,
    /// but limactl needs to find helpers such as qemu-img and the guest agents.
    static let extraPaths = ["/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin"]

    public init(limactlURL: URL, environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.limactlURL = limactlURL
        var env = environment
        let current = env["PATH"].map { $0.split(separator: ":").map(String.init) } ?? ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let merged = Self.extraPaths.filter { !current.contains($0) } + current
        env["PATH"] = merged.joined(separator: ":")
        // Some commands write into the current directory (e.g. `limactl edit` saves
        // lima.REJECTED.yaml), so give them a scratch directory of their own.
        self.runner = ProcessRunner(executableURL: limactlURL, environment: env,
                                    currentDirectoryURL: Self.workDirectory)
    }

    /// `$TMPDIR/HanaLima`, created on demand.
    static let workDirectory: URL = {
        let dir = FileManager.default.temporaryDirectory.appending(path: "HanaLima", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// Finds limactl: `$LIMACTL` first, then the usual Homebrew locations, then PATH.
    public static func locate(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        let fm = FileManager.default
        var candidates: [String] = []
        if let explicit = environment["LIMACTL"], !explicit.isEmpty { candidates.append(explicit) }
        candidates += extraPaths.map { "\($0)/limactl" }
        candidates += (environment["PATH"] ?? "").split(separator: ":").map { "\($0)/limactl" }
        return candidates.first { fm.isExecutableFile(atPath: $0) }.map(URL.init(fileURLWithPath:))
    }

    /// The process environment limactl runs with (also used for the embedded terminal).
    public var environment: [String: String] { runner.environment }

    // MARK: - Queries

    public func version() async throws -> String {
        let out = try await runner.run(["--version"]).stdoutString
        // "limactl version 2.2.1"
        return out.split(separator: " ").last.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? out
    }

    /// `yaml` as Lima would run it on this Mac: defaults, `_config/default.yaml` and
    /// `override.yaml` applied (`limactl validate --fill`). Throws if Lima rejects it.
    public func filledConfig(_ yaml: String) async throws -> String {
        let file = FileManager.default.temporaryDirectory.appending(path: "hanalima-fill-\(UUID().uuidString).yaml")
        try yaml.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        return try await runner.run(["validate", "--fill", file.path]).stdoutString
    }

    public func list() async throws -> [LimaInstance] {
        let out = try await runner.run(["list", "--format=json", "--tty=false"])
        return try LimaInstance.decodeList(out.stdout)
    }

    /// The templates `limactl create` accepts, with their files (from `limactl info`, which lists
    /// the same names as `--list-templates` plus the internal `_images/`, `_default/` ones).
    /// "Latest" templates are resolved to the versioned image they use now.
    public func templates() async throws -> [LimaTemplate] {
        struct Info: Decodable {
            struct Template: Decodable { var name: String; var location: String? }
            var templates: [Template]
        }
        let out = try await runner.run(["info"])
        let info = try JSONDecoder().decode(Info.self, from: out.stdout)
        return info.templates.filter { !$0.name.hasPrefix("_") }.map { t in
            var template = LimaTemplate(name: t.name, location: t.location.map { URL(filePath: $0) })
            template.resolvedImage = TemplateCatalog.resolveImage(of: template)
            return template
        }
    }

    /// `LIMA_HOME`: where Lima keeps instances and disks (`~/.lima` unless overridden).
    public func limaHome() async throws -> URL {
        struct Info: Decodable { var limaHome: String }
        let out = try await runner.run(["info"])
        return URL(filePath: try JSONDecoder().decode(Info.self, from: out.stdout).limaHome, directoryHint: .isDirectory)
    }

    /// `limactl prune`: deletes Lima's download cache. With `keepReferred`, keeps the files that an
    /// instance or a template still points to (so only images left behind by Lima updates go).
    /// Instances don't depend on the cache; a deleted image is downloaded again when needed.
    public func prune(keepReferred: Bool) -> AsyncThrowingStream<LogEntry, Error> {
        logStream(["prune", "--tty=false"] + (keepReferred ? ["--keep-referred"] : []))
    }

    /// Reads the instance's `lima.yaml` as written by `limactl create`.
    public func configYAML(of instance: LimaInstance) throws -> String {
        try String(contentsOf: instance.configURL, encoding: .utf8)
    }

    /// The editable config, combining the raw lima.yaml with the effective config from `list`.
    public func config(of instance: LimaInstance) throws -> InstanceConfig {
        InstanceConfig(raw: try JSONValue.parseYAML(configYAML(of: instance)), effective: instance.config)
    }

    public func disks() async throws -> [LimaDisk] {
        let out = try await runner.run(["disk", "list", "--json", "--tty=false"])
        return try LimaDisk.decodeList(out.stdout)
    }

    // MARK: - Editing (instance must be stopped)

    /// Applies yq expressions with `limactl edit --set`, which validates the result.
    public func edit(_ name: String, set expressions: [String]) -> AsyncThrowingStream<LogEntry, Error> {
        logStream(["edit", name, "--start=false"] + expressions.flatMap { ["--set", $0] })
    }

    /// Replaces lima.yaml with `yaml` through `limactl edit`, so Lima validates it exactly as it
    /// would an interactive edit. limactl only reads a whole document through `$VISUAL`, so we
    /// point that at a script that copies our content into the editor's temp file.
    public func replaceConfig(_ name: String, yaml: String) -> AsyncThrowingStream<LogEntry, Error> {
        let source = Self.workDirectory.appending(path: "edit-\(UUID().uuidString).yaml")
        do {
            try yaml.write(to: source, atomically: true, encoding: .utf8)
            let editor = try Self.copyEditorScript()
            let stream = logStream(["edit", name, "--start=false"], tty: true,
                                   extraEnvironment: ["VISUAL": editor.path, "HANALIMA_EDIT_SOURCE": source.path])
            return AsyncThrowingStream { continuation in
                let task = Task {
                    defer { try? FileManager.default.removeItem(at: source) }
                    do {
                        for try await entry in stream { continuation.yield(entry) }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        } catch {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
    }

    private static func copyEditorScript() throws -> URL {
        let url = workDirectory.appending(path: "copy-editor.sh")
        let script = "#!/bin/sh\nexec /bin/cp \"$HANALIMA_EDIT_SOURCE\" \"$1\"\n"
        if (try? String(contentsOf: url, encoding: .utf8)) != script {
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        return url
    }

    // MARK: - Disks

    /// `size` uses Lima's syntax, e.g. "20GiB".
    public func createDisk(_ name: String, size: String, format: String = "qcow2") -> AsyncThrowingStream<LogEntry, Error> {
        logStream(["disk", "create", name, "--size=\(size)", "--format=\(format)"])
    }

    public func resizeDisk(_ name: String, size: String) -> AsyncThrowingStream<LogEntry, Error> {
        logStream(["disk", "resize", name, "--size=\(size)"])
    }

    public func deleteDisk(_ name: String) -> AsyncThrowingStream<LogEntry, Error> {
        logStream(["disk", "delete", name])
    }

    // MARK: - Lifecycle (streamed so the UI can show progress)

    public func create(_ options: CreateOptions) -> AsyncThrowingStream<LogEntry, Error> {
        logStream(options.arguments)
    }

    /// `limactl clone` (the source must be stopped). See `InstanceCopy`.
    public func clone(_ source: String, as name: String, set expressions: [String] = []) -> AsyncThrowingStream<LogEntry, Error> {
        logStream(["clone", "--tty=false"] + expressions.flatMap { ["--set", $0] } + [source, name])
    }

    /// `limactl rename` (the instance must be stopped). See `InstanceRename`.
    public func rename(_ name: String, to newName: String) -> AsyncThrowingStream<LogEntry, Error> {
        logStream(["rename", "--tty=false", name, newName])
    }

    /// Runs `script` in the guest through `limactl shell`, fed to `sh -s` on stdin (so nothing
    /// in it needs quoting), as root with `asRoot`. Streams its output; the VM must be ready.
    /// `background` for a script that runs as long as something is on screen: the app ends it
    /// when it quits.
    public func runScript(in name: String, script: String, asRoot: Bool, background: Bool = false) -> AsyncThrowingStream<OutputLine, Error> {
        // SIGTERM on cancel: limactl shell ignores SIGINT and waits for the remote command.
        runner.lines(Self.scriptArguments(name: name, asRoot: asRoot), background: background, input: Data(script.utf8),
                     terminateOnCancel: true)
    }

    /// `limactl copy` of one file or folder (see `FileTransfer`); one side is `instance:path`.
    /// `interrupt` sends SIGINT, which limactl passes on to scp (SIGTERM ended limactl but left
    /// scp copying, 2026-12-04), and the output goes on until limactl has exited. A copy stopped
    /// this way may exit 0, so the caller has to remember that it stopped it.
    public func copy(source: String, target: String, recursive: Bool = true) -> (lines: AsyncThrowingStream<OutputLine, Error>,
                                                                                interrupt: @Sendable () -> Void) {
        runner.interruptibleLines(FileTransfer.copyArguments(source: source, target: target, recursive: recursive))
    }

    /// `copy` of the guest's `path` into `folder` on the Mac, by way of a private folder there
    /// (`FetchStage`): the item appears under `name` once it is complete, or not at all.
    public func fetch(from name: String, path: String, into folder: URL, name item: String,
                      recursive: Bool = true) throws -> (lines: AsyncThrowingStream<OutputLine, Error>, interrupt: @Sendable () -> Void) {
        let stage = try FetchStage(in: folder)
        let copy = copy(source: FileTransfer.guestOperand(instance: name, path: path), target: stage.url.path, recursive: recursive)
        // limactl may exit 0 after an interrupt, with part of the item.
        let interrupted = Mutex(false)
        let lines = AsyncThrowingStream<OutputLine, Error> { continuation in
            Task {
                var failure: (any Error)?
                do {
                    for try await line in copy.lines { continuation.yield(line) }
                    guard !interrupted.withLock({ $0 }) else { throw CancellationError() }
                    try stage.place(item)
                } catch { failure = error }
                // Before the end is known: then nothing of the copy is left.
                stage.discard()
                continuation.finish(throwing: failure)
            }
        }
        return (lines, { interrupted.withLock { $0 = true }; copy.interrupt() })
    }

    /// Looks at the guest side of a copy (see `FileTransfer.GuestProbe`): the folder a send
    /// goes into, with the sent item's name, or a fetch's source with `itemName` nil.
    public func probeGuest(in name: String, path: String, itemName: String?) async throws -> FileTransfer.GuestProbe {
        let output = runScript(in: name, script: FileTransfer.probeScript(path: path, itemName: itemName), asRoot: false)
        return try await FileTransfer.probe(output)
    }

    static func scriptArguments(name: String, asRoot: Bool) -> [String] {
        ["shell", "--tty=false", name] + (asRoot ? ["sudo", "--"] : []) + ["sh", "-s"]
    }

    public func start(_ name: String) -> AsyncThrowingStream<LogEntry, Error> {
        #if DEBUG
        // To see a start that gives up while the VM goes on booting, without waiting 10 minutes.
        if let timeout = ProcessInfo.processInfo.environment["HANALIMA_START_TIMEOUT"] {
            return logStream(["start", "--timeout=\(timeout)", name])
        }
        #endif
        return logStream(["start", name])
    }

    public func stop(_ name: String, force: Bool = false) -> AsyncThrowingStream<LogEntry, Error> {
        logStream(["stop"] + (force ? ["--force"] : []) + [name])
    }

    public func restart(_ name: String) -> AsyncThrowingStream<LogEntry, Error> {
        logStream(["restart", name])
    }

    public func delete(_ name: String, force: Bool = false) -> AsyncThrowingStream<LogEntry, Error> {
        logStream(["delete"] + (force ? ["--force"] : []) + [name])
    }

    // MARK: - Screenshots

    /// A PNG of the VM's display window. Lima 2.2 supports this only for VZ instances with
    /// `video.display` enabled, while their window is open (the host agent captures it).
    public func screenshot(_ name: String) async throws -> Data {
        let dir = Self.workDirectory.appending(path: "screenshots", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appending(path: "\(name)-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        _ = try await runner.run(["screenshot", name, "-o", file.path, "--tty=false"])
        return try Data(contentsOf: file)
    }

    // MARK: - Snapshots (QEMU only; see LimaSnapshot)

    /// Lima 2.3 prints `ID TAG CREATED` and offers `--json`; Lima 2.2 printed qemu-img's table and
    /// rejects the flag, so that is the fallback.
    public func snapshots(_ name: String) async throws -> [LimaSnapshot] {
        if let out = try? await runner.run(["snapshot", "list", name, "--json", "--tty=false"]) {
            return LimaSnapshot.parseJSONLines(out.stdoutString)
        }
        return LimaSnapshot.parseList(try await runner.run(["snapshot", "list", name, "--tty=false"]).stdoutString)
    }

    public func createSnapshot(_ name: String, tag: String) -> AsyncThrowingStream<LogEntry, Error> {
        logStream(["snapshot", "create", name, "--tag", tag])
    }

    /// Restores the main disk to `tag`. Changes made after the snapshot are lost. Lima 2.3 looks
    /// the tag up and refuses one that isn't unique; HanaLima's tags are.
    public func applySnapshot(_ name: String, tag: String) -> AsyncThrowingStream<LogEntry, Error> {
        logStream(["snapshot", "apply", name, "--tag", tag])
    }

    public func deleteSnapshot(_ name: String, tag: String) -> AsyncThrowingStream<LogEntry, Error> {
        logStream(["snapshot", "delete", name, "--tag", tag])
    }

    // MARK: - Start at login (`limactl autostart`)

    /// The LaunchAgent `limactl autostart enable` writes. Lima itself treats an instance as
    /// registered exactly when this file exists (pkg/autostart, v2.2.1). While registered,
    /// `limactl start`/`stop` go through launchd.
    public static func autostartPlist(for name: String, home: String = NSHomeDirectory()) -> URL {
        URL(fileURLWithPath: home).appending(path: "Library/LaunchAgents/io.lima-vm.autostart.\(name).plist")
    }

    public func isAutostartEnabled(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: Self.autostartPlist(for: name).path)
    }

    /// Registers or unregisters `name` to start at login. Doesn't start or stop the VM now.
    public func setAutostart(_ name: String, enabled: Bool) async throws {
        _ = try await runner.run(["autostart", enabled ? "enable" : "disable", name, "--tty=false"])
    }

    /// Turns Lima's deletion protection (`limactl protect`/`unprotect`) on or off. Lima refuses
    /// `limactl delete`, even with `--force`, while it is on.
    public func setProtected(_ name: String, enabled: Bool) async throws {
        _ = try await runner.run([enabled ? "protect" : "unprotect", name, "--tty=false"])
    }

    /// Kills `limactl watch` processes orphaned by an earlier app instance that was force-quit
    /// (normal quits clean up via `ProcessRunner.terminateBackgroundProcesses()`). Only processes
    /// with our exact arguments whose parent has died (re-parented to launchd) are touched.
    public func terminateOrphanedWatchers() async {
        let ps = ProcessRunner(executableURL: URL(fileURLWithPath: "/bin/ps"), environment: [:])
        guard let out = try? await ps.run(["-axo", "pid=,ppid=,command="]).stdoutString else { return }
        let signature = "\(limactlURL.path) \(Self.watchArguments.joined(separator: " "))"
        for line in out.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count == 3, parts[1] == "1", parts[2] == signature, let pid = pid_t(parts[0]) else { continue }
            kill(pid, SIGTERM)
        }
    }

    static let watchArguments = ["watch", "--json", "--tty=false"]

    /// Streams `limactl watch --json` for all instances (including ones created later).
    /// Finishes when the process exits; callers should restart it.
    public func watch() -> AsyncThrowingStream<WatchEvent, Error> {
        let lines = runner.lines(Self.watchArguments, background: true)
        return AsyncThrowingStream { continuation in
            let task = Task {
                let decoder = JSONDecoder()
                do {
                    for try await line in lines {
                        guard case .stdout(let text) = line,
                              let event = try? decoder.decode(WatchEvent.self, from: Data(text.utf8))
                        else { continue }
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Command line for an interactive shell in the instance (for a terminal emulator).
    public func shellCommand(_ name: String) -> (executable: String, arguments: [String]) {
        (limactlURL.path, ["shell", name])
    }

    // MARK: -

    /// Runs a command non-interactively with JSON logging and yields its log lines.
    private func logStream(_ arguments: [String], tty: Bool = false,
                           extraEnvironment: [String: String] = [:]) -> AsyncThrowingStream<LogEntry, Error> {
        let lines = runner.lines(arguments + ["--tty=\(tty)", "--log-format=json"],
                                 extraEnvironment: extraEnvironment)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await line in lines {
                        continuation.yield(LogEntry.parse(line.text))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
