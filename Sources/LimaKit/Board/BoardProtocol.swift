import Foundation

/// The messages between the Mac and the USB board (docs/30, chapter 5), without their frames. The
/// firmware's side is Firmware/common/protocol.c. Numbers are little-endian.
enum BoardProtocol {
    private static let major: UInt8 = 1
    private static let headerSize = 10

    enum Request: Equatable {
        case hello
        /// Keeps the session: the board ends one it hears nothing of.
        case ping
        case goodbye
        case transfer([I2CMessage])
        case strike(Strike)
        /// What to do with a line, by its place in what the board tells of them. Nil: let go of it.
        case drive(UInt8, high: Bool?)

        fileprivate var type: UInt8 {
            switch self {
            case .hello: 0x01
            case .ping: 0x02
            case .goodbye: 0x03
            case .transfer: 0x10
            case .strike: 0x11
            case .drive: 0x13
            }
        }
    }

    /// What a fault of the Mac's did to a transfer of the guest's. The board saw none, or one that
    /// went well, so it is told, for its LED.
    struct Strike: Equatable {
        enum Kind: UInt8 {
            /// The part didn't get it.
            case notSent = 1
            /// The part answered, and the guest got something else.
            case altered = 2
        }

        let kind: Kind
        /// The part that the fault is about.
        let address: UInt8
        /// What the transfer does with that part. One of them at least.
        let writes: Bool, reads: Bool

        /// Nil when no fault did anything to the transfer.
        init?(_ messages: [I2CMessage], _ answers: [I2CAnswer]) {
            let kinds = answers.map { answer -> Kind? in
                switch answer {
                case .struck: .notSent
                case .altered: .altered
                case .ok, .refused, .skipped, .failed: nil
                }
            }
            guard let index = kinds.firstIndex(where: { $0 != nil }), let kind = kinds[index] else { return nil }
            let toThePart = messages.filter { $0.address == messages[index].address }
            self.init(kind: kind, address: messages[index].address, writes: toThePart.contains { $0.readCount == nil },
                      reads: toThePart.contains { $0.readCount != nil })
        }

        init(kind: Kind, address: UInt8, writes: Bool, reads: Bool) {
            self.kind = kind
            self.address = address
            self.writes = writes
            self.reads = reads
        }
    }

    /// What the board says about itself.
    struct Hello: Equatable {
        let minor: UInt8
        /// `boardKind`, or that of a board for the development.
        let kind: UInt8
        /// The same as the USB serial number.
        let id: String
        let features: UInt16
        let maxMessages: Int
        /// What the messages of a transfer write and read together.
        let maxBytes: Int
        let i2cHz: Int
        /// How long the board waits for a request before it ends the session.
        let sessionTimeout: Duration
    }

    /// RP2040-Zero, for parts that are wired to it.
    static let boardKind: UInt8 = 2
    static let i2cFeature: UInt16 = 1 << 0
    /// It takes `Request.strike`.
    static let strikeFeature: UInt16 = 1 << 2
    /// It takes `Request.drive`, for some of its lines.
    static let outputFeature: UInt16 = 1 << 4

    struct TransferResult: Equatable {
        enum Status: UInt8 {
            case ok = 0x00, malformed = 0x01, unsupported = 0x02
            /// No part acknowledged the address, or the part didn't acknowledge a byte written.
            case noAddress = 0x03, dataRefused = 0x04
            /// A part held the clock for too long, or a line stayed low before the transfer.
            case clockHeld = 0x05, stuck = 0x06
            case timedOut = 0x07, wrongSession = 0x09
        }

        let status: Status
        /// The message that failed.
        let message: Int?
        /// 0 for the address, then 1 for the first byte of data.
        let byte: Int?
        /// What each message before the failed one returned; empty for a write.
        let answers: [[UInt8]]
    }

    static let maxMessages = 16
    /// What the messages of a transfer write and read together.
    static let maxBytes = 512

    /// Whether this version of the protocol can say it.
    static func fits(_ messages: [I2CMessage]) -> Bool {
        (1...maxMessages).contains(messages.count) && messages.allSatisfy { $0.address < 0x80 && (0...maxBytes).contains($0.count) }
            && messages.reduce(0) { $0 + $1.count } <= maxBytes
    }

    /// Only for messages that fit.
    static func body(_ request: Request, session: UInt32, sequence: UInt32) -> [UInt8] {
        let header = [major, request.type] + bytes(session) + bytes(sequence)
        if case .strike(let strike) = request {
            return header + [strike.kind.rawValue, strike.address, (strike.writes ? 1 : 0) | (strike.reads ? 2 : 0)]
        }
        if case .drive(let line, let high) = request { return header + [line, high.map { $0 ? 2 : 1 } ?? 0] }
        guard case .transfer(let messages) = request else { return header }
        return messages.reduce(header + [UInt8(messages.count)]) { body, message in
            switch message.direction {
            case .write(let data): body + [message.address, 0] + bytes(UInt16(data.count)) + data
            case .read(let count): body + [message.address, 1] + bytes(UInt16(count))
            }
        }
    }

    /// The payload of the reply to `request`, or nil when `body` is something else: a late reply
    /// to one that was given up on, for instance.
    static func reply(_ body: [UInt8], to request: Request, session: UInt32, sequence: UInt32) -> [UInt8]? {
        let header = [major, request.type | 0x80] + bytes(session) + bytes(sequence)
        return body.starts(with: header) ? Array(body.dropFirst(headerSize)) : nil
    }

    /// The lines, in the order of `BoardDefinition.Pin`, or nil when `body` is something else. The board
    /// says this without being asked, after HELLO and PING and when a line has changed, and after
    /// the status in the reply to `Request.drive`.
    static func inputs(_ body: [UInt8], session: UInt32) -> [BoardInput]? {
        let start: Int
        if body.starts(with: [major, 0xA0] + bytes(session) + bytes(UInt32(0))) {
            start = headerSize
        } else if body.starts(with: [major, 0x93] + bytes(session)) {
            start = headerSize + 1
        } else {
            return nil
        }
        guard body.count > start, body.count == start + 1 + 3 * Int(body[start]) else { return nil }
        return stride(from: start + 1, to: body.count, by: 3).map { BoardInput(isHigh: body[$0] != 0, edges: number(body[$0 + 1 ..< $0 + 3])) }
    }

    /// Nil when it isn't what this version of the protocol says. A later minor version may add to
    /// the end.
    static func hello(_ payload: [UInt8]) -> Hello? {
        guard payload.count >= 22, payload[0] == 0 else { return nil }
        return Hello(minor: payload[1], kind: payload[2], id: payload[3..<11].map { String(format: "%02X", $0) }.joined(),
                     features: UInt16(number(payload[11..<13])), maxMessages: Int(payload[13]),
                     maxBytes: number(payload[14..<16]), i2cHz: number(payload[16..<20]),
                     sessionTimeout: .milliseconds(number(payload[20..<22])))
    }

    /// Nil when it doesn't fit `messages`.
    static func result(_ payload: [UInt8], of messages: [I2CMessage]) -> TransferResult? {
        guard payload.count >= 4, let status = TransferResult.Status(rawValue: payload[0]) else { return nil }
        let failed = payload[1] == 0xFF ? nil : Int(payload[1])
        let byte = number(payload[2..<4])
        guard failed ?? 0 < messages.count, status != .ok || (failed == nil && byte == 0xFFFF) else { return nil }
        var rest = payload.dropFirst(4)
        let answers = messages.prefix(status == .ok ? messages.count : failed ?? 0).map { message in
            guard case .read(let count) = message.direction else { return [UInt8]() }
            defer { rest = rest.dropFirst(count) }
            return Array(rest.prefix(count))
        }
        guard rest.isEmpty, answers.reduce(4, { $0 + $1.count }) == payload.count,
              zip(messages, answers).allSatisfy({ $0.readCount ?? 0 == $1.count }) else { return nil }
        return TransferResult(status: status, message: failed, byte: byte == 0xFFFF ? nil : byte, answers: answers)
    }

    private static func bytes(_ value: some FixedWidthInteger) -> [UInt8] { withUnsafeBytes(of: value.littleEndian, Array.init) }
    private static func number(_ bytes: ArraySlice<UInt8>) -> Int { bytes.reversed().reduce(0) { $0 << 8 | Int($1) } }
}

/// A line of the USB board, and what it is or was.
public struct BoardInput: Equatable, Sendable {
    public let isHigh: Bool
    /// How often it changed since the board spoke of it before.
    let edges: Int

    /// What the guest should see one after the other, when it saw `previous` last: at least that
    /// there was a pulse. Linux remembers no more than one edge of a line either.
    public func values(after previous: Bool) -> [Bool] {
        if isHigh != previous { return edges > 1 ? [isHigh, previous, isHigh] : [isHigh] }
        return edges > 1 ? [!previous, previous] : []
    }
}

private extension I2CMessage {
    /// Bytes written or read.
    var count: Int {
        switch direction {
        case .write(let data): data.count
        case .read(let count): count
        }
    }

    /// Nil for a write.
    var readCount: Int? {
        if case .read(let count) = direction { count } else { nil }
    }
}
