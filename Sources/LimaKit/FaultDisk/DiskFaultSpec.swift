import Foundation

/// One fault to arm. The wire format keeps the trigger beside the kind and duration.
public struct DiskFaultSpec: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case ioError, hold, powerCut, delay
    }

    public enum Trigger: Equatable, Sendable {
        case immediate
        case afterWrites(Int)
        case afterFlushes(Int)

        var count: Int {
            switch self {
            case .immediate: 0
            case .afterWrites(let n), .afterFlushes(let n): n
            }
        }
    }

    /// For `powerCut` only (docs/27 chapter 13): from arming until the cut, flushes succeed without
    /// writing back. At the cut, keep the 4 KiB blocks the seed picks and drop the rest, or with
    /// `discardBlocks` (docs/28) drop the blocks named and keep the rest.
    public struct LieOnFlush: Codable, Equatable, Sendable {
        /// Blocks picked by where they are in a file, so the pick stays when the file moves on the
        /// disk (docs/28 chapter 10). The caller finds them in the guest.
        public struct FileBlocks: Codable, Equatable, Sendable {
            /// Stands for the file in the pick; not a path.
            public let name: String
            /// The file's 4 KiB block that `blocks` begins at.
            public let first: Int64
            /// On the disk, in the file's order.
            public let blocks: [Int64]

            public init(name: String, first: Int64, blocks: [Int64]) {
                self.name = name
                self.first = first
                self.blocks = blocks
            }

            private enum CodingKeys: CodingKey { case name, first, blocks }

            public init(from decoder: Decoder) throws {
                try requireKeys(try decoder.container(keyedBy: AnyKey.self), ["name", "first", "blocks"])
                let c = try decoder.container(keyedBy: CodingKeys.self)
                name = try c.decode(String.self, forKey: .name)
                first = try c.decode(Int64.self, forKey: .first)
                blocks = try c.decode([Int64].self, forKey: .blocks)
            }
        }

        public let keepPercent: Int
        public let seed: UInt32?
        /// On the wire always with `keepOthers: true`, so the text says what happens to the rest.
        public let discardBlocks: [Int64]?
        /// With `keepPercent` and `seed`, which still pick among the other blocks.
        public let fileBlocks: FileBlocks?

        public static let keepRange = 0...99
        /// For `discardBlocks` and `fileBlocks`.
        public static let maxNamedBlocks = 1024

        public init(keepPercent: Int = 0, seed: UInt32? = nil, fileBlocks: FileBlocks? = nil) {
            self.keepPercent = keepPercent
            self.seed = seed
            self.fileBlocks = fileBlocks
            discardBlocks = nil
        }

        public init(discardBlocks: [Int64]) {
            keepPercent = 0
            seed = nil
            self.discardBlocks = discardBlocks
            fileBlocks = nil
        }

        /// The blocks named one by one, in either form.
        var namedBlocks: [Int64]? { discardBlocks ?? fileBlocks?.blocks }

        private enum CodingKeys: CodingKey { case keepPercent, seed, discardBlocks, keepOthers, fileBlocks }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            try requireKeys(try decoder.container(keyedBy: AnyKey.self), ["keepPercent", "seed", "discardBlocks", "keepOthers", "fileBlocks"])
            for key in [CodingKeys.keepPercent, .seed, .discardBlocks, .keepOthers, .fileBlocks] where c.contains(key) {
                guard try !c.decodeNil(forKey: key) else {
                    throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "null is not allowed")
                }
            }
            discardBlocks = try c.decodeIfPresent([Int64].self, forKey: .discardBlocks)
            guard try c.decodeIfPresent(Bool.self, forKey: .keepOthers) == (discardBlocks == nil ? nil : true) else {
                throw DecodingError.dataCorruptedError(forKey: .keepOthers, in: c,
                                                       debugDescription: discardBlocks == nil ? "keepOthers is for discardBlocks only" : "discardBlocks needs keepOthers: true")
            }
            guard discardBlocks == nil || !(c.contains(.keepPercent) || c.contains(.seed) || c.contains(.fileBlocks)) else {
                throw DecodingError.dataCorruptedError(forKey: .discardBlocks, in: c, debugDescription: "discardBlocks takes no keepPercent, seed or fileBlocks")
            }
            keepPercent = try c.decodeIfPresent(Int.self, forKey: .keepPercent) ?? 0
            seed = try c.decodeIfPresent(UInt32.self, forKey: .seed)
            fileBlocks = try c.decodeIfPresent(FileBlocks.self, forKey: .fileBlocks)
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            if let discardBlocks {
                try c.encode(discardBlocks, forKey: .discardBlocks)
                try c.encode(true, forKey: .keepOthers)
            } else {
                try c.encode(keepPercent, forKey: .keepPercent)
                try c.encodeIfPresent(seed, forKey: .seed)
                try c.encodeIfPresent(fileBlocks, forKey: .fileBlocks)
            }
        }

        func validated() throws {
            if let namedBlocks {
                let key = fileBlocks == nil ? "discardBlocks" : "fileBlocks"
                guard (1...Self.maxNamedBlocks).contains(namedBlocks.count) else {
                    throw DriverControl.Failure("\(key) takes 1–\(Self.maxNamedBlocks) block numbers")
                }
                // The bound of any disk, so that sector numbers can be made of them; `checkBlocks` knows the disk's own.
                let any = 0..<Int64.max / Int64(FaultCutEntry.blockSize)
                guard namedBlocks.allSatisfy(any.contains) else {
                    throw DriverControl.Failure("a block number is negative or outside any disk")
                }
                guard Set(namedBlocks).count == namedBlocks.count else { throw DriverControl.Failure("\(key) names a block twice") }
                if let fileBlocks {
                    // Part of what is hashed: nothing that could be read two ways.
                    guard fileBlocks.name.wholeMatch(of: /[A-Za-z0-9_-]{1,64}/) != nil else {
                        throw DriverControl.Failure("fileBlocks.name takes 1–64 of A–Z, a–z, 0–9, - and _")
                    }
                    guard any.contains(fileBlocks.first) else { throw DriverControl.Failure("fileBlocks.first is negative or outside any file") }
                    guard keepPercent > 0 else { throw DriverControl.Failure("fileBlocks needs keepPercent 1–99 and a seed") }
                }
            }
            guard Self.keepRange.contains(keepPercent) else { throw DriverControl.Failure("keepPercent must be 0–99") }
            guard (keepPercent == 0) == (seed == nil) else {
                throw DriverControl.Failure(keepPercent == 0 ? "seed is for keepPercent 1–99 only" : "keepPercent needs a seed")
            }
        }
    }

    /// For `powerCut` only (docs/28): decide as a recorded cut did, if the same sectors are cached.
    public struct ReplayCut: Codable, Equatable, Sendable {
        /// The ID of a record in the VM's folder, its own or imported.
        public let source: UUID
        /// Must be the source's.
        public let flush: FaultCutRecord.Flush

        public init(source: UUID, flush: FaultCutRecord.Flush) {
            self.source = source
            self.flush = flush
        }

        private enum CodingKeys: CodingKey { case source, flush }

        public init(from decoder: Decoder) throws {
            try requireKeys(try decoder.container(keyedBy: AnyKey.self), ["source", "flush"])
            let c = try decoder.container(keyedBy: CodingKeys.self)
            source = try c.decode(UUID.self, forKey: .source)
            flush = try c.decode(FaultCutRecord.Flush.self, forKey: .flush)
        }
    }

    public let kind: Kind
    public let trigger: Trigger
    public let seconds: Int?
    /// How long each request waits, for `delay` only (docs/27 chapter 10).
    public let delayMilliseconds: Int?
    public let lieOnFlush: LieOnFlush?
    /// For `powerCut` only: save what became of every block (`FaultCutRecord`). Never false once validated.
    public let recordCut: Bool?
    public let replayCut: ReplayCut?
    /// For `powerCut` only: keep the disk as the cut left it (`FaultCutImage`), guest data and all.
    /// Never false once validated.
    public let keepImage: Bool?

    public static let delayRange = 1...10_000
    public static let defaultDelayMilliseconds = 100

    public init(kind: Kind, trigger: Trigger = .immediate, seconds: Int? = nil, delayMilliseconds: Int? = nil,
                lieOnFlush: LieOnFlush? = nil, recordCut: Bool? = nil, replayCut: ReplayCut? = nil, keepImage: Bool? = nil) {
        self.kind = kind
        self.trigger = trigger
        self.seconds = seconds
        self.delayMilliseconds = delayMilliseconds
        self.lieOnFlush = lieOnFlush
        self.recordCut = recordCut
        self.replayCut = replayCut
        self.keepImage = keepImage
    }

    /// Status and event lines carry the keys added later beside `fault`, so an app that predates
    /// them can still read the lines (this type refuses unknown keys).
    public var base: Self {
        Self(kind: kind, trigger: trigger, seconds: seconds, delayMilliseconds: delayMilliseconds)
    }

    /// From arming to the cut, flushes succeed without writing back.
    public var liesOnFlush: Bool { lieOnFlush != nil || replayCut?.flush == .lie }

    /// Apply the default duration only to faults that can expire.
    public func validated() throws -> Self {
        guard trigger == .immediate || trigger.count >= 1 else {
            throw DriverControl.Failure("the trigger count must be positive")
        }
        guard kind == .delay || delayMilliseconds == nil else {
            throw DriverControl.Failure("delayMilliseconds is for delay only")
        }
        guard kind == .powerCut || lieOnFlush == nil else { throw DriverControl.Failure("lieOnFlush is for powerCut only") }
        guard kind == .powerCut || recordCut == nil else { throw DriverControl.Failure("recordCut is for powerCut only") }
        guard kind == .powerCut || replayCut == nil else { throw DriverControl.Failure("replayCut is for powerCut only") }
        guard kind == .powerCut || keepImage == nil else { throw DriverControl.Failure("keepImage is for powerCut only") }
        if kind == .powerCut {
            guard seconds == nil else { throw DriverControl.Failure("powerCut takes no duration") }
            guard lieOnFlush == nil || replayCut == nil else { throw DriverControl.Failure("replayCut takes no lieOnFlush") }
            // Firing at once would leave no time to lie.
            guard trigger != .immediate || !liesOnFlush else {
                throw DriverControl.Failure("\(replayCut == nil ? "lieOnFlush" : "flush: lie") needs afterWrites or afterFlushes")
            }
            try lieOnFlush?.validated()
            let recorded = replayCut != nil ? "replayCut" : lieOnFlush?.discardBlocks != nil ? "discardBlocks"
                : lieOnFlush?.fileBlocks != nil ? "fileBlocks" : keepImage == true ? "keepImage" : nil
            if let recorded, recordCut == false { throw DriverControl.Failure("\(recorded) always records the cut") }
            return Self(kind: kind, trigger: trigger, lieOnFlush: lieOnFlush, recordCut: recorded != nil || recordCut == true ? true : nil,
                        replayCut: replayCut, keepImage: keepImage == true ? true : nil)
        }
        let duration = seconds ?? 30
        guard (1...300).contains(duration) else { throw DriverControl.Failure("seconds must be 1–300") }
        var delay: Int?
        if kind == .delay {
            delay = delayMilliseconds ?? Self.defaultDelayMilliseconds
            guard Self.delayRange.contains(delay!) else { throw DriverControl.Failure("delayMilliseconds must be 1–10000") }
        }
        return Self(kind: kind, trigger: trigger, seconds: duration, delayMilliseconds: delay)
    }

    private enum CodingKeys: CodingKey { case kind, afterWrites, afterFlushes, seconds, delayMilliseconds, lieOnFlush, recordCut, replayCut, keepImage }

    /// Unknown keys and nulls are refused: a misspelt trigger must not arm an immediate power cut.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let names = Set(try decoder.container(keyedBy: AnyKey.self).allKeys.map(\.stringValue))
        let unknown = names.subtracting(["kind", "afterWrites", "afterFlushes", "seconds", "delayMilliseconds", "lieOnFlush", "recordCut", "replayCut", "keepImage"])
        guard unknown.isEmpty else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "unknown key \(unknown.sorted().joined(separator: ", "))"))
        }
        for key in [CodingKeys.afterWrites, .afterFlushes, .seconds, .delayMilliseconds, .lieOnFlush, .recordCut, .replayCut, .keepImage] where c.contains(key) {
            guard try !c.decodeNil(forKey: key) else {
                throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "null is not allowed")
            }
        }
        kind = try c.decode(Kind.self, forKey: .kind)
        seconds = try c.decodeIfPresent(Int.self, forKey: .seconds)
        delayMilliseconds = try c.decodeIfPresent(Int.self, forKey: .delayMilliseconds)
        lieOnFlush = try c.decodeIfPresent(LieOnFlush.self, forKey: .lieOnFlush)
        recordCut = try c.decodeIfPresent(Bool.self, forKey: .recordCut)
        replayCut = try c.decodeIfPresent(ReplayCut.self, forKey: .replayCut)
        keepImage = try c.decodeIfPresent(Bool.self, forKey: .keepImage)
        let writes = try c.decodeIfPresent(Int.self, forKey: .afterWrites)
        let flushes = try c.decodeIfPresent(Int.self, forKey: .afterFlushes)
        switch (writes, flushes) {
        case (nil, nil): trigger = .immediate
        case (let n?, nil): trigger = .afterWrites(n)
        case (nil, let n?): trigger = .afterFlushes(n)
        case (_?, _?):
            throw DecodingError.dataCorruptedError(forKey: .afterFlushes, in: c, debugDescription: "only one trigger is allowed")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        try c.encodeIfPresent(seconds, forKey: .seconds)
        try c.encodeIfPresent(delayMilliseconds, forKey: .delayMilliseconds)
        try c.encodeIfPresent(lieOnFlush, forKey: .lieOnFlush)
        try c.encodeIfPresent(recordCut, forKey: .recordCut)
        try c.encodeIfPresent(replayCut, forKey: .replayCut)
        try c.encodeIfPresent(keepImage, forKey: .keepImage)
        switch trigger {
        case .immediate: break
        case .afterWrites(let n): try c.encode(n, forKey: .afterWrites)
        case .afterFlushes(let n): try c.encode(n, forKey: .afterFlushes)
        }
    }
}

/// Any key, to list or reject keys a container doesn't know.
struct AnyKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { stringValue = string }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}
