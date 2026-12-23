import CryptoKit
import Foundation

extension DiskFaultSpec.LieOnFlush {
    /// How blocks are picked (docs/27 chapter 13). A new rule gets a new name, so records stay comparable.
    public static let algorithm = "hl1"
    /// For the blocks of `fileBlocks`; the others stay with `algorithm` (docs/28 chapter 10).
    public static let fileAlgorithm = "hlf1"

    /// Whether the cut keeps this 4 KiB block: the seed and the block number only, never the
    /// order or the time the guest wrote it.
    public func keeps(block: Int64) -> Bool {
        guard let seed else { return false }
        return keeps("\(Self.algorithm)/\(seed)/\(block)")
    }

    /// Whether the cut keeps the file's 4 KiB block `index`, wherever it is on the disk.
    public func keeps(fileBlock index: Int64, of name: String) -> Bool {
        guard let seed else { return false }
        return keeps("\(Self.fileAlgorithm)/\(seed)/\(name)/\(index)")
    }

    private func keeps(_ key: String) -> Bool {
        guard keepPercent > 0 else { return false }
        let digest = SHA256.hash(data: Data(key.utf8))
        let h = digest.prefix(4).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        return 100 * h < UInt64(keepPercent) << 32
    }
}

/// What a lying or recorded power cut did with the cache. Never guest data.
public struct FaultDiskCutResult: Codable, Equatable, Sendable {
    public enum WriteBack: String, Codable, Sendable {
        /// Nothing picked: the file was not touched.
        case none
        case succeeded
        /// A write or the fsync failed: part of the picked blocks may be in the file.
        case failed
    }

    /// How the blocks were picked.
    public let algorithm: String
    public var blockSize = FaultCutEntry.blockSize
    public let candidateBlocks: Int
    public let candidateBytes: Int
    public let selectedBlocks: Int
    public let selectedBytes: Int
    public let writeBack: WriteBack
    /// SHA-256 of each block number (8 bytes, big-endian) and its written-sector mask (1 byte), in
    /// block order: equal digests mean the same sectors were in the cache, or were picked.
    public let candidateDigest: String
    public let selectedDigest: String
    /// Bytes of the cache now in the file. Nil when a write-back failed, at the cut or earlier, and
    /// part of the cache may already be in the file.
    public let persistedBytes: Int?
    /// From picking to the end of the write-back; set by the driver.
    public var writeBackMilliseconds: Int?

    public var droppedBytes: Int? { persistedBytes.map { candidateBytes - $0 } }

    /// `amountKnown` is false when an earlier write-back failed.
    init(_ entries: [FaultCutEntry], algorithm: String, writeBack: WriteBack, amountKnown: Bool) {
        let kept = entries.filter { $0.keep == true }
        self.algorithm = algorithm
        candidateBlocks = entries.count
        candidateBytes = entries.reduce(0) { $0 + $1.bytes }
        selectedBlocks = kept.count
        selectedBytes = kept.reduce(0) { $0 + $1.bytes }
        self.writeBack = writeBack
        candidateDigest = Self.digest(entries)
        selectedDigest = Self.digest(kept)
        persistedBytes = amountKnown && writeBack != .failed ? selectedBytes : nil
    }

    static func digest(_ entries: [FaultCutEntry]) -> String {
        CheckedFile.sha256(entries.reduce(into: Data(capacity: entries.count * 9)) { data, entry in
            withUnsafeBytes(of: entry.block.bigEndian) { data.append(contentsOf: $0) }
            data.append(entry.dirtyMask)
        })
    }
}
