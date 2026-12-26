import Foundation
import Testing
@testable import LimaKit

/// A BME280 that is only a definition (docs/33), read by Linux's own `bmp280` driver. Run
/// scripts/build-app.sh first, and set `HANALIMA_E2E_TEMPLATE` to a guest whose image has the
/// driver, such as ubuntu-lts.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HANALIMA_E2E"] == "1"),
       .enabled(if: BoardGuest.template != "alpine", "Alpine's image has no bmp280 driver"),
       .enabled(if: ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27,
                "Custom virtio devices require macOS 27 or later"))
struct DefinedI2CPartEndToEndTests {
    @Test(.timeLimit(.minutes(10)))
    func linuxReadsADefinedBME280() async throws {
        let vm = "hanalima-e2e-part-\(BoardGuest.template)"
        defer { BoardGuest.delete(vm) }
        let guest = try await BoardGuest(vm, board: BoardDefinition(i2c: [.init(address: 0x48, celsius: 25)], parts: [try BME280.definition()]))
        let bus = try await guest.findBus()
        func ask(_ op: DriverControl.Op, _ change: BoardChange? = nil, run: UUID? = nil) throws -> BoardStatus {
            try #require(try DriverControl.send(.init(op: op, boardRun: run, boardChange: change), instanceDir: guest.dir).board)
        }
        let status = try ask(.boardStatus)
        #expect(status.sensors.map(\.address) == [0x48])
        #expect(status.parts?.map(\.name) == ["BME280"] && status.parts?.first?.values.map(\.value) == [1013, 25, 50])

        func bind() async throws {
            try await guest.sh("""
                modprobe bmp280-i2c
                echo bme280 0x76 > /sys/bus/i2c/devices/i2c-\(bus)/new_device
                udevadm settle
                """)
        }
        try await bind()
        /// °C, hPa and % as the driver computes them.
        func read() async throws -> [Double] {
            let text = try await guest.sh("cd /sys/bus/i2c/devices/\(bus)-0076/iio:device*; cat in_temp_input in_pressure_input in_humidityrelative_input")
            let numbers = text.split(separator: "\n").compactMap { Double($0) }
            try #require(numbers.count == 3, "\(text)")
            return [numbers[0] / 1000, numbers[1] * 10, numbers[2] / 1000]
        }
        var got: [[Double]] = [try await read()], wanted = [[25.0, 1013, 50]]
        for values in [[-40.0, 300, 0], [85, 1100, 100], [21.37, 987.65, 43.21]] {
            for (name, value) in zip(["temperature", "pressure", "humidity"], values) {
                _ = try ask(.boardSet, .value(address: 0x76, name: name, value), run: status.runID)
            }
            got.append(try await read())
            wanted.append(values)
        }
        print("wanted \(wanted)\ngot \(got)")
        for (got, wanted) in zip(got, wanted) {
            #expect(zip(got, wanted).allSatisfy { abs($0 - $1) <= 0.02 }, "\(got) for \(wanted)")
        }
        #expect(throws: DriverControl.Failure.self) { try ask(.boardSet, .value(address: 0x76, name: "temperature", 86), run: status.runID) }

        // What it does is in the recording like any other part's.
        func tape(_ command: DriverControl.Request) throws { _ = try DriverControl.send(command, instanceDir: guest.dir) }
        try await guest.sh("echo 0x76 > /sys/bus/i2c/devices/i2c-\(bus)/delete_device")
        try tape(.init(op: .boardTape, boardRun: status.runID, boardTape: .record))
        try await bind()
        try await Task.sleep(for: .seconds(1))  // As when the real part was recorded.
        _ = try await read()
        try tape(.init(op: .boardTape, boardRun: status.runID, boardTape: .save))
        func requests(_ recording: BoardRecording) -> [String] {
            recording.entries.compactMap { if case .i2c(let messages, _) = $0.item { messages.map { "\($0.direction)" }.joined() } else { nil } }
        }
        #expect(try requests(.load(BoardRecording.url(instanceDir: guest.dir))) == requests(BME280.recording("bme280-recording")))
        #expect(try await guest.sh("dmesg | grep -cE 'bmp280.*(fail|error)|Oops|BUG: ' || true") == "0")
    }
}
