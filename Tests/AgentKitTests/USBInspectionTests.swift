import Foundation
import LimaKit
import Testing
@testable import AgentKit

@Suite struct USBInspectionTests {
    private let vm1 = USBTarget(instanceDir: "/vm1", machineIdentifier: "AQ==")
    private let vm2 = USBTarget(instanceDir: "/vm2", machineIdentifier: "Ag==")
    private let stick = USBDeviceIdentity(vendor: 0x8564, product: 0x1000, serial: "SECRET13AS", locationID: 0x0321_4400, name: "Stick")
    private let wifi = USBDeviceIdentity(vendor: 0x0411, product: 0x03d1, serial: nil, locationID: 0x0321_4100, name: "WI-U2\t866\nDM")

    private func device(_ id: String, _ identity: USBDeviceIdentity, to destination: USBTarget? = nil, rule: USBRouteDecision.Rule? = nil,
                        hold: USBRouteDecision.Hold? = nil, _ state: USBRoutingStatus.State = .observed, error: String? = nil) -> USBRoutingStatus.Device {
        USBRoutingStatus.Device(registryID: id, identity: identity, destination: destination, rule: rule, hold: hold, state: state, error: error)
    }

    private func inspection(routes: USBRoutes = USBRoutes(), reports: [String: [USBRoutingStatus.Device]] = [:],
                            running: [String] = ["vm1"], unreachable: [String] = [], supported: Bool = true) -> USBInspection {
        USBInspection(supported: supported, routes: .success(routes),
                      reports: reports.mapValues { USBRoutingStatus(me: nil, revision: routes.revision, error: nil, devices: $0) },
                      targets: ["vm1": vm1, "vm2": vm2], running: running, unreachable: unreachable)
    }

    @Test func aBuildThatCannotPassDevicesSaysSo() {
        #expect(inspection(supported: false).text.hasPrefix("# usb unsupported"))
    }

    @Test func noDriverRunningIsNotTheSameAsNoDevice() {
        #expect(inspection(running: []).text.contains("no VM with the HanaLima driver is running"))
        let none = inspection(reports: ["vm1": []]).text
        #expect(none.contains("no device has reached HanaLima") && none.contains("Virtual Machine Accessories"))
        // Every driver silent: nothing is known, so nothing is said about the menu.
        let silent = inspection(unreachable: ["vm1"]).text
        #expect(!silent.contains("no device has reached") && silent.contains("the driver of vm1 doesn't answer"))
    }

    @Test func aDeviceRowHasNoSerialNumberFolderOrDriverError() {
        var routes = USBRoutes(defaultRoute: vm2, rules: [.init(match: stick.serialMatch!, destination: vm1)])
        routes.revision = "ABCDEF01-2345"
        let text = inspection(routes: routes, reports: ["vm1": [
            device("1a", stick, to: vm1, rule: .serial, .attached, error: "attaching: /Users/me/secret"),
            device("2b", wifi, to: vm2, rule: .defaultRoute)]]).text
        let lines = text.split(separator: "\n").map(String.init)
        #expect(lines[0] == "# usb revision=abcdef01 default=vm2 drivers=1")
        #expect(lines.contains("1a\tStick\t8564:1000\tserial,port\tserial\tvm1\tvm1\tattached"))
        // No serial number: only the port tells it apart; its VM isn't running.
        #expect(lines.contains("2b\tWI-U2 866 DM\t0411:03d1\tport\tdefault\tvm2\t-\theld:destinationStopped"))
        #expect(!text.contains("SECRET") && !text.contains("/vm1") && !text.contains("/Users/me"))
        #expect(text.contains("1a: the driver reported an error"))
    }

    @Test func heldStatesSayWhy() {
        let i = inspection(reports: ["vm1": [device("1", stick, hold: .noDefault)],
                                     "vm2": []], running: ["vm1", "vm2"])
        #expect(i.text.contains("\theld:noDefault"))
        // Sent to a running VM whose driver doesn't list it: macOS gave it to another app.
        let other = inspection(reports: ["vm1": [device("1", stick, to: vm2, rule: .serial)], "vm2": []], running: ["vm1", "vm2"])
        #expect(other.text.contains("\theld:notGivenToDestination") && other.text.contains("Unknown Application"))
        let missing = USBTarget(instanceDir: "/gone", machineIdentifier: "Aw==")
        #expect(inspection(reports: ["vm1": [device("1", stick, to: missing, rule: .serial)]]).text.contains("\t?\t-\theld:destinationMissing"))
    }

    @Test func twoDevicesWithOneSerialNumberAreToldApartByPortOnly() {
        var twin = stick
        twin.locationID = 0x0321_4200
        let i = inspection(reports: ["vm1": [device("1", stick, hold: .duplicate), device("2", twin, hold: .duplicate)]])
        #expect(i.rows.allSatisfy { i.matches($0, among: i.rows) == ["port"] })
    }

    @Test func rulesOfAbsentDevicesAreNamedByTheirPlace() {
        let gone = USBRoutes.Match(vendor: 1, product: 2, serial: "HIDDEN")
        let port = USBRoutes.Match(vendor: 3, product: 4, locationID: 0x0100_0000)
        let routes = USBRoutes(rules: [.init(match: stick.serialMatch!, destination: vm1), .init(match: gone, destination: vm2),
                                       .init(match: port, destination: vm1)])
        let text = inspection(routes: routes, reports: ["vm1": [device("1", stick, to: vm1, rule: .serial, .attached)]]).text
        #expect(text.contains("r1\t0001:0002\tserial\tvm2") && text.contains("r2\t0003:0004\tport 0x01000000\tvm1"))
        #expect(!text.contains("r0\t") && !text.contains("HIDDEN"))
        #expect(USBInspection.ruleIndex("r2") == 2 && USBInspection.ruleIndex("x") == nil)
    }

    @Test func aTableNeverSavedHasTheRevisionInitial() {
        #expect(inspection(reports: ["vm1": []]).text.hasPrefix("# usb revision=initial default=- drivers=1"))
    }
}
