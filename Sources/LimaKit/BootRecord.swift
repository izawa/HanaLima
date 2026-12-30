import Foundation

/// How far a VM's last start got, read from the events its host agent writes to `ha.stdout.log`.
/// `limactl start` waits only so long (10 minutes for Linux) and then fails while the VM and the
/// host agent go on, so its error doesn't say whether the VM is up. Lima recreates the file
/// before it starts the host agent: while the VM is listed as running, the file is that boot's.
public struct BootRecord: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        /// Lima hasn't said "running" yet. With the requirement it is checking, if it wrote one.
        case booting(WatchEvent.RequirementProgress?)
        case running
        /// Lima is done waiting, and some requirement was never met (SSH, a mount, a boot script).
        case degraded([String])
    }

    /// When Lima made the log: tells one boot from another.
    public let startedAt: Date
    public let phase: Phase

    /// Nil if the VM was never started. `last` is what was read before: a boot that is over isn't
    /// read again, since a guest can make the log before "running" long.
    public init?(instanceDir: URL, last: BootRecord? = nil) {
        guard let (handle, info) = BootLogs.openLog(instanceDir.appending(path: "ha.stdout.log")) else { return nil }
        let startedAt = Date(timeIntervalSince1970: Double(info.st_birthtimespec.tv_sec) + Double(info.st_birthtimespec.tv_nsec) / 1e9)
        if let last, last.startedAt == startedAt, last.isOver { self = last; return }
        self.startedAt = startedAt
        phase = Self.phase { (try? handle.read(upToCount: 64 * 1024)) ?? nil }
    }

    private var isOver: Bool { if case .booting = phase { false } else { true } }

    /// Reads up to the "running" event, however far down it is: missing it would leave NIC 0 on a
    /// VM that is to be isolated. What follows it (port forwards) isn't read.
    static func phase(chunk: @escaping () -> Data?) -> Phase {
        var requirement: WatchEvent.RequirementProgress?
        var lines = LogLines(chunk: chunk)
        while let line = lines.next() {
            guard let status = try? JSONDecoder().decode(WatchEvent.Event.self, from: line).status else { continue }
            if status.running == true {
                return status.degraded == true ? .degraded((status.errors ?? []).map(BootLogs.flatten)) : .running
            }
            if let progress = status.requirementProgress { requirement = progress }
        }
        let isOver = requirement?.done == true || requirement?.failed == true
        return .booting(isOver ? nil : requirement)
    }
}

/// The lines of a log that may be long, read a chunk at a time.
struct LogLines: Sequence, IteratorProtocol {
    let chunk: () -> Data?
    private var rest = Data()
    private var isAtEnd = false

    init(chunk: @escaping () -> Data?) { self.chunk = chunk }

    init(_ handle: FileHandle) { self.init { (try? handle.read(upToCount: 64 * 1024)) ?? nil } }

    mutating func next() -> Data? {
        while true {
            if let end = rest.firstIndex(of: 0x0A) {
                defer { rest = rest[(end + 1)...] }
                return rest[..<end]
            }
            if isAtEnd { return nil }
            // At the end, a last line without its newline is read too (half of one isn't JSON).
            if let more = chunk(), !more.isEmpty { rest = Data(rest) + more } else { isAtEnd = true; rest.append(0x0A) }
        }
    }
}
