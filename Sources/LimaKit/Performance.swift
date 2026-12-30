import Darwin
import Foundation

/// What a VM costs the Mac, read from the process that runs the guest (docs/04, "性能のグラフ").
///
/// A VZ guest (Lima's vz and the HanaLima driver alike) runs in a system XPC service,
/// `com.apple.Virtualization.VirtualMachine`, not in the driver or the host agent: the guest's
/// CPU time and disk I/O are charged there (measured 2026-12-16). That process has the VM's
/// `disk` open, which is how it is told apart from other VMs'. A QEMU guest runs in the
/// `qemu-system-*` process whose pid Lima reports.
public enum VMProcess {
    /// One reading of a process's counters; `start` tells a reused pid from the same process.
    public struct Reading: Sendable, Equatable {
        public var pid: Int32
        public var start: UInt64
        /// User and system time, in seconds.
        public var cpuSeconds: Double
        /// The memory charged to the process. For a VZ guest this rises to the pages the guest
        /// ever touched and doesn't fall when the guest frees them, so it says what the VM
        /// costs the Mac, not what the guest needs.
        public var footprint: UInt64
        public var diskRead: UInt64
        public var diskWritten: UInt64

        public init(pid: Int32, start: UInt64, cpuSeconds: Double, footprint: UInt64, diskRead: UInt64, diskWritten: UInt64) {
            self.pid = pid
            self.start = start
            self.cpuSeconds = cpuSeconds
            self.footprint = footprint
            self.diskRead = diskRead
            self.diskWritten = diskWritten
        }
    }

    static let vzServiceName = "com.apple.Virtualization.VirtualMachine"

    /// The boot disk a running guest has open: the disposable clone when there is one (the
    /// driver boots from it and leaves `disk` closed), else `disk`, through its link when it
    /// lives on another volume.
    static func bootDiskPaths(instanceDir: URL) -> [String] {
        [instanceDir.appending(path: Disposable.diskName), ExternalDisk.diskURL(instanceDir: instanceDir)]
            .map { $0.resolvingSymlinksInPath().path }
    }

    /// The pid of the VZ service that has this VM's boot disk open; nil unless exactly one does.
    public static func vzServicePID(instanceDir: URL) -> Int32? {
        for path in bootDiskPaths(instanceDir: instanceDir) where FileManager.default.fileExists(atPath: path) {
            var pids = [pid_t](repeating: 0, count: 256)
            let bytes = proc_listpidspath(UInt32(PROC_ALL_PIDS), 0, path, 0, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
            guard bytes > 0 else { continue }
            let found = pids.prefix(Int(bytes) / MemoryLayout<pid_t>.size).filter { $0 > 0 && executableName(of: $0) == vzServiceName }
            if found.count == 1 { return found[0] }
        }
        return nil
    }

    static func executableName(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return URL(fileURLWithPath: String(cString: buffer)).lastPathComponent
    }

    /// The process's counters; nil when it is gone or isn't ours to read.
    public static func reading(pid: Int32) -> Reading? {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard status == 0 else { return nil }
        // The times are in Mach time units (125/3 ns on Apple silicon), not nanoseconds.
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let ticks = Double(info.ri_user_time) + Double(info.ri_system_time)
        return Reading(pid: pid, start: info.ri_proc_start_abstime,
                       cpuSeconds: ticks * Double(timebase.numer) / Double(timebase.denom) / 1e9,
                       footprint: info.ri_phys_footprint,
                       diskRead: info.ri_diskio_bytesread, diskWritten: info.ri_diskio_byteswritten)
    }

    /// The counters of the process that runs this VM's guest. `known` is the pid found last
    /// time (searching every process's open files is the costly part), trusted only while it
    /// is the same process: a reused pid may be another VM's service. `qemuPID` is Lima's
    /// driver pid for a QEMU VM, nil for a VZ one.
    public static func reading(instanceDir: URL, qemuPID: Int32?, known: Reading?) -> Reading? {
        if let qemuPID { return reading(pid: qemuPID) }
        if let known, let reading = reading(pid: known.pid), reading.start == known.start { return reading }
        return vzServicePID(instanceDir: instanceDir).flatMap(reading(pid:))
    }
}

/// The guest's own view of its memory, read from `/proc/meminfo` over `limactl shell`. The
/// Mac's side can't tell: a VZ guest's footprint stays up after the guest frees its memory.
public enum GuestMemory {
    public struct Reading: Sendable, Equatable {
        public var total: UInt64
        public var available: UInt64
        /// What programs hold: the total less what the kernel says it could hand out.
        public var used: UInt64 { total - min(available, total) }
    }

    static let prefix = "hanalima-mem"
    public static let interval = 2
    /// How many readings one run prints before it ends by itself, so a shell that outlives
    /// its connection doesn't go on for ever.
    public static let readingsPerRun = 150

    /// Prints a reading every `interval` seconds; exits when `/proc/meminfo` has no
    /// `MemAvailable` (not Linux) or when nobody reads the output any more.
    /// `clockDivisor`: how many times slower the guest's clock runs (`GuestClock`).
    public static func script(clockDivisor: Int = 1) -> String { """
        i=0
        while [ $i -lt \(readingsPerRun) ]; do
          awk '/^MemTotal:/{t=$2} /^MemAvailable:/{a=$2} END{ if (t == "" || a == "") exit 1; print "\(prefix)", t, a }' /proc/meminfo || exit 1
          sleep \(clockDivisor == 1 ? "\(interval)" : "\(Double(interval) / Double(clockDivisor))") || exit 1
          i=$((i+1))
        done
        """ }

    /// One line of the script's output (kB, as the kernel prints them).
    public static func reading(fromLine line: String) -> Reading? {
        let fields = line.split(separator: " ")
        guard fields.count == 3, fields[0] == prefix, let total = UInt64(fields[1]), let available = UInt64(fields[2]),
              total > 0, total < 1 << 40, available <= total else { return nil }
        return Reading(total: total * 1024, available: available * 1024)
    }
}

/// The last minutes of one VM's readings, as the rates a graph draws.
public struct PerformanceHistory: Sendable, Equatable {
    /// CPU and disk rates between two readings of the guest's process.
    public struct HostPoint: Sendable, Equatable, Identifiable {
        public var time: Date
        /// Points with the same number are one unbroken line; a gap or a new process starts another.
        public var run: Int
        /// The share of the VM's virtual CPUs in use: 100 with all of them busy.
        public var cpuPercent: Double
        public var readRate: Double
        public var writeRate: Double
        public var id: Date { time }
    }

    public struct MemoryPoint: Sendable, Equatable, Identifiable {
        public var time: Date
        public var run: Int
        public var used: UInt64
        public var total: UInt64
        public var id: Date { time }
    }

    /// How far back the graphs go.
    public static let span: TimeInterval = 300
    /// Readings further apart than this aren't joined: the rate over a long gap would hide
    /// what happened in it, and a guest that was paused or asleep is not a guest at zero.
    public static let maxGap: TimeInterval = 10
    /// Memory readings closer together than this are dropped: the guest prints them, and a
    /// guest that prints faster than the script should mustn't fill the history.
    public static let minMemoryInterval: TimeInterval = 1

    public private(set) var host: [HostPoint] = []
    public private(set) var memory: [MemoryPoint] = []
    /// What the guest's process holds of the Mac's memory, at the last reading.
    public private(set) var footprint: UInt64?

    /// The latest rates, unless they are older than a gap: an old value isn't the current one.
    public func currentHost(at now: Date) -> HostPoint? {
        host.last.flatMap { Self.isCurrent($0.time, at: now) ? $0 : nil }
    }

    public func currentMemory(at now: Date) -> MemoryPoint? {
        memory.last.flatMap { Self.isCurrent($0.time, at: now) ? $0 : nil }
    }

    private static func isCurrent(_ time: Date, at now: Date) -> Bool {
        (0...maxGap).contains(now.timeIntervalSince(time))
    }


    private var last: (time: Date, reading: VMProcess.Reading)?
    /// The guest's process of the readings kept; another one is another boot of the VM.
    private var process: (pid: Int32, start: UInt64)?
    private var hostRun = 0
    private var memoryRun = 0

    public init() {}

    public static func == (a: Self, b: Self) -> Bool {
        a.host == b.host && a.memory == b.memory && a.footprint == b.footprint
    }

    /// The process read last time, to read again without searching.
    public var knownProcess: VMProcess.Reading? { last?.reading }

    /// A reading of the guest's process, or nil when there was none this time.
    public mutating func add(_ reading: VMProcess.Reading?, cpus: Int, at time: Date) {
        // A reading from before the last one means the Mac's clock was set back: the old
        // ones can't be placed after it, so this series starts over. Each series judges by
        // its own readings (the two are taken on different threads and may arrive out of order).
        if let last, time < last.time {
            host = []
            self.last = nil
        }
        defer { trim(now: time) }
        guard let reading else {
            last = nil
            footprint = nil
            return
        }
        footprint = reading.footprint
        // Another process is another boot: what the last one did isn't this guest's past
        // (the memory readings could otherwise join across a quick restart).
        if let process, process != (reading.pid, reading.start) {
            host = []
            memory = []
        }
        process = (reading.pid, reading.start)
        defer { last = (time, reading) }
        guard let last, last.reading.pid == reading.pid, last.reading.start == reading.start,
              reading.cpuSeconds >= last.reading.cpuSeconds, reading.diskRead >= last.reading.diskRead,
              reading.diskWritten >= last.reading.diskWritten else {
            hostRun += 1
            return
        }
        let elapsed = time.timeIntervalSince(last.time)
        guard elapsed > 0, elapsed <= Self.maxGap else {
            hostRun += 1
            return
        }
        let percent = (reading.cpuSeconds - last.reading.cpuSeconds) / elapsed / Double(max(cpus, 1)) * 100
        host.append(HostPoint(time: time, run: hostRun, cpuPercent: min(max(percent, 0), 100),
                              readRate: Double(reading.diskRead - last.reading.diskRead) / elapsed,
                              writeRate: Double(reading.diskWritten - last.reading.diskWritten) / elapsed))
    }

    public mutating func add(_ reading: GuestMemory.Reading, at time: Date) {
        if let previous = memory.last, time < previous.time { memory = [] }
        if let previous = memory.last {
            let elapsed = time.timeIntervalSince(previous.time)
            guard elapsed >= Self.minMemoryInterval else { return }
            if elapsed > Self.maxGap { memoryRun += 1 }
        }
        memory.append(MemoryPoint(time: time, run: memoryRun, used: reading.used, total: reading.total))
        trim(now: time)
    }

    private mutating func trim(now: Date) {
        let oldest = now.addingTimeInterval(-Self.span)
        host.removeAll { $0.time < oldest }
        memory.removeAll { $0.time < oldest }
    }
}
