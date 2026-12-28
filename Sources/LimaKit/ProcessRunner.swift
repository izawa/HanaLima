import Foundation

/// Result of a finished command.
public struct CommandOutput: Sendable {
    public let status: Int32
    public let stdout: Data
    public let stderr: String

    public var stdoutString: String { String(decoding: stdout, as: UTF8.self) }
}

/// A line emitted by a streaming command.
public enum OutputLine: Sendable, Equatable {
    case stdout(String)
    case stderr(String)

    public var text: String {
        switch self {
        case .stdout(let s), .stderr(let s): s
        }
    }
}

public struct CommandError: Error, LocalizedError, Sendable {
    public let arguments: [String]
    public let status: Int32
    public let stderr: String

    public var errorDescription: String? {
        let detail = LogEntry.summarize(stderr: stderr)
        return detail.isEmpty
            ? "limactl \(arguments.first ?? "") failed (exit \(status))"
            : detail
    }
}

/// Runs an external executable. Blocking pipe reads happen on dedicated threads so
/// stdout and stderr can never deadlock each other.
public struct ProcessRunner: Sendable {
    public let executableURL: URL
    public let environment: [String: String]
    /// Working directory for child processes (nil inherits ours).
    public let currentDirectoryURL: URL?

    public init(executableURL: URL, environment: [String: String], currentDirectoryURL: URL? = nil) {
        self.executableURL = executableURL
        self.environment = environment
        self.currentDirectoryURL = currentDirectoryURL
    }

    /// Runs to completion, collecting output. Throws `CommandError` on non-zero exit.
    public func run(_ arguments: [String]) async throws -> CommandOutput {
        var stdout = Data()
        var stderr = ""
        for try await chunk in chunks(arguments, handle: ProcessHandle()) {
            switch chunk {
            case .stdout(let d): stdout.append(d.data)
            case .stderr(let d): stderr += String(decoding: d.data, as: UTF8.self)
            }
        }
        // Cancelling stops the process and ends the stream without an error; the output so far
        // must not pass for the command's (a cancelled `limactl list` read as "no VMs").
        try Task.checkCancellation()
        return CommandOutput(status: 0, stdout: stdout, stderr: stderr)
    }

    /// Streams output line by line. `\r` is treated as a line break so progress bars
    /// show up as successive lines. Cancelling the consuming task terminates the process.
    /// Pass `background: true` for long-lived helpers (e.g. `limactl watch`) that must not
    /// outlive the app; see `ProcessRunner.terminateBackgroundProcesses()`.
    /// `input` is written to the process's stdin, then stdin is closed (nil: no stdin).
    /// `terminateOnCancel`: SIGTERM instead of SIGINT when the stream is cancelled.
    public func lines(_ arguments: [String], background: Bool = false,
                      extraEnvironment: [String: String] = [:], input: Data? = nil,
                      terminateOnCancel: Bool = false) -> AsyncThrowingStream<OutputLine, Error> {
        lines(arguments, background: background, extraEnvironment: extraEnvironment, input: input,
              handle: ProcessHandle(terminateOnCancel: terminateOnCancel))
    }

    /// `lines`, plus a way to stop the process that keeps the stream going until it has exited
    /// (cancelling the consumer ends the stream at once, while the process may still run). The
    /// stream then finishes without an error, whatever the exit status.
    public func interruptibleLines(_ arguments: [String]) -> (lines: AsyncThrowingStream<OutputLine, Error>,
                                                              interrupt: @Sendable () -> Void) {
        let handle = ProcessHandle()
        return (lines(arguments, handle: handle), { handle.cancel() })
    }

    private func lines(_ arguments: [String], background: Bool = false,
                       extraEnvironment: [String: String] = [:], input: Data? = nil,
                       handle: ProcessHandle) -> AsyncThrowingStream<OutputLine, Error> {
        // Full: the pipe isn't read on, which holds the process back.
        AsyncThrowingStream(bufferingPolicy: .bufferingOldest(Self.maxQueuedLines)) { continuation in
            let task = Task {
                var out = LineSplitter()
                var err = LineSplitter()
                func pass(_ line: OutputLine) async {
                    while case .dropped = continuation.yield(line) {
                        guard (try? await Task.sleep(for: .milliseconds(5))) != nil else { return }
                    }
                }
                do {
                    for try await chunk in chunks(arguments, background: background,
                                                  extraEnvironment: extraEnvironment, input: input,
                                                  handle: handle) {
                        switch chunk {
                        case .stdout(let d): for l in out.feed(d.data) { await pass(.stdout(l)) }
                        case .stderr(let d): for l in err.feed(d.data) { await pass(.stderr(l)) }
                        }
                    }
                    if let l = out.flush() { await pass(.stdout(l)) }
                    if let l = err.flush() { await pass(.stderr(l)) }
                    continuation.finish()
                } catch {
                    if let l = out.flush() { await pass(.stdout(l)) }
                    if let l = err.flush() { await pass(.stderr(l)) }
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// A line is at most `LineSplitter.maxLineBytes`, so a stream holds at most 16 MiB.
    private static let maxQueuedLines = 256

    private enum Chunk: Sendable {
        case stdout(Piece)
        case stderr(Piece)
    }

    /// What one read gave. Its place is free again once the consumer lets go of it.
    private final class Piece: Sendable {
        let data: Data
        private let places: Places
        init(_ data: Data, _ places: Places) { self.data = data; self.places = places }
        deinit { places.free() }
    }

    /// How many pieces may wait for the consumer. A reader waits for a place, and with it the
    /// process, whose pipe fills up.
    private final class Places: @unchecked Sendable {
        private let condition = NSCondition()
        private var left = 16
        private var open = true
        private var waiting = 0
        private var passed = 0

        func take(_ bytes: Int) {
            condition.withLock {
                waiting += 1
                while left <= 0, open { condition.wait() }
                waiting -= 1
                left -= 1
                passed += bytes
            }
        }

        func free() { condition.withLock { left += 1; condition.signal() } }

        /// Nobody reads any more: whoever waits goes on.
        func close() { condition.withLock { open = false; condition.broadcast() } }

        var state: (isWaiting: Bool, passed: Int) { condition.withLock { (waiting > 0, passed) } }
    }

    /// Terminates every running process started with `background: true`.
    /// Call from `applicationWillTerminate`; it's synchronous and safe to call more than once.
    public static func terminateBackgroundProcesses() {
        BackgroundProcesses.shared.terminateAll()
    }

    private func chunks(_ arguments: [String], background: Bool = false,
                        extraEnvironment: [String: String] = [:], input: Data? = nil,
                        handle: ProcessHandle) -> AsyncThrowingStream<Chunk, Error> {
        let (stream, continuation) = AsyncThrowingStream<Chunk, Error>.makeStream()
        let places = Places()
        @Sendable func pass(_ data: Data, _ chunk: (Piece) -> Chunk) {
            places.take(data.count)
            continuation.yield(chunk(Piece(data, places)))
        }
        let executableURL = executableURL
        let environment = environment.merging(extraEnvironment) { _, new in new }
        let currentDirectoryURL = currentDirectoryURL

        DispatchQueue.global().async {
            let process = Process()
            process.executableURL = executableURL
            process.arguments = arguments
            process.environment = environment
            if let currentDirectoryURL { process.currentDirectoryURL = currentDirectoryURL }
            let inPipe: Pipe? = input == nil ? nil : Pipe()
            process.standardInput = inPipe ?? FileHandle.nullDevice
            let outPipe = Pipe()
            let errPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError = errPipe

            let stderrCopy = LockedData()
            do {
                try handle.launch(process)
            } catch {
                continuation.finish(throwing: error)
                return
            }
            if let inPipe, let input {
                // Written on its own thread: a script longer than the pipe buffer would block us
                // before we read the output.
                DispatchQueue.global().async {
                    try? inPipe.fileHandleForWriting.write(contentsOf: input)
                    try? inPipe.fileHandleForWriting.close()
                }
            }
            if background { BackgroundProcesses.shared.insert(process.processIdentifier) }
            defer { if background { BackgroundProcesses.shared.remove(process.processIdentifier) } }

            let group = DispatchGroup()
            group.enter()
            DispatchQueue.global().async {
                Self.drain(outPipe.fileHandleForReading) { pass($0, Chunk.stdout) }
                group.leave()
            }
            group.enter()
            DispatchQueue.global().async {
                Self.drain(errPipe.fileHandleForReading) {
                    stderrCopy.append($0)
                    pass($0, Chunk.stderr)
                }
                group.leave()
            }
            process.waitUntilExit()
            // Grandchildren (e.g. a backgrounded ssh) can inherit the pipes and keep them open
            // long after our process is gone; don't let them hold the stream hostage.
            // A slow consumer gets what the process left, though: of each output, at most 64 KiB in
            // the pipe and as much that was read and waits for its place.
            let before = places.state.passed
            while group.wait(timeout: .now() + 1) == .timedOut,
                  case let now = places.state, now.isWaiting, now.passed - before <= 4 * 64 * 1024 {}

            let status = process.terminationStatus
            if status == 0 || handle.wasCancelled {
                continuation.finish()
            } else {
                continuation.finish(throwing: CommandError(
                    arguments: arguments,
                    status: status,
                    stderr: String(decoding: stderrCopy.data, as: UTF8.self)))
            }
        }

        continuation.onTermination = { termination in
            places.close()
            if case .cancelled = termination { handle.cancel() }
        }
        return stream
    }

    private static func drain(_ fh: FileHandle, _ emit: (Data) -> Void) {
        while true {
            let data = fh.availableData
            if data.isEmpty { return }
            emit(data)
        }
    }
}

/// Lets a cancellation from another thread terminate a process that may not have launched yet.
private final class ProcessHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false
    /// SIGTERM instead of SIGINT: `limactl shell` ignores SIGINT and waits for the remote command.
    private let terminateOnCancel: Bool

    init(terminateOnCancel: Bool = false) { self.terminateOnCancel = terminateOnCancel }

    var wasCancelled: Bool { lock.withLock { cancelled } }

    func launch(_ process: Process) throws {
        try lock.withLock {
            if cancelled { throw CancellationError() }
            self.process = process
            try process.run()
        }
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            if let process, process.isRunning { terminateOnCancel ? process.terminate() : process.interrupt() }
        }
    }
}

/// PIDs of long-lived helper processes to kill when the app exits.
private final class BackgroundProcesses: @unchecked Sendable {
    static let shared = BackgroundProcesses()
    private let lock = NSLock()
    private var pids: Set<pid_t> = []

    func insert(_ pid: pid_t) { lock.withLock { _ = pids.insert(pid) } }
    func remove(_ pid: pid_t) { lock.withLock { _ = pids.remove(pid) } }

    func terminateAll() {
        lock.withLock {
            for pid in pids { kill(pid, SIGTERM) }
            pids.removeAll()
        }
    }
}

/// The end of a command's stderr, for its error message: a command that writes megabytes to
/// stderr (a guest script run for MCP, say) must not fill the app's memory.
private final class LockedData: @unchecked Sendable {
    static let limit = 64 * 1024
    private let lock = NSLock()
    private var buffer = Data()
    var data: Data { lock.withLock { buffer } }
    func append(_ d: Data) {
        lock.withLock {
            buffer.append(d)
            if buffer.count > Self.limit { buffer = Data(buffer.suffix(Self.limit)) }
        }
    }
}

/// Splits a byte stream into lines on `\n` or `\r`, skipping empty lines.
struct LineSplitter {
    /// Output with no line break for this long is passed on in pieces of this size, so that it
    /// isn't all held in memory waiting for one.
    static let maxLineBytes = 64 * 1024
    private var pending = Data()

    mutating func feed(_ data: Data) -> [String] {
        pending.append(data)
        var lines: [String] = []
        while let idx = pending.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
            let line = pending[pending.startIndex..<idx]
            pending.removeSubrange(pending.startIndex...idx)
            if !line.isEmpty { lines.append(String(decoding: line, as: UTF8.self)) }
        }
        while pending.count >= Self.maxLineBytes {
            lines.append(String(decoding: pending.prefix(Self.maxLineBytes), as: UTF8.self))
            pending.removeFirst(Self.maxLineBytes)
        }
        return lines
    }

    mutating func flush() -> String? {
        defer { pending.removeAll() }
        return pending.isEmpty ? nil : String(decoding: pending, as: UTF8.self)
    }
}
