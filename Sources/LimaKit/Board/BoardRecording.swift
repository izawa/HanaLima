import Foundation

/// What a guest asked of its board and was answered, complete, so that it can be replayed without
/// the parts (docs/30, chapter 6). The live view (`BoardTrace`) leaves things out; this doesn't.
public struct BoardRecording: Equatable, Sendable {
    public enum Item: Equatable, Sendable {
        case i2c([I2CMessage], [I2CAnswer])
        /// `answer` is nil for a request that was refused.
        case gpio(GPIORequest, answer: UInt8?)
        /// Something outside changed what comes to a line.
        case outside(line: Int, high: Bool)

        /// About its size in memory; the file isn't more than three times as large.
        var payload: Int {
            guard case .i2c(let messages, let answers) = self else { return 64 }
            return zip(messages, answers).reduce(0) { sum, part in
                if case .write(let bytes) = part.0.direction { sum + 64 + bytes.count } else { sum + 64 + (part.1.bytes?.count ?? 0) }
            }
        }
    }

    public struct Entry: Equatable, Sendable {
        /// Nanoseconds since the recording began.
        public let time: UInt64
        public let item: Item
    }

    public enum Unusable: Error, Equatable, Sendable {
        case missing, notARecording
        case version(Int)
        /// It has no end, or doesn't hold together.
        case damaged
    }

    /// Where a recording ends itself; replay needs all of it in memory.
    static let maxEntries = 100_000, maxPayload = 16 << 20
    static let maxFileSize = 64 << 20

    /// The devices it needs: whether there is a bus, and the lines and wires.
    public let hasBus: Bool
    public let gpio: BoardDefinition.GPIO?
    /// What came to each line from outside when it began.
    public let outside: [Bool]
    public internal(set) var entries: [Entry] = []

    init(hasBus: Bool, gpio: BoardDefinition.GPIO?, outside: [Bool]) {
        self.hasBus = hasBus
        self.gpio = gpio
        self.outside = outside
    }

    /// The parts don't matter, nor does the order in which the wires are written. Which lines
    /// are pins does, and which of them can be outputs, but not where the pins are.
    func fits(hasBus: Bool, gpio: BoardDefinition.GPIO?) -> Bool {
        self.hasBus == hasBus && self.gpio?.lines == gpio?.lines && self.gpio?.peers == gpio?.peers
            && self.gpio?.pins?.mapValues(\.canBeOutput) == gpio?.pins?.mapValues(\.canBeOutput)
    }

    // MARK: - The file

    /// One for each VM, readable only by the person: it holds all the guest read and wrote.
    public static func url(instanceDir: URL) -> URL { instanceDir.appending(path: "hanalima-board-recording.jsonl") }

    public static func load(_ url: URL) throws -> BoardRecording {
        guard let data = try CheckedFile.read(url, limit: maxFileSize) else { throw Unusable.missing }
        return try BoardRecording(data)
    }

    public func save(to url: URL) throws { try CheckedFile.write(encoded(), to: url, replacing: true) }

    /// Also what a crash left of one that was being written.
    static func remove(instanceDir: URL) throws {
        let name = url(instanceDir: instanceDir).lastPathComponent
        for file in try FileManager.default.contentsOfDirectory(atPath: instanceDir.path)
        where file == name || (file.hasPrefix(name + ".") && file.hasSuffix(".tmp")) {
            guard unlink(instanceDir.appending(path: file).path) == 0 || errno == ENOENT else { throw CheckedFile.systemError() }
        }
    }

    private static let format = "hanalima-board-recording"

    private struct Header: Codable {
        let format: String, version: Int
        let i2c: Bool
        let gpio: BoardDefinition.GPIO?
        let outside: [Bool]
    }

    /// One of the three kinds of entry, or the end.
    fileprivate struct Line: Codable {
        struct Message: Codable {
            enum Result: String, Codable { case ok, refused, skipped }
            let address: UInt8
            var write: Data?, read: Int?
            let result: Result
            /// What was read.
            var data: Data?
            var refusedByte: Int?
            /// Instead of `refusedByte`: what went wrong with a real part.
            var failure: I2CAnswer.Failure?
        }
        struct Request: Codable { let type: UInt16, line: Int, value: UInt32, answer: UInt8? }
        struct Outside: Codable { let line: Int, high: Bool }

        var ns: UInt64?
        var i2c: [Message]?
        var gpio: Request?
        var outside: Outside?
        /// How many entries there are.
        var end: Int?
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(Header(format: Self.format, version: 1, i2c: hasBus, gpio: gpio, outside: outside))
        for entry in entries {
            data.append(0x0A)
            data.append(try encoder.encode(Line(entry: entry)))
        }
        data.append(0x0A)
        data.append(try encoder.encode(Line(end: entries.count)))
        data.append(0x0A)
        return data
    }

    init(_ data: Data) throws {
        var lines = data.split(separator: 0x0A, maxSplits: Self.maxEntries + 3, omittingEmptySubsequences: false)
        guard let first = lines.first else { throw Unusable.notARecording }
        struct Kind: Decodable { let format: String, version: Int }
        guard let kind = try? JSONDecoder().decode(Kind.self, from: first), kind.format == Self.format else { throw Unusable.notARecording }
        guard kind.version == 1 else { throw Unusable.version(kind.version) }
        do {
            let header = try JSONDecoder().decode(Header.self, from: first)
            try header.gpio?.validate()
            self.init(hasBus: header.i2c, gpio: header.gpio, outside: header.outside)
            // The last line ends with a newline, too.
            guard hasBus || gpio != nil, outside.count == gpio?.lines.count ?? 0, lines.count >= 3, lines.removeLast().isEmpty,
                  try JSONDecoder().decode(Line.self, from: lines.removeLast()).end == lines.count - 1,
                  lines.count - 1 <= Self.maxEntries else { throw Unusable.damaged }
            entries.reserveCapacity(lines.count - 1)
            var payload = 0
            for line in lines.dropFirst() {
                let entry = try autoreleasepool { try JSONDecoder().decode(Line.self, from: line).entry }
                guard let entry, entry.time >= entries.last?.time ?? 0, entry.time < 1 << 62, isPossible(entry.item) else { throw Unusable.damaged }
                payload += entry.item.payload
                guard payload <= Self.maxPayload else { throw Unusable.damaged }
                entries.append(entry)
            }
        } catch {
            throw Unusable.damaged
        }
    }

    private func isPossible(_ item: Item) -> Bool {
        switch item {
        case .i2c(let messages, let answers):
            guard hasBus, !messages.isEmpty, messages.count == answers.count else { return false }
            var failed = false
            return zip(messages, answers).allSatisfy { message, answer in
                defer { if answer.bytes == nil { failed = true } }
                // Several can fail when it isn't known how far the transfer got.
                guard failed ? answer.bytes == nil : answer != .skipped else { return false }
                switch message.direction {
                case .write(let bytes): return bytes.count <= VirtioI2CRequest.maxLength && answer.bytes?.isEmpty != false
                case .read(let count): return (0...VirtioI2CRequest.maxLength).contains(count) && answer.bytes.map { $0.count == count } != false
                }
            }
        case .gpio(let request, let answer): return request.isValid && outside.indices.contains(request.line) && (!request.isRead || answer != nil)
        case .outside(let line, _): return outside.indices.contains(line)
        }
    }
}

extension BoardRecording.Line {
    fileprivate init(entry: BoardRecording.Entry) {
        self.init(ns: entry.time, end: nil)
        switch entry.item {
        case .i2c(let messages, let answers): i2c = zip(messages, answers).map(Message.init)
        case .gpio(let request, let answer): gpio = Request(type: request.type, line: request.line, value: request.value, answer: answer)
        case .outside(let line, let high): outside = Outside(line: line, high: high)
        }
    }

    /// Nil unless it is exactly one.
    fileprivate var entry: BoardRecording.Entry? {
        guard let ns, end == nil else { return nil }
        switch (i2c, gpio, outside) {
        case (let i2c?, nil, nil):
            let parts = i2c.compactMap(\.part)
            guard parts.count == i2c.count else { return nil }
            return .init(time: ns, item: .i2c(parts.map(\.0), parts.map(\.1)))
        case (nil, let gpio?, nil):
            return .init(time: ns, item: .gpio(.init(type: gpio.type, line: gpio.line, value: gpio.value), answer: gpio.answer))
        case (nil, nil, let outside?): return .init(time: ns, item: .outside(line: outside.line, high: outside.high))
        default: return nil
        }
    }
}

extension BoardRecording.Line.Message {
    fileprivate init(_ message: I2CMessage, _ answer: I2CAnswer) {
        address = message.address
        switch answer {
        case .ok, .altered: result = .ok
        case .refused(let byte): (result, refusedByte) = (.refused, byte)
        case .struck: (result, refusedByte) = (.refused, 0)
        case .failed(let reason): (result, failure) = (.refused, reason)
        case .skipped: result = .skipped
        }
        switch message.direction {
        case .write(let bytes): write = Data(bytes)
        case .read(let count): (read, data) = (count, answer.bytes.map { Data($0) })
        }
    }

    fileprivate var part: (I2CMessage, I2CAnswer)? {
        let direction: I2CMessage.Direction
        switch (write, read) {
        case (let write?, nil): direction = .write(Array(write))
        case (nil, let read?): direction = .read(read)
        default: return nil
        }
        guard address < 0x80 else { return nil }
        let answer: I2CAnswer = switch result {
        case .ok: .ok(data.map(Array.init) ?? [])
        case .refused: failure.map(I2CAnswer.failed) ?? .refused(byte: refusedByte)
        case .skipped: .skipped
        }
        return (I2CMessage(address: address, direction), answer)
    }
}
