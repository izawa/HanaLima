import Foundation
import Yams

extension I2CPartDefinition {
    static let maxFileSize = 64 << 10

    public static func load(_ url: URL) throws -> I2CPartDefinition {
        let data = try FileHandle(forReadingFrom: url).read(upToCount: maxFileSize + 1) ?? Data()
        guard data.count <= maxFileSize else { throw tooLong }
        guard let yaml = String(data: data, encoding: .utf8) else { throw Problem(place: "YAML", reason: .syntax("not UTF-8")) }
        return try parse(yaml: yaml)
    }

    private static let tooLong = Problem(place: "YAML", reason: .syntax("longer than \(maxFileSize >> 10) KiB"))

    /// Reads the text of the scalars itself. Yams would make the same number of 0x14 and 20, and
    /// it traps on some numbers (see `FaultScenarioDraft`).
    public static func parse(yaml: String) throws(Problem) -> I2CPartDefinition {
        func syntax(_ message: String) -> Problem { Problem(place: "YAML", reason: .syntax(message)) }
        guard yaml.utf8.count <= maxFileSize else { throw tooLong }
        // Nested aliases multiply what Yams has to walk before anything here sees them.
        guard !yaml.contains(where: { $0 == "&" || $0 == "*" }) else { throw syntax("& and * are not allowed") }
        let root: Node?
        do { root = try Yams.compose(yaml: yaml) } catch { throw syntax("\(error)") }
        guard let root else { throw syntax("it is empty") }

        let common: Set = ["version", "name", "address", "notes", "values"], kinds: [String: Set] = ["1": ["registers"], "2": ["response", "integration", "commands"]]
        let version = try YAMLMap(root, "", kinds.values.reduce(common) { $0.union($1) }).text("version")
        guard let keys = kinds[version] else { throw Problem(place: "version", reason: .version) }
        let map = try YAMLMap(root, "", common.union(keys))
        let part = I2CPartDefinition(
            name: try map.text("name"), address: try map.byte("address"), notes: try map.optional("notes", map.text),
            registers: version == "2" ? [] : try map.maps("registers", ["at", "name", "bytes", "writable", "resetOn", "measure", "varies"]).map { item throws(Problem) in
                Register(at: try item.byte("at"), name: try item.text("name"), bytes: try item.bytes("bytes"),
                         writable: try item.optional("writable", item.bytes), resetOn: try item.optional("resetOn", item.byte),
                         measure: try item.optional("measure") { key throws(Problem) in
                             let measure = try item.map(key, ["mask", "once", "always"])
                             return Measure(mask: try measure.byte("mask"), once: try measure.optional("once", measure.bytes),
                                            always: try measure.optional("always", measure.bytes))
                         },
                         varies: try item.optional("varies", item.flag))
            },
            values: try map.optional("values") { key throws(Problem) in
                try map.maps(key, ["name", "unit", "at", "format", "shift", "min", "max", "initial", "scale", "offset", "enabledBy"]).map { item throws(Problem) in
                    guard let format = Value.Format(rawValue: try item.text("format")) else { throw item.problem("format", .outOfRange) }
                    return Value(name: try item.text("name"), unit: try item.text("unit"), at: try item.byte("at"), format: format,
                                 shift: try item.optional("shift", item.integer), min: try item.number("min"), max: try item.number("max"),
                                 initial: try item.number("initial"), scale: try item.number("scale"), offset: try item.number("offset"),
                                 enabledBy: try item.optional("enabledBy") { key throws(Problem) in
                                     let enable = try item.map(key, ["at", "mask"])
                                     return Value.Enable(at: try enable.byte("at"), mask: try enable.byte("mask"))
                                 })
                }
            },
            commandSet: version == "2" ? try commandSet(map) : nil)
        try part.validate()
        return part
    }

    private static func commandSet(_ map: YAMLMap) throws(Problem) -> CommandSet {
        CommandSet(
            response: try map.bytes("response"),
            integration: try map.optional("integration") { key throws(Problem) in
                let item = try map.map(key, ["initial", "min", "max"])
                func setting(_ key: String) throws(Problem) -> UInt8 {
                    guard let setting = UInt8(exactly: try item.integer(key)) else { throw item.problem(key, .outOfRange) }
                    return setting
                }
                return Integration(initial: try setting("initial"), min: try setting("min"), max: try setting("max"))
            },
            commands: try map.maps("commands", ["write", "mask", "name", "action", "timeMs", "gain", "shift"]).map { item throws(Problem) in
                guard let action = Command.Action(rawValue: try item.text("action")) else { throw item.problem("action", .outOfRange) }
                return Command(write: try item.bytes("write"), mask: try item.optional("mask", item.bytes), name: try item.text("name"), action: action,
                               timeMs: try item.optional("timeMs", item.number), gain: try item.optional("gain", item.number),
                               shift: try item.optional("shift", item.integer))
            })
    }
}

extension I2CPartDefinition {
    /// A file that `parse` makes the same definition of. Throws when there is none: a definition
    /// written into a board by hand can be longer than a file may be.
    public func yaml() throws(Problem) -> String {
        var lines = ["version: \(commandSet == nil ? 1 : 2)", "name: \(quoted(name))", "address: \(hex(address))"]
        if let notes { lines.append("notes: \(quoted(notes))") }
        if let commandSet {
            lines += ["", "response: \(list(commandSet.response))"]
            if let integration = commandSet.integration { lines.append("integration: { initial: \(integration.initial), min: \(integration.min), max: \(integration.max) }") }
            lines += ["", "commands:"]
            for command in commandSet.commands {
                var keys = ["write: \(list(command.write))"]
                if let mask = command.mask { keys.append("mask: \(list(mask))") }
                keys += ["name: \(quoted(command.name))", "action: \(command.action.rawValue)"]
                if let time = command.timeMs { keys.append("timeMs: \(BoardDraft.text(time))") }
                if let gain = command.gain { keys.append("gain: \(BoardDraft.text(gain))") }
                if let shift = command.shift { keys.append("shift: \(shift)") }
                lines += item(keys)
            }
        } else {
            lines += ["", "registers:"]
        }
        for register in registers {
            var keys = ["at: \(hex(register.at))", "name: \(quoted(register.name))", "bytes: \(list(register.bytes))"]
            if let writable = register.writable { keys.append("writable: \(list(writable))") }
            if let reset = register.resetOn { keys.append("resetOn: \(hex(reset))") }
            if let measure = register.measure {
                var inner = ["mask: \(hex(measure.mask))"]
                if let once = measure.once { inner.append("once: \(list(once))") }
                if let always = measure.always { inner.append("always: \(list(always))") }
                keys.append("measure: { \(inner.joined(separator: ", ")) }")
            }
            if let varies = register.varies { keys.append("varies: \(varies)") }
            lines += item(keys)
        }
        if let values {
            lines += ["", values.isEmpty ? "values: []" : "values:"]
            for value in values {
                var keys = ["name: \(quoted(value.name))", "unit: \(quoted(value.unit))", "at: \(hex(value.at))", "format: \(value.format.rawValue)"]
                if let shift = value.shift { keys.append("shift: \(shift)") }
                keys += [("min", value.min), ("max", value.max), ("initial", value.initial), ("scale", value.scale), ("offset", value.offset)]
                    .map { "\($0): \(BoardDraft.text($1))" }
                if let enable = value.enabledBy { keys.append("enabledBy: { at: \(hex(enable.at)), mask: \(hex(enable.mask)) }") }
                lines += item(keys)
            }
        }
        let text = lines.joined(separator: "\n") + "\n"
        guard try Self.parse(yaml: text) == self else { throw Problem(place: "YAML", reason: .syntax("it doesn't read back the same")) }
        return text
    }

    private func item(_ keys: [String]) -> [String] { keys.enumerated().map { ($0 == 0 ? "  - " : "    ") + $1 } }

    private func hex(_ byte: UInt8) -> String { String(format: "0x%02X", byte) }

    /// Eight in a line.
    private func list(_ bytes: [UInt8]) -> String {
        let rows = stride(from: 0, to: bytes.count, by: 8).map { bytes[$0..<min($0 + 8, bytes.count)].map(hex).joined(separator: ", ") }
        return rows.count < 2 ? "[\(rows.first ?? "")]" : "[\n      \(rows.joined(separator: ",\n      "))]"
    }

    /// Without what `parse` refuses in a file (& and *), and what YAML would change or not take.
    private func quoted(_ text: String) -> String {
        if text.wholeMatch(of: /[A-Za-z][A-Za-z0-9_]*/) != nil { return text }
        return "\"" + text.unicodeScalars.map { scalar in
            switch scalar.properties.generalCategory {
            case _ where "\"\\&*".unicodeScalars.contains(scalar): String(format: "\\x%02X", scalar.value)
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned, .surrogate: String(format: "\\U%08X", scalar.value)
            default: String(scalar)
            }
        }.joined() + "\""
    }
}

/// A YAML mapping with known keys only, and where it is.
private struct YAMLMap {
    typealias Problem = I2CPartDefinition.Problem
    private let entries: [String: Node]
    private let place: String

    init(_ node: Node, _ place: String, _ keys: Set<String>) throws(Problem) {
        guard case .mapping(let mapping) = node else { throw Problem(place: place.isEmpty ? "YAML" : place, reason: .syntax("expected keys and values")) }
        var entries: [String: Node] = [:]
        for (key, value) in mapping {
            guard case .scalar(let name) = key else { throw Problem(place: place.isEmpty ? "YAML" : place, reason: .syntax("a key must be text")) }
            let inside = place.isEmpty ? name.string : "\(place).\(name.string)"
            guard keys.contains(name.string) else { throw Problem(place: inside, reason: .unknownKey) }
            guard entries.updateValue(value, forKey: name.string) == nil else { throw Problem(place: inside, reason: .duplicate) }
        }
        (self.entries, self.place) = (entries, place)
    }

    func problem(_ key: String, _ reason: Problem.Reason) -> Problem { Problem(place: place.isEmpty ? key : "\(place).\(key)", reason: reason) }

    private func node(_ key: String) throws(Problem) -> Node {
        guard let node = entries[key] else { throw problem(key, .missing) }
        return node
    }

    func optional<T>(_ key: String, _ read: (String) throws(Problem) -> T) throws(Problem) -> T? { entries[key] == nil ? nil : try read(key) }

    func text(_ key: String) throws(Problem) -> String {
        guard case .scalar(let scalar) = try node(key) else { throw problem(key, .badText) }
        return scalar.string
    }

    func map(_ key: String, _ keys: Set<String>) throws(Problem) -> YAMLMap { try YAMLMap(node(key), place.isEmpty ? key : "\(place).\(key)", keys) }

    private func list(_ key: String) throws(Problem) -> [Node] {
        guard case .sequence(let sequence) = try node(key) else { throw problem(key, .syntax("expected a list")) }
        // No list has more entries than there are registers.
        guard sequence.count <= 0x100 else { throw problem(key, .badCount) }
        return Array(sequence)
    }

    func maps(_ key: String, _ keys: Set<String>) throws(Problem) -> [YAMLMap] {
        var maps: [YAMLMap] = []
        for (index, node) in try list(key).enumerated() { maps.append(try YAMLMap(node, "\(place.isEmpty ? key : "\(place).\(key)")[\(index)]", keys)) }
        return maps
    }

    func byte(_ key: String) throws(Problem) -> UInt8 { try byte(node(key), key) }

    func bytes(_ key: String) throws(Problem) -> [UInt8] {
        var bytes: [UInt8] = []
        for node in try list(key) { bytes.append(try byte(node, key)) }
        return bytes
    }

    private func byte(_ node: Node, _ key: String) throws(Problem) -> UInt8 {
        guard case .scalar(let scalar) = node, scalar.string.wholeMatch(of: /0x[0-9A-Fa-f]{1,2}/) != nil,
              let byte = UInt8(scalar.string.dropFirst(2), radix: 16) else { throw problem(key, .notHexadecimal) }
        return byte
    }

    func number(_ key: String) throws(Problem) -> Double {
        // Double reads more than people write: 0x1p3, nan.
        guard let text = try? text(key), text.wholeMatch(of: /[-+]?[0-9]+(\.[0-9]+)?([eE][-+]?[0-9]+)?/) != nil, let number = Double(text) else {
            throw problem(key, entries[key] == nil ? .missing : .notANumber)
        }
        return number
    }

    func integer(_ key: String) throws(Problem) -> Int {
        let text = try text(key)
        guard text.wholeMatch(of: /[0-9]{1,3}/) != nil, let number = Int(text) else { throw problem(key, .notANumber) }
        return number
    }

    func flag(_ key: String) throws(Problem) -> Bool {
        guard let flag = ["true": true, "false": false][try text(key)] else { throw problem(key, .syntax("expected true or false")) }
        return flag
    }
}
