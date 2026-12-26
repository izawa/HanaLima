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

        let map = try YAMLMap(root, "", ["version", "name", "address", "notes", "registers", "values"])
        guard try map.text("version") == "1" else { throw Problem(place: "version", reason: .version) }
        let part = I2CPartDefinition(
            name: try map.text("name"), address: try map.byte("address"), notes: try map.optional("notes", map.text),
            registers: try map.maps("registers", ["at", "name", "bytes", "writable", "resetOn", "measure", "varies"]).map { item throws(Problem) in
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
            })
        try part.validate()
        return part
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
        guard text.wholeMatch(of: /[0-9]{1,2}/) != nil, let number = Int(text) else { throw problem(key, .notANumber) }
        return number
    }

    func flag(_ key: String) throws(Problem) -> Bool {
        guard let flag = ["true": true, "false": false][try text(key)] else { throw problem(key, .syntax("expected true or false")) }
        return flag
    }
}
