import Foundation

/// A board while its VM runs (`DriverControl`'s boardStatus).
public struct BoardStatus: Codable, Equatable, Sendable {
    public struct Sensor: Codable, Equatable, Sendable {
        public let address: UInt8
        /// What the sensor measures.
        public let celsius: Double
        /// What the guest added to it.
        public let offset: Double
        /// What the guest reads.
        public let reading: Double
    }

    public struct Line: Codable, Equatable, Sendable {
        public let name: String
        public let direction: GPIODirection
        /// What the guest reads.
        public let high: Bool
        /// What it would read without a fault.
        public let source: Bool
        /// What comes from outside. It counts while neither end of the wire is an output.
        public let outside: Bool
        /// The line at the other end of its wire.
        public let peer: Int?
        /// The line from a real part that it is connected to.
        public let pin: BoardDefinition.Pin?
        public let trigger: GPIOTrigger
    }

    /// The USB board with the real parts of the bus.
    public struct Hardware: Codable, Equatable, Sendable {
        public let serial: String
        public let state: USBBoard.State
        /// The addresses of its real parts, as far as they are known: `USBBoard.partAddresses`.
        public let partAddresses: [UInt8]

        public init(serial: String, state: USBBoard.State, partAddresses: [UInt8] = []) {
            self.serial = serial
            self.state = state
            self.partAddresses = partAddresses
        }
    }

    /// This run of the VM: events count from its start, and changes are for it only.
    public let runID: UUID
    public let sensors: [Sensor]
    public let lines: [Line]
    /// The number of the last event, 0 before the first.
    public let lastEvent: UInt64
    public let tape: BoardTapeStatus
    public let faults: [BoardFaultStatus]
    /// Nil when the bus has simulated parts only.
    public let hardware: Hardware?

    public init(runID: UUID, sensors: [Sensor], lines: [Line], lastEvent: UInt64, tape: BoardTapeStatus = .init(state: .idle), faults: [BoardFaultStatus] = [],
                hardware: Hardware? = nil) {
        self.hardware = hardware
        self.faults = faults
        self.tape = tape
        self.runID = runID
        self.sensors = sensors
        self.lines = lines
        self.lastEvent = lastEvent
    }

    /// An output at either end decides the value.
    public func isDriven(_ line: Int) -> Bool {
        lines[line].direction == .output || lines[line].peer.map { lines[$0].direction == .output } == true
    }

    /// It is a pin of the USB board, also while the board is away: not for a person to change.
    public func isReal(_ line: Int) -> Bool { hardware != nil && lines[line].pin != nil }

    /// The addresses that an I2C fault can be about: the simulated sensors, then the real parts.
    public var faultableParts: [UInt8] {
        let sensors = sensors.map(\.address)
        return sensors + (hardware?.partAddresses ?? []).filter { !sensors.contains($0) }
    }

    /// Both ends are outputs, with different values.
    public func isInConflict(_ line: Int) -> Bool {
        guard let peer = lines[line].peer else { return false }
        return lines[line].direction == .output && lines[peer].direction == .output && lines[line].high != lines[peer].high
    }
}

/// What can be changed while the VM runs. It lasts until the VM stops, also when the guest restarts.
public enum BoardChange: Codable, Equatable, Sendable {
    case temperature(address: UInt8, celsius: Double)
    case outside(line: Int, high: Bool)
}
