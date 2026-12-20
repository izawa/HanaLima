import Foundation

/// One entry in hanalima-fault-events.jsonl. Only counters and control metadata leave the device.
public struct DiskFaultEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case armed, fired, cleared, expired, endedByReset, powerCut, hostIOError
    }

    public struct Counts: Codable, Equatable, Sendable {
        /// Request numbers start at one and cover the entire run.
        public internal(set) var requests = 0
        public internal(set) var successfulWrites = 0
        public internal(set) var successfulFlushes = 0
        public internal(set) var lastSuccessfulFlush: Int?
        /// These two counts start over when a fault is armed.
        public internal(set) var errors = 0
        public internal(set) var held = 0
    }

    public struct HostError: Codable, Equatable, Sendable {
        public enum Operation: String, Codable, Sendable { case read, write, sync }

        public let operation: Operation
        public let errno: Int32
    }

    public let runID: String
    public let date: Date
    public let kind: Kind
    public let fault: DiskFaultSpec?
    public let counts: Counts
    public let droppedBytes: Int?
    public let pressureFlushes: Int?
    public let hostError: HostError?
}
