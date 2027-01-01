import Foundation

extension LimaInstance {
    /// Also with a value the driver would refuse.
    public var hasBoard: Bool { boardOption != nil }
    /// Nil also when the value isn't a UUID.
    public var boardID: UUID? { boardOption?.stringValue.flatMap(UUID.init(uuidString:)) }
    private var boardOption: JSONValue? { usesHanaLimaDriver ? config?["vmOpts"]?["hanalima"]?["board"] : nil }
}

/// A VM's virtual I2C bus and GPIO lines (docs/30): `hanalima-board-<uuid>.json` in the instance
/// folder. lima.yaml has only the UUID, in `vmOpts.hanalima.board`.
public struct BoardDefinition: Codable, Equatable, Sendable {
    public struct Sensor: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable { case tmp117 }
        public var type: Kind
        /// The 7-bit address, 72 (0x48) to 75 (0x4B) for a TMP117.
        public var address: UInt8
        public var celsius: Double

        public init(type: Kind = .tmp117, address: UInt8, celsius: Double) {
            self.type = type
            self.address = address
            self.celsius = celsius
        }
    }

    /// What is wrong with a definition. The description is for the driver's messages.
    public enum Problem: Error, Equatable, Sendable, CustomStringConvertible {
        case missing, version(Int), empty
        case badAddress(UInt8), duplicateAddress(UInt8), badTemperature(address: UInt8)
        /// `line` is the number of the line.
        case lineCount, badName(line: Int), duplicateName(String)
        case part(name: String, I2CPartDefinition.Problem)
        /// `real` must name parts of the definition, each once.
        case badReal
        case wireEnds, twoWires(String), unknownLine(String), sharedPin(Pin), pinsOfTwoBoards
        /// The same pin can't be a line and the clock of the parts in `real`.
        case clockIsLine(Pin)

        public var description: String {
            switch self {
            case .missing: "there is no such file"
            case .version(let version): "version \(version) is not supported"
            case .empty: "there is neither i2c nor gpio"
            case .badAddress(let address): "a tmp117 can't be at address \(address)"
            case .duplicateAddress(let address): "two parts have the address \(address)"
            case .badTemperature(let address): "the temperature of the sensor at \(address) is outside a tmp117's range"
            case .part(let name, let problem): "the part \(name.debugDescription): \(problem)"
            case .badReal: "real must be a list of addresses of parts, each once"
            case .lineCount: "there must be 1 to \(BoardDefinition.maxLines) gpio lines"
            case .badName(let line): "gpio line \(line) needs a name of 1 to 31 printable ASCII characters"
            case .duplicateName(let name): "two gpio lines have the name \(name.debugDescription)"
            case .wireEnds: "a wire must have two ends"
            case .twoWires(let name): "the gpio line \(name.debugDescription) can have only one wire"
            case .unknownLine(let name): "there is no gpio line \(name.debugDescription) for a wire"
            case .sharedPin(let pin): "two gpio lines are connected to \(pin.rawValue)"
            case .pinsOfTwoBoards: "the pins are of two kinds of boards"
            case .clockIsLine(let pin): "\(pin.rawValue) is a gpio line, so there can't be parts in real"
            }
        }
    }

    /// A definition file that can't be used, or a change that can't be made.
    public struct Failure: Error, CustomStringConvertible {
        public let description: String
        /// Nil when the file couldn't be read or isn't a definition at all.
        public let problem: Problem?

        init(_ description: String, problem: Problem? = nil) {
            self.description = description
            self.problem = problem
        }
    }

    /// The addresses a TMP117 can have, and what it can measure.
    public static let sensorAddresses = TMP117.addresses
    public static let sensorCelsius = TMP117.celsius
    public static let maxLines = 64

    /// Where a line meets the real parts: a pin of a USB board.
    public enum Pin: String, CaseIterable, Codable, Sendable {
        case gp14, gp15, gp26, gp27
        case atomG1, atomG41, atomG5, atomG6

        public var board: USBBoard.Kind { USBBoard.Kind.allCases.first { $0.pins.contains(self) }! }
        /// Its place in what the board tells.
        public var index: Int { board.pins.firstIndex(of: self)! }
        /// Of the others only a part may decide the value.
        public var canBeOutput: Bool { [.gp14, .gp26, .atomG5].contains(self) }
        /// Also the clock of the board's I2C bus: a VM has one of the two.
        public var isClock: Bool { self == .atomG1 }
    }

    public struct GPIO: Codable, Equatable, Sendable {
        /// The names, in the order of the line numbers.
        public var lines: [String]
        /// Pairs of line names. When one of the two is an output, the other reads its value.
        public var wires: [[String]]?
        /// By line name: the pin that the line is while the VM uses a USB board.
        public var pins: [String: Pin]?

        /// The only kind of board that has these pins.
        public var board: USBBoard.Kind? { pins?.values.first?.board }

        /// For each line, the one at the other end of its wire.
        var peers: [Int?] {
            lines.map { name in wires?.first { $0.contains(name) }?.first { $0 != name }.flatMap(lines.firstIndex) }
        }

        public init(lines: [String], wires: [[String]]? = nil, pins: [String: Pin]? = nil) {
            self.pins = pins
            self.lines = lines
            self.wires = wires
        }
    }

    /// 2 with parts or `real`, and 3 with a part that has commands, so that a driver that doesn't know of them refuses the board: it
    /// would mix up what is for a simulated part and what is for a real one.
    public let version: Int
    /// Without sensors, parts and an empty list of sensors, the guest gets no bus.
    public var i2c: [Sensor]?
    /// Not empty.
    public let parts: [I2CPartDefinition]?
    /// Not empty. The addresses of the sensors and parts that aren't simulated for now: what is
    /// for them goes to the USB board, and fails without one.
    public let real: [UInt8]?
    /// Without it, the guest gets no lines.
    public var gpio: GPIO?

    public init(i2c: [Sensor]? = nil, parts: [I2CPartDefinition]? = nil, real: [UInt8]? = nil, gpio: GPIO? = nil) {
        version = Self.version(parts, real)
        self.parts = parts
        self.real = real
        self.i2c = i2c
        self.gpio = gpio
    }

    private static func version(_ parts: [I2CPartDefinition]?, _ real: [UInt8]?) -> Int {
        parts?.contains { $0.commandSet != nil } == true ? 3 : parts == nil && real == nil ? 1 : 2
    }

    public var hasBus: Bool { i2c != nil || parts != nil }
    /// The line that is the clock of the USB board's bus: the VM has no use of that bus then.
    public var clockLine: Pin? { gpio?.pins?.values.first(where: \.isClock) }
    public var simulatedSensors: [Sensor] { (i2c ?? []).filter { real?.contains($0.address) != true } }
    public var simulatedParts: [I2CPartDefinition] { (parts ?? []).filter { real?.contains($0.address) != true } }
    /// The names of the parts that the USB board is asked for, by address.
    public var realPartNames: [UInt8: String] {
        let names = (i2c ?? []).map { ($0.address, "TMP117") } + (parts ?? []).map { ($0.address, $0.name) }
        return Dictionary(names.filter { real?.contains($0.0) == true }) { first, _ in first }
    }
    /// Of the simulated parts.
    var addresses: [UInt8] { simulatedSensors.map(\.address) + simulatedParts.map(\.address) }

    private static let maxFileSize = 1 << 20

    public static func url(instanceDir: URL, id: UUID) -> URL {
        instanceDir.appending(path: "hanalima-board-\(id.uuidString.lowercased()).json")
    }

    public static func load(instanceDir: URL, id: UUID) throws -> BoardDefinition {
        try read(instanceDir: instanceDir, id: id).definition
    }

    /// Also whether saving `definition` again would keep everything the file says: one written by
    /// hand can have keys that this version doesn't know.
    public static func read(instanceDir: URL, id: UUID) throws -> (definition: BoardDefinition, isComplete: Bool) {
        let file = url(instanceDir: instanceDir, id: id)
        do {
            guard let data = try CheckedFile.read(file, limit: maxFileSize) else { throw Problem.missing }
            let definition = try JSONDecoder().decode(BoardDefinition.self, from: data)
            try definition.validate()
            func json(_ data: Data) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: data) }
            return (definition, try json(data) == json(JSONEncoder().encode(definition)))
        } catch {
            throw Failure("\(file.lastPathComponent): \(error)", problem: error as? Problem)
        }
    }

    func save(instanceDir: URL, id: UUID, replacing: Bool) throws {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        guard data.count <= Self.maxFileSize else { throw Failure("the definition is larger than 1 MiB") }
        try CheckedFile.write(data, to: Self.url(instanceDir: instanceDir, id: id), replacing: replacing)
    }

    func validate() throws(Problem) {
        guard version == Self.version(parts, real) else { throw .version(version) }
        guard hasBus || gpio != nil, parts?.isEmpty != true else { throw .empty }
        try gpio?.validate()
        var addresses: Set<UInt8> = []
        for sensor in i2c ?? [] {
            guard Self.sensorAddresses.contains(sensor.address) else { throw .badAddress(sensor.address) }
            guard addresses.insert(sensor.address).inserted else { throw .duplicateAddress(sensor.address) }
            guard Self.sensorCelsius.contains(sensor.celsius) else { throw .badTemperature(address: sensor.address) }
        }
        for part in parts ?? [] {
            do { try part.validate() } catch { throw .part(name: part.name, error) }
            guard addresses.insert(part.address).inserted else { throw .duplicateAddress(part.address) }
        }
        if let real {
            guard !real.isEmpty, Set(real).count == real.count, addresses.isSuperset(of: real) else { throw .badReal }
            if let clockLine { throw .clockIsLine(clockLine) }
        }
    }
}

extension BoardDefinition.GPIO {
    func validate() throws(BoardDefinition.Problem) {
        guard (1...BoardDefinition.maxLines).contains(lines.count) else { throw .lineCount }
        var names: Set<String> = []
        for (line, name) in lines.enumerated() {
            // Linux gives programs the first 31 characters.
            guard (1...31).contains(name.utf8.count), name.utf8.allSatisfy({ (0x20...0x7E).contains($0) }) else { throw .badName(line: line) }
            guard names.insert(name).inserted else { throw .duplicateName(name) }
        }
        var wired: Set<String> = []
        for wire in wires ?? [] {
            guard wire.count == 2 else { throw .wireEnds }
            for end in wire {
                guard names.contains(end) else { throw .unknownLine(end) }
                guard wired.insert(end).inserted else { throw .twoWires(end) }
            }
        }
        var used: Set<BoardDefinition.Pin> = []
        for (name, pin) in (pins ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard names.contains(name) else { throw .unknownLine(name) }
            guard wired.insert(name).inserted else { throw .twoWires(name) }
            guard used.insert(pin).inserted else { throw .sharedPin(pin) }
        }
        guard Set(used.map(\.board)).count <= 1 else { throw .pinsOfTwoBoards }
    }
}
