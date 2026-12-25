import Foundation

/// Where a guest asked for something else than in the recording.
public struct BoardMismatch: Codable, Equatable, Sendable {
    /// A message, as much of it as shows the difference.
    public struct Message: Codable, Equatable, Sendable {
        static let window = 16
        public let address: UInt8
        public let isRead: Bool
        public let length: Int
        /// The first byte that differs, of a write that is otherwise alike or has another length.
        public let differs: Int?
        /// Some of what is written, from byte `offset` on.
        public let bytes: Data
        public let offset: Int
    }

    public enum Request: Codable, Equatable, Sendable {
        /// In message number `message` (from 0) of a transfer. Nil when there is no such message.
        case i2c(message: Int, expected: Message?, got: Message?)
        case gpio(expected: GPIORequest?, got: GPIORequest)
        /// The right request, but the other end of the wire isn't as far yet: an input that
        /// changed before it in the recording can't change now.
        case tooEarly(GPIORequest)
    }

    /// The number of the expected entry (from 1); nil past the end of the recording.
    public let entry: Int?
    public let request: Request
}

/// Gives the answers of a recording to a guest that asks for the same again.
///
/// I2C transfers must come in the recorded order. GPIO requests must for each line: Linux reads a
/// line in its interrupt thread while a program is busy with the other end of the wire, so the
/// order across lines differs from run to run. Changes from outside come after the requests that
/// were before them on either end of the wire, as long after as in the recording, or right before
/// the next request if that comes earlier: their order counts more than their time.
struct BoardReplay {
    private let entries: [BoardRecording.Entry]
    /// For each bus, line, and pair of lines, the entries that belong to it, and how many are done.
    private var transfers = Queue()
    private var requests: [Queue]
    private var inputs: [Queue]
    /// For an input change: how long after what was before it on the wire.
    private var delays: [Int: UInt64] = [:]
    /// The line that stands for both ends of its wire.
    private let pair: [Int]
    /// When the latest request or change of a pair was.
    private var latest: [UInt64]
    private(set) var done = 0
    private(set) var mismatch: BoardMismatch?

    private struct Queue {
        var entries: [Int] = []
        var done = 0
        var next: Int? { done < entries.count ? entries[done] : nil }
    }

    var total: Int { entries.count }

    /// `now` is in nanoseconds, as everywhere here.
    init(_ recording: BoardRecording, now: UInt64) {
        entries = recording.entries
        pair = recording.gpio?.peers.enumerated().map { line, peer in min(line, peer ?? line) } ?? []
        requests = pair.map { _ in Queue() }
        inputs = requests
        latest = pair.map { _ in now }
        var before = pair.map { _ in UInt64(0) }
        for (index, entry) in entries.enumerated() {
            switch entry.item {
            case .i2c: transfers.entries.append(index)
            case .gpio(let request, _):
                requests[request.line].entries.append(index)
                before[pair[request.line]] = entry.time
            case .outside(let line, _):
                inputs[pair[line]].entries.append(index)
                delays[index] = entry.time - before[pair[line]]
                before[pair[line]] = entry.time
            }
        }
    }

    /// Nothing is carried out after a mismatch, and the program must not be left waiting.
    private static func refusal(_ messages: [I2CMessage]) -> [I2CAnswer] {
        messages.indices.map { $0 == 0 ? .refused(byte: nil) : .skipped }
    }

    mutating func transfer(_ messages: [I2CMessage]) -> [I2CAnswer] {
        guard mismatch == nil else { return Self.refusal(messages) }
        var expected: [I2CMessage] = []
        if let index = transfers.next, case .i2c(let recorded, let answers) = entries[index].item {
            if recorded == messages {
                transfers.done += 1
                done += 1
                return answers
            }
            expected = recorded
        }
        let index = zip(expected, messages).enumerated().first { $1.0 != $1.1 }?.offset ?? min(expected.count, messages.count)
        let (old, new) = (expected.dropFirst(index).first, messages.dropFirst(index).first)
        mismatch = .init(entry: transfers.next.map { $0 + 1 }, request: .i2c(message: index, expected: old.map { .init($0, against: new) }, got: new.map { .init($0, against: old) }))
        return Self.refusal(messages)
    }

    /// The changes from outside to make first, and then what to do with the request.
    mutating func request(_ request: GPIORequest, now: UInt64) -> (inputs: [BoardChange], verdict: GPIOVerdict) {
        guard mismatch == nil else { return ([], .refuse) }
        let next = requests[request.line].next
        guard let next, case .gpio(request, let answer) = entries[next].item else {
            var expected: GPIORequest?
            if let next, case .gpio(let recorded, _) = entries[next].item { expected = recorded }
            mismatch = .init(entry: next.map { $0 + 1 }, request: .gpio(expected: expected, got: request))
            return ([], .refuse)
        }
        let pair = pair[request.line]
        var due: [BoardChange] = []
        while let input = inputs[pair].next, input < next {
            guard isReady(input, pair) else {
                mismatch = .init(entry: next + 1, request: .tooEarly(request))
                return (due, .refuse)
            }
            due.append(take(input, pair, now: now))
        }
        requests[request.line].done += 1
        done += 1
        latest[pair] = now
        guard let answer else { return (due, .refuse) }  // As a real pin was.
        return (due, request.isRead ? .answer(answer) : .simulate)
    }

    /// When the next change from outside is due, as far as that is known.
    var nextInput: UInt64? { inputs.indices.compactMap(due).min() }

    /// The changes that are due by now.
    mutating func takeInputs(now: UInt64) -> [BoardChange] {
        var taken: [BoardChange] = []
        for pair in inputs.indices {
            while let time = due(pair), time <= now, let input = inputs[pair].next { taken.append(take(input, pair, now: now)) }
        }
        return taken
    }

    private func due(_ pair: Int) -> UInt64? {
        guard mismatch == nil, let input = inputs[pair].next, isReady(input, pair) else { return nil }
        return latest[pair] + (delays[input] ?? 0)
    }

    /// Both ends of the wire have come to it.
    private func isReady(_ input: Int, _ pair: Int) -> Bool {
        requests.indices.allSatisfy { self.pair[$0] != pair || requests[$0].next.map { $0 > input } != false }
    }

    private mutating func take(_ input: Int, _ pair: Int, now: UInt64) -> BoardChange {
        guard case .outside(let line, let high) = entries[input].item else { preconditionFailure("not an input") }
        inputs[pair].done += 1
        done += 1
        latest[pair] = now
        return .outside(line: line, high: high)
    }
}

extension BoardMismatch.Message {
    fileprivate init(_ message: I2CMessage, against other: I2CMessage?) {
        address = message.address
        guard case .write(let written) = message.direction else {
            guard case .read(let count) = message.direction else { preconditionFailure() }
            (isRead, length, differs, bytes, offset) = (true, count, nil, Data(), 0)
            return
        }
        (isRead, length) = (false, written.count)
        if let other, other.address == message.address, case .write(let others) = other.direction {
            differs = zip(written, others).enumerated().first { $1.0 != $1.1 }?.offset ?? min(written.count, others.count)
        } else {
            differs = nil
        }
        offset = max(0, (differs ?? 0) - 4)
        bytes = Data(written.dropFirst(offset).prefix(Self.window))
    }
}
