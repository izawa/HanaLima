import CryptoKit
import Foundation

extension DiskFaultSpec.LieOnFlush {
    /// How blocks are picked (docs/27 chapter 13). A new rule gets a new name, so records stay comparable.
    public static let algorithm = "hl1"

    /// Whether the cut keeps this 4 KiB block: the seed and the block number only, never the
    /// order or the time the guest wrote it.
    public func keeps(block: Int64) -> Bool {
        guard keepPercent > 0, let seed else { return false }
        let digest = SHA256.hash(data: Data("\(Self.algorithm)/\(seed)/\(block)".utf8))
        let h = digest.prefix(4).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        return 100 * h < UInt64(keepPercent) << 32
    }
}

/// What a lying power cut did with the cache. Never guest data.
public struct FaultDiskCutResult: Codable, Equatable, Sendable {
    public enum WriteBack: String, Codable, Sendable {
        /// Nothing picked: the file was not touched.
        case none
        case succeeded
        /// A write or the fsync failed: part of the picked blocks may be in the file.
        case failed
    }

    public var algorithm = DiskFaultSpec.LieOnFlush.algorithm
    public var blockSize = 4096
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

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
