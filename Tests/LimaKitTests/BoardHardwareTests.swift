import Foundation
import Testing
@testable import LimaKit

/// A real RP2040-Zero with HanaLima's firmware and nothing wired to it (docs/30, stage 6A):
///
///     HANALIMA_ZERO_PORT=/dev/cu.usbmodem… swift test --filter BoardHardwareTests
///
/// With `HANALIMA_ZERO_WIRED=1` it has the circuit of chapter 4: the wire from GPIO 26 to 27, and
/// the other board with the firmware of the test part.
///
/// Or an AtomS3 Lite (docs/32, stage 4), at `HANALIMA_ATOM_PORT`: with nothing in its socket and
/// nobody at its button, or with a BH1750 there and `HANALIMA_ATOM_BH1750=1`.
@Suite(.serialized, .enabled(if: ["HANALIMA_ZERO_PORT", "HANALIMA_ATOM_PORT"].contains { ProcessInfo.processInfo.environment[$0] != nil }))
struct BoardHardwareTests {
    private static let zero = ProcessInfo.processInfo.environment["HANALIMA_ZERO_PORT"]
    private static let atom = ProcessInfo.processInfo.environment["HANALIMA_ATOM_PORT"]
    private static let path = zero ?? atom
    private static let isAtom = zero == nil
    private static let isWired = !isAtom && ProcessInfo.processInfo.environment["HANALIMA_ZERO_WIRED"] != nil
    private static let hasBH1750 = isAtom && ProcessInfo.processInfo.environment["HANALIMA_ATOM_BH1750"] != nil
    private let path = Self.path ?? ""
    private let readID = [I2CMessage(address: 0x48, .write([0x0F])), I2CMessage(address: 0x48, .read(2))]
    private let nobody = [I2CMessage(address: 0x10, .read(1))]

    /// Nobody answers when nothing is wired to the board.
    private var status: BoardProtocol.TransferResult.Status { Self.isWired ? .ok : .noAddress }

    @Test(.enabled(if: !isWired)) func passesEveryAddressOn() throws {
        let port = try BoardSerialPort(path: path), hello = try port.hello()
        print("The board: \(hello)")
        #expect(hello.kind == (Self.isAtom ? USBBoard.Kind.atomS3Lite : .rp2040Zero).rawValue)
        #expect(hello.features == 0x17)
        // The pins' own resistors keep the empty bus high, so that it is one where nobody answers.
        for address in UInt8(0x08)...0x77 {
            let result = try port.transfer([I2CMessage(address: address, .write([]))])
            let isThere = Self.hasBH1750 && address == 0x23
            #expect(isThere ? result.status == .ok : result.status == .noAddress && result.byte == 0, "\(address): \(result)")
        }
        for _ in 0..<1000 { #expect(try port.transfer(readID).status == .noAddress) }
        try port.goodbye()
    }

    /// The part answers over the wires, and fails as it is told to.
    @Test(.enabled(if: isWired)) func usesThePart() throws {
        let port = try BoardSerialPort(path: path)
        _ = try port.hello()
        func read(_ register: UInt8) throws -> BoardProtocol.TransferResult {
            try port.transfer([I2CMessage(address: 0x48, .write([register])), I2CMessage(address: 0x48, .read(2))])
        }
        func write(_ bytes: [UInt8]) throws -> BoardProtocol.TransferResult { try port.transfer([I2CMessage(address: 0x48, .write(bytes))]) }
        try #require(try read(0xF0).status == .ok, "the part doesn't answer")
        #expect(try read(0xF0).answers.last == [0x48, 0x4C])
        var bad = 0
        for _ in 0..<5000 where try read(0x0F).answers.last != [0x01, 0x17] { bad += 1 }
        #expect(bad == 0)
        for (code, status) in [(0x01, .noAddress), (0x22, .dataRefused), (0x03, .clockHeld), (0x04, .stuck)] as [(UInt8, BoardProtocol.TransferResult.Status)] {
            #expect(try write([0xF2, 0xA5, code]).status == .ok, "\(status)")
            let result = try write([0x02, 0x12, 0x34])
            #expect(result.status == status, "\(result)")
            for _ in 0..<(code == 0x04 ? 24 : 0) {
                Thread.sleep(forTimeInterval: 0.25)
                #expect(try port.ping())
            }
            #expect(try read(0x0F).answers.last == [0x01, 0x17], "after \(status)")
        }
        try port.goodbye()
    }

    /// What was read before the failure isn't lost.
    @Test(.enabled(if: isWired)) func tellsWhereItFailed() throws {
        let port = try BoardSerialPort(path: path)
        _ = try port.hello()
        for _ in 0..<100 {
            #expect(try port.transfer(readID + nobody) == .init(status: .noAddress, message: 2, byte: 0, answers: [[], [0x01, 0x17]]))
        }
        #expect(try port.transfer(readID).status == .ok)
        try port.goodbye()
    }

    /// The longest transfer, and what the board refuses.
    @Test(.enabled(if: isWired)) func carriesOutOtherLengths() throws {
        let port = try BoardSerialPort(path: path)
        _ = try port.hello()
        let start = ContinuousClock.now
        let long = try port.transfer([I2CMessage(address: 0x48, .write([0x0F])), I2CMessage(address: 0x48, .read(511))])
        print("512 bytes: \(ContinuousClock.now - start)")
        #expect(long.status == .ok && long.answers.last?.starts(with: [0x01, 0x17]) == true)
        #expect(try port.transfer([I2CMessage(address: 0x48, .read(0))]).status == .unsupported)
        #expect(try port.transfer(readID).answers == [[], [0x01, 0x17]])
        try port.goodbye()
    }

    /// The longest transfer, while the Mac asks for nothing else, takes less than the 100 ms that the
    /// board gives it. The clock is also the first line: what the board does to it isn't told as changes.
    @Test(.enabled(if: hasBH1750)) func readsTheBH1750() throws {
        let port = try BoardSerialPort(path: path)
        var levels: [Bool] = [], edges = 0
        port.onInputs = { inputs in
            levels = inputs.map(\.isHigh)
            edges += inputs.reduce(0) { $0 + $1.edges }
        }
        _ = try port.hello()
        let light = { (message: I2CMessage.Direction) in try port.transfer([I2CMessage(address: 0x23, message)]) }
        #expect(try light(.write([0x01])).status == .ok)
        #expect(try light(.write([0x10])).status == .ok)
        Thread.sleep(forTimeInterval: 0.2)
        let answer = try #require(try light(.read(2)).answers.first)
        print("The light: \(Double(Int(answer[0]) << 8 | Int(answer[1])) / 1.2) lx")
        var times: [Duration] = []
        for _ in 0..<300 {
            let start = ContinuousClock.now
            let long = try light(.read(512))
            times.append(ContinuousClock.now - start)
            #expect(long.status == .ok && long.answers.first?.count == 512, "\(long.status)")
            #expect(try port.ping())
        }
        times.sort()
        print("512 bytes: \(times[times.count / 2]), at most \(times.last!)")
        #expect(times.last! < .milliseconds(100))
        for _ in 0..<5000 { #expect(try light(.read(2)).status == .ok) }
        #expect(try port.ping())
        #expect(levels.first == true && edges == 0, "\(levels), \(edges)")
        try port.goodbye()
    }

    /// What the Mac's faults did to transfers is for the LED. That it shows them, a person has to
    /// see: `showsItsStates`.
    @Test func takesWordOfFaults() throws {
        let port = try BoardSerialPort(path: path)
        #expect(try port.hello().features & BoardProtocol.strikeFeature != 0)
        #expect(try port.strike(.init(kind: .notSent, address: 0x48, writes: true, reads: false)))
        #expect(try port.strike(.init(kind: .altered, address: 0x48, writes: false, reads: true)))
        #expect(try port.transfer(readID).status == status)
        try port.goodbye()
        #expect(try !port.strike(.init(kind: .notSent, address: 0x48, writes: true, reads: false)))
    }

    @Test func aQuietSessionEnds() throws {
        let port = try BoardSerialPort(path: path)
        let timeout = try port.hello().sessionTimeout
        for _ in 0..<3 {
            Thread.sleep(forTimeInterval: timeout / .seconds(1) * 0.6)
            #expect(try port.ping())
        }
        #expect(try port.transfer(readID).status == status)
        Thread.sleep(forTimeInterval: timeout / .seconds(1) * 1.2)
        #expect(try port.transfer(readID).status == .wrongSession)
        #expect(try !port.ping())
        _ = try port.hello()
        try port.goodbye()
        #expect(try port.transfer(readID).status == .wrongSession)
    }

    /// The lines are told of also while one request follows the other.
    @Test func tellsOfTheLinesBetweenRequests() throws {
        let port = try BoardSerialPort(path: path)
        var told = 0
        port.onInputs = { _ in told += 1 }
        _ = try port.hello()
        for _ in 0..<200 {
            told = 0
            #expect(try port.ping())  // After this it tells of them in any case.
            for _ in 0..<5 { #expect(try port.transfer(nobody).status == .noAddress) }
            #expect(told > 0)
        }
        try port.goodbye()
    }

    @Test func startsOverAfterAnotherConnection() throws {
        for _ in 0..<20 {
            let port = try BoardSerialPort(path: path)
            _ = try port.hello()
            #expect(try port.transfer(readID).status == status)
        }
    }

    /// What a program that ended in the middle of a request leaves behind.
    @Test func startsOverAfterHalfARequest() throws {
        let half = try FileHandle(forUpdating: URL(filePath: path))
        try half.write(contentsOf: BoardFrame.encode(BoardProtocol.body(.transfer(readID), session: 1, sequence: 2)).prefix(12))
        try half.close()
        let port = try BoardSerialPort(path: path)
        _ = try port.hello()
        #expect(try port.transfer(readID).status == status)
    }

    /// The two pins that can be outputs, as the board itself sees them.
    @Test func drivesItsPins() throws {
        let isWired = Self.isWired
        var levels: [Bool] = [], edges = 0
        var port: BoardSerialPort!
        func reopen() throws {
            port = nil  // Only one can have it open.
            port = try BoardSerialPort(path: path)
            port.onInputs = { inputs in
                levels = inputs.map(\.isHigh)
                edges += inputs.reduce(0) { $0 + $1.edges }
            }
            _ = try port.hello()
        }
        try reopen()
        func drive(_ line: UInt8, _ high: Bool?, leaves expected: [Bool]) throws {
            #expect(try port.drive(line, high: high) == true)
            #expect(levels == expected, "line \(line), \(String(describing: high))")
        }
        let low = Self.isAtom ? [true, true, false, false] : [false, false, false, false]
        #expect(try port.drive(2, high: nil) == true)
        try #require(levels == low, "is something wired to the pins?")
        guard !Self.isAtom else {
            edges = 0
            for _ in 0..<2000 {
                try drive(2, true, leaves: [true, true, true, false])
                try drive(2, false, leaves: low)
            }
            #expect(edges == 4000)
            for line: UInt8 in [0, 1, 3, 4] { #expect(try port.drive(line, high: true) == false) }
            for end in 0..<3 {
                try drive(2, true, leaves: [true, true, true, false])
                switch end {
                case 0: try port.goodbye()
                case 1: Thread.sleep(forTimeInterval: 1.2)
                default: break
                }
                try reopen()
                // What it says after HELLO may come after the answer to the first of these.
                for _ in 0..<2 {
                    #expect(try port.ping())
                    Thread.sleep(forTimeInterval: 0.02)
                }
                #expect(levels == low, "ending \(end)")
            }
            return try port.goodbye()
        }
        edges = 0
        for _ in 0..<1000 {
            try drive(2, true, leaves: [false, false, true, isWired])
            try drive(2, false, leaves: low)
            try drive(0, true, leaves: [true, false, false, false])
            try drive(0, nil, leaves: low)
        }
        #expect(edges == (isWired ? 6000 : 4000))
        for line: UInt8 in [1, 3, 4] { #expect(try port.drive(line, high: true) == false) }
        // After a GOODBYE, silence, and the port that is closed. Whether that or the HELLO after it
        // let go can't be seen from here: the firmware's own tests know.
        for end in 0..<3 {
            try drive(0, true, leaves: [true, false, false, false])
            try drive(2, true, leaves: [true, false, true, isWired])
            switch end {
            case 0: try port.goodbye()
            case 1: Thread.sleep(forTimeInterval: 1.2)
            default: try reopen()
            }
            #expect(try port.drive(0, high: nil) == (end == 2 ? true : nil))
            try reopen()
            #expect(try port.drive(2, high: nil) == true)
            #expect(levels == low, "ending \(end)")
        }
        try port.goodbye()
    }

    /// For a person: each state for a few seconds, and what the LED should do meanwhile. Only with
    /// `HANALIMA_ZERO_SHOW`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HANALIMA_ZERO_SHOW"] != nil)) func showsItsStates() throws {
        var port: BoardSerialPort? = try BoardSerialPort(path: path)
        /// Keeps the session, and does `often` once a second.
        func show(_ text: String, often: () throws -> Void = {}) throws {
            print(text)
            fflush(nil)
            for step in 0..<24 {
                if step % 4 == 0 { try often() }
                #expect(try port?.ping() != false)
                Thread.sleep(forTimeInterval: 0.25)
            }
        }
        func strike(_ kind: BoardProtocol.Strike.Kind) throws {
            #expect(try port?.strike(.init(kind: kind, address: 0x48, writes: true, reads: true)) == true)
        }
        _ = try port?.hello()
        try show("1. green")
        try show("2. green, red for half a second each second: nobody answers") { _ = try port?.transfer(nobody) }
        try show("3. green, purple for half a second each second: not sent") { try strike(.notSent) }
        try show("4. green, cyan and then purple each second: the answer was changed") { try strike(.altered) }
        port = nil
        try show("5. red, on and off: the Mac is lost")
        port = try BoardSerialPort(path: path)
        _ = try port?.hello()
        try show("6. green again")
        try port?.goodbye()
        port = nil
        try show("7. blue: nobody uses the board. It is dim for a moment once a second")
    }
}
