import Foundation
import Testing
@testable import LimaKit

/// The simulated I2C bus (docs/30) from a guest: two TMP117 sensors, a missing part, a transfer
/// that fails in the middle, a pause, a restart. Run scripts/build-app.sh first. Alpine by default;
/// `HANALIMA_E2E_TEMPLATE` changes it, and both may run at once.
///
/// Don't end a guest program that is waiting for I2C (`kill`, `timeout`): some kernels corrupt
/// their memory then (docs/30 chapter 10).
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HANALIMA_E2E"] == "1"),
       .enabled(if: ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27,
                "Custom virtio devices require macOS 27 or later"))
struct DriverI2CEndToEndTests {
    @Test(.timeLimit(.minutes(15)))
    func readSensors() async throws {
        let vm = "hanalima-e2e-i2c-\(BoardGuest.template)"
        defer { BoardGuest.delete(vm) }
        let guest = try await BoardGuest(vm, board: BoardDefinition(i2c: [.init(address: 0x48, celsius: 25), .init(address: 0x49, celsius: -25)]))
        func sh(_ script: String) async throws -> String { try await guest.sh(script) }
        /// With -f: the sensor may belong to a driver.
        func read(_ address: Int, _ bus: String) async throws -> String {
            try await sh("i2ctransfer -f -y \(bus) w1@\(address) 0x00 r2")
        }

        // Before anything is installed: is the sensor's driver part of the image?
        let hasDriver = try await sh("modinfo -n tmp117 2>/dev/null || true") != ""
        print("kernel \(try await sh("uname -r")), tmp117 driver: \(hasDriver)")
        #expect(hasDriver || BoardGuest.template == "alpine")
        try await guest.install(command: "i2ctransfer", apk: "i2c-tools", apt: "i2c-tools")
        var bus = try await guest.findBus()

        #expect(try await sh("i2ctransfer -y \(bus) w1@0x48 0x0f r2") == "0x01 0x17")
        #expect(try await sh("i2ctransfer -y \(bus) w1@0x48 0x00 r2") == "0x0c 0x80")
        #expect(try await sh("i2ctransfer -y \(bus) w1@0x49 0x00 r2") == "0xf3 0x80")
        #expect(try await sh("i2ctransfer -y \(bus) w1@0x48 0x00 r2 w1@0x49 0x00 r2") == "0x0c 0x80\n0xf3 0x80")
        // Zero-length writes: the two sensors answer, nothing else does.
        let found = try await sh("i2cdetect -y -q \(bus) 0x48 0x4b | grep '^40:'")
        #expect(found.split(separator: " ") == ["40:", "48", "49", "--", "--"], "\(found)")

        // i2ctransfer ends with 0 when Linux sent only a part of the messages.
        #expect(try await sh("i2ctransfer -y \(bus) w1@0x48 0x00 r2@0x10 r2@0x48 2>&1 || true").contains("only 1/3"))
        #expect(try await sh("i2ctransfer -y \(bus) w1@0x10 0x00 r2 2>&1 || true").contains("only 0/2"))

        // A missing part, alone and in the middle of a transfer. If the messages came back first
        // one first, this would corrupt the guest's memory (seen on Alpine's 6.18.60).
        let rounds = try await sh("""
            n=0; end=$(($(date +%s) + 15))
            while [ $(date +%s) -lt $end ]; do
                i2ctransfer -y \(bus) w1@0x48 0x00 r2@0x10 r2@0x48 >/dev/null 2>&1 || true
                i2ctransfer -y \(bus) w1@0x10 0x00 r2 >/dev/null 2>&1 || true
                test "$(i2ctransfer -y \(bus) w1@0x49 0x00 r2)" = "0xf3 0x80"
                n=$((n + 1))
            done
            echo $n
            """)
        print("rounds with a failing transfer: \(rounds)")
        #expect(try await sh("dmesg | grep -cE 'segfault|Oops|BUG: |Bad page|corrupt|Unable to handle|unhandled' || true") == "0")

        if hasDriver {
            try await guest.sh("""
                echo tmp117 0x48 > /sys/bus/i2c/devices/i2c-\(bus)/new_device
                echo tmp117 0x49 > /sys/bus/i2c/devices/i2c-\(bus)/new_device
                udevadm settle
                """)
            func iio(_ address: String, _ file: String) -> String { "/sys/bus/i2c/devices/\(bus)-00\(address)/iio:device*/\(file)" }
            #expect(try await sh("cat \(iio("48", "in_temp_raw")) \(iio("49", "in_temp_raw")) \(iio("48", "in_temp_scale"))")
                    == "3200\n-3200\n7.812500")
            try await guest.sh("echo 128 > $(echo \(iio("48", "in_temp_calibbias")))")
            #expect(try await sh("cat \(iio("48", "in_temp_raw"))") == "3328")
        } else {
            try await guest.sh("i2ctransfer -y \(bus) w3@0x48 0x07 0x00 0x80")
        }

        _ = try DriverControl.send(.init(op: .pause), instanceDir: guest.dir)
        _ = try DriverControl.send(.init(op: .resume), instanceDir: guest.dir)
        #expect(throws: DriverControl.Failure.self, "a VM with a board can't be hibernated") {
            try DriverControl.send(.init(op: .hibernate), instanceDir: guest.dir)
        }
        #expect(try await read(0x48, bus) == "0x0d 0x00")

        // The sensors keep their registers across a restart of the guest, and lose them with the VM.
        try await guest.restart("reboot")
        bus = try await guest.findBus()
        #expect(try await read(0x48, bus) == "0x0d 0x00")
        try await guest.stop()
        try await guest.start()
        bus = try await guest.findBus()
        #expect(try await read(0x48, bus) == "0x0c 0x80")
    }
}
