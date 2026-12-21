import Foundation
import Yams

/// Faults in order, run by the driver one after another (docs/27 chapter 11).
/// The app reads the YAML; the driver gets the same steps as JSON and checks them again.
public struct FaultScenario: Codable, Equatable, Sendable {
    public enum Step: Codable, Equatable, Sendable {
        case fault(DiskFaultSpec)
        case wait(seconds: Int)

        private enum Keys: String, CodingKey { case waitSeconds }

        /// A step is either a `DiskFaultSpec` (its keys, flat) or `waitSeconds` alone.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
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

    /// Read and check. Errors name the step, counting from 1.
    public static func parse(yaml: String, flushNegotiated: Bool) throws(Problem) -> FaultScenario {
        // Size and aliases before Yams reads it: Yams replaces an alias with what it names, so the
        // nodes can't show one, and a few nested aliases multiply what has to be walked.
        guard yaml.utf8.count <= byteLimit else { throw .syntax("longer than 32 KiB") }
        guard !yaml.contains(where: { $0 == "&" || $0 == "*" }) else {
            throw .syntax("anchors and aliases (& and *) are not allowed")
        }
        // Tags too, even standard ones: a node shows only the resolved tag, so `!!null powerCut`
        // looks like plain text there.
        guard !yaml.contains("!") else { throw .syntax("tags (!) are not allowed") }
        let scenario: FaultScenario
        do {
            // One document only (compose refuses a second, even a broken one): it would otherwise be ignored.
            guard let node = try Yams.compose(yaml: yaml) else { throw Problem.syntax("expected one YAML document") }
            try Self.checkNodes(node)
            scenario = try YAMLDecoder().decode(FaultScenario.self, from: node)
        } catch let problem as Problem {
            throw problem
        } catch let error as DecodingError {
            throw Self.problem(error)
        } catch {
            throw .syntax("\(error)")
        }
        return try scenario.validated(flushNegotiated: flushNegotiated)
    }

    /// Defaults filled in. Everything is checked before the first step runs.
    public func validated(flushNegotiated: Bool) throws(Problem) -> FaultScenario {
        guard (1...Self.stepLimit).contains(steps.count) else { throw .stepCount(steps.count) }
        var checked: [Step] = []
        for (index, step) in steps.enumerated() {
            let number = index + 1
            switch step {
            case .wait(let seconds):
                guard Self.waitRange.contains(seconds) else { throw .waitRange(step: number) }
                checked.append(step)
            case .fault(let raw):
                let spec: DiskFaultSpec
                do { spec = try raw.validated() } catch { throw .invalid(step: number, "\(error)") }
                // The power cut stops the VM, so nothing after it would run.
                guard spec.kind != .powerCut || number == steps.count else { throw .powerCutNotLast(step: number) }
                if !flushNegotiated, spec.kind == .powerCut || spec.trigger.isAfterFlushes { throw .needsFlush(step: number) }
                checked.append(.fault(spec))
            }
        }
        return FaultScenario(steps: checked)
    }

    /// Plain YAML only, before anything is built from it. The text is checked on every edit, so
    /// nothing here may trap or take long: Yams traps on a sequence as a key and on a long base-60
    /// number (even in a str-tagged scalar), a tagged key or one of Yams's own keys (yamlTag) is
    /// skipped by the decoder's unknown-key check (a misspelt trigger), and aliases can multiply
    /// what has to be walked.
    private static let numberKeys: Set<String> = ["afterWrites", "afterFlushes", "seconds", "delayMilliseconds", "waitSeconds"]
    private static let keys = numberKeys.union(["steps", "kind"])

    private static func checkNodes(_ root: Node) throws(Problem) {
        let plain: Set<String> = ["str", "int", "bool", "float", "null", "map", "seq"].map { "tag:yaml.org,2002:" + $0 }
            .reduce(into: []) { $0.insert($1) }
        var budget = 4096  // 64 steps of a few keys each need far fewer.
        // `step` counts from 1 inside an item of `steps`, so the message can name it.
        func walk(_ node: Node, depth: Int, step: Int?) throws(Problem) {
            func fail(_ message: String) -> Problem { step.map { .invalid(step: $0, message) } ?? .syntax(message) }
            budget -= 1
            guard budget >= 0, depth <= 8 else { throw .syntax("too many values or levels") }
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
                    if numberKeys.contains(name.string), case .scalar(let number) = value,
                       number.string.wholeMatch(of: /-?(0|[1-9][0-9]*)/) == nil {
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
        // steps[i] is the second element of the path.
        if path.count >= 2, path[0].stringValue == CodingKeys.steps.rawValue, let index = path[1].intValue {
            let key = path.dropFirst(2).map(\.stringValue).joined(separator: ".")
            return .invalid(step: index + 1, key.isEmpty ? detail : "\(key): \(detail)")
        }
        return .syntax(detail)
    }
}

extension DiskFaultSpec.Trigger {
    var isAfterFlushes: Bool {
        if case .afterFlushes = self { true } else { false }
    }
}
