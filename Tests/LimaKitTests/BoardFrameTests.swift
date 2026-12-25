import Foundation
import Testing
@testable import LimaKit

/// The Mac's side of the USB board's protocol, with the vectors the firmware is tested with too.
struct BoardFrameTests {
    private struct Vector {
        let body: [UInt8], wire: [UInt8]
    }

    private static let vectors: [String: Vector] = {
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Firmware/test/vectors.txt")
        let lines = (try? String(contentsOf: file, encoding: .utf8))?.split(separator: "\n").filter { !$0.hasPrefix("#") } ?? []
        return Dictionary(uniqueKeysWithValues: lines.map { line in
            let fields = line.split(separator: " ").map(String.init)
            return (fields[0], Vector(body: bytes(fields[1]), wire: bytes(fields[2])))
        })
    }()

    private static func bytes(_ hex: String) -> [UInt8] {
        stride(from: 0, to: hex.count, by: 2).map { UInt8(hex.dropFirst($0).prefix(2), radix: 16)! }
    }

    private static let session: UInt32 = 0x0403_0201
    private static let readID = [I2CMessage(address: 0x6B, .write([0])), I2CMessage(address: 0x6B, .read(1))]
    private static let unsent = BoardProtocol.Strike(kind: .notSent, address: 0x6B, writes: true, reads: false)

    private func payload(_ name: String, to request: BoardProtocol.Request, sequence: UInt32) throws -> [UInt8] {
        let body = try #require(Self.vectors[name]).body
        return try #require(BoardProtocol.reply(body, to: request, session: Self.session, sequence: sequence))
    }

    @Test func framesAreTheFirmwares() {
        #expect(Self.vectors.count == 19)
        for (name, vector) in Self.vectors {
            #expect(BoardFrame.encode(vector.body) == vector.wire, "\(name)")
            var whole = BoardFrame.Decoder(), pieces = BoardFrame.Decoder()
            #expect(whole.receive([0] + vector.wire + vector.wire) == [vector.body, vector.body], "\(name)")
            #expect(vector.wire.flatMap { pieces.receive([$0]) } == [vector.body], "\(name)")
        }
    }

    @Test func theBoardTellsOfItsLines() throws {
        func inputs(_ body: [UInt8]) -> [BoardInput]? { BoardProtocol.inputs(body, session: Self.session) }
        let first = try #require(Self.vectors["inputs-first"]).body, changed = try #require(Self.vectors["inputs-changed"]).body
        #expect(inputs(first) == [BoardInput(isHigh: false, edges: 0), BoardInput(isHigh: true, edges: 0)])
        #expect(inputs(changed) == [BoardInput(isHigh: true, edges: 1), BoardInput(isHigh: true, edges: 65535)])
        #expect(BoardProtocol.inputs(first, session: Self.session + 1) == nil)
        #expect(inputs(first.dropLast()) == nil)
        #expect(inputs(first + [0]) == nil)
        #expect(inputs(Array(first.prefix(10))) == nil)
        for name in Self.vectors.keys where !name.hasPrefix("inputs") && name != "drive-reply" { #expect(inputs(Self.vectors[name]!.body) == nil) }
    }

    /// The reply to a request about a line has all of them, too.
    @Test func theBoardIsToldOfOutputs() throws {
        let high = BoardProtocol.Request.drive(2, high: true)
        #expect(BoardProtocol.body(high, session: Self.session, sequence: 20) == Self.vectors["drive"]?.body)
        #expect(BoardProtocol.body(.drive(0, high: false), session: Self.session, sequence: 20).suffix(2) == [0, 1])
        #expect(BoardProtocol.body(.drive(0, high: nil), session: Self.session, sequence: 20).suffix(2) == [0, 0])
        let reply = try #require(Self.vectors["drive-reply"]).body
        #expect(try payload("drive-reply", to: high, sequence: 20).first == 0)
        let low = BoardInput(isHigh: false, edges: 0), rose = BoardInput(isHigh: true, edges: 1)
        #expect(BoardProtocol.inputs(reply, session: Self.session) == [low, low, rose, rose])
        #expect(BoardProtocol.inputs(reply, session: Self.session + 1) == nil)
        // One that was refused for its session has no lines.
        #expect(BoardProtocol.inputs(Array(reply.prefix(11)), session: Self.session) == nil)
    }

    @Test func aDamagedFrameIsDropped() throws {
        let vector = try #require(Self.vectors["hello-reply"])
        for index in vector.wire.indices.dropLast() {
            var changed = vector.wire, short = vector.wire, cut = vector.wire
            changed[index] ^= 0x10
            short.remove(at: index)
            cut[index] = 0
            for damaged in [changed, short, cut] {
                var decoder = BoardFrame.Decoder()
                #expect(decoder.receive(damaged + [0] + vector.wire) == [vector.body])
            }
        }
        var decoder = BoardFrame.Decoder()
        #expect(decoder.receive([UInt8](repeating: 0x55, count: 5000) + [0, 0] + vector.wire) == [vector.body])
    }

    @Test(arguments: [0, 1] as [UInt8]) func everyLengthComesBack(fill: UInt8) {
        var decoder = BoardFrame.Decoder()
        for count in 1...BoardFrame.maxBody {
            let body = [UInt8](repeating: fill, count: count)
            #expect(decoder.receive(BoardFrame.encode(body)) == [body])
        }
    }

    @Test func requestsAreTheFirmwares() throws {
        #expect(BoardProtocol.body(.hello, session: Self.session, sequence: 1) == Self.vectors["hello"]?.body)
        #expect(BoardProtocol.body(.transfer(Self.readID), session: Self.session, sequence: 2) == Self.vectors["read-id"]?.body)
        #expect(BoardProtocol.body(.ping, session: Self.session, sequence: 6) == Self.vectors["ping"]?.body)
        #expect(BoardProtocol.body(.goodbye, session: Self.session, sequence: 7) == Self.vectors["goodbye"]?.body)
        #expect(BoardProtocol.body(.strike(Self.unsent), session: Self.session, sequence: 18) == Self.vectors["strike"]?.body)
        let longest = [I2CMessage](repeating: I2CMessage(address: 0x48, .write([])), count: 15)
            + [I2CMessage(address: 0x48, .write((0..<512).map { UInt8($0 % 255 + 1) }))]
        #expect(BoardProtocol.body(.transfer(longest), session: Self.session, sequence: 5) == Self.vectors["longest"]?.body)
    }

    @Test func onlyWhatFitsIsSent() {
        func read(_ count: Int, times: Int = 1) -> [I2CMessage] { Array(repeating: I2CMessage(address: 0x48, .read(count)), count: times) }
        for messages in [read(512), read(0, times: 16), read(32, times: 16), read(500) + [I2CMessage(address: 0x48, .write([UInt8](repeating: 1, count: 12)))]] {
            #expect(BoardProtocol.fits(messages))
        }
        for messages in [[], read(0, times: 17), read(513), read(-1), read(257, times: 2), [I2CMessage(address: 0x80, .read(1))]] {
            #expect(!BoardProtocol.fits(messages))
        }
    }

    @Test func repliesAreTheFirmwares() throws {
        let hello = try payload("hello-reply", to: .hello, sequence: 1)
        #expect(BoardProtocol.hello(hello)
            == .init(minor: 3, kind: BoardProtocol.boardKind, id: "1112131415161718", features: 5, maxMessages: 16, maxBytes: 512, i2cHz: 100_000,
                     sessionTimeout: .seconds(1)))
        // The last byte is new in minor version 1, and a later one may add more.
        #expect(BoardProtocol.hello(hello + [0xFF]) == BoardProtocol.hello(hello))
        #expect(BoardProtocol.hello(hello.dropLast()) == BoardProtocol.hello(hello))
        #expect(BoardProtocol.hello(hello.dropLast(2)) == nil)
        #expect(try payload("strike-reply", to: .strike(Self.unsent), sequence: 18) == [0])
        #expect(try payload("ping-reply", to: .ping, sequence: 6) == [0])
        #expect(try payload("goodbye-reply", to: .goodbye, sequence: 7) == [0])
        #expect(try payload("refused-reply", to: .ping, sequence: 8) == [9])
        let request = BoardProtocol.Request.transfer(Self.readID)
        #expect(BoardProtocol.result(try payload("read-id-reply", to: request, sequence: 2), of: Self.readID)
            == .init(status: .ok, message: nil, byte: nil, answers: [[], [5]]))
        #expect(BoardProtocol.result(try payload("unsupported-reply", to: request, sequence: 3), of: Self.readID)
            == .init(status: .unsupported, message: nil, byte: nil, answers: []))
        #expect(BoardProtocol.result(try payload("no-address-reply", to: request, sequence: 4), of: Self.readID)
            == .init(status: .noAddress, message: 1, byte: 0, answers: [[]]))
    }

    /// What the board is told of a transfer that a fault changed: the part it is about, and what
    /// the transfer does with that part.
    @Test func tellsWhatAFaultDid() {
        let other = I2CMessage(address: 0x10, .write([0]))
        func strike(_ messages: [I2CMessage], _ answers: [I2CAnswer]) -> BoardProtocol.Strike? { .init(messages, answers) }
        for answers in [[.ok([]), .ok([5])], [.ok([]), .refused(byte: 0)], [.failed(.unknown), .skipped], []] as [[I2CAnswer]] {
            #expect(strike(Self.readID, answers) == nil)
        }
        #expect(strike(Self.readID, [.struck, .skipped]) == .init(kind: .notSent, address: 0x6B, writes: true, reads: true))
        #expect(strike([other, Self.readID[1]], [.ok([]), .struck]) == .init(kind: .notSent, address: 0x6B, writes: false, reads: true))
        #expect(strike([other, Self.readID[0], other], [.ok([]), .struck, .skipped]) == Self.unsent)
        #expect(strike(Self.readID, [.ok([]), .altered([1], original: [5])]) == .init(kind: .altered, address: 0x6B, writes: true, reads: true))
        let bodies = [(Self.unsent, [1, 0x6B, 1]), (.init(kind: .altered, address: 0x48, writes: false, reads: true), [2, 0x48, 2]),
                      (.init(kind: .altered, address: 0x7F, writes: true, reads: true), [2, 0x7F, 3])] as [(BoardProtocol.Strike, [UInt8])]
        for (strike, payload) in bodies {
            #expect(BoardProtocol.body(.strike(strike), session: Self.session, sequence: 9).dropFirst(10) == payload[...])
        }
    }

    @Test func otherRepliesAreNotTaken() throws {
        let body = try #require(Self.vectors["read-id-reply"]).body
        let request = BoardProtocol.Request.transfer(Self.readID)
        #expect(BoardProtocol.reply(body, to: request, session: Self.session, sequence: 3) == nil)
        #expect(BoardProtocol.reply(body, to: request, session: Self.session + 1, sequence: 2) == nil)
        #expect(BoardProtocol.reply(body, to: .hello, session: Self.session, sequence: 2) == nil)
        for payload in [[], [0, 0xFF, 0xFF], [0, 0xFF, 0xFF, 0xFF], [0, 0xFF, 0xFF, 0xFF, 5, 5], [0, 0xFF, 0, 0, 5], [0, 1, 0xFF, 0xFF, 5],
                        [3, 2, 0, 0], [0x33, 0xFF, 0xFF, 0xFF]] as [[UInt8]] {
            #expect(BoardProtocol.result(payload, of: Self.readID) == nil)
        }
    }
}
