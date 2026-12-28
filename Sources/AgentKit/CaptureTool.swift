import Foundation
import MCPKit
import NetworkKit

/// A retry may wait for a different time without changing the job's identity.
public struct DeviceArguments: Sendable {
    public enum Failure: Error { case invalid(String) }

    public let key: String
    public let wait: Int
    public let input: MCPKit.JSONValue

    public init(_ arguments: MCPKit.JSONValue) throws {
        guard var object = arguments.objectValue else { throw Failure.invalid("arguments must be an object") }
        guard let key = object["key"]?.stringValue, !key.isEmpty else { throw Failure.invalid("key is required") }
        self.key = key
        if let raw = object.removeValue(forKey: "wait") {
            guard let n = raw.intValue, (0...120).contains(n) else { throw Failure.invalid("wait must be an integer in 0...120") }
            wait = n
        } else {
            wait = 0
        }
        input = .object(object)
    }
}

public struct CaptureTool {
    /// The control reply precedes the next status file. Remember that file's sequence
    /// so the previous capture in it can't hide a start or prevent an immediate stop.
    public struct Started {
        public let id: String
        private let runID: String?
        private let sequence: UInt64?

        public init(id: String, sample: NetworkObservation?) {
            self.id = id
            runID = sample?.runID
            sequence = sample?.sequence
        }

        public func isCurrent(_ sample: NetworkObservation?) -> Bool {
            guard let sample else { return runID == nil }
            guard runID == nil || runID == sample.runID else { return false }
            if let capture = sample.capture, capture.id == id { return CaptureTool.isRecording(capture) }
            return sample.sequence == sequence
        }
    }

    public let network: String
    /// Only stop takes an ID. Never send a stop without one: netd would stop any capture.
    public let capture: String?

    public init(_ arguments: DeviceArguments) throws {
        typealias Failure = DeviceArguments.Failure
        let input = arguments.input
        if let unknown = input.objectValue?.keys.first(where: { !["key", "action", "network", "capture"].contains($0) }) {
            throw Failure.invalid("unknown argument: \(unknown)")
        }
        guard let network = input["network"]?.stringValue, !network.isEmpty else { throw Failure.invalid("network is required") }
        self.network = network
        switch input["action"]?.stringValue {
        case "start":
            guard input["capture"] == nil else { throw Failure.invalid("capture is only for stop") }
            capture = nil
        case "stop":
            guard let id = input["capture"]?.stringValue, !id.isEmpty else { throw Failure.invalid("capture ID is required for stop") }
            capture = id
        default:
            throw Failure.invalid("action must be start or stop")
        }
    }

    /// A helper failure can include a Mac path, as can the reason after a write error.
    public static func failure(_ error: Error) -> String {
        guard let message = (error as? NetdControl.Failure)?.message else { return "invalid response from the helper" }
        switch message {
        case "a capture is already running", "no such capture running": return "STALE: " + message
        case "not allowed": return "the helper refused access"
        case _ where message.hasPrefix("can't create "): return "can't create the capture file"
        case _ where message.hasPrefix("can't write "): return "can't write the capture file"
        case _ where message.hasPrefix("the helper isn't listening") || message.hasPrefix("socket:"):
            return "can't connect to the helper"
        case "write to the helper failed", "the helper closed the connection": return "lost connection to the helper"
        default: return "the helper refused the capture request"
        }
    }

    static func reason(_ capture: NetworkObservation.Capture) -> String {
        guard let reason = capture.reason else { return "-" }
        switch reason {
        case "stopped", "size limit", "time limit", "helper exited": return reason
        default: return reason.hasPrefix("write failed") ? "write failed" : "unknown"
        }
    }

    public static func isRecording(_ capture: NetworkObservation.Capture) -> Bool {
        capture.endedAt == nil && capture.reason == nil
    }

    static func state(_ capture: NetworkObservation.Capture, stopping: Bool = false) -> String {
        if capture.endedAt != nil { return "ended" }
        return !stopping && isRecording(capture) ? "recording" : "finishing"
    }

    public static func result(_ capture: NetworkObservation.Capture, stopping: Bool) -> String {
        "id=\(capture.id) state=\(state(capture, stopping: stopping)) frames=\(capture.frames) bytes=\(capture.bytes) "
            + "lost=\(capture.lost) reason=\(reason(capture)) limits=\(NetdControl.maxCaptureBytes >> 20) MiB/\(Int(NetdControl.maxCaptureTime)) s"
    }
}
