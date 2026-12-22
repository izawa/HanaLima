/// Two lists of cached sectors, both in block order, side by side (docs/28 chapter 3).
public struct FaultCutComparison: Equatable, Sendable {
    /// Blocks `first`…`last`, next to each other and alike in both lists. Nil: not cached there.
    public struct Run: Equatable, Sendable {
        public struct Side: Equatable, Sendable {
            public let dirtyMask: UInt8
            public let keep: Bool?
        }
        public let first: Int64
        public internal(set) var last: Int64
        public let a: Side?
        public let b: Side?

        public var blocks: Int { Int(last - first) + 1 }
        /// The same sectors with the same decision. A cut called off has none, which isn't a difference.
        public var isSame: Bool {
            guard let a, let b, a.dirtyMask == b.dirtyMask else { return false }
            return a.keep == nil || b.keep == nil || a.keep == b.keep
        }
    }

    public private(set) var runs: [Run] = []
    public private(set) var sharedSectors = 0
    public private(set) var unionSectors = 0
    /// Of the shared sectors, those decided alike.
    public private(set) var agreeingSectors = 0
    /// How `b` differs from `a`.
    public private(set) var mismatch = FaultCutMismatch()
    /// Both cuts happened and share a sector: only then do the decisions compare.
    public private(set) var comparesDecisions = false

    public var sameSectors: Bool { mismatch == FaultCutMismatch() }

    public init(_ a: [FaultCutEntry], _ b: [FaultCutEntry]) {
        var decided = true
        var i = 0, j = 0
        while i < a.count || j < b.count {
            let left = i < a.count ? a[i] : nil, right = j < b.count ? b[j] : nil
            let block = min(left?.block ?? .max, right?.block ?? .max)
            let x = left?.block == block ? left : nil, y = right?.block == block ? right : nil
            if x != nil { i += 1 }
            if y != nil { j += 1 }
            add(block, x, y)
            if x.map({ $0.keep == nil }) == true || y.map({ $0.keep == nil }) == true { decided = false }
        }
        comparesDecisions = decided && sharedSectors > 0
    }

    private mutating func add(_ block: Int64, _ a: FaultCutEntry?, _ b: FaultCutEntry?) {
        let left = a?.dirtyMask ?? 0, right = b?.dirtyMask ?? 0
        let shared = (left & right).nonzeroBitCount
        sharedSectors += shared
        unionSectors += (left | right).nonzeroBitCount
        if let x = a?.keep, x == b?.keep { agreeingSectors += shared }
        mismatch.missingSectors += (left & ~right).nonzeroBitCount
        mismatch.addedSectors += (right & ~left).nonzeroBitCount
        if b == nil { mismatch.missingBlocks += 1 } else if a == nil { mismatch.addedBlocks += 1 } else if left != right { mismatch.changedBlocks += 1 }
        func side(_ entry: FaultCutEntry?) -> Run.Side? { entry.map { .init(dirtyMask: $0.dirtyMask, keep: $0.keep) } }
        let run = Run(first: block, last: block, a: side(a), b: side(b))
        if let last = runs.last, last.last + 1 == block, last.a == run.a, last.b == run.b {
            runs[runs.count - 1].last = block
        } else {
            runs.append(run)
        }
    }
}

extension FaultCutRecord {
    /// Refuses two records whose block numbers don't mean the same places.
    public func compared(to other: FaultCutRecord) throws -> FaultCutComparison {
        guard capacitySectors == other.capacitySectors else { throw Failure("the disks have different capacities") }
        return FaultCutComparison(entries, other.entries)
    }
}
