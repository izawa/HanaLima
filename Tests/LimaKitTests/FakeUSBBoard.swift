import Darwin
import Foundation
import Synchronization
@testable import LimaKit

/// What the USB board does at its end of the serial port, on a pseudo-terminal: for what a real
/// one can't be made to do, such as not to answer. Every part at any address answers a read with 0x05s.
final class FakeUSBBoard: Sendable {
    enum Behavior: Sendable {
        case answers
        case waits(Double)
        /// Takes transfers, and doesn't say what became of them.
        case swallows
        /// Hears nothing at all, like firmware that hangs.
        case dead
    }

    static let serial = "0011223344556677"
    let path: String
    private let master: Int32
    /// Firmware from before the Mac told of its faults: it has no outputs either.
    private let isOld: Bool
    /// What it says of its kind.
    private let kind: UInt8
    private let id: [UInt8]
    let behavior = Mutex(Behavior.answers)
    /// Sessions that began, transfers that came, sessions that the Mac ended.
    let hellos = Mutex(0), transfers = Mutex(0), goodbyes = Mutex(0)
    /// What the Mac told of its faults: the kind, the address, the directions.
    let strikes = Mutex<[[UInt8]]>([])
    /// The addresses where nobody answers.
    let missing = Mutex<Set<UInt8>>([])
    /// A transfer waits for its answer.
    let isBusy = Mutex(false)
    /// Ends the session, as a second without requests does.
    let endsSession = Mutex(false)
    private let isDone = Mutex(false)
    /// The levels of the lines, and their edges that the Mac hasn't been told of. GPIO 26 is wired to 27.
    private let inputs = Mutex((levels: [false, false, false, false], edges: [0, 0, 0, 0]))
    /// The lines that the Mac drives now, and how often it asked for a change of one.
    let outputs = Mutex<[Int: Bool]>([:]), drives = Mutex(0)

    init(isOld: Bool = false, kind: UInt8 = USBBoard.Kind.rp2040Zero.rawValue, id: [UInt8] = (0..<8).map { $0 * 0x11 }) throws {
        self.isOld = isOld
        self.kind = kind
        self.id = id
        (master, path) = try Self.terminal()
        _ = fcntl(master, F_SETFL, O_NONBLOCK)
        Thread.detachNewThread { [self] in run() }
    }

    /// A pseudo-terminal: our end, and the path of the other.
    static func terminal() throws -> (master: Int32, path: String) {
        // While other tests open and close theirs, macOS now and then fails this with an errno of -6:
        // the kernel's own word for "open it again".
        var master = posix_openpt(O_RDWR | O_NOCTTY)
        for _ in 0..<20 where master < 0 {
            usleep(5000)
            master = posix_openpt(O_RDWR | O_NOCTTY)
        }
        // Not `ptsname`: tests that run at the same time would share its buffer.
        var name = [CChar](repeating: 0, count: 128)
        guard master >= 0, grantpt(master) == 0, unlockpt(master) == 0, ptsname_r(master, &name, name.count) == 0 else {
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
        return (master, String(cString: name))
    }

    /// Until it has a transfer that waits for its answer.
    func waitForTransfer() async throws {
        for _ in 0..<1000 where !isBusy.withLock(\.self) { try await Task.sleep(for: .milliseconds(5)) }
        guard isBusy.withLock(\.self) else { throw POSIXError(.ETIMEDOUT) }
    }

    /// The Mac is told after the transfer that is under way.
    func change(_ line: Int, edges: Int = 1) {
        inputs.withLock {
            $0.edges[line] += edges
            if edges % 2 == 1 { $0.levels[line].toggle() }
        }
    }

    /// Lets go of a line, or drives it, and with it what it is wired to.
    private func drive(_ line: Int, _ high: Bool?) {
        outputs.withLock { $0[line] = high }
        for end in line == 2 ? [2, 3] : [line] where inputs.withLock({ $0.levels[end] != (high ?? false) }) { change(end) }
    }

    private func endSession(_ session: inout [UInt8]) {
        session = []
        for line in outputs.withLock({ Array($0.keys) }) { drive(line, nil) }
    }

    /// What the board says of its lines.
    private func lines(_ levels: [Bool], _ edges: [Int]) -> [UInt8] {
        [UInt8(levels.count)] + zip(levels, edges).flatMap { [$0 ? 1 : 0, UInt8($1), 0] }
    }

    private func write(_ body: [UInt8]) {
        let frame = BoardFrame.encode(body)
        _ = frame.withUnsafeBytes { Darwin.write(master, $0.baseAddress, $0.count) }
    }

    /// Ends the board's side; the instance keeps itself alive until then.
    func close() { isDone.withLock { $0 = true } }

    private func run() {
        defer { Darwin.close(master) }
        var decoder = BoardFrame.Decoder(), session: [UInt8] = [], last = ContinuousClock.now, isNew = false
        func tellOfLines() {
            guard !session.isEmpty else { return }
            let (levels, edges) = inputs.withLock { let now = $0; $0.edges = $0.edges.map { _ in 0 }; return now }
            guard isNew || edges.contains(where: { $0 != 0 }) else { return }
            isNew = false
            write([1, 0xA0] + session + [0, 0, 0, 0] + lines(levels, edges))
        }
        while !isDone.withLock(\.self) {
            if ContinuousClock.now - last > .seconds(1) { endSession(&session) }
            tellOfLines()
            var buffer = [UInt8](repeating: 0, count: 2048)
            let count = Darwin.read(master, &buffer, buffer.count)
            guard count > 0 else { usleep(500); continue }  // Also while nothing has the port open.
            for body in decoder.receive(buffer.prefix(count)) {
                let behavior = behavior.withLock(\.self)
                if case .dead = behavior { continue }
                last = .now
                if endsSession.withLock({ let ends = $0; $0 = false; return ends }) { endSession(&session) }
                let type = body[1], asked = Array(body[2..<6])
                var payload: [UInt8]
                if type == 0x01 {
                    hellos.withLock { $0 += 1 }
                    endSession(&session)
                    session = asked
                    isNew = true
                    inputs.withLock { $0.edges = $0.edges.map { _ in 0 } }
                    payload = [0, isOld ? 0 : 3, kind] + id + [isOld ? 3 : 0x17, 0, 16, 0, 2] + [0xA0, 0x86, 1, 0] + [0xE8, 3]
                        + (isOld ? [] : [0])
                } else if asked != session {
                    payload = type == 0x10 ? [9, 0xFF, 0xFF, 0xFF] : [9]
                } else if type == 0x10 {
                    transfers.withLock { $0 += 1 }
                    switch behavior {
                    case .answers, .dead: break
                    case .waits(let seconds):
                        isBusy.withLock { $0 = true }
                        Thread.sleep(forTimeInterval: seconds)
                        isBusy.withLock { $0 = false }
                        last = .now
                    case .swallows: continue
                    }
                    payload = Self.carryOut(body, missing: missing.withLock(\.self))
                } else if type == 0x13 {
                    drives.withLock { $0 += 1 }
                    if case .swallows = behavior { continue }
                    if case .waits(let seconds) = behavior {
                        isBusy.withLock { $0 = true }
                        // Meanwhile it goes on telling of its lines.
                        for _ in 0..<Int(seconds * 100) {
                            Thread.sleep(forTimeInterval: 0.01)
                            tellOfLines()
                        }
                        isBusy.withLock { $0 = false }
                        last = .now
                    }
                    drive(Int(body[10]), body[11] == 0 ? nil : body[11] == 2)
                    let (levels, edges) = inputs.withLock { let now = $0; $0.edges = $0.edges.map { _ in 0 }; return now }
                    payload = [0] + lines(levels, edges)
                } else if type == 0x11 {
                    strikes.withLock { $0.append(Array(body[10...])) }
                    if isOld { continue }  // It answers nothing that it doesn't know.
                    payload = [0]
                } else {
                    if type == 0x03 {
                        endSession(&session)
                        goodbyes.withLock { $0 += 1 }
                    } else {
                        isNew = true
                    }
                    payload = [0]
                }
                write([body[0], type | 0x80] + body[2..<10] + payload)
            }
        }
    }

    /// The result of a transfer, with the bytes that it reads.
    private static func carryOut(_ body: [UInt8], missing: Set<UInt8>) -> [UInt8] {
        var at = 11, bytes: [UInt8] = []
        for message in 0..<body[10] {
            if missing.contains(body[at]) { return [3, message, 0, 0] + bytes }
            let length = Int(body[at + 2]) | Int(body[at + 3]) << 8, isRead = body[at + 1] == 1
            at += 4 + (isRead ? 0 : length)
            if isRead { bytes += [UInt8](repeating: 0x05, count: length) }
        }
        return [0, 0xFF, 0xFF, 0xFF] + bytes
    }
}
