import Foundation
import Yams

/// A scenario as written in YAML (docs/27 chapter 12): a bad-sector step may name a guest file,
/// which only the app can turn into sectors. `resolved` makes the `FaultScenario` to send.
public struct FaultScenarioDraft: Decodable, Equatable, Sendable {
    public typealias Problem = FaultScenario.Problem

    public enum Step: Decodable, Equatable, Sendable {
        /// A timed fault or a wait, as sent.
        case ready(FaultScenario.Step)
        case badSectors(BadSectorEntry.Kind, Source)

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            guard c.contains(AnyKey("addBadSectors")) else {
                self = .ready(try FaultScenario.Step(from: decoder))
                return
            }
            guard c.allKeys.count == 1 else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "addBadSectors takes no other key"))
            }
            let add = try c.nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey("addBadSectors"))
            try requireKeys(add, ["kind", "ranges", "file"])
            let kind = try add.decode(BadSectorEntry.Kind.self, forKey: AnyKey("kind"))
            switch (add.contains(AnyKey("ranges")), add.contains(AnyKey("file"))) {
            case (true, false):
                var list = try add.nestedUnkeyedContainer(forKey: AnyKey("ranges"))
                var ranges: [SectorRange] = []
                while !list.isAtEnd {
                    let range = try list.nestedContainer(keyedBy: AnyKey.self)
                    try requireKeys(range, ["start", "count"])
                    ranges.append(SectorRange(start: try range.decode(UInt64.self, forKey: AnyKey("start")),
                                              count: try range.decode(UInt64.self, forKey: AnyKey("count"))))
                }
                self = .badSectors(kind, .ranges(ranges))
            case (false, true):
                let file = try add.nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey("file"))
                try requireKeys(file, ["path", "offset", "length"])
                self = .badSectors(kind, .file(GuestFileSelection(
                    path: try file.decode(String.self, forKey: AnyKey("path")),
                    offset: try file.decodeIfPresent(UInt64.self, forKey: AnyKey("offset")) ?? 0,
                    length: try file.decodeIfPresent(UInt64.self, forKey: AnyKey("length")))))
            default:
                throw DecodingError.dataCorrupted(.init(codingPath: add.codingPath, debugDescription: "write either ranges or file"))
            }
        }
    }

    public enum Source: Equatable, Sendable {
        case ranges([SectorRange])
        case file(GuestFileSelection)
    }

    /// Bytes of a guest file; `length` nil means to the end of the file.
    public struct GuestFileSelection: Hashable, Sendable {
        public let path: String
        public let offset: UInt64
        public let length: UInt64?

        public init(path: String, offset: UInt64 = 0, length: UInt64? = nil) {
            self.path = path
            self.offset = offset
            self.length = length
        }
    }

    /// Thrown by `FaultScenario.parse`, which has no guest to ask.
    struct FileNeedsGuest: Error, CustomStringConvertible {
        var description: String { "a guest file needs the app" }
    }

    public let steps: [Step]

    private enum CodingKeys: String, CodingKey { case steps }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        if let unknown = c.allKeys.first(where: { $0.stringValue != CodingKeys.steps.rawValue }) {
            throw DecodingError.dataCorrupted(.init(codingPath: [unknown], debugDescription: "unknown key \(unknown.stringValue)"))
        }
        steps = try decoder.container(keyedBy: CodingKeys.self).decode([Step].self, forKey: .steps)
    }

    /// The guest files, each once with the first step (from 1) that names it. Compared as bytes:
    /// Swift treats canonically equivalent strings as equal, but ext4 names are bytes, so "é" and
    /// "e" with a combining accent are two files.
    public var fileSteps: [(step: Int, path: String)] {
        var seen: Set<Data> = []
        return steps.enumerated().compactMap { index, step in
            guard case .badSectors(_, .file(let file)) = step, seen.insert(Data(file.path.utf8)).inserted else { return nil }
            return (index + 1, file.path)
        }
    }

    public var addsBadSectors: Bool {
        steps.contains { if case .badSectors = $0 { true } else { false } }
    }

    /// The last step, when it cuts the power.
    public var powerCut: DiskFaultSpec? {
        if case .ready(.fault(let spec)) = steps.last, spec.kind == .powerCut { spec } else { nil }
    }

    public var endsInPowerCut: Bool { powerCut != nil }

    /// Read and check. Errors name the step, counting from 1.
    public static func parse(yaml: String, flushNegotiated: Bool) throws(Problem) -> FaultScenarioDraft {
        let byteLimit = FaultScenario.byteLimit
        // Size and aliases before Yams reads it: Yams replaces an alias with what it names, so the
        // nodes can't show one, and a few nested aliases multiply what has to be walked.
        guard yaml.utf8.count <= byteLimit else { throw .syntax("longer than 32 KiB") }
        guard !yaml.contains(where: { $0 == "&" || $0 == "*" }) else {
            throw .syntax("anchors and aliases (& and *) are not allowed")
        }
        // Tags too, even standard ones: a node shows only the resolved tag, so `!!null powerCut`
        // looks like plain text there.
        guard !yaml.contains("!") else { throw .syntax("tags (!) are not allowed") }
        let draft: FaultScenarioDraft
        do {
            // One document only (compose refuses a second, even a broken one): it would otherwise be ignored.
            guard let node = try Yams.compose(yaml: yaml) else { throw Problem.syntax("expected one YAML document") }
            try Self.checkNodes(node)
            draft = try YAMLDecoder().decode(FaultScenarioDraft.self, from: node)
        } catch let problem as Problem {
            throw problem
        } catch let error as DecodingError {
            throw Self.problem(error)
        } catch {
            throw .syntax("\(error)")
        }
        return try draft.validated(flushNegotiated: flushNegotiated)
    }

    /// Read and check steps given as JSON (MCP). None of YAML's traps apply; `FLUSH` is checked
    /// once the VM they are for is known (`FaultScenario.validated`).
    public static func parse(json: Data) throws(Problem) -> FaultScenarioDraft {
        guard json.count <= FaultScenario.byteLimit else { throw .syntax("longer than 32 KiB") }
        let draft: FaultScenarioDraft
        do {
            draft = try JSONDecoder().decode(FaultScenarioDraft.self, from: json)
        } catch let error as DecodingError {
            throw Self.problem(error)
        } catch {
            throw .syntax("\(error)")
        }
        return try draft.validated(flushNegotiated: true)
    }

    /// Defaults filled in; a file is checked as far as the app can without the guest.
    public func validated(flushNegotiated: Bool) throws(Problem) -> FaultScenarioDraft {
        guard (1...FaultScenario.stepLimit).contains(steps.count) else { throw .stepCount(steps.count) }
        var checked: [Step] = []
        for (index, step) in steps.enumerated() {
            let number = index + 1
            switch step {
            case .ready(let ready):
                checked.append(.ready(try FaultScenario.check(ready, number: number, total: steps.count,
                                                              flushNegotiated: flushNegotiated)))
            case .badSectors(_, .ranges(let ranges)):
                try FaultScenario.checkRanges(ranges, number: number)
                checked.append(step)
            case .badSectors(_, .file(let file)):
                guard file.path.hasPrefix("/") else { throw .invalid(step: number, "file.path: start with /") }
                // The guest script can't carry these (GuestFileExtents.script).
                guard !file.path.unicodeScalars.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\0" }) else {
                    throw .invalid(step: number, "file.path: no line breaks or NUL")
                }
                guard file.length != 0 else { throw .invalid(step: number, "file.length: at least 1") }
                checked.append(step)
            }
        }
        return FaultScenarioDraft(steps: checked)
    }

    init(steps: [Step]) { self.steps = steps }

    /// The scenario to send. `file` turns a guest file into an entry (the app asks the guest);
    /// its error is shown with the step's number. Each entry gets a new ID here, so keep the
    /// result to resend it.
    public func resolved(file: (BadSectorEntry.Kind, GuestFileSelection) throws -> BadSectorEntry) throws(Problem) -> FaultScenario {
        var steps: [FaultScenario.Step] = []
        for (index, step) in self.steps.enumerated() {
            switch step {
            case .ready(let ready): steps.append(ready)
            case .badSectors(let kind, .ranges(let ranges)):
                // Checked before merging: an invalid range could overflow its end.
                try FaultScenario.checkRanges(ranges, number: index + 1)
                steps.append(.addBadSectors(BadSectorEntry(kind: kind, ranges: SectorRange.merged(ranges))))
            case .badSectors(let kind, .file(let selection)):
                do {
                    // Merged as the table will keep them, so what is shown is what is added.
                    var entry = try file(kind, selection)
                    try FaultScenario.checkRanges(entry.ranges, number: index + 1)
                    entry.ranges = SectorRange.merged(entry.ranges)
                    steps.append(.addBadSectors(entry))
                } catch let problem as Problem {
                    throw problem
                } catch {
                    throw .invalid(step: index + 1, (error as? LocalizedError)?.errorDescription ?? "\(error)")
                }
            }
        }
        return FaultScenario(steps: steps)
    }

    /// Plain YAML only, before anything is built from it. The text is checked on every edit, so
    /// nothing here may trap or take long: Yams traps on a sequence as a key and on a long base-60
    /// number (even in a str-tagged scalar), a tagged key or one of Yams's own keys (yamlTag) is
    /// skipped by the decoder's unknown-key check (a misspelt trigger), and aliases can multiply
    /// what has to be walked.
    private static let numberKeys: Set<String> = ["afterWrites", "afterFlushes", "seconds", "delayMilliseconds", "waitSeconds",
                                                  "keepPercent", "seed", "start", "count", "offset", "length"]
    private static let keys = numberKeys.union(["steps", "kind", "addBadSectors", "ranges", "file", "path", "lieOnFlush", "recordCut", "keepOthers", "discardBlocks",
                                                "replayCut", "source", "flush", "keepImage"])

    private static func checkNodes(_ root: Node) throws(Problem) {
        let plain: Set<String> = ["str", "int", "bool", "float", "null", "map", "seq"].map { "tag:yaml.org,2002:" + $0 }
            .reduce(into: []) { $0.insert($1) }
        var budget = 4096  // 64 steps of a few keys each need far fewer.
        // `step` counts from 1 inside an item of `steps`, so the message can name it.
        func walk(_ node: Node, depth: Int, step: Int?) throws(Problem) {
            func fail(_ message: String) -> Problem { step.map { .invalid(step: $0, message) } ?? .syntax(message) }
            budget -= 1
            guard budget >= 0, depth <= 10 else { throw .syntax("too many values or levels") }
            let tag = node.tag.description
            guard plain.contains(tag) else { throw fail("tags are not allowed (\(tag))") }
            switch node {
            case .scalar(let scalar):
                // Numbers in plain decimal only: Yams reads 1:05 as base 60 (and traps on a long
                // one) and 010 as octal, even quoted. No value here needs a colon.
                if scalar.string.contains(":") { throw fail("base-60 numbers are not allowed") }
            case .mapping(let mapping):
                for (key, value) in mapping {
                    guard case .scalar(let name) = key, key.tag.description == "tag:yaml.org,2002:str" else {
                        throw fail("a key must be text")
                    }
                    // Where each key may go is the decoder's to check.
                    guard keys.contains(name.string) else { throw fail("unknown key \(name.string)") }
                    // Yams reads 010 as octal and drops underscores (_010), even quoted.
                    let numbers: [Node] = if name.string == "discardBlocks", case .sequence(let list) = value { Array(list) }
                        else if numberKeys.contains(name.string) { [value] } else { [] }
                    for case .scalar(let number) in numbers where number.string.wholeMatch(of: /-?(0|[1-9][0-9]*)/) == nil {
                        throw fail("write \(name.string) in plain decimal (\(number.string))")
                    }
                    try walk(value, depth: depth + 1, step: step)
                }
            case .sequence(let sequence):
                let isSteps = depth == 1 && step == nil
                for (index, item) in sequence.enumerated() { try walk(item, depth: depth + 1, step: isSteps ? index + 1 : step) }
            case .alias:
                throw .syntax("anchors and aliases (& and *) are not allowed")
            }
        }
        try walk(root, depth: 0, step: nil)
    }

    private static func problem(_ error: DecodingError) -> Problem {
        let (path, detail): ([CodingKey], String) = switch error {
        case .dataCorrupted(let c), .keyNotFound(_, let c), .typeMismatch(_, let c), .valueNotFound(_, let c):
            (c.codingPath, c.debugDescription)
        @unknown default: ([], "\(error)")
        }
        // A JSON number too large for its type comes without a path; its reason has the number.
        if case .dataCorrupted(let c) = error, let reason = (c.underlyingError as NSError?)?.userInfo[NSDebugDescriptionErrorKey] as? String {
            return .syntax(reason)
        }
        // steps[i] is the second element of the path.
        if path.count >= 2, path[0].stringValue == "steps", let index = path[1].intValue {
            let key = path.dropFirst(2).map(\.stringValue).joined(separator: ".")
            return .invalid(step: index + 1, key.isEmpty ? detail : "\(key): \(detail)")
        }
        return .syntax(detail)
    }
}
