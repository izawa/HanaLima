@testable import LimaKit

/// For parts that take no time.
extension SimulatedI2CBus {
    mutating func transfer(_ messages: [I2CMessage]) -> [I2CAnswer] { transfer(messages, time: 0) }
    mutating func setValue(_ value: Double, of name: String, at address: UInt8) throws { try setValue(value, of: name, at: address, time: 0) }
}
