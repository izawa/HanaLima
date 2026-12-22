import Foundation
import LimaKit

/// One VM's fault disk (docs/27) as tab-separated rows for MCP's `inspect` (docs/14 §12). Reads
/// only. Bad-sector labels stay out: they hold paths of the guest's files.
public struct FaultInspection: Sendable {
    public enum State: Equatable, Sendable {
        /// The VM isn't running: the table and the events come from its files.
        case stopped
        case attached(FaultDiskStatus)
        /// Running without the disk its settings name (set after it started, or by another app).
        case notAttached
        /// The driver predates what is asked of it here.
        case oldDriver
        /// The driver didn't answer: starting, stopping or busy. Nothing is known.
        case noAnswer

        /// Why the driver of a running VM refused `faultSectors`, from its `status`. It also says
        /// "no fault disk" before the VM has started and after it has stopped.
        public static func refused(_ reason: String, status: DriverControl.Response?, diskID: UUID?) -> State {
            guard let status, status.ok, status.state != "none" else { return .noAnswer }
            // Drivers before fault disks leave `faultDisk` out; drivers before bad sectors have only the disk.
            if status.faultDisk == false || (status.faultDisk == nil && diskID == nil) { return .notAttached }
            // Any other refusal with the disk there: it was attached between the two requests.
            return reason == "unknown request" ? .oldDriver : .noAnswer
        }
    }

    public var name: String
    /// The disk the settings name; the next start attaches it.
    public var diskID: UUID?
    public var bytes: Int64?
    public var state: State
    /// Nil when it can't be read.
    public var table: BadSectorTable?
    /// The newest first; nil when they can't be read.
    public var events: [DiskFaultEvent]?

    public init(name: String, diskID: UUID?, bytes: Int64?, state: State, table: BadSectorTable? = nil,
                events: [DiskFaultEvent]? = []) {
        self.name = name; self.diskID = diskID; self.bytes = bytes; self.state = state
        self.table = table; self.events = events
    }

    public static let header = "vm\tstate\tsizeGiB\tphase\tscenario\tbadSectorEntries"
    static let sectorHeader = "entry\tkind\tsectors\tranges(start+count)"
    static let eventHeader = "event\ttime\trun\tkind\tdetail"
    static let rangesShown = 8

    private var status: FaultDiskStatus? {
        if case .attached(let status) = state { status } else { nil }
    }

    /// One line per VM, for the list without `ids`.
    public var row: String {
        let size = bytes.map { String(format: "%g", Double($0) / Double(1 << 30)) } ?? "-"
        let entries = (table?.entries.count ?? status?.badSectors?.entries).map(String.init) ?? "-"
        return [name, stateName, size, status?.phase.rawValue ?? "-", status?.scenario.map(Self.scenario) ?? "-", entries]
            .joined(separator: "\t")
    }

    private var stateName: String {
        switch state {
        case .stopped: "stopped"
        case .attached: "attached"
        case .notAttached: "notAttached"
        case .oldDriver: "oldDriver"
        case .noAnswer: "noAnswer"
        }
    }

    /// Everything about this VM's disk: `limit` bad-sector entries from `offset`, and with the
    /// first of them the newest `limit` events.
    public func details(limit: Int, offset: Int = 0) -> String {
        if diskID == nil, state == .stopped || state == .notAttached {
            // A disk taken off leaves its events.
            return (["# faults \(name)", "none\tthe VM has no fault disk"] + (offset == 0 && events != [] ? eventLines(limit) : []))
                .joined(separator: "\n")
        }
        var lines = ["# faults \(name)", Self.header, row]
        // The disk of this run, which the settings may no longer name.
        let id = status?.badSectors?.diskID ?? diskID
        if let id {
            // Unless the driver says so, this run may have another disk than the settings name.
            let known = status != nil || state == .stopped
            lines.append("\(known ? "device" : "device_in_settings")\t/dev/disk/by-id/virtio-\(FaultDiskRequest.serial(for: id))")
        }
        if let status { lines += Self.rows(status) }
        switch state {
        case .stopped where bytes == nil: lines.append("note\tthe disk's file is missing: the VM can't start with it")
        case .stopped, .attached: break
        case .notAttached: lines.append("note\tthis run started without the disk: stop and start the VM to attach it")
        case .oldDriver: lines.append("note\tthe VM runs an older HanaLima's driver: stop and start it from this HanaLima")
        case .noAnswer: lines.append("note\tthe driver doesn't answer (starting, stopping or busy): what the disk is doing is unknown; ask again")
        }
        if status != nil, diskID != id { lines.append("note\tthe settings changed since this run started: the next start won't attach this disk") }
        if let table {
            var row = "badSectors\tentries=\(table.entries.count)\trevision=\(table.revision)"
            if let stats = status?.badSectors?.stats {
                row += "\tfailedReads=\(stats.failedReads)\tlostWrites=\(stats.lostWrites)\tlostBytes=\(stats.lostBytes)\trepairedSectors=\(stats.repairedSectors)"
            }
            lines.append(row)
            if !table.entries.isEmpty { lines.append(Self.sectorHeader) }
            // Any cursor is taken: adding `limit` to it could overflow.
            let page = table.entries.dropFirst(offset).prefix(limit)
            lines += page.map(Self.row)
            if !page.isEmpty, page.endIndex < table.entries.count { lines.append("next\t\(page.endIndex)") }
        } else {
            lines.append("badSectors\tunknown (the table can't be read now)")
        }
        return (lines + (offset == 0 ? eventLines(limit) : [])).joined(separator: "\n")
    }

    private func eventLines(_ limit: Int) -> [String] {
        guard let events else { return ["events\tunknown (the file can't be read)"] }
        guard !events.isEmpty else { return ["events\tnone"] }
        return ["events\tnewest first, at most \(limit)", Self.eventHeader] + events.prefix(limit).map(Self.row)
    }

    // MARK: - Rows

    private static func rows(_ status: FaultDiskStatus) -> [String] {
        var lines = ["run\t\(run(status.runID))"]
        if let fault = status.armedFault, status.phase != .idle {
            var row = "fault\t\(status.phase.rawValue)\t\(describe(fault))"
            if status.remaining > 0 { row += "\ttriggerIn=\(status.remaining)" }
            if let seconds = status.remainingSeconds { row += "\tendsInSeconds=\(seconds)" }
            lines.append(row)
        }
        if let scenario = status.scenario {
            var row = "scenario\t\(scenario.id)\t\(Self.scenario(scenario))"
            if let wait = scenario.waitRemainingSeconds { row += "\twaitSeconds=\(wait)" }
            if let failure = scenario.failure { row += "\t\(reason(failure))" }
            lines.append(row)
        }
        lines.append("counts\t\(counts(status.counts, knowsSync: status.lieOnFlushVersion != nil))\tpending=\(status.pending)\tcacheDirtyBytes=\(status.dirtyBytes)\tcacheFullWriteBacks=\(status.pressureFlushes)")
        if !status.flushNegotiated { lines.append("note\tthe guest didn't negotiate FLUSH: power cuts and afterFlushes are refused") }
        if status.liedSinceSync == true { lines.append("note\tthe cache holds writes a flush lied about") }
        return lines
    }

    private static func scenario(_ scenario: FaultScenarioStatus) -> String {
        "\(scenario.result?.rawValue ?? "running") step \(scenario.step)/\(scenario.total)"
    }

    /// A run's ID, short: request numbers start over with each run.
    private static func run(_ id: String) -> String { String(id.prefix(8)).lowercased() }

    /// Drivers before the lying cut never set `lastSyncedFlush`.
    private static func counts(_ counts: DiskFaultEvent.Counts, knowsSync: Bool = false) -> String {
        let faulty = [("errors", counts.errors), ("held", counts.held), ("delayed", counts.delayed), ("liedFlushes", counts.liedFlushes)]
        return "requests=\(counts.requests) writes=\(counts.successfulWrites) flushes=\(counts.successfulFlushes)"
            + faulty.filter { $0.1 != 0 }.map { " \($0.0)=\($0.1)" }.joined()
            + (counts.lastSuccessfulFlush == nil && counts.lastSyncedFlush == nil ? ""
                : " lastSuccessfulFlush=\(counts.lastSuccessfulFlush.map(String.init) ?? "none")"
                    + " lastSyncedFlush=\(counts.lastSyncedFlush.map(String.init) ?? (knowsSync || counts.liedFlushes > 0 ? "none" : "unknown"))")
    }

    /// In the words of a scenario's step.
    static func describe(_ fault: DiskFaultSpec) -> String {
        var parts = ["kind=\(fault.kind.rawValue)"]
        switch fault.trigger {
        case .immediate: break
        case .afterWrites(let n): parts.append("afterWrites=\(n)")
        case .afterFlushes(let n): parts.append("afterFlushes=\(n)")
        }
        if let seconds = fault.seconds { parts.append("seconds=\(seconds)") }
        if let delay = fault.delayMilliseconds { parts.append("delayMilliseconds=\(delay)") }
        if let lie = fault.lieOnFlush {
            parts.append("lieOnFlush.keepPercent=\(lie.keepPercent)" + (lie.seed.map { " seed=\($0)" } ?? ""))
        }
        return parts.joined(separator: " ")
    }

    private static func row(_ entry: BadSectorEntry) -> String {
        var ranges = entry.ranges.prefix(rangesShown).map { "\($0.start)+\($0.count)" }.joined(separator: ",")
        if entry.ranges.count > rangesShown { ranges += ",… \(entry.ranges.count - rangesShown) more" }
        return [entry.id.uuidString.lowercased(), entry.kind.rawValue, "\(entry.sectors)", ranges].joined(separator: "\t")
    }

    private static func row(_ event: DiskFaultEvent) -> String {
        var parts: [String] = []
        if let fault = event.armedFault { parts.append(describe(fault)) }
        if let scenario = event.scenario {
            parts.append("scenario=\(scenario.id) step=\(scenario.step)/\(scenario.total)" + (scenario.result.map { " result=\($0.rawValue)" } ?? ""))
        }
        if let sectors = event.badSectors {
            parts.append((sectors.kind.map { "\($0.rawValue) " } ?? "") + "sectors=\(sectors.sectors) revision=\(sectors.revision)"
                + (sectors.entryID.map { " entry=\($0.uuidString.lowercased())" } ?? ""))
        } else {
            parts.append(counts(event.counts))
        }
        if event.kind == .powerCut {
            parts.append("droppedBytes=\(event.droppedBytes.map(String.init) ?? "unknown")")
            if let total = event.pressureFlushes {
                parts.append("cacheFullWriteBacks=\(total)" + (event.armedCache.map { " sinceArmed=\(total - $0.pressureFlushes)" } ?? ""))
            }
        }
        if let cut = event.cut {
            parts.append("candidateBlocks=\(cut.candidateBlocks) pickedBlocks=\(cut.selectedBlocks) writeBack=\(cut.writeBack.rawValue)"
                + " persistedBytes=\(cut.persistedBytes.map(String.init) ?? "unknown")"
                + " candidateDigest=\(cut.candidateDigest.prefix(16)) pickedDigest=\(cut.selectedDigest.prefix(16))")
        }
        if let error = event.hostError { parts.append("hostError=\(error.operation.rawValue) errno=\(error.errno)") }
        return ["event", MapInspection.timestamp(event.date), run(event.runID), event.kind.rawValue, parts.joined(separator: "; ")].joined(separator: "\t")
    }

    /// One line, no tabs; a system error can name a file of the Mac, which stays out.
    public static func reason(_ text: String) -> String {
        text.contains("/") ? "the reason is in the app's Faults tab" : String(text.map { $0.isNewline || $0 == "\t" ? " " : $0 })
    }
}
