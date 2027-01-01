import Darwin
import Foundation

/// The USB board's serial port, one request at a time. Every call but `receive` blocks.
final class BoardSerialPort {
    typealias Failure = SerialPort.Failure

    private let port: SerialPort
    var descriptor: Int32 { port.descriptor }
    /// Called from within any of the calls.
    var onInputs: ([BoardInput]) -> Void = { _ in }
    private var decoder = BoardFrame.Decoder()
    /// Another each time the port is opened: the board refuses requests of an older one, and a
    /// late reply to one of those isn't taken for a new one.
    private let session = UInt32.random(in: 1 ... .max)
    private var sequence: UInt32 = 0

    init(path: String) throws { port = try SerialPort(path: path) }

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
        try port.write([0] + BoardFrame.encode(BoardProtocol.body(request, session: session, sequence: sequence)), until: deadline)
        while true {
            try port.wait(for: POLLIN, until: deadline)
            // All of them: another may follow the reply.
            let payloads = try bodies().compactMap { BoardProtocol.reply($0, to: request, session: session, sequence: sequence) }
            if let payload = payloads.first { return payload }
        }
    }

    /// Takes what the board says without being asked. Call it when there is something to read.
    func receive() throws { _ = try bodies() }

    /// What has arrived, after telling `onInputs` of its part.
    private func bodies() throws -> [[UInt8]] {
        return decoder.receive(try port.read()).filter { body in
            guard let inputs = BoardProtocol.inputs(body, session: session) else { return true }
            onInputs(inputs)  // In the order they came: a notice may follow a reply at once.
            return body[1] != 0xA0
        }
    }
}
