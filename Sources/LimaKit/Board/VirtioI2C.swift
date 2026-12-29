import Dispatch
import Foundation

/// One virtio-i2c request: an 8-byte header, the message's bytes, a status byte.
public struct VirtioI2CRequest: Sendable {
    public static let headerSize = 8
    /// Linux's message length has 16 bits.
    static let maxLength = 65535

    /// Nil for a request this device doesn't understand.
    let message: I2CMessage?
    /// The transfer goes on in the next request (FAIL_NEXT).
    let more: Bool
    /// With the status byte.
    let writableBytes: Int

    /// Byte counts are what is left after the header, from the device's side. `payload` reads that
    /// many bytes, and is called only once the lengths have been checked.
    public init(header: Data?, readableBytes: Int, writableBytes: Int, payload: (Int) throws -> Data) {
        self.writableBytes = writableBytes
        guard let header = header.map(Array.init), header.count == Self.headerSize else {
            message = nil
            more = false
            return
        }
        // Little-endian: the address (shifted by one) in 2 bytes, 2 of padding, the flags in 4.
        more = header[4] & 1 != 0
        let isRead = header[4] & 2 != 0
        guard header[0] & 1 == 0, header[1] == 0, header[4] & ~3 == 0, header[5...].allSatisfy({ $0 == 0 }),
              isRead ? readableBytes == 0 : writableBytes == 1,
              (1...Self.maxLength + 1).contains(writableBytes), readableBytes <= Self.maxLength else {
            message = nil
            return
        }
        let direction: I2CMessage.Direction? = isRead ? .read(writableBytes - 1) : (try? payload(readableBytes)).map { .write(Array($0)) }
        message = direction.map { I2CMessage(address: header[0] >> 1, $0) }
    }

    /// What the guest gets back; the status is the last byte. Nil when no answer fits, or when the
    /// room for it is more than Linux would ever give.
    func reply(_ result: [UInt8]?) -> Data? {
        guard (1...Self.maxLength + 1).contains(writableBytes) else { return nil }
        if let result, result.count == writableBytes - 1 { return Data(result + [0]) }
        return Data(count: writableBytes - 1) + [1]
    }
}

/// What to write to a virtio element, which then goes back to the guest. Without data nothing fits.
public struct VirtioReply<Element> {
    public let element: Element
    public let data: Data?
}

/// Puts the requests of a transfer together and answers them all at once. `Element` is the virtio
/// element of a request: it is kept until it comes back in a reply (or `reset`). One transfer at a
/// time: while its answers are awaited (`isExecuting`), the next request stays in the guest's queue.
public struct VirtioI2CTransfer<Element> {
    /// Linux sends far fewer. A guest that never ends a transfer must not fill the Mac's memory.
    static var maxRequests: Int { 1024 }
    private var requests: [(request: VirtioI2CRequest, element: Element)] = []
    /// Given up on (`giveUp`): what still comes belongs to that transfer, up to its last request.
    private var discarding = false
    /// Complete, and given to `execute`, which had no answers yet: `finish` is to come.
    public private(set) var isExecuting = false
    /// When the first request came.
    private var started: UInt64 = 0
    /// When `execute` got it.
    private var executed: UInt64 = 0
    private let record: (BoardEvent.Kind) -> Void

    public init(record: @escaping (BoardEvent.Kind) -> Void = { _ in }) { self.record = record }

    /// The end of a transfer hasn't come yet.
    public var isWaiting: Bool { !requests.isEmpty && !isExecuting }

    /// The replies to send, in this order; none while the transfer isn't complete. `execute` gets
    /// a complete transfer in which every request was understood, and when it was, and returns one answer for each,
    /// or nil to give them to `finish` later.
    public mutating func receive(_ request: VirtioI2CRequest, element: Element,
                                 execute: ([I2CMessage], _ time: UInt64) -> [I2CAnswer]?) -> [VirtioReply<Element>] {
        precondition(!isExecuting)
        if requests.isEmpty { started = DispatchTime.now().uptimeNanoseconds }
        requests.append((request, element))
        guard !request.more else {
            guard requests.count == Self.maxRequests else { return [] }
            discarding = true
            return finish([], instead: .unfinished)
        }
        defer { discarding = false }
        guard !discarding else { return finish([], instead: .unfinished) }
        let messages = requests.compactMap(\.request.message)
        guard messages.count == requests.count else { return finish([], instead: .skipped) }
        executed = DispatchTime.now().uptimeNanoseconds
        guard let answers = execute(messages, executed) else {
            isExecuting = true
            return []
        }
        return finish(answers, instead: .skipped)
    }

    /// The answers `execute` didn't have yet.
    public mutating func finish(_ answers: [I2CAnswer]) -> [VirtioReply<Element>] {
        guard isExecuting else { return [] }
        isExecuting = false
        return finish(answers, instead: .skipped)
    }

    /// Fails a transfer whose end doesn't come. Only for a guest that never sends it: if Linux is
    /// still sending, this breaks the order `finish` needs.
    public mutating func giveUp() -> [VirtioReply<Element>] {
        guard isWaiting else { return [] }
        discarding = true
        return finish([], instead: .unfinished)
    }

    /// The guest reset the device: its old elements are not valid any more.
    public mutating func reset() { self = Self(record: record) }

    /// Last request first. i2c-virtio in Linux 6.16 and later, until b707db9a2cb2, frees the whole
    /// transfer as soon as it sees one message fail: the others must be back by then, or the
    /// answer is written to memory the guest already uses for something else (docs/30 chapter 10).
    ///
    /// Without answers nothing was carried out: `instead` says why.
    private mutating func finish(_ answers: [I2CAnswer], instead: I2CRecord.Outcome) -> [VirtioReply<Element>] {
        defer { requests = [] }
        record(.i2c(I2CRecord(requests.enumerated().map { index, entry in
            (entry.request.message, answers.indices.contains(index) ? answers[index] : nil)
        }, instead: instead, duration: DispatchTime.now().uptimeNanoseconds - started, uptime: answers.isEmpty ? nil : executed)))
        return requests.enumerated().reversed().map { index, entry in
            VirtioReply(element: entry.element, data: entry.request.reply(answers.indices.contains(index) ? answers[index].bytes : nil))
        }
    }
}
