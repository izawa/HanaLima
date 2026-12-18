import Foundation
import Testing
@testable import AgentKit
import MCPKit
import NetworkKit

struct CaptureToolTests {
    @Test func startAndStop() throws {
        let start = try DeviceArguments(["action": "start", "key": "k", "network": "lab"])
        let retry = try DeviceArguments(["action": "start", "key": "k", "network": "lab", "wait": 120])
        #expect(start.key == "k")
        #expect(start.input == retry.input)
        #expect(start.wait == 0)
        #expect(retry.wait == 120)
        let command = try CaptureTool(start)
        #expect(command.network == "lab")
        #expect(command.capture == nil)
        let stop = try CaptureTool(DeviceArguments(["action": "stop", "key": "s", "network": "lab", "capture": "a1", "wait": 0]))
        #expect(stop.capture == "a1")
    }

    @Test func refusesInvalidArguments() {
        let invalid: [MCPKit.JSONValue] = [
            [],
            ["key": "", "network": "lab", "action": "start"],
            ["network": "lab", "action": "start"],
            ["key": "k", "network": "lab"],
            ["key": "k", "action": "start"],
            ["key": "k", "network": "", "action": "start"],
            ["key": "k", "network": "lab", "action": "status"],
            ["key": "k", "network": "lab", "action": "start", "capture": "a1"],
            ["key": "k", "network": "lab", "action": "start", "approved": true],
            ["key": "k", "network": "lab", "action": "stop"],
            ["key": "k", "network": "lab", "action": "stop", "capture": ""],
            ["key": "k", "network": "lab", "action": "stop", "capture": 3],
        ]
        for input in invalid {
            #expect(throws: DeviceArguments.Failure.self) { try CaptureTool(DeviceArguments(input)) }
        }
        for wait: MCPKit.JSONValue in [-1, 121, 1.5, "3", true, .null] {
            #expect(throws: DeviceArguments.Failure.self) {
                try DeviceArguments(["key": "k", "action": "start", "network": "lab", "wait": wait])
            }
        }
    }

    @Test func startReplyCanPrecedeTheFirstStatusWithItsID() {
        var sample = NetworkObservation(runID: "run1", sequence: 1, sampledAt: .now, uptime: 1, ports: [])
        sample.capture = .init(id: "previous", file: "old", startedAt: .now)
        sample.capture?.endedAt = .now
        let started = CaptureTool.Started(id: "a1", sample: sample)
        #expect(started.isCurrent(sample))
        #expect(!started.isCurrent(nil))
        sample.sequence += 1
        #expect(!started.isCurrent(sample))
        sample.capture = .init(id: "a1", file: "new", startedAt: .now)
        #expect(started.isCurrent(sample))
        #expect(CaptureTool.Started(id: "a1", sample: nil).isCurrent(sample))
        sample.runID = "run2"
        #expect(!started.isCurrent(sample))
        sample.runID = "run1"
        sample.capture?.reason = "stopped"
        #expect(!started.isCurrent(sample))
        sample.capture?.endedAt = .now
        #expect(!started.isCurrent(sample))
    }

    @Test func helperErrorsNeverIncludePaths() {
        func message(_ raw: String) -> String { CaptureTool.failure(NetdControl.Failure(message: raw)) }
        #expect(message("a capture is already running") == "STALE: a capture is already running")
        #expect(message("no such capture running") == "STALE: no such capture running")
        #expect(message("can't create /private/a.pcap.partial: denied") == "can't create the capture file")
        #expect(message("can't write /private/a.pcap") == "can't write the capture file")
        #expect(message("the helper isn't listening (refused)") == "can't connect to the helper")
        #expect(message("unexpected /private/a.pcap") == "the helper refused the capture request")
        #expect(CaptureTool.failure(CocoaError(.fileReadUnknown)) == "invalid response from the helper")
    }

    @Test func stopMayReturnBeforeTheWriterFinishes() {
        var capture = NetworkObservation.Capture(id: "a1", file: "/private/a.pcap", startedAt: .now)
        #expect(CaptureTool.result(capture, stopping: false)
                == "id=a1 state=recording frames=0 bytes=0 lost=0 reason=- limits=64 MiB/300 s")
        #expect(CaptureTool.result(capture, stopping: true).contains("state=finishing"))
        capture.endedAt = .now
        capture.reason = "write failed: /private/a.pcap"
        #expect(CaptureTool.result(capture, stopping: true)
                == "id=a1 state=ended frames=0 bytes=0 lost=0 reason=write failed limits=64 MiB/300 s")
    }
}
