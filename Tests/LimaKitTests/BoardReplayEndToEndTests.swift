import Foundation
import Testing
@testable import LimaKit

/// Records a test in a guest, and has the same test pass from the recording alone (docs/30, stage
/// 4A). Run scripts/build-app.sh first.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HANALIMA_E2E"] == "1"),
       .enabled(if: ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27,
                "Custom virtio devices require macOS 27 or later"))
struct BoardReplayEndToEndTests {
    /// Reads and changes the sensor, asks for one that isn't there, sees a wire's edges, and waits
    /// for a button to be pressed and let go. Nothing here may be killed while it waits for I2C.
    private static let script = """
        cat > /run/i2c <<'X'
        out=$(i2ctransfer -y "$@" 2>&1)  # Its exit status is 0 also after a failure.
        case "$out" in *rror*|*arning*) echo failed;; ?*) echo "$out";; esac
        X
        cat > /run/test <<'X'
        chip=$(gpiodetect | awk '/virtio/{print $1}')
        bus=$1 offset=${2:-0x80}
        gpiomon -n 2 -c $chip --format='%l %e' BUTTON > /run/button 2>&1 & button=$!
        gpiomon -n 2 -c $chip --format='%l %e' SENSE > /run/sense 2>&1 & sense=$!
        sleep 1
        sh /run/i2c $bus w1@0x48 0x00 r2
        sh /run/i2c $bus w3@0x48 0x07 0x00 $offset
        sh /run/i2c $bus w1@0x48 0x00 r2
        sh /run/i2c $bus w1@0x4b 0x00 r2
        gpioset -t 200ms,0 -c $chip LED=1
        wait $sense; cat /run/sense
        wait $button; cat /run/button
        X
        """
    private static let answers = "0x0f 0x80\n0x10 0x00\nfailed\nSENSE 1\nSENSE 2\nBUTTON 1\nBUTTON 2"

    private struct Lab: Sendable {
        let guest: BoardGuest
        let bus: String

        func status() throws -> BoardStatus { try #require(DriverControl.send(.init(op: .boardStatus), instanceDir: guest.dir).board) }

        @discardableResult
        func tape(_ command: BoardTapeCommand) throws -> BoardTapeStatus {
            try #require(DriverControl.send(.init(op: .boardTape, boardRun: status().runID, boardTape: command), instanceDir: guest.dir, timeout: 30).board).tape
        }

        func change(_ change: BoardChange) throws {
            _ = try DriverControl.send(.init(op: .boardSet, boardRun: status().runID, boardChange: change), instanceDir: guest.dir)
        }

        func refuses(_ refusal: BoardTape.Refusal, _ body: () throws -> Void) {
            let failure = #expect(throws: DriverControl.Failure.self) { try body() }
            #expect(failure?.description == refusal.rawValue)
        }

        func run(_ offset: String = "0x80") async throws -> String { try await guest.sh("sh /run/test \(bus) \(offset) 2>/dev/null") }
    }

    private func prepare(_ guest: BoardGuest) async throws -> Lab {
        try await guest.sh(Self.script)
        return Lab(guest: guest, bus: try await guest.findBus())
    }

    @Test(.timeLimit(.minutes(15)))
    func theRecordingIsEnough() async throws {
        let vm = "hanalima-e2e-replay-\(BoardGuest.template)"
        defer { BoardGuest.delete(vm) }
        let gpio = BoardDefinition.GPIO(lines: ["LED", "SENSE", "BUTTON"], wires: [["LED", "SENSE"]])
        let guest = try await BoardGuest(vm, board: BoardDefinition(i2c: [.init(address: 0x48, celsius: 31)], gpio: gpio))
        try await guest.install(command: "gpioinfo", apk: "libgpiod", apt: "gpiod")
        try await guest.install(command: "i2ctransfer", apk: "i2c-tools", apt: "i2c-tools")
        let lab = try await prepare(guest)
        lab.refuses(.missing) { try lab.tape(.replay) }

        // Record, with a person who presses the button once the guest waits for it.
        try lab.tape(.record)
        async let recorded = lab.run()
        while try lab.status().lines[2].trigger != .both { try await Task.sleep(for: .milliseconds(100)) }
        try await Task.sleep(for: .seconds(2))
        try lab.change(.outside(line: 2, high: true))
        try await Task.sleep(for: .milliseconds(300))
        try lab.change(.outside(line: 2, high: false))
        #expect(try await recorded == Self.answers)
        #expect(try lab.tape(.save) == .init(state: .idle))
        let file = BoardRecording.url(instanceDir: guest.dir)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        let recording = try BoardRecording.load(file)

        // The simulation would give other answers now, and failed presses the button.
        try lab.change(.temperature(address: 0x48, celsius: -10))
        #expect(try await lab.guest.sh("i2ctransfer -y \(lab.bus) w1@0x48 0x00 r2") == "0xfb 0x80")
        #expect(try lab.tape(.replay).total == recording.entries.count)
        lab.refuses(.replaying) { try lab.change(.temperature(address: 0x48, celsius: 0)) }
        lab.refuses(.wrongState) { try lab.tape(.record) }
        async let replayed = lab.run()
        // The button is due while the VM is paused.
        try await Task.sleep(for: .seconds(2))
        _ = try DriverControl.send(.init(op: .pause), instanceDir: guest.dir)
        try await Task.sleep(for: .seconds(3))
        _ = try DriverControl.send(.init(op: .resume), instanceDir: guest.dir)
        #expect(try await replayed == Self.answers)
        #expect(try lab.status().tape == .init(state: .replaying, done: recording.entries.count, total: recording.entries.count))

        // One request more than there were.
        #expect(try await guest.sh("sh /run/i2c \(lab.bus) w1@0x48 0x00 r2") == "failed")
        #expect(try #require(lab.status().tape.mismatch).entry == nil)
        #expect(try lab.tape(.endReplay) == .init(state: .idle))
        #expect(try await guest.sh("i2ctransfer -y \(lab.bus) w1@0x48 0x00 r2") == "0xfb 0x80", "the sensor is as it was")

        // One byte that differs: that transfer and everything after it fails.
        try lab.tape(.replay)
        let wrong = Task { try await lab.run("0x81") }
        while try lab.status().tape.mismatch == nil { try await Task.sleep(for: .milliseconds(100)) }
        let mismatch = try #require(try lab.status().tape.mismatch)
        #expect(recording.entries[try #require(mismatch.entry) - 1].item == .i2c([.init(address: 0x48, .write([7, 0, 0x80]))], [.ok([])]))
        guard case .i2c(0, let expected?, let got?) = mismatch.request else { Issue.record("\(mismatch)"); return }
        #expect(expected.bytes == Data([7, 0, 0x80]) && got.bytes == Data([7, 0, 0x81]) && got.differs == 2)
        try await Task.sleep(for: .seconds(2))
        // Its monitors would wait for ever: the lines have stopped, too. They let go all the same.
        let before = try lab.status().lastEvent
        try await Task.sleep(for: .seconds(1))
        #expect(try lab.status().lastEvent == before, "Linux doesn't ask again and again")
        try await guest.sh("pkill gpiomon; pkill gpioset || true; sleep 1")
        let output = try await wrong.value
        #expect(output.hasPrefix("0x0f 0x80\nfailed\nfailed\nfailed"), "\(output)")
        try lab.tape(.endReplay)
        #expect(try lab.status().lines.allSatisfy { $0.direction == .none && $0.trigger == .off })

        // A line in use, a restart, and what becomes of a recording then.
        try await guest.sh("nohup gpiomon -c $(gpiodetect | awk '/virtio/{print $1}') BUTTON >/dev/null 2>&1 </dev/null & sleep 1")
        lab.refuses(.inUse) { try lab.tape(.replay) }
        try await guest.sh("pkill gpiomon; sleep 1")
        try lab.tape(.record)
        try await guest.restart("reboot")
        #expect(try lab.status().tape.lastEnd == .guestRestarted)
        #expect(try BoardRecording.load(file) == recording)

        // A board without the sensor.
        try await guest.stop()
        try guest.write(BoardDefinition(i2c: [], gpio: gpio))
        try await guest.start()
        let bare = try await prepare(guest)
        try bare.tape(.replay)
        #expect(try await bare.run() == Self.answers)
        #expect(try bare.status().tape == .init(state: .replaying, done: recording.entries.count, total: recording.entries.count))
        #expect(try await guest.sh("dmesg | grep -iE 'gpio.*(fail|error|incorrect)|segfault|Oops|BUG: |Unable to handle' || true") == "")

        // Other lines.
        try await guest.stop()
        try guest.write(BoardDefinition(i2c: [], gpio: .init(lines: ["LED", "SENSE", "KEY"], wires: [["LED", "SENSE"]])))
        try await guest.start()
        lab.refuses(.otherBoard) { try lab.tape(.replay) }
        try await guest.stop()
    }
}
