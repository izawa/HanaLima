import Foundation
import MCPKit
import NetworkKit
import Testing
import WirelessKit
@testable import AgentKit

@Suite struct WirelessToolTests {
    private func command(_ json: String) throws -> WirelessCommand {
        guard case .object(var object) = try MCPKit.JSONValue.parse(json) else { throw CancellationError() }
        object["key"] = "k"
        object["network"] = object["network"] ?? "cafe"
        return try WirelessCommand(DeviceArguments(.object(object)))
    }

    private func refusal(_ json: String) -> String? {
        do { _ = try command(json) } catch DeviceArguments.Failure.invalid(let message) { return message } catch { return "\(error)" }
        return nil
    }

    @Test func setsALossOrGivesItBack() throws {
        #expect(try command(#"{"action":"loss","from":"ap","to":"phone","dB":85.5,"wait":5}"#) == command(#"{"action":"loss","from":"ap","to":"phone","dB":85.5,"oneWay":false}"#))
        #expect(try command(#"{"action":"loss","from":"ap","to":"phone","dB":null,"oneWay":true}"#).action == .loss(from: "ap", to: "phone", dB: nil, oneWay: true))
        // Left out by mistake isn't the default.
        #expect(refusal(#"{"action":"loss","from":"ap","to":"phone"}"#)?.hasPrefix("dB must be a number") == true)
        #expect(refusal(#"{"action":"loss","from":"ap","to":"phone","dB":"85"}"#)?.hasPrefix("dB must be a number") == true)
        #expect(refusal(#"{"action":"loss","from":"ap","dB":85}"#) == "to (a string) is required")
        #expect(refusal(#"{"action":"loss","from":"ap","to":"phone","dB":85,"oneWay":1}"#) == "oneWay must be true or false")
        #expect(refusal(#"{"action":"loss","from":"ap","to":"phone","dB":85,"scenario":""}"#) == "scenario isn't an argument of this action")
    }

    @Test func runsAndStops() throws {
        let yaml = "tracks:\\n  - between: [ap, phone]\\n    loss: [[0, 50], [30, 110]]"
        #expect(try command(#"{"action":"run","scenario":"\#(yaml)"}"#).action == .run(ScenarioDraft(yaml: yaml.replacingOccurrences(of: "\\n", with: "\n"))))
        #expect(refusal(#"{"action":"run","scenario":"tracks: 5"}"#) == "scenario: tracks must be a list of at least one")
        #expect(refusal(#"{"action":"run","scenario":"\#(yaml)# \#(String(repeating: "x", count: 256 << 10))"}"#) == "scenario: longer than 256 KiB")
        let run = UUID()
        #expect(try command(#"{"action":"stop","run":"\#(run.uuidString.lowercased())"}"#).action == .stop(run))
        for wrong in [#"{"action":"stop"}"#, #"{"action":"stop","run":"last"}"#, #"{"action":"save"}"#, "{}", #"{"action":"stop","run":"\#(run)","network":""}"#] { #expect(refusal(wrong) != nil) }
    }

    @Test func wordsTheEndOfARun() throws {
        let scenario = try LossScenario(tracks: [.init([.init(from: UUID(), to: UUID())], [.init(tenths: 0, dB: 50), .init(tenths: 300, dB: 110)])])
        func result(_ end: String?) throws -> JobTargetResult {
            let start = try JSONEncoder().encode(ScenarioRecord.Line(start: .init(date: .now, scenario: scenario, names: [:])))
            return WirelessRunReport.result(try #require(ScenarioRecord(start + Data("\n\(end ?? "")".utf8))), network: "cafe")
        }
        let done = try result(#"{"end":{"time":30,"wasStopped":false,"omitted":0}}"#)
        #expect(done.outcome == "done" && done.message == "completed after 30 s; moves=0 maxUp_ms=- maxDown_ms=-; events: inspect wireless, query \(scenario.id.uuidString.lowercased())")
        #expect(try result(#"{"end":{"time":4.52,"wasStopped":true,"omitted":0}}"#).message?.hasPrefix("stopped after 4.5 s") == true)
        #expect(try result(nil).outcome == "failed")
        #expect(try result(#"{"end":{"time":30,"wasStopped":false,"omitted":3}}"#).message?.contains("maxDown_ms=- (3 events weren't recorded") == true)
    }
}
