import Darwin
import Foundation

/// Puts HanaLima's firmware on an AtomS3 Lite (docs/32 chapter 6).
public struct AtomS3Writer: Sendable {
    /// What can be written to, as USB shows it.
    public enum Target: Hashable, Sendable {
        /// An AtomS3 Lite with HanaLima's firmware, by its serial number. It needs no button.
        case board(String)
        /// An ESP32-S3 by the address of its chip, `28:84:…`. Neither which device it is can be
        /// seen, nor whether it waits for a program.
        case chip(String)

        fileprivate var address: [UInt8] {
            switch self {
            case .board(let serial): stride(from: 4, to: serial.utf8.count, by: 2).compactMap { UInt8(serial.dropFirst($0).prefix(2), radix: 16) }
            case .chip(let serial): serial.split(separator: ":").compactMap { UInt8($0, radix: 16) }
            }
        }
    }

    public enum Failure: Error, Equatable {
        /// A VM, or another program.
        case inUse
        /// More than one device could be meant.
        case severalDevices
        /// The button wasn't pressed for long enough.
        case notWaiting
        case notAnAtomS3Lite
        /// The chip only takes programs that its maker has signed or encrypted.
        case protected
        /// Nothing was written.
        case lost(String)
        /// The flash has neither the old program nor all of the new one.
        case interrupted(String)
        /// It was written well.
        case notStarted
    }

    /// For tests: what is on USB.
    var ports: @Sendable () -> [USBSerialPort] = { USBSerialPort.connected() }
    var patience = Duration.seconds(10)

    public init() {}

    /// What is connected. Opens nothing: that could disturb another device.
    public func targets() -> [Target] { ports().compactMap(Self.target) }

    private static func target(of port: USBSerialPort) -> Target? {
        if port.usbID == USBBoard.Kind.atomS3Lite.usbID, port.product == "HanaLima Board" { .board(port.serial) }
        else if port.usbID == (0x303A, 0x1001) { .chip(port.serial) } else { nil }
    }

    /// Returns the board's serial number once the new firmware runs on it. Blocks for some
    /// seconds; `progress` goes from 0 to 1 while the flash is written. Another device than `target`
    /// isn't written to, nor is a chip that can't be an AtomS3 Lite's.
    public func write(_ image: Data, to target: Target, progress: (Double) -> Void) throws(Failure) -> String {
        let address = target.address, chip = address.map { String(format: "%02X", $0) }.joined(separator: ":")
        if case .board = target {
            guard let path = try path(ofOnly: target) else { throw .lost("the board is gone") }
            do { _ = try SerialPort(path: path, baud: B1200) } catch { throw Self.failure(error) { .lost($0) } }
        }
        guard let path = try wait(for: { () throws(Failure) in try self.path(ofOnly: .chip(chip)) }) else { throw .lost("the chip isn't there") }
        let rom: ESP32S3ROM
        do { rom = try ESP32S3ROM(path: path) } catch { throw Self.failure(error) { _ in .notWaiting } }
        let found: ESP32S3ROM.Chip?
        do { found = try rom.chip() } catch is ESP32S3ROM.Protected { throw .protected } catch { throw Self.failure(error) { .lost($0) } }
        guard let found, found.isFN8 else { throw .notAnAtomS3Lite }
        guard found.address == address else { throw .lost("another chip answered") }
        do {
            try rom.write(image, progress: progress)
        } catch { throw Self.failure(error) { .interrupted($0) } }
        // If this gets lost, the board doesn't start, which is what is told then.
        try? rom.restart()
        let serial = "4153" + address.map { String(format: "%02X", $0) }.joined()
        let starts = wait { () -> Bool? in
            guard let path = self.path(of: .board(serial)) else { return nil }
            do {
                let port = try BoardSerialPort(path: path), hello = try port.hello()
                // Without it, its LED would show a lost connection.
                try? port.goodbye()
                return hello.id == serial && hello.kind == USBBoard.Kind.atomS3Lite.rawValue
            } catch {
                // A running VM that uses this board was faster. It only finds one that started.
                return (error as? SerialPort.Failure)?.isBusy == true ? true : nil
            }
        }
        guard starts == true else { throw .notStarted }
        return serial
    }

    private func path(of target: Target) -> String? { ports().first { Self.target(of: $0) == target }?.path }

    /// Another one may have been connected since the person chose.
    private func path(ofOnly target: Target) throws(Failure) -> String? {
        let found = ports().filter { Self.target(of: $0) != nil }
        guard found.count < 2 else { throw .severalDevices }
        return found.first { Self.target(of: $0) == target }?.path
    }

    private func wait<T, E: Error>(for value: () throws(E) -> T?) throws(E) -> T? {
        let deadline = ContinuousClock.now + patience
        while true {
            if let value = try value() { return value }
            guard .now < deadline else { return nil }
            usleep(100_000)
        }
    }

    private static func failure(_ error: any Error, _ other: (String) -> Failure) -> Failure {
        if let error = error as? SerialPort.Failure, error.isBusy { .inUse } else { other("\(error)") }
    }
}
