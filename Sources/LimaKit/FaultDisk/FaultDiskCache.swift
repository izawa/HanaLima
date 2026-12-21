import Foundation

/// The backing file. A short write must throw, just like a failed sync.
public protocol FaultDiskWriter {
    func write(_ data: Data, offset: Int64) throws
    func sync() throws
}

/// Volatile writes on the device queue. The bound counts allocated blocks, while
/// dirtyBytes counts only distinct sectors a power cut would discard.
public struct FaultDiskCache: Sendable {
    public static let capacity = 64 << 20
    private static let blockSize = 4096
    private static let sectorSize = FaultDiskRequest.sectorSize

    private struct Block: Sendable {
        var bytes = Data(count: blockSize)
        var dirty: UInt8 = 0

        mutating func store(_ data: Data, at index: Int) -> Int {
            let bit = UInt8(1) << (index / sectorSize)
            bytes.replaceSubrange(index..<(index + sectorSize), with: data)
            let added = dirty & bit == 0
            dirty |= bit
            return added ? sectorSize : 0
        }
    }

    private let blockLimit: Int
    private var blocks: [Int64: Block] = [:]
    public private(set) var dirtyBytes = 0
    public private(set) var pressureFlushes = 0
    /// A write-back failed and none has succeeded since: some cached sectors may be in the file already.
    public private(set) var writeBackFailed = false

    public init(capacity: Int = Self.capacity) {
        blockLimit = capacity / Self.blockSize
    }

    /// Check byte offsets before any arithmetic or write-back. The request already checked disk capacity.
    private func check(offset: Int64, length: Int) throws {
        guard offset >= 0, offset.isMultiple(of: Int64(Self.sectorSize)),
              length > 0, length.isMultiple(of: Self.sectorSize), offset <= Int64.max - Int64(length) else {
            throw FaultDiskRequest.Failure("invalid sector range")
        }
    }

    /// Flush before changing any block if this entire request won't fit alongside the existing writes.
    public mutating func write(_ data: Data, offset: Int64, writer: any FaultDiskWriter) throws {
        try check(offset: offset, length: data.count)
        let size = Int64(Self.blockSize)
        let touched = (offset / size)...((offset + Int64(data.count) - 1) / size)
        guard touched.count <= blockLimit else { throw FaultDiskRequest.Failure("write exceeds cache capacity") }
        if blocks.count + touched.count > blockLimit {
            let added = touched.count { blocks[$0] == nil }
            if blocks.count + added > blockLimit {
                try flush(to: writer)
                pressureFlushes += 1
            }
        }

        for i in stride(from: 0, to: data.count, by: Self.sectorSize) {
            let position = offset + Int64(i)
            let start = data.startIndex + i
            let sector = data[start..<(start + Self.sectorSize)]
            dirtyBytes += blocks[position / size, default: Block()].store(sector, at: Int(position % size))
        }
    }

    /// Overlay only written sectors on the data read from the backing file.
    public func overlay(_ data: inout Data, offset: Int64) throws {
        try check(offset: offset, length: data.count)
        let size = Int64(Self.blockSize)
        for i in stride(from: 0, to: data.count, by: Self.sectorSize) {
            let position = offset + Int64(i)
            let index = Int(position % size)
            guard let block = blocks[position / size], block.dirty & (1 << (index / Self.sectorSize)) != 0 else { continue }
            let start = data.startIndex + i
            data.replaceSubrange(start..<(start + Self.sectorSize), with: block.bytes[index..<(index + Self.sectorSize)])
        }
    }

    /// Write contiguous dirty sectors together. Keep every block for retry until sync succeeds.
    public mutating func flush(to writer: any FaultDiskWriter) throws {
        do {
            for (number, block) in blocks { try Self.writeBack(number, block, to: writer) }
            try writer.sync()
        } catch {
            // A failed sync of an empty cache leaves no cached sector in doubt.
            if !blocks.isEmpty { writeBackFailed = true }
            throw error
        }
        writeBackFailed = false
        drop()
    }

    /// Only the sectors the guest wrote: the rest of the block is not in the cache.
    private static func writeBack(_ number: Int64, _ block: Block, to writer: any FaultDiskWriter) throws {
        var mask = block.dirty
        while mask != 0 {
            let first = mask.trailingZeroBitCount
            let count = (~(mask >> first)).trailingZeroBitCount
            let start = first * sectorSize
            let end = (first + count) * sectorSize
            try writer.write(block.bytes[start..<end], offset: number * Int64(blockSize) + Int64(start))
            mask &= UInt8.max << (first + count)
        }
    }

    /// A lying power cut: write back the blocks the seed picks, in block order, sync once, and drop
    /// the whole cache. A failed write or sync stops the write-back and is not retried; the error is returned.
    public mutating func cut(_ lie: DiskFaultSpec.LieOnFlush, to writer: any FaultDiskWriter) -> (FaultDiskCutResult, (any Error)?) {
        var candidate = Data(), selected = Data()
        var candidateBytes = 0, selectedBytes = 0
        var picked: [Int64] = []
        for number in blocks.keys.sorted() {
            let block = blocks[number]!
            let entry = withUnsafeBytes(of: number.bigEndian) { Data($0) } + [block.dirty]
            let bytes = block.dirty.nonzeroBitCount * Self.sectorSize
            candidate += entry
            candidateBytes += bytes
            if lie.keeps(block: number) {
                selected += entry
                selectedBytes += bytes
                picked.append(number)
            }
        }
        var failure: (any Error)?
        if !picked.isEmpty {
            do {
                for number in picked { try Self.writeBack(number, blocks[number]!, to: writer) }
                try writer.sync()
            } catch {
                failure = error
            }
        }
        let writeBack: FaultDiskCutResult.WriteBack = picked.isEmpty ? .none : failure == nil ? .succeeded : .failed
        let persisted = writeBackFailed || failure != nil ? nil : writeBack == .none ? 0 : selectedBytes
        drop()
        let result = FaultDiskCutResult(candidateBlocks: candidate.count / 9, candidateBytes: candidateBytes,
                                        selectedBlocks: picked.count, selectedBytes: selectedBytes, writeBack: writeBack,
                                        candidateDigest: FaultDiskCutResult.digest(candidate),
                                        selectedDigest: FaultDiskCutResult.digest(selected), persistedBytes: persisted)
        return (result, failure)
    }

    /// A power cut discards pending writes without touching the file. Nil after a failed write-back,
    /// when some of them may be in the file already.
    @discardableResult
    public mutating func drop() -> Int? {
        let dropped = writeBackFailed ? nil : dirtyBytes
        blocks.removeAll()
        dirtyBytes = 0
        writeBackFailed = false
        return dropped
    }
}
