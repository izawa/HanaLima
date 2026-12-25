import Darwin
import Foundation

/// The USB board's serial port, one request at a time. Every call but `receive` blocks.
final class BoardSerialPort {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    let descriptor: Int32
    /// Called from within any of the calls.
    var onInputs: ([BoardInput]) -> Void = { _ in }
    private var decoder = BoardFrame.Decoder()
    /// Another each time the port is opened: the board refuses requests of an older one, and a
    /// late reply to one of those isn't taken for a new one.
    private let session = UInt32.random(in: 1 ... .max)
    private var sequence: UInt32 = 0

    /// `/dev/cu.usbmodem…`
    init(path: String) throws {
        descriptor = open(path, O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC)
        // `deinit` runs, and closes it, also when this throws.
        guard descriptor >= 0 else { throw Self.failure("can't open \(path)") }
        var settings = termios()
        guard ioctl(descriptor, TIOCEXCL) == 0, tcgetattr(descriptor, &settings) == 0 else { throw Self.failure("can't use \(path)") }
        cfmakeraw(&settings)
        settings.c_cflag |= tcflag_t(CLOCAL | CREAD)
        // Never 1200: that restarts the board for a new firmware.
        cfsetspeed(&settings, speed_t(B115200))
        guard tcsetattr(descriptor, TCSANOW, &settings) == 0, tcflush(descriptor, TCIOFLUSH) == 0 else { throw Self.failure("can't set up \(path)") }
    }

    deinit {
        if descriptor >= 0 { close(descriptor) }
    }

    /// First, before any transfer.
    func hello(timeout: Duration = .seconds(1)) throws -> BoardProtocol.Hello {
        guard let hello = BoardProtocol.hello(try exchange(.hello, timeout: timeout)) else { throw Failure(description: "the board's answer makes no sense") }
        return hello
    }

    /// Often enough when there is nothing to transfer: see `Hello.sessionTimeout`.
    func ping() throws -> Bool { try isTaken(.ping) }

    /// Last: the board needn't take the Mac for gone.
    func goodbye() throws { _ = try isTaken(.goodbye) }

    /// Only for a board with `BoardProtocol.strikeFeature`.
    @discardableResult
    func strike(_ strike: BoardProtocol.Strike) throws -> Bool { try isTaken(.strike(strike)) }

    /// What the board did about `Request.drive`. Nil when it has ended the session, which let go
    /// of all lines. `onInputs` has been told of what this did to them.
    func drive(_ line: UInt8, high: Bool?) throws -> Bool? {
        guard let status = try exchange(.drive(line, high: high), timeout: .seconds(1)).first else { throw Failure(description: "the board's answer makes no sense") }
        return status == BoardProtocol.TransferResult.Status.wrongSession.rawValue ? nil : status == 0
    }

    /// Whether the board took a request that it only acknowledges. It doesn't when it has ended
    /// the session: `hello` begins the next one. A port that doesn't answer is an error.
    private func isTaken(_ request: BoardProtocol.Request) throws -> Bool { try exchange(request, timeout: .seconds(1)) == [0] }

    func transfer(_ messages: [I2CMessage], timeout: Duration = .seconds(1)) throws -> BoardProtocol.TransferResult {
        guard BoardProtocol.fits(messages) else { throw Failure(description: "the transfer is too long for the board") }
        guard let result = BoardProtocol.result(try exchange(.transfer(messages), timeout: timeout), of: messages) else {
            throw Failure(description: "the board's answer makes no sense")
        }
        return result
    }

    /// The payload of the reply. A request without one isn't sent again: the board may have
    /// carried it out.
    private func exchange(_ request: BoardProtocol.Request, timeout: Duration) throws -> [UInt8] {
        let deadline = ContinuousClock.now + timeout
        sequence += 1
        // The zero ends whatever the board got before.
        try write([0] + BoardFrame.encode(BoardProtocol.body(request, session: session, sequence: sequence)), until: deadline)
        while true {
            try wait(for: POLLIN, until: deadline)
            // All of them: another may follow the reply.
            let payloads = try bodies().compactMap { BoardProtocol.reply($0, to: request, session: session, sequence: sequence) }
            if let payload = payloads.first { return payload }
        }
    }

    /// Takes what the board says without being asked. Call it when there is something to read.
    func receive() throws { _ = try bodies() }

    /// What has arrived, after telling `onInputs` of its part.
    private func bodies() throws -> [[UInt8]] {
        var buffer = [UInt8](repeating: 0, count: 1024)
        let count = read(descriptor, &buffer, buffer.count)
        if count < 0, errno == EAGAIN || errno == EINTR { return [] }
        guard count > 0 else { throw count == 0 ? Failure(description: "the board is gone") : Self.failure("can't read from the board") }
        return decoder.receive(buffer.prefix(count)).filter { body in
            guard let inputs = BoardProtocol.inputs(body, session: session) else { return true }
            onInputs(inputs)  // In the order they came: a notice may follow a reply at once.
            return body[1] != 0xA0
        }
    }

    private func write(_ bytes: [UInt8], until deadline: ContinuousClock.Instant) throws {
        var rest = bytes[...]
        while !rest.isEmpty {
            try wait(for: POLLOUT, until: deadline)
            let count = rest.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
            if count < 0, errno == EAGAIN || errno == EINTR { continue }
            guard count >= 0 else { throw Self.failure("can't write to the board") }
            rest = rest.dropFirst(count)
        }
    }

    private func wait(for event: Int32, until deadline: ContinuousClock.Instant) throws {
        while true {
            let left = (deadline - .now) / .milliseconds(1)
            guard left > 0 else { throw Failure(description: "the board doesn't answer") }
            var entry = pollfd(fd: descriptor, events: Int16(event), revents: 0)
            let ready = poll(&entry, 1, Int32(left.rounded(.up)))
            if ready > 0, .now < deadline {
                guard entry.revents & Int16(event) != 0 else { throw Failure(description: "the board is gone") }
                return
            }
            guard ready >= 0 || errno == EINTR else { throw Self.failure("can't wait for the board") }
        }
    }

    private static func failure(_ what: String) -> Failure { Failure(description: "\(what): \(String(cString: strerror(errno)))") }
}
