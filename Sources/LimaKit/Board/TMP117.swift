/// A simulated TI TMP117 temperature sensor (data sheet SNOSD82D).
///
/// Conversions take no time: the temperature register always has a result and Data_Ready is always
/// set. The limits can be written and read back, but raise no alert. The EEPROM registers are not
/// there; pointing at one fails, which a real sensor doesn't do.
struct TMP117: Sendable {
    static let addresses: ClosedRange<UInt8> = 0x48...0x4B
    static let celsius = -55.0...150.0

    enum Register: UInt8 {
        case temperature = 0, configuration = 1, highLimit = 2, lowLimit = 3, offset = 7, deviceID = 0x0F
    }

    /// Before the offset, in 1/128 °C.
    private var measured: Int16
    private(set) var pointer = Register.temperature
    private var configuration: UInt16 = 0x0220
    private var highLimit: UInt16 = 0x6000
    private var lowLimit: UInt16 = 0x8000
    private var offset: UInt16 = 0

    init(celsius: Double) { measured = Self.raw(celsius) }

    /// What the guest wrote stays.
    mutating func measure(_ celsius: Double) { measured = Self.raw(celsius) }

    func status(address: UInt8) -> BoardStatus.Sensor {
        .init(address: address, celsius: Self.celsius(measured), offset: Self.celsius(Int16(bitPattern: offset)), reading: Self.celsius(temperature))
    }

    private static func raw(_ celsius: Double) -> Int16 { Int16((celsius * 128).rounded()) }
    static func celsius(_ raw: Int16) -> Double { Double(raw) / 128 }
    static func isSoftReset(_ configuration: UInt16) -> Bool { configuration & 1 << 1 != 0 }

    private var temperature: Int16 { Int16(clamping: Int(measured) + Int(Int16(bitPattern: offset))) }

    /// Register number, then nothing (it is kept for later reads) or the two bytes to store there.
    mutating func write(_ bytes: [UInt8]) -> I2CAnswer {
        guard let first = bytes.first else { return .ok([]) }
        guard bytes.count == 1 || bytes.count == 3 else { return .refused(byte: nil) }
        guard let register = Register(rawValue: first) else { return .refused(byte: 1) }
        pointer = register
        if bytes.count == 3 { store(UInt16(bytes[1]) << 8 | UInt16(bytes[2])) }
        return .ok([])
    }

    /// Only lengths the data sheet describes.
    func read(_ count: Int) -> I2CAnswer {
        guard (0...2).contains(count) else { return .refused(byte: nil) }
        return .ok(Array([UInt8(value >> 8), UInt8(value & 0xFF)].prefix(count)))
    }

    private var value: UInt16 {
        switch pointer {
        case .temperature: UInt16(bitPattern: temperature)
        case .configuration: configuration | 1 << 13  // Data_Ready
        case .highLimit: highLimit
        case .lowLimit: lowLimit
        case .offset: offset
        case .deviceID: 0x0117
        }
    }

    private mutating func store(_ value: UInt16) {
        switch pointer {
        case .temperature, .deviceID: break  // Read-only: acknowledged and ignored.
        case .configuration where Self.isSoftReset(value):
            self = TMP117(measured: measured)
        case .configuration:
            configuration = value & 0x0FFC  // The rest are flags and unused bits.
            switch value >> 10 & 3 {
            case 2: configuration &= ~(3 << 10)  // Continuous, reads back as 00.
            case 3: configuration &= ~(1 << 11)  // One-shot, already done: shut down (01).
            default: break
            }
        case .highLimit: highLimit = value
        case .lowLimit: lowLimit = value
        case .offset: offset = value
        }
    }

    private init(measured: Int16) { self.measured = measured }
}
