import Foundation

/// The fault disk's raw file in the instance folder, `hanalima-fault-<uuid>.raw` (docs/27).
/// Stage 3 contract; the model work fills in creating, listing and deleting.
public enum FaultDiskImage {
    public struct Entry: Equatable, Sendable, Identifiable {
        public let id: UUID
        public let bytes: Int64
        public init(id: UUID, bytes: Int64) {
            self.id = id
            self.bytes = bytes
        }
    }

    public static func url(instanceDir: URL, id: UUID) -> URL {
        instanceDir.appending(path: "hanalima-fault-\(id.uuidString.lowercased()).raw")
    }
}
