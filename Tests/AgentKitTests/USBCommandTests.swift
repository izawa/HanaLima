import Foundation
import LimaKit
import MCPKit
import Testing
@testable import AgentKit

@Suite struct USBCommandTests {
    private func command(_ json: [String: MCPKit.JSONValue]) throws -> USBCommand {
        var json = json
        json["key"] = "k"
        json["revision"] = json["revision"] ?? "abcdef01"
        return try USBCommand(DeviceArguments(.object(json)))
    }

    @Test func eachActionTakesItsOwnArguments() throws {
        #expect(try command(["action": "route", "device": "1a", "vm": "ap"]).action == .route(device: "1a", vm: "ap", bySerial: nil))
        #expect(try command(["action": "route", "device": "1a", "vm": "ap", "match": "port"]).action == .route(device: "1a", vm: "ap", bySerial: false))
        #expect(try command(["action": "inherit", "device": "1a"]).action == .inherit(device: "1a"))
        #expect(try command(["action": "set_default", "vm": "ap"]).action == .setDefault(vm: "ap"))
        #expect(try command(["action": "clear_default"]).action == .setDefault(vm: nil))
        #expect(try command(["action": "retarget", "rule": "r1", "vm": "ap"]).action == .retarget(rule: "r1", vm: "ap"))
        #expect(try command(["action": "forget", "rule": "r1"]).action == .forget(rule: "r1"))
        #expect(try command(["action": "reattach", "device": "1a", "wait": 30]).action == .reattach(device: "1a"))
    }

    @Test func anArgumentThatWouldBeIgnoredIsRefused() {
        #expect(throws: DeviceArguments.Failure.self) { try command(["action": "clear_default", "vm": "ap"]) }
        #expect(throws: DeviceArguments.Failure.self) { try command(["action": "inherit", "device": "1a", "match": "port"]) }
        #expect(throws: DeviceArguments.Failure.self) { try command(["action": "route", "device": "1a"]) }
        #expect(throws: DeviceArguments.Failure.self) { try command(["action": "route", "device": "1a", "vm": "ap", "match": "name"]) }
        #expect(throws: DeviceArguments.Failure.self) { try command(["action": "forget", "rule": "r1", "serial": "x"]) }
        #expect(throws: DeviceArguments.Failure.self) { try command(["action": "attach", "device": "1a"]) }
        #expect(throws: DeviceArguments.Failure.self) { try USBCommand(DeviceArguments(.object(["key": "k", "action": "clear_default"]))) }
    }

    private let vm1 = USBTarget(instanceDir: "/vm1", machineIdentifier: "AQ==")
    private let stick = USBDeviceIdentity(vendor: 0x8564, product: 0x1000, serial: "13AS", locationID: 0x0321_4400, name: "Stick")

    private func inspection(_ routes: USBRoutes, _ devices: [USBRoutingStatus.Device] = []) -> USBInspection {
        USBInspection(supported: true, routes: .success(routes),
                      reports: ["vm1": USBRoutingStatus(me: nil, revision: routes.revision, error: nil, devices: devices)],
                      targets: ["vm1": vm1], running: ["vm1"])
    }

    @Test func theRevisionMustBeTheOneSavedNow() throws {
        var routes = USBRoutes()
        #expect(try inspection(routes).routes(at: "initial") == routes)
        routes.revision = "ABCDEF01-0000"
        #expect(try inspection(routes).routes(at: "abcdef01") == routes)
        #expect(throws: DeviceArguments.Failure.self) { try inspection(routes).routes(at: "initial") }
    }

    @Test func idsAreResolvedAgainstWhatIsReportedNow() throws {
        let gone = USBRoutes.Match(vendor: 1, product: 2, serial: "x")
        let routes = USBRoutes(rules: [.init(match: stick.serialMatch!, destination: vm1), .init(match: gone, destination: vm1)])
        let device = USBRoutingStatus.Device(registryID: "1a", identity: stick, destination: vm1, rule: .serial, hold: nil, state: .attached, error: nil)
        let i = inspection(routes, [device])
        #expect(try i.row("1a").holder == "vm1")
        #expect(throws: DeviceArguments.Failure.self) { try i.row("2b") }
        #expect(try i.absentRule("r1", in: routes).match == gone)
        // r0 is a connected device's rule: changed with route or inherit, not retarget.
        #expect(throws: DeviceArguments.Failure.self) { try i.absentRule("r0", in: routes) }
        #expect(throws: DeviceArguments.Failure.self) { try i.absentRule("r9", in: routes) }
        #expect(try i.target("vm1") == vm1)
        #expect(throws: DeviceArguments.Failure.self) { try i.target("other") }
        // Serial by default; a device without one can't be asked for by serial.
        #expect(try i.bySerial(nil, for: i.row("1a")) && !(try i.bySerial(false, for: i.row("1a"))))
        var bare = device
        bare.identity = USBDeviceIdentity(vendor: 1, product: 1, serial: nil, locationID: 0x0100_0000, name: nil)
        let j = inspection(routes, [bare])
        #expect(try !j.bySerial(nil, for: j.row("1a")))
        #expect(throws: DeviceArguments.Failure.self) { try j.bySerial(true, for: j.row("1a")) }
    }
}
