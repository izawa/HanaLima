import Foundation
import Testing
@testable import LimaKit

/// Adding, changing and removing a virtual board (docs/30, stage 3C), seen from the guest. Run
/// scripts/build-app.sh first. Alpine by default; `HANALIMA_E2E_TEMPLATE` changes it.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HANALIMA_E2E"] == "1"),
       .enabled(if: ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27,
                "Custom virtio devices require macOS 27 or later"))
struct BoardSetupEndToEndTests {
    @Test(.timeLimit(.minutes(15)))
    func attachReplaceRemove() async throws {
        let vm = "hanalima-e2e-boardset-\(BoardGuest.template)"
        defer { BoardGuest.delete(vm) }
        let guest = try await BoardGuest(vm, board: try BoardDraft.first.definition())
        func boards() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: guest.dir.path).filter { $0.hasPrefix("hanalima-board-") }
        }
        /// The line names, and every sensor's temperature register.
        func look() async throws -> (lines: String, sensors: [String]) {
            let bus = try await guest.findBus()
            var sensors: [String] = []
            for address in BoardDefinition.sensorAddresses {
                sensors.append(try await guest.sh("i2ctransfer -f -y \(bus) w1@\(address) 0 r2 2>/dev/null || true"))
            }
            return (try await guest.sh("gpioinfo"), sensors)
        }
        try await guest.install(command: "i2ctransfer", apk: "i2c-tools", apt: "i2c-tools")
        try await guest.install(command: "gpioinfo", apk: "libgpiod", apt: "gpiod")
        let first = try await look()
        #expect(["BUTTON", "LED", "SENSE"].allSatisfy(first.lines.contains))
        #expect(first.sensors == ["0x0c 0x80", "", "", ""])

        await #expect(throws: BoardSetup.Failure.vmChanged, "not while it runs") {
            try await BoardSetup.remove.apply(to: guest.instance(), client: guest.client)
        }
        let refusal = #expect(throws: DriverControl.Failure.self, "hibernate") {
            _ = try DriverControl.send(.init(op: .hibernate), instanceDir: guest.dir, timeout: 60)
        }
        #expect(refusal?.isRefusal == true && refusal?.description.contains("virtual board") == true)
        #expect(try await guest.sh("echo still here") == "still here")

        try await guest.stop()
        var draft = BoardDraft(try BoardDefinition.load(instanceDir: guest.dir, id: #require(try await guest.instance().boardID)))
        draft.rename(draft.lines[0].id, to: "LAMP")
        draft.removeLine(draft.lines[2].id)
        draft.addSensor()
        draft.sensors[0].celsius = "-25"
        try await BoardSetup.replace(draft.definition()).apply(to: guest.instance(), client: guest.client)
        await #expect(throws: BoardSetup.Failure.vmChanged, "there is one already") {
            try await BoardSetup.attach(draft.definition()).apply(to: guest.instance(), client: guest.client)
        }
        #expect(try boards().count == 1)
        try await guest.start()
        let second = try await look()
        #expect(["LAMP", "SENSE"].allSatisfy(second.lines.contains) && !second.lines.contains("BUTTON"))
        #expect(second.sensors == ["0xf3 0x80", "0x0c 0x80", "", ""])

        try await guest.stop()
        var other = try await guest.instance()
        other.config?["vmOpts"]?["hanalima"]?["board"] = .string(UUID().uuidString)
        let stale = other
        await #expect(throws: BoardSetup.Failure.vmChanged, "the person saw another board") {
            try await BoardSetup.remove.apply(to: stale, client: guest.client)
        }
        let recording = BoardRecording.url(instanceDir: guest.dir)
        try Data("what the guest read".utf8).write(to: recording)
        try await BoardSetup.remove.apply(to: guest.instance(), client: guest.client)
        #expect(!FileManager.default.fileExists(atPath: recording.path))
        #expect(try await guest.instance().hasBoard == false)
        #expect(try boards() == [])
        try await guest.start()
        #expect(try await guest.sh("ls /sys/bus/i2c/devices | wc -l") == "0")
    }
}
