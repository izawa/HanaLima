import Darwin
import Foundation

/// A Linux VM on Virtualization.framework that went wrong while it booted, though Lima goes on
/// waiting for it (docs/04).
public enum BootTrouble: Equatable, Sendable {
    /// VZ ended it. Lima's vz only logs that and keeps the VM listed as running.
    case died
    /// Only its first CPU runs, and it reads nothing more: it seems stuck, but a guest limited to
    /// one CPU can look the same.
    case stalled

    /// What HanaLima's driver answers Lima's wait for SSH with when the guest is gone, or says of a
    /// guest that gave up later; Lima hands it on to `limactl start`, which then fails at once.
    public static let guestStopped = "the guest stopped before it was ready"

    /// What the driver said when it ended a start because the guest had stopped ("" if it knew no
    /// reason), or nil if `line` of `limactl start` isn't that. Matched from its beginning: other
    /// lines quote what the guest sent, which can be anything.
    public static func driverEndedStart(_ line: String) -> String? {
        guard line.contains(guestStopped) else { return nil }  // most lines: spares making the pattern
        let setup = #"time="[^"]*" level=error msg="Failed to perform additional setup for SSH" error=""#
        let pattern = #"^\[hostagent\] (?:(?:"# + setup + #")?rpc error: code = \w+ desc = |Driver stopped due to error: `)"#
            + guestStopped + #"(?:: ([^"`\\\n]*))?"#
        guard let match = try? Regex(pattern, as: (Substring, Substring?).self).firstMatch(in: line) else { return nil }
        return match.output.1.map(String.init) ?? ""
    }

    /// Whether Lima's vz logged that VZ ended the VM. The log is made anew at each start; the
    /// process is asked for too, so nothing is said to have ended that still runs.
    public static func vzDied(instanceDir: URL) -> Bool {
        // The process first: the log, which can be long, is then read only once it is gone.
        guard VMProcess.vzServicePID(instanceDir: instanceDir) == nil,
              let (handle, _) = BootLogs.openLog(instanceDir.appending(path: "ha.stderr.log")) else { return false }
        return saysDied(LogLines(handle))
    }

    static func saysDied(_ lines: LogLines) -> Bool {
        lines.contains { line in
            // The whole message: the guest's own output is in this log too.
            LogEntry.parse(String(decoding: line, as: UTF8.self)).message == "[VZ] - vm state change: `VirtualMachineStateError`"
        }
    }
}

/// Tells from the readings of one boot whether it is stuck. Measured
/// (2026-12-29): a stuck boot had read 23.5 MB, one waiting in the boot menu 5.8 MB (its CPUs look
/// the same), and a good one uses its second CPU within 3 s.
///
/// The bytes read tell the two apart only with HanaLima's driver. Lima's vz reads through the
/// Mac's cache, and what comes from there isn't counted: a stuck boot had 1.1 MB. So there a
/// boot menu left waiting counts as stuck too.
public struct StallWatch: Sendable {
    public struct Sample: Equatable, Sendable {
        public var process: VMProcess.Reading
        /// CPU seconds since the start, one per virtual CPU, in order.
        public var cpus: [Double]

        public init(process: VMProcess.Reading, cpus: [Double]) {
            self.process = process
            self.cpus = cpus
        }

        /// Nil without a VZ process, or with fewer than two virtual CPUs: that can't be told from a busy one.
        public init?(instanceDir: URL) {
            guard let pid = VMProcess.vzServicePID(instanceDir: instanceDir), let process = VMProcess.reading(pid: pid),
                  let cpus = VMProcess.virtualCPUSeconds(pid: pid), cpus.count > 1 else { return nil }
            self.init(process: process, cpus: cpus)
        }
    }

    static let lasting: TimeInterval = 10
    /// Over less than this a share of CPU time says little.
    static let minInterval: TimeInterval = 2
    static let idleSeconds = 0.01
    static let bootMenuBytes: UInt64 = 12 << 20
    static let slackBytes: UInt64 = 1 << 20

    private var first: (time: Date, sample: Sample)?
    private var last: (time: Date, sample: Sample)?
    public private(set) var isStalled = false

    private let tellsBootMenu: Bool
    private let clockDivisor: Int

    /// `clockDivisor`: the guest's clock runs that many times slower (`GuestClock`), and so do the
    /// loops in which it only waits.
    public init(tellsBootMenu: Bool, clockDivisor: Int = 1) {
        self.tellsBootMenu = tellsBootMenu
        self.clockDivisor = clockDivisor
    }

    public mutating func add(_ sample: Sample?, at time: Date) {
        guard let sample, sample.cpus.count > 1, sample.cpus.dropFirst().allSatisfy({ $0 < Self.idleSeconds }),
              !tellsBootMenu || sample.process.diskRead >= Self.bootMenuBytes else {
            return self = StallWatch(tellsBootMenu: tellsBootMenu, clockDivisor: clockDivisor)
        }
        guard let first, let last, sample.process.pid == first.sample.process.pid, sample.process.start == first.sample.process.start,
              time >= last.time, sample.process.diskRead <= first.sample.process.diskRead + Self.slackBytes else { return begin(sample, at: time) }
        let elapsed = time.timeIntervalSince(last.time)
        guard elapsed >= Self.minInterval else { return }
        // Falls short too when the Mac slept or was too busy to run the guest.
        guard sample.cpus[0] - last.sample.cpus[0] >= 0.9 * elapsed else { return begin(sample, at: time) }
        self.last = (time, sample)
        isStalled = time.timeIntervalSince(first.time) >= Self.lasting * Double(clockDivisor)
    }

    private mutating func begin(_ sample: Sample, at time: Date) {
        first = (time, sample)
        last = (time, sample)
        isStalled = false
    }
}

extension VMProcess {
    /// The CPU seconds of each of the guest's virtual CPUs, in order, by the names VZ gives their
    /// threads; nil if they can't all be read.
    static func virtualCPUSeconds(pid: pid_t) -> [Double]? {
        var threads = [UInt64](repeating: 0, count: 512)
        let bytes = proc_pidinfo(pid, PROC_PIDLISTTHREADS, 0, &threads, Int32(threads.count * MemoryLayout<UInt64>.size))
        guard bytes > 0 else { return nil }
        var seconds: [Int: Double] = [:]
        for thread in threads.prefix(Int(bytes) / MemoryLayout<UInt64>.size) {
            var info = proc_threadinfo()
            let size = Int32(MemoryLayout<proc_threadinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTHREADINFO, thread, &info, size) == size else { continue }
            let name = withUnsafeBytes(of: info.pth_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let prefix = "com.apple.virtualization.thread.cpu-"
            guard name.hasPrefix(prefix), let cpu = Int(name.dropFirst(prefix.count)) else { continue }
            seconds[cpu] = Double(info.pth_user_time + info.pth_system_time) / 1e9
        }
        let all = (0..<seconds.count).compactMap { seconds[$0] }
        return all.isEmpty || all.count != seconds.count ? nil : all
    }
}
