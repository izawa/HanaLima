import Foundation

/// Faults in order, run by the driver one after another (docs/27 chapters 11 and 12).
/// The app reads the YAML into a `FaultScenarioDraft`, turns guest files into sectors, and sends
/// this as JSON; the driver checks it again.
public struct FaultScenario: Codable, Equatable, Sendable {
    public enum Step: Codable, Equatable, Sendable {
        case fault(DiskFaultSpec)
        case wait(seconds: Int)
        /// Sectors only: a guest file has been turned into sectors by the app.
        case addBadSectors(BadSectorEntry)

        private enum Keys: String, CodingKey { case waitSeconds, addBadSectors }

        /// A step is a `DiskFaultSpec` (its keys, flat), `waitSeconds` alone or `addBadSectors` alone.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            if c.contains(AnyKey(Keys.addBadSectors.rawValue)) {
                guard c.allKeys.count == 1 else { throw corrupted(decoder, "addBadSectors takes no other key") }
                // The synthesized decoders skip unknown keys: refuse them here, inside too.
                let entry = try c.nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey(Keys.addBadSectors.rawValue))
                try requireKeys(entry, ["id", "kind", "ranges", "label"])
                var ranges = try entry.nestedUnkeyedContainer(forKey: AnyKey("ranges"))
                while !ranges.isAtEnd {
                    try requireKeys(try ranges.nestedContainer(keyedBy: AnyKey.self), ["start", "count"])
                }
                self = .addBadSectors(try c.decode(BadSectorEntry.self, forKey: AnyKey(Keys.addBadSectors.rawValue)))
                return
            }
            guard c.contains(AnyKey(Keys.waitSeconds.rawValue)) else {
                self = .fault(try DiskFaultSpec(from: decoder))
                return
            }
            guard c.allKeys.count == 1 else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                        debugDescription: "waitSeconds takes no other key"))
            }
            self = .wait(seconds: try decoder.container(keyedBy: Keys.self).decode(Int.self, forKey: .waitSeconds))
        }

        public func encode(to encoder: Encoder) throws {
            switch self {
            case .fault(let spec): try spec.encode(to: encoder)
            case .wait(let seconds):
                var c = encoder.container(keyedBy: Keys.self)
                try c.encode(seconds, forKey: .waitSeconds)
            case .addBadSectors(let entry):
                var c = encoder.container(keyedBy: Keys.self)
                try c.encode(entry, forKey: .addBadSectors)
            }
        }
    }

    /// Why a scenario cannot start. `step` counts from 1.
    public enum Problem: Error, Equatable, Sendable {
        case syntax(String)
        case stepCount(Int)
        case invalid(step: Int, String)
        case waitRange(step: Int)
        case powerCutNotLast(step: Int)
        case needsFlush(step: Int)
    }

    public static let stepLimit = 64
    /// The text is read on every edit; 64 steps need far less.
    public static let byteLimit = 32 * 1024
    public static let waitRange = 1...3600

    public let steps: [Step]

    public init(steps: [Step]) { self.steps = steps }

    private enum CodingKeys: String, CodingKey { case steps }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        if let unknown = c.allKeys.first(where: { $0.stringValue != CodingKeys.steps.rawValue }) {
            throw DecodingError.dataCorrupted(.init(codingPath: [unknown], debugDescription: "unknown key \(unknown.stringValue)"))
        }
        steps = try decoder.container(keyedBy: CodingKeys.self).decode([Step].self, forKey: .steps)
    }

    /// Read and check a scenario without guest files (tests, and the E2E through the control socket).
    public static func parse(yaml: String, flushNegotiated: Bool) throws(Problem) -> FaultScenario {
        try FaultScenarioDraft.parse(yaml: yaml, flushNegotiated: flushNegotiated).resolved { _, _ in
            throw FaultScenarioDraft.FileNeedsGuest()
        }
    }

    /// Defaults filled in. Everything is checked before the first step runs.
    public func validated(flushNegotiated: Bool) throws(Problem) -> FaultScenario {
        guard (1...Self.stepLimit).contains(steps.count) else { throw .stepCount(steps.count) }
        var checked: [Step] = []
        for (index, step) in steps.enumerated() {
            checked.append(try Self.check(step, number: index + 1, total: steps.count, flushNegotiated: flushNegotiated))
        }
        return FaultScenario(steps: checked)
    }

    static func check(_ step: Step, number: Int, total: Int, flushNegotiated: Bool) throws(Problem) -> Step {
        switch step {
        case .wait(let seconds):
            guard waitRange.contains(seconds) else { throw .waitRange(step: number) }
            return step
        case .fault(let raw):
            let spec: DiskFaultSpec
            do { spec = try raw.validated() } catch { throw .invalid(step: number, "\(error)") }
            // Its block numbers come from a script that looked them up just before arming; the app and
            // MCP, which send scenarios, don't look them up or show them.
            guard spec.lieOnFlush?.fileBlocks == nil else { throw .invalid(step: number, "fileBlocks is for faultArm only") }
            // The power cut stops the VM, so nothing after it would run.
            guard spec.kind != .powerCut || number == total else { throw .powerCutNotLast(step: number) }
            if !flushNegotiated, spec.kind == .powerCut || spec.trigger.isAfterFlushes { throw .needsFlush(step: number) }
            return .fault(spec)
        case .addBadSectors(let entry):
            try checkRanges(entry.ranges, number: number)
            guard (entry.label?.utf8.count ?? 0) <= BadSectorEntry.maxLabelBytes else { throw .invalid(step: number, "label too long") }
            return step
        }
    }

    static func checkRanges(_ ranges: [SectorRange], number: Int) throws(Problem) {
        guard !ranges.isEmpty else { throw .invalid(step: number, "ranges: at least one range") }
        guard ranges.count <= BadSectorTable.maxRangesPerEntry else {
            throw .invalid(step: number, "ranges: at most \(BadSectorTable.maxRangesPerEntry) ranges")
        }
        guard ranges.allSatisfy({ $0.isValid(capacitySectors: .max) }) else { throw .invalid(step: number, "ranges: invalid range") }
    }

    public var addsBadSectors: Bool {
        steps.contains { if case .addBadSectors = $0 { true } else { false } }
    }

    /// The last step, when it cuts the power.
    public var powerCut: DiskFaultSpec? {
        if case .fault(let spec) = steps.last, spec.kind == .powerCut { spec } else { nil }
    }

    /// Adds every step's bad sectors to a copy of `table` in order, as the driver will: overlaps,
    /// limits and the file size are found before anything runs, at the step that first fails.
    /// The copy is not kept.
    public func checkTable(_ table: BadSectorTable, capacitySectors: UInt64) throws(Problem) {
        var copy = table
        var tables: [(step: Int, table: BadSectorTable)] = []
        for (index, step) in steps.enumerated() {
            guard case .addBadSectors(let entry) = step else { continue }
            do { try copy.add(entry, capacitySectors: capacitySectors) } catch {
                // An earlier step may already have made the file too large: that one fails first.
                try Self.checkSize(tables)
                throw .invalid(step: index + 1, "\(error)")
            }
            tables.append((index + 1, copy))
        }
        try Self.checkSize(tables)
    }

    /// The file only grows, so encode the last table, and walk back only when it is too large
    /// (encoding the whole table at every step took about 0.5 s for a table of many ranges).
    private static func checkSize(_ tables: [(step: Int, table: BadSectorTable)]) throws(Problem) {
        guard let last = tables.last, (try? BadSectorStore.encoded(last.table)) == nil else { return }
        for (step, table) in tables {
            do { _ = try BadSectorStore.encoded(table) } catch { throw .invalid(step: step, "\(error)") }
        }
    }
}

extension DiskFaultSpec.Trigger {
    var isAfterFlushes: Bool {
        if case .afterFlushes = self { true } else { false }
    }
}

private func corrupted(_ decoder: Decoder, _ message: String) -> DecodingError {
    .dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: message))
}

/// The synthesized decoders skip unknown keys; a misspelt key must not be ignored.
func requireKeys(_ container: KeyedDecodingContainer<AnyKey>, _ allowed: Set<String>) throws {
    if let unknown = container.allKeys.first(where: { !allowed.contains($0.stringValue) }) {
        throw DecodingError.dataCorrupted(.init(codingPath: container.codingPath + [unknown],
                                                debugDescription: "unknown key \(unknown.stringValue)"))
    }
}
