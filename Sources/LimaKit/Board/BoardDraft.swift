import Foundation

/// A board definition while a person edits it: wires follow their lines through renames and moves,
/// and a half-typed name or temperature is allowed.
public struct BoardDraft: Equatable, Sendable {
    public struct Sensor: Identifiable, Equatable, Sendable {
        public let id = UUID()
        public var address: UInt8
        /// As typed.
        public var celsius: String
    }

    public struct Line: Identifiable, Equatable, Sendable {
        public let id = UUID()
        public var name: String
        /// The line at the other end of the wire, which names this one.
        public fileprivate(set) var peer: UUID?
        /// The pin of the USB board, in the place of a wire.
        public fileprivate(set) var pin: BoardDefinition.Pin?
    }

    public var sensors: [Sensor]
    public private(set) var lines: [Line]
    /// The definition has a bus without a sensor, which the guest does see.
    private let hasEmptyBus: Bool

    public init(_ definition: BoardDefinition) {
        sensors = (definition.i2c ?? []).map { Sensor(address: $0.address, celsius: Self.text($0.celsius)) }
        hasEmptyBus = definition.i2c?.isEmpty == true
        lines = (definition.gpio?.lines ?? []).map { Line(name: $0, pin: definition.gpio?.pins?[$0]) }
        for wire in definition.gpio?.wires ?? [] {
            let ends = wire.compactMap { name in lines.first { $0.name == name }?.id }
            if ends.count == 2 { connect(ends[0], to: ends[1]) }
        }
    }

    /// What "Add…" starts with.
    public static let first = BoardDraft(BoardDefinition(
        i2c: [.init(address: 0x48, celsius: 25)], gpio: .init(lines: ["LED", "SENSE", "BUTTON"], wires: [["LED", "SENSE"]])))

    /// Checked. Without sensors there is no bus, and without lines no GPIO device. Without either
    /// it is a bus for real parts only.
    public func definition() throws(BoardDefinition.Problem) -> BoardDefinition {
        let wires = lines.enumerated().compactMap { index, line in
            lines[index...].first { $0.id == line.peer }.map { [line.name, $0.name] }
        }
        // Of two lines with the same name one is lost here, and then refused with the other.
        let pins = Dictionary(lines.compactMap { line in line.pin.map { (line.name, $0) } }) { first, _ in first }
        let definition = BoardDefinition(
            i2c: sensors.isEmpty && !hasEmptyBus && !lines.isEmpty ? nil : sensors.map { .init(address: $0.address, celsius: Self.number($0.celsius)) },
            gpio: lines.isEmpty ? nil : .init(lines: lines.map(\.name), wires: wires.isEmpty ? nil : wires, pins: pins.isEmpty ? nil : pins))
        try definition.validate()
        return definition
    }

    /// Nil when every address is taken.
    public var freeAddress: UInt8? { BoardDefinition.sensorAddresses.first { address in !sensors.contains { $0.address == address } } }

    public mutating func addSensor() {
        if let freeAddress { sensors.append(Sensor(address: freeAddress, celsius: "25")) }
    }

    public mutating func addLine() {
        let names = Set(lines.map(\.name))
        let name = (lines.count...).lazy.map { "GPIO\($0)" }.first { !names.contains($0) }!
        lines.append(Line(name: name))
    }

    public mutating func rename(_ line: UUID, to name: String) { update(line) { $0.name = name } }

    public mutating func removeLine(_ line: UUID) {
        connect(line, to: nil)
        lines.removeAll { $0.id == line }
    }

    /// Exchanges the line with the one before (-1) or after it (1).
    public mutating func move(_ line: UUID, by offset: Int) {
        guard let index = lines.firstIndex(where: { $0.id == line }), lines.indices.contains(index + offset) else { return }
        lines.swapAt(index, index + offset)
    }

    /// Takes away the wires both lines had.
    public mutating func connect(_ line: UUID, to peer: UUID?) {
        guard line != peer else { return }
        for index in lines.indices {
            if let old = lines[index].peer, old == line || old == peer { lines[index].peer = nil }
        }
        update(line) { ($0.peer, $0.pin) = (peer, nil) }
        if let peer { update(peer) { ($0.peer, $0.pin) = (line, nil) } }
    }

    /// Takes the pin from the line that had it, and the wire from this one.
    public mutating func connect(_ line: UUID, to pin: BoardDefinition.Pin) {
        connect(line, to: nil)
        for index in lines.indices where lines[index].pin == pin { lines[index].pin = nil }
        update(line) { $0.pin = pin }
    }

    private mutating func update(_ line: UUID, _ change: (inout Line) -> Void) {
        if let index = lines.firstIndex(where: { $0.id == line }) { change(&lines[index]) }
    }

    private static func text(_ celsius: Double) -> String { celsius == celsius.rounded() ? String(Int(celsius)) : String(celsius) }

    /// Not a number unless all of it is one.
    private static func number(_ text: String) -> Double {
        Double(text.trimmingCharacters(in: .whitespaces).replacing(",", with: ".")) ?? .nan
    }
}
