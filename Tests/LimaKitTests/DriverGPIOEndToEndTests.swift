import Foundation
import Testing
@testable import LimaKit

/// The virtual GPIO lines (docs/30) from a guest, on a board with an I2C sensor: the names, both
/// edges through a wire, two lines waiting at once, a pause, and restarts while interrupts are
/// being waited for. Run scripts/build-app.sh first; it can run along with the I2C one.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HANALIMA_E2E"] == "1"),
       .enabled(if: ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27,
                "Custom virtio devices require macOS 27 or later"))
struct DriverGPIOEndToEndTests {
    @Test(.timeLimit(.minutes(15)))
    func useLines() async throws {
        let vm = "hanalima-e2e-gpio-\(BoardGuest.template)"
        defer { BoardGuest.delete(vm) }
        let guest = try await BoardGuest(vm, board: BoardDefinition(
            i2c: [.init(address: 0x48, celsius: 25)],
            gpio: .init(lines: ["LED", "SENSE", "Relay A", "B", "FREE"], wires: [["LED", "SENSE"], ["B", "Relay A"]])))
        try await guest.install(command: "gpioinfo", apk: "libgpiod", apt: "gpiod")
        try await guest.install(command: "i2ctransfer", apk: "i2c-tools", apt: "i2c-tools")
        print("kernel \(try await guest.sh("uname -r")), \(try await guest.sh("gpioinfo --version | head -1"))")

        let info = try await guest.sh("gpioinfo -c $(\(Self.chip))")
        print(info)
        for (line, name) in ["LED", "SENSE", "Relay A", "B", "FREE"].enumerated() {
            #expect(info.split(separator: "\n").contains { $0.contains("line") && $0.contains(" \(line):") && $0.contains("\"\(name)\"") }, "\(name)")
        }

        // An input reads what its peer drives, and 0 once the peer is let go.
        #expect(try await guest.sh("""
            c=$(\(Self.chip))
            gpioset -t 2s,0 -c $c LED=1 >/dev/null 2>&1 &
            sleep 1; gpioget --numeric -c $c SENSE; gpioget --numeric -c $c B; wait; gpioget --numeric -c $c SENSE
            """) == "1\n0\n0")

        try await checkEdges(guest)
        _ = try DriverControl.send(.init(op: .pause), instanceDir: guest.dir)
        try await Task.sleep(for: .seconds(2))
        _ = try DriverControl.send(.init(op: .resume), instanceDir: guest.dir)
        // The monitors of checkEdges are still waiting.
        #expect(try await guest.sh("\(Self.pulse("LED")); \(Self.pulse("'Relay A'")); sleep 1; sort /run/edges | uniq -c | awk '{$1=$1; print}'")
                == "2 B 1\n2 B 2\n2 SENSE 1\n2 SENSE 2")

        // Programs that end let go of their lines, and others can wait for them again.
        try await guest.sh("pkill gpiomon; sleep 1")
        try await checkEdges(guest)

        // Restarts that don't stop the monitors first, so the driver has to let go of their requests.
        let driver = DriverControl.driverPID(instanceDir: guest.dir)
        try #require(driver != nil)
        for count in 1...3 {
            try await guest.restart("sync; echo b > /proc/sysrq-trigger")
            let log = try String(contentsOf: guest.dir.appending(path: "driver.stderr.log"), encoding: .utf8)
            #expect(log.components(separatedBy: "the guest left 2 GPIO interrupts waiting").count - 1 == count)
            try await checkEdges(guest)
            #expect(try await guest.sh("i2ctransfer -y \(try await guest.findBus()) w1@0x48 0x00 r2") == "0x0c 0x80")
        }
        #expect(DriverControl.driverPID(instanceDir: guest.dir) == driver)
        #expect(try await guest.sh("dmesg | grep -iE 'gpio.*(fail|error|incorrect)|segfault|Oops|BUG: |Unable to handle' || true") == "")

        // Lines without a bus.
        try await guest.stop()
        try guest.write(BoardDefinition(gpio: .init(lines: ["ONLY"])))
        try await guest.start()
        #expect(try await guest.sh("gpioinfo -c $(\(Self.chip))").contains("\"ONLY\""))
        #expect(try await guest.sh("grep -l '^i2c_virtio' /sys/bus/i2c/devices/i2c-*/name 2>/dev/null || true") == "")
        try await guest.stop()
    }

    private static let chip = "gpiodetect | awk '/virtio/{print $1}'"

    /// 1 for long enough that Linux, which reads the line again to name an edge, still sees it.
    private static func pulse(_ line: String) -> String { "gpioset -t 200ms,0 -c $(\(chip)) \(line)=1" }

    /// Leaves two monitors waiting. The second to start hears first.
    private func checkEdges(_ guest: BoardGuest) async throws {
        #expect(try await guest.sh("""
            c=$(\(Self.chip)); : > /run/edges
            for line in SENSE B; do
                nohup gpiomon -c $c --format='%l %e' $line >> /run/edges 2>&1 </dev/null &
                sleep 1
            done
            \(Self.pulse("'Relay A'")); sleep 1; cat /run/edges; echo --
            \(Self.pulse("LED")); sleep 1; cat /run/edges
            """) == "B 1\nB 2\n--\nB 1\nB 2\nSENSE 1\nSENSE 2")
    }
}
