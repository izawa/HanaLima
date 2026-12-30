import Foundation
import LimaKit
import MCPKit
import Testing
@testable import AgentKit

@Suite struct FaultCommandTests {
    private func command(_ json: String) throws -> FaultCommand {
        guard case .object(var object) = try MCPKit.JSONValue.parse(json) else { throw CancellationError() }
        object["key"] = "k"
        object["vm"] = object["vm"] ?? "a"
        return try FaultCommand(DeviceArguments(.object(object)))
    }

    private func start(_ steps: String) throws -> FaultCommand { try command(#"{"action":"start","steps":\#(steps)}"#) }

    private func refusal(_ body: () throws -> FaultCommand) -> String? {
        do { _ = try body() } catch DeviceArguments.Failure.invalid(let message) { return message } catch { return "\(error)" }
        return nil
    }

    @Test func eachActionTakesItsOwnArguments() throws {
        #expect(try command(#"{"action":"create"}"#).action == .create(bytes: 2 << 30))
        #expect(try command(#"{"action":"create","sizeGiB":4096}"#).action == .create(bytes: 4096 << 30))
        #expect(try command(#"{"action":"clear","wait":30}"#).action == .clear)
        #expect(try command(#"{"action":"clear_sectors"}"#).action == .clearSectors)
        #expect(refusal { try command(#"{"action":"create","steps":[]}"#) } == "steps isn't an argument of this action")
        #expect(refusal { try command(#"{"action":"clear","sizeGiB":2}"#) } == "sizeGiB isn't an argument of this action")
        #expect(refusal { try command(#"{"action":"clear","scenario":"x"}"#) } == "scenario isn't an argument of this action")
        #expect(refusal { try command(#"{"action":"start"}"#) } != nil)
        #expect(refusal { try command(#"{"action":"detach"}"#) } != nil)
        for size in ["0", "4097", "1.5", #""2""#, "null"] {
            #expect(refusal { try command(#"{"action":"create","sizeGiB":\#(size)}"#) } == "sizeGiB must be an integer in 1...4096")
        }
        #expect(throws: DeviceArguments.Failure.self) { try FaultCommand(DeviceArguments(.object(["key": "k", "action": "clear"]))) }
    }

    @Test func stepsBecomeTheSameDraftAsYAML() throws {
        let json = """
            [{"kind":"ioError","seconds":5},{"waitSeconds":10},{"kind":"delay","afterWrites":3,"delayMilliseconds":500},
             {"addBadSectors":{"kind":"unreadable","ranges":[{"start":2048,"count":8}]}},
             {"addBadSectors":{"kind":"writeLost","file":{"path":"/mnt/a","length":4096}}},
             {"kind":"powerCut","afterFlushes":20,"lieOnFlush":{"keepPercent":50,"seed":4294967295}}]
            """
        let yaml = """
            steps:
              - kind: ioError
                seconds: 5
              - waitSeconds: 10
              - kind: delay
                afterWrites: 3
                delayMilliseconds: 500
              - addBadSectors: {kind: unreadable, ranges: [{start: 2048, count: 8}]}
              - addBadSectors: {kind: writeLost, file: {path: /mnt/a, length: 4096}}
              - kind: powerCut
                afterFlushes: 20
                lieOnFlush: {keepPercent: 50, seed: 4294967295}
            """
        #expect(try start(json).action == .start(try FaultScenarioDraft.parse(yaml: yaml, flushNegotiated: true)))
    }

    /// A misspelt trigger must not become a fault that fires at once.
    @Test func aStepThatWouldMeanSomethingElseIsRefused() {
        #expect(refusal { try start(#"[{"kind":"powerCut","afterFlush":20}]"#) }?.hasPrefix("step 1: ") == true)
        #expect(refusal { try start(#"[{"waitSeconds":1},{"kind":"powerCut","afterFlushes":null}]"#) }?.hasPrefix("step 2: ") == true)
        #expect(refusal { try start(#"[{"kind":"powerCut","afterFlushes":2,"lieOnFlush":{"keep":50}}]"#) }?.hasPrefix("step 1: ") == true)
        #expect(refusal { try start(#"[{"kind":"powerCut","afterFlushes":2,"lieOnFlush":{"keepPercent":null}}]"#) }?.hasPrefix("step 1: ") == true)
        #expect(refusal { try start(#"[{"kind":"powerCut","afterFlushes":2,"lieOnFlush":null}]"#) }?.hasPrefix("step 1: ") == true)
        #expect(refusal { try start(#"[{"kind":"powerCut"},{"waitSeconds":1}]"#) } == "step 1: powerCut can only be the last step")
        #expect(refusal { try start(#"[{"kind":"ioError","seconds":"5"}]"#) }?.hasPrefix("step 1: ") == true)
        #expect(refusal { try start(#"[{"kind":"ioError","addBadSectors":{"kind":"unreadable","ranges":[{"start":0,"count":1}]}}]"#) } != nil)
        for file in [#"{"path":"/a","length":null}"#, #"{"path":"/a","offset":null,"length":1}"#] {
            #expect(refusal { try start(#"[{"addBadSectors":{"kind":"unreadable","file":\#(file)}}]"#) } == "null in steps: leave the key out instead")
        }
        #expect(refusal { try start("[]") } == "steps must be 1-64 (got 0)")
        #expect(refusal { try start(#"{"kind":"ioError"}"#) } != nil)
    }

    @Test func aNumberThatWouldBeRoundedIsRefused() {
        let message = "numbers in steps must be whole and below 10^15"
        #expect(refusal { try start(#"[{"addBadSectors":{"kind":"unreadable","ranges":[{"start":9007199254740993,"count":1}]}}]"#) } == message)
        #expect(refusal { try start(#"[{"waitSeconds":1.5}]"#) } == message)
        #expect(refusal { try start(#"[{"kind":"powerCut","afterFlushes":2,"lieOnFlush":{"keepPercent":50,"seed":4294967296}}]"#) }?.contains("4294967296") == true)
    }

    // MARK: - Approval

    @Test func onlyThePersonsThingsAskForApproval() throws {
        let cut = try start(#"[{"kind":"powerCut","afterFlushes":1}]"#), hold = try start(#"[{"kind":"hold"}]"#)
        let sectors = try command(#"{"action":"clear_sectors"}"#), create = try command(#"{"action":"create"}"#)
        for command in [cut, hold, sectors, create] {
            #expect(command.needsApproval(owned: false, usb: .none))
            #expect(!command.needsApproval(owned: true, usb: .none))
        }
        #expect(cut.needsApproval(owned: true, usb: .attached))
        #expect(cut.needsApproval(owned: true, usb: .unknown))
        #expect(!hold.needsApproval(owned: true, usb: .attached))
    }

    @Test func anythingUnclearAboutUSBCountsAsAttached() throws {
        func use(_ state: USBRoutingStatus.State) -> FaultCommand.USBUse {
            let device = USBRoutingStatus.Device(registryID: "1", identity: .init(vendor: 1, product: 2, serial: nil, locationID: 0, name: nil),
                                                 destination: nil, rule: nil, hold: nil, state: state, error: nil)
            return .init(.init(ok: true, usbRouting: USBRoutingStatus(me: nil, revision: "r", error: nil, devices: [device])))
        }
        #expect(FaultCommand.USBUse(nil) == .unknown)
        #expect(FaultCommand.USBUse(.init(ok: true)) == .none)
        // v0.19's driver.
        #expect(FaultCommand.USBUse(try JSONDecoder().decode(DriverControl.Response.self, from: Data(#"{"ok":true,"usbTarget":true}"#.utf8))) == .unknown)
        for state in [USBRoutingStatus.State.attaching, .attached, .detaching] { #expect(use(state) == .attached) }
        for state in [USBRoutingStatus.State.observed, .waiting] { #expect(use(state) == .none) }
    }

    // MARK: - Wording

    @Test func onlyACompletedScenarioIsDone() {
        func outcome(_ result: FaultScenarioRun.Result) -> String { FaultScenarioReport.result(vm: "a", result, step: 1, total: 2).outcome }
        #expect(outcome(.finished) == "done" && outcome(.powerCut) == "unverified")  // Its event isn't given here.
        for result in [FaultScenarioRun.Result.cancelled, .triggerNotMet, .vmStopped, .reset, .failed] { #expect(outcome(result) == "failed") }
        let failed = FaultScenarioReport.result(vm: "a", .failed, step: 2, total: 3, failure: "can't write /Users/me/x").message ?? ""
        #expect(!failed.contains("/Users") && failed.contains("step 2/3"))
    }

    @Test func progressHasNoCountdown() throws {
        func progress(_ wait: Int) throws -> String {
            let json = #"{"id":"x","step":1,"total":2,"waitRemainingSeconds":\#(wait)}"#
            return FaultScenarioReport.progress(try JSONDecoder().decode(FaultScenarioStatus.self, from: Data(json.utf8)), phase: .idle)
        }
        #expect(try progress(9) == progress(8) && progress(9) == "step 1/2: waiting")
    }

    // MARK: - Reusing a VM

    /// A fault disk added since `apply` makes the VM another one than declared; without one the
    /// recorded hash is what it was before fault disks.
    @Test func aFaultDiskOrAGuestClockChangesTheRecordedSettings() throws {
        func settings(_ options: String) throws -> String? {
            let line = #"{"name":"a","status":"Stopped","dir":"/a","vmType":"hanalima","config":{"vmType":"hanalima","vmOpts":{"hanalima":{\#(options)}}}}"#
            return PlannerFacts.Made.settings(of: try JSONDecoder().decode(LimaInstance.self, from: Data(line.utf8)))
        }
        let plain = try settings(""), disk = try settings(#""faultDisk":"3f2504e0-4f89-41d3-9a0c-0305e82c3301""#)
        #expect(plain != nil && disk != nil && plain != disk)
        #expect(try settings(#""clipboard":false"#) == plain)
        #expect(try settings(#""clockDivisor":4"#) != plain && settings(#""clockDivisor":1"#) == plain)
    }
}
