import Foundation
import Testing
@testable import LimaKit

/// A BH1750 that is only a definition (docs/33, chapter 18), read by Linux's own `bh1750` driver.
/// Run scripts/build-app.sh first, and set `HANALIMA_E2E_TEMPLATE` to a guest whose image has the
/// driver, such as ubuntu-lts.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HANALIMA_E2E"] == "1"),
       .enabled(if: BoardGuest.template != "alpine", "Alpine's image has no bh1750 driver"),
       .enabled(if: ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27,
                "Custom virtio devices require macOS 27 or later"))
struct CommandI2CPartEndToEndTests {
    @Test(.timeLimit(.minutes(10)))
    func linuxReadsADefinedBH1750() async throws {
        let vm = "hanalima-e2e-command-\(BoardGuest.template)"
        defer { BoardGuest.delete(vm) }
        let part = try I2CPartDefinition.load(BME280.file.deletingLastPathComponent().appending(path: "BH1750.yaml")), board = BoardDefinition(parts: [part])
        let guest = try await BoardGuest(vm, board: board)
        let bus = try await guest.findBus()
        func ask(_ op: DriverControl.Op, _ change: BoardChange? = nil, run: UUID? = nil) throws -> BoardStatus {
            try #require(try DriverControl.send(.init(op: op, boardRun: run, boardChange: change), instanceDir: guest.dir).board)
        }
        let status = try ask(.boardStatus)
        try await guest.sh("""
            modprobe bh1750
            echo bh1750 0x23 > /sys/bus/i2c/devices/i2c-\(bus)/new_device
            udevadm settle
            """)
        /// lx, with the integration time that Linux gives in seconds.
        func read(_ time: String) async throws -> Double {
            let text = try await guest.sh("cd /sys/bus/i2c/devices/\(bus)-0023/iio:device*; echo \(time) > in_illuminance_integration_time; cat in_illuminance_raw in_illuminance_scale")
            let numbers = text.split(separator: "\n").compactMap { Double($0) }
            try #require(numbers.count == 2, "\(text)")
            return numbers[0] * numbers[1]
        }
        // 31, 69 and 254 times 1.74 ms, and a new light each time: an old value would show.
        for (time, setting) in [("0.053940", 31.0), ("0.120060", 69), ("0.441960", 254)] {
            for lux in [0, 54612, 12.5, 321] {
                _ = try ask(.boardSet, .value(address: 0x23, name: "illuminance", lux), run: status.runID)
                let got = try await read(time)
                print("\(setting): \(lux) lx as \(got)")
                // Half a step of the part, and the digits that Linux leaves out of the scale.
                // At 254 the count of the bright light stops at 65535.
                let lux = min(lux, 65535 / 1.2 * 69 / setting)
                #expect(abs(got - lux) <= 0.5 / 1.2 * 69 / setting + lux * 1e-4, "\(got) for \(lux)")
            }
        }

        // The log tells of the same values, and of a program that doesn't wait.
        try await guest.sh("""
            echo 0x23 > /sys/bus/i2c/devices/i2c-\(bus)/delete_device
            command -v python3 >&2
            python3 - <<'EOF'
            import fcntl, os
            f = os.open('/dev/i2c-\(bus)', os.O_RDWR)
            fcntl.ioctl(f, 0x703, 0x23)
            os.write(f, b'\\x20')
            os.read(f, 2)
            EOF
            """)
        var log = BoardLog(board: board)
        while true {
            let answer = try DriverControl.send(.init(op: .boardTrace, boardRun: status.runID, boardAfter: log.last), instanceDir: guest.dir)
            let events = answer.boardEvents ?? []
            log.add(events, status: try #require(answer.board))
            if events.isEmpty { break }
        }
        let reads: [(values: [I2CDecoder.Value], isEarly: Bool)] = log.rows.flatMap { row -> [([I2CDecoder.Value], Bool)] in
            guard case .event(let entry) = row else { return [] }
            return entry.meanings.compactMap { if case .reading(let values, let isEarly) = $0 { (values, isEarly) } else { nil } }
        }
        #expect(reads.count == 13 && reads.dropLast().allSatisfy { !$0.isEarly && $0.values.count == 1 }, "\(reads)")
        #expect(reads.last?.isEarly == true)
        #expect(try await guest.sh("dmesg | grep -cE 'bh1750.*(fail|error)|Oops|BUG: ' || true") == "0")

        // An older version refuses the VM instead of passing the part's traffic to a real one.
        let older = URL(filePath: "/Applications/HanaLima.app")
        guard Bundle(url: older)?.infoDictionary?["CFBundleShortVersionString"] as? String == "0.32.1" else { return }
        try await guest.stop()
        let client = LimaClient(limactlURL: LimaClient.locate()!, environment: ProcessInfo.processInfo.environment.merging(
            ["LIMA_DRIVERS_PATH": older.appending(path: "Contents/Helpers/HanaLimaDriver.app/Contents/MacOS").path]) { $1 })
        var said = ""
        do {
            for try await entry in client.start(vm) { said += "\(entry)\n" }
            Issue.record("it started")
        } catch {
            said += "\(error)"
        }
        #expect(try await guest.instance().status != .running)
        #expect(said.contains("version 3 is not supported"), "\(said)")
    }
}
