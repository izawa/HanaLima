import Foundation

/// A virtio-blk request after the device has consumed its 16-byte header.
public struct FaultDiskRequest: Sendable {
    public static let headerSize = 16
    public static let sectorSize = 512

    public enum RequestType: UInt32, Sendable {
        case read = 0, write = 1, flush = 4, getID = 8
    }

    public enum Status: UInt8, Sendable {
        case ok = 0, ioError = 1, unsupported = 2
    }

    public struct Failure: Error, CustomStringConvertible {
        public let status: Status
        public let description: String

        init(_ description: String, status: Status = .ioError) {
            self.description = description
            self.status = status
        }
    }

    public let type: RequestType
    public let sector: UInt64
    /// File offset for reads and writes. Other commands ignore the sector.
    public let offset: Int64
    /// Payload bytes, excluding the header and status.
    public let length: Int

    /// Pad this many bytes before writing status, even on early failure. Nil means no status fits.
    public static func statusPadding(writableBytes: Int) -> Int? {
        writableBytes > 0 ? writableBytes - 1 : nil
    }

    public static func serial(for id: UUID) -> String {
        "hlfault-" + id.uuidString.lowercased().filter { $0 != "-" }.prefix(12)
    }

    /// Where a Linux guest finds the disk.
    public static func guestPath(for id: UUID) -> String { "/dev/disk/by-id/virtio-" + serial(for: id) }

    /// Both counts are from the device's perspective. Writable bytes include the final status.
    public init(header: Data, readableBytes: Int, writableBytes: Int, capacitySectors: UInt64) throws(Failure) {
        guard header.count == Self.headerSize else { throw Failure("expected a 16-byte header") }
        guard let space = Self.statusPadding(writableBytes: writableBytes) else { throw Failure("no room for status") }
        let raw = header.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) }
        guard let type = RequestType(rawValue: raw) else { throw Failure("unknown request type", status: .unsupported) }
        self.type = type
        sector = header.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self)) }

        switch type {
        case .read, .write:
            guard type == .read ? readableBytes == 0 : space == 0 else { throw Failure("wrong data direction") }
            length = type == .read ? space : readableBytes
            guard length > 0, length.isMultiple(of: Self.sectorSize) else { throw Failure("expected whole sectors") }
            let count = UInt64(length / Self.sectorSize)
            let limit = min(capacitySectors, UInt64(Int64.max) / UInt64(Self.sectorSize))
            guard sector <= limit, count <= limit - sector else { throw Failure("request outside the disk") }
            offset = Int64(sector) * Int64(Self.sectorSize)
        case .flush:
            guard readableBytes == 0, space == 0 else { throw Failure("flush takes no data") }
            offset = 0
            length = 0
        case .getID:
            guard readableBytes == 0 else { throw Failure("getID takes no input") }
            offset = 0
            length = min(20, space)
        }
    }
}
