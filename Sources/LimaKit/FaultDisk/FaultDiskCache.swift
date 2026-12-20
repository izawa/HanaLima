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
        for (number, block) in blocks {
            var mask = block.dirty
            while mask != 0 {
                let first = mask.trailingZeroBitCount
                let count = (~(mask >> first)).trailingZeroBitCount
                let start = first * Self.sectorSize
                let end = (first + count) * Self.sectorSize
                try writer.write(block.bytes[start..<end], offset: number * Int64(Self.blockSize) + Int64(start))
                mask &= UInt8.max << (first + count)
            }
        }
        try writer.sync()
        drop()
    }

    /// A power cut discards pending writes without touching the file.
    @discardableResult
    public mutating func drop() -> Int {
        let dropped = dirtyBytes
        blocks.removeAll()
        dirtyBytes = 0
        return dropped
    }
}
