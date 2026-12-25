import Foundation
import Testing
@testable import LimaKit

/// Watching and changing a virtual board from outside (docs/30, stage 3A): the sensor and the
/// lines through the control socket, every event of a busy guest, and restarts that don't wait for
/// the requests in flight. Run scripts/build-app.sh first.
///
/// `HANALIMA_BOARD_BATCH=1` makes the driver leave the rest of a queue for later after each
/// element, which a guest can hardly bring about. Both may run at once.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HANALIMA_E2E"] == "1"),
       .enabled(if: ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27,
                "Custom virtio devices require macOS 27 or later"))
struct DriverBoardControlEndToEndTests {
    private static let batch = ProcessInfo.processInfo.environment["HANALIMA_BOARD_BATCH"]
    private static let button = 2

    @Test(.timeLimit(.minutes(15)))
    func watchAndChange() async throws {
        let vm = "hanalima-e2e-bctl-\(BoardGuest.template)\(Self.batch ?? "")"
        defer { BoardGuest.delete(vm) }
        let guest = try await BoardGuest(vm, board: BoardDefinition(
            i2c: [.init(address: 0x48, celsius: 25)], gpio: .init(lines: ["LED", "SENSE", "BUTTON"], wires: [["LED", "SENSE"]])))
        try await guest.install(command: "gpioinfo", apk: "libgpiod", apt: "gpiod")
        try await guest.install(command: "i2ctransfer", apk: "i2c-tools", apt: "i2c-tools")
        try await guest.install(command: "python3", apk: "python3", apt: "python3")
        func ask(_ op: DriverControl.Op, _ change: BoardChange? = nil, run: UUID? = nil, after: UInt64? = nil) throws -> DriverControl.Response {
            try DriverControl.send(.init(op: op, boardRun: run, boardChange: change, boardAfter: after), instanceDir: guest.dir)
        }
        var bus = try await guest.findBus()
        let first = try #require(try ask(.boardStatus).board), run = first.runID
        #expect(first.sensors.map(\.reading) == [25])
        #expect(first.lines.map(\.name) == ["LED", "SENSE", "BUTTON"])

        // The temperature.
        let before = first.lastEvent
        let set = try ask(.boardSet, .temperature(address: 0x48, celsius: -10.5), run: run)
        #expect(set.board?.sensors.first?.reading == -10.5)
        #expect(try await guest.sh("i2ctransfer -y \(bus) w1@0x48 0x00 r2") == "0xfa 0xc0")

        // A button that isn't there.
        try await guest.sh("nohup gpiomon -c $(\(Self.chip)) --format='%l %e' BUTTON > /run/edges 2>&1 </dev/null & sleep 1")
        for high in [true, false] {
            _ = try ask(.boardSet, .outside(line: Self.button, high: high), run: run)
            try await Task.sleep(for: .milliseconds(300))
        }
        #expect(try await guest.sh("cat /run/edges") == "BUTTON 1\nBUTTON 2")
        let kinds = try #require(try ask(.boardTrace, run: run, after: before).boardEvents).map(\.kind)
        let read = kinds.compactMap { kind -> I2CRecord? in if case .i2c(let record) = kind { record } else { nil } }
        #expect(read.contains { $0.messages.map { Array($0.data) } == [[0], [0xFA, 0xC0]] })
        #expect(kinds.filter { [.level(line: 2, high: true, cause: .outside), .interrupt(line: 2), .level(line: 2, high: false, cause: .outside)].contains($0) }
                == [.level(line: 2, high: true, cause: .outside), .interrupt(line: 2), .level(line: 2, high: false, cause: .outside), .interrupt(line: 2)])

        // What must be refused.
        func refused(_ change: BoardChange, _ run: UUID, _ comment: Comment) {
            #expect(throws: DriverControl.Failure.self, comment) { try ask(.boardSet, change, run: run) }
        }
        refused(.outside(line: 2, high: true), UUID(), "another run")
        refused(.outside(line: 9, high: true), run, "no such line")
        refused(.temperature(address: 0x48, celsius: 1000), run, "out of range")
        try await guest.sh("nohup gpioset -t 3s,0 -c $(\(Self.chip)) LED=1 >/dev/null 2>&1 </dev/null & sleep 1")
        refused(.outside(line: 1, high: false), run, "an output drives it")
        _ = try DriverControl.send(.init(op: .pause), instanceDir: guest.dir)
        refused(.outside(line: 2, high: true), run, "paused")
        _ = try DriverControl.send(.init(op: .resume), instanceDir: guest.dir)
        _ = try ask(.boardSet, .outside(line: 2, high: true), run: run)

        // Everything a busy guest does arrives.
        try await guest.sh(Self.installLoad(bus))
        var last = try #require(try ask(.boardStatus).board).lastEvent, seen = 0, lost = 0, largest = 0
        async let load = guest.sh("python3 /run/load.py 15")
        let end = ContinuousClock.now + .seconds(17)
        while ContinuousClock.now < end {
            let batch = try #require(try ask(.boardTrace, run: run, after: last).boardEvents)
            if let next = batch.first?.sequence { lost += Int(next - last - 1) }
            seen += batch.count
            largest = max(largest, batch.count)
            last = batch.last?.sequence ?? last
            if batch.count < BoardTrace.maxBatch { try await Task.sleep(for: .milliseconds(100)) }
        }
        let rate = try #require(Int(try await load))
        print("\(rate) I2C transfers/s watched, \(try await guest.sh("python3 /run/load.py 8")) unwatched; \(seen) events, \(largest) at most in 100 ms")
        #expect(lost == 0)
        #expect(seen >= rate * 14)

        // Restarts in the middle of all that.
        let driver = DriverControl.driverPID(instanceDir: guest.dir)
        try #require(driver != nil)
        if let batch = Self.batch {
            let environment = try await ProcessRunner(executableURL: URL(filePath: "/bin/ps"), environment: [:]).run(["eww", "-o", "command=", "-p", "\(driver!)"]).stdoutString
            #expect(environment.contains("HANALIMA_BOARD_BATCH=\(batch)"))
        }
        for round in 1...4 {
            try await guest.sh(Self.installLoad(bus))
            try await guest.sh("""
                c=$(\(Self.chip))
                nohup python3 /run/load.py 600 >/dev/null 2>&1 </dev/null &
                nohup gpiomon -c $c SENSE >/dev/null 2>&1 </dev/null &
                nohup gpioset -t 1ms -c $c LED=1 >/dev/null 2>&1 </dev/null &
                sleep 2
                """)
            let recent = try #require(try ask(.boardStatus).board).lastEvent - 200
            let busy = try #require(try ask(.boardTrace, run: run, after: recent).boardEvents).map(\.kind)
            #expect(busy.contains { if case .i2c = $0 { true } else { false } }, "the I2C bus is busy, round \(round)")
            #expect(busy.contains(.interrupt(line: 1)), "the lines are busy, round \(round)")
            try await guest.restart("sync; echo b > /proc/sysrq-trigger")
            bus = try await guest.findBus()
            #expect(try await guest.sh("i2ctransfer -y \(bus) w1@0x48 0x00 r2") == "0xfa 0xc0")
            #expect(try await guest.sh("gpioget --numeric -c $(\(Self.chip)) BUTTON") == "1")
        }
        #expect(DriverControl.driverPID(instanceDir: guest.dir) == driver)
        #expect(try #require(try ask(.boardTrace, run: UUID(), after: .max).boardEvents).isEmpty == false, "another run's number doesn't count")

        // Stopped, all of it goes back to the definition.
        try await guest.stop()
        try await guest.start()
        let again = try #require(try ask(.boardStatus).board)
        #expect(again.runID != run && again.sensors == first.sensors && again.lines.allSatisfy { !$0.outside })
        try await guest.stop()
    }

    private static let chip = "gpiodetect | awk '/virtio/{print $1}'"

    /// Reads the temperature as fast as it can for some seconds, and prints transfers per second.
    private static func installLoad(_ bus: String) -> String {
        """
        modprobe i2c-dev
        cat > /run/load.py <<'END'
        import fcntl, os, sys, time
        fd = os.open("/dev/i2c-\(bus)", os.O_RDWR)
        fcntl.ioctl(fd, 0x0706, 0x48)  # I2C_SLAVE_FORCE
        seconds, count, end = int(sys.argv[1]), 0, time.time() + int(sys.argv[1])
        while time.time() < end:
            os.write(fd, b"\\0"); os.read(fd, 2); count += 2
        print(count // seconds)
        END
        """
    }
}
