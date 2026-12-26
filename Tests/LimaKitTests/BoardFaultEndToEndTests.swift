import Foundation
import Testing
@testable import LimaKit

/// Puts faults between a guest and its board (docs/30, stage 4B). Run scripts/build-app.sh first.
///
/// No program here may get a signal while it waits for I2C: see chapter 10.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HANALIMA_E2E"] == "1"),
       .enabled(if: ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27,
                "Custom virtio devices require macOS 27 or later"))
struct BoardFaultEndToEndTests {
    private struct Lab: Sendable {
        let guest: BoardGuest
        let bus: String

        func status() throws -> BoardStatus { try #require(DriverControl.send(.init(op: .boardStatus), instanceDir: guest.dir).board) }

        func arm(_ target: BoardFault.Target) throws -> BoardFault {
            let fault = BoardFault(target)
            let answer = try DriverControl.send(.init(op: .boardArm, boardRun: status().runID, boardFault: fault), instanceDir: guest.dir)
            #expect(answer.board?.faults.contains { $0.fault == fault } == true)
            return fault
        }

        func clear(_ fault: BoardFault) throws {
            _ = try DriverControl.send(.init(op: .boardClear, boardRun: status().runID, boardFaultID: fault.id), instanceDir: guest.dir)
        }

        func set(_ line: Int, _ high: Bool) throws {
            _ = try DriverControl.send(.init(op: .boardSet, boardRun: status().runID, boardChange: .outside(line: line, high: high)), instanceDir: guest.dir)
        }

        func tape(_ command: BoardTapeCommand) throws {
            _ = try DriverControl.send(.init(op: .boardTape, boardRun: status().runID, boardTape: command), instanceDir: guest.dir, timeout: 30)
        }

        func events(after last: UInt64) throws -> [BoardEvent] {
            try #require(DriverControl.send(.init(op: .boardTrace, boardRun: status().runID, boardAfter: last), instanceDir: guest.dir).boardEvents)
        }

        /// What `i2ctransfer` says, `failed` for a failure: its exit status is 0 all the same.
        func i2c(_ messages: String, times: Int = 1) async throws -> [String] {
            try await guest.sh("""
                for i in $(seq \(times)); do
                  out=$(i2ctransfer -y \(bus) \(messages) 2>&1) || true
                  case "$out" in *rror*|*arning*) echo failed;; '') echo done;; *) echo $out;; esac
                done
                """).split(separator: "\n").map(String.init)
        }

        /// Has a guest's gpiomon watch SENSE while `body` runs, and returns the edges it saw.
        func edges(_ body: () async throws -> Void) async throws -> [String] {
            try await guest.sh("""
                nohup gpiomon -c \(Self.chip) --format=%e SENSE > /run/edges 2>&1 </dev/null &
                """)
            while try status().lines[1].trigger != .both { try await Task.sleep(for: .milliseconds(100)) }
            try await Task.sleep(for: .milliseconds(500))
            try await body()
            return try await guest.sh("sleep 1; pkill gpiomon; sleep 0.5; cat /run/edges").split(separator: "\n").map(String.init)
        }

        static let chip = "$(gpiodetect | awk '/virtio/{print $1}')"
    }

    private func refuses(_ refusal: String, _ body: () throws -> Void) {
        let failure = #expect(throws: DriverControl.Failure.self) { try body() }
        #expect(failure?.description == refusal)
    }

    @Test(.timeLimit(.minutes(15)))
    func faultsReachTheGuestOnly() async throws {
        let vm = "hanalima-e2e-boardfault-\(BoardGuest.template)"
        defer { BoardGuest.delete(vm) }
        let board = BoardDefinition(i2c: [.init(address: 0x48, celsius: 25), .init(address: 0x49, celsius: 26), .init(address: 0x4A, celsius: 27)], real: [0x4A],
                                    gpio: .init(lines: ["LED", "SENSE", "BUTTON"], wires: [["LED", "SENSE"]]))
        let guest = try await BoardGuest(vm, board: board)
        try await guest.install(command: "gpioinfo", apk: "libgpiod", apt: "gpiod")
        try await guest.install(command: "i2ctransfer", apk: "i2c-tools", apt: "i2c-tools")
        let lab = Lab(guest: guest, bus: try await guest.findBus())

        try await i2c(lab)
        try await gpio(lab)
        try await together(lab)
        #expect(try await guest.sh("dmesg | grep -iE 'gpio.*(fail|error|incorrect)|segfault|Oops|BUG: |Unable to handle' || true") == "")
        try await guest.stop()
    }

    private func i2c(_ lab: Lab) async throws {
        let read = "w1@0x48 0x00 r2"
        // Both reads of the third transfer; the other sensor isn't touched.
        let before = try lab.status().lastEvent
        let replaced = try lab.arm(.i2c(address: 0x48, .replace(Data([0x2D, 0])), from: 3, count: 1))
        refuses("armed") { _ = try lab.arm(.i2c(address: 0x49, .fail, from: 1, count: nil)) }
        refuses("faulted") { try lab.tape(.record) }
        let plain = "0x0c 0x80 0x0d 0x00 0x0c 0x80"
        #expect(try await lab.i2c("\(read) w1@0x49 0x00 r2 \(read)", times: 4) == [plain, plain, "0x2d 0x00 0x0d 0x00 0x2d 0x00", plain])
        #expect(try lab.status().faults.map { [$0.seen, $0.struck] } == [[3, 1]])
        let records = try lab.events(after: before).compactMap { if case .i2c(let record) = $0.kind { record } else { nil } }
        #expect(records.map(\.isInjected) == [false, false, true, false])
        #expect(records.dropFirst(2).first?.messages.compactMap(\.injected) == Array(repeating: .bytes(original: Data([0x0C, 0x80])), count: 2))
        // It has ended: a recording may begin, and nothing can be put in then.
        try lab.tape(.record)
        refuses("tapeInUse") { _ = try lab.arm(.i2c(address: 0x48, .fail, from: 1, count: nil)) }
        try lab.tape(.discard)
        try lab.clear(replaced)
        refuses("gone") { try lab.clear(replaced) }

        // A failure in the middle: what came before it is done, nothing after it is.
        let failing = try lab.arm(.i2c(address: 0x49, .fail, from: 1, count: nil))
        #expect(try await lab.i2c("w3@0x48 0x07 0x00 0x80 w3@0x49 0x07 0x00 0x80 w3@0x48 0x07 0x01 0x00", times: 3) == ["failed", "failed", "failed"])
        #expect(try lab.status().sensors.map(\.offset) == [1, 0])
        #expect(try await lab.i2c(read) == ["0x0d 0x00"])
        #expect(try lab.status().faults.map(\.struck) == [3])
        // Also about a real part, without a USB board: refused before the fault, and nothing is written.
        #expect(try await lab.i2c("w3@0x48 0x07 0x01 0x00 r2@0x49 r2@0x4a") == ["failed"])
        #expect(try lab.status().faults.map(\.struck) == [3] && lab.status().sensors.map(\.offset) == [1, 0])
        try lab.clear(failing)
        #expect(try await lab.i2c("w1@0x49 0x00 r2") == ["0x0d 0x00"])

        let flipped = try lab.arm(.i2c(address: 0x48, .xor(Data([0x80, 0])), from: 1, count: nil))
        #expect(try await lab.i2c(read) == ["0x8d 0x00"])
        #expect(try await lab.i2c("w1@0x48 0x00 r1") == ["0x0d"], "another length")
        try lab.clear(flipped)
    }

    private func gpio(_ lab: Lab) async throws {
        // Nothing but the fault changes: the guest is told all the same.
        let forced = try await lab.edges {
            for high in [true, false, true] {
                let fault = try lab.arm(.gpio(line: 1, high ? .stuck(true) : .invert))
                #expect(try lab.status().lines.map(\.high) == [false, true, false] && !lab.status().lines[1].source)
                try await Task.sleep(for: .milliseconds(200))
                try lab.clear(fault)
                try await Task.sleep(for: .milliseconds(200))
            }
        }
        #expect(forced == ["1", "2", "1", "2", "1", "2"])

        // The other end of the wire has its own value, and SENSE the opposite.
        let inverted = try lab.arm(.gpio(line: 1, .invert))
        #expect(try await lab.guest.sh("""
            nohup gpioset -c \(Lab.chip) LED=1 >/dev/null 2>&1 </dev/null & sleep 1
            gpioget --numeric -c \(Lab.chip) SENSE; pkill gpioset; sleep 0.5; gpioget --numeric -c \(Lab.chip) SENSE
            """) == "0\n1")
        try lab.clear(inverted)

        // Slow enough for Linux to see every edge the right way round.
        let slow = try lab.arm(.gpio(line: 1, .chatter(times: 2, milliseconds: 200)))
        let settling = try await lab.edges {
            try lab.set(1, true)
            try await Task.sleep(for: .milliseconds(1200))
            #expect(try lab.status().lines[1].high)
        }
        #expect(settling == ["1", "2", "1", "2", "1"])
        try lab.clear(slow)

        // May be too fast for that: only what the driver did is certain.
        for milliseconds in [20, 5, 1] {
            let fault = try lab.arm(.gpio(line: 1, .chatter(times: 20, milliseconds: milliseconds)))
            let last = try lab.status().lastEvent
            let high = try !lab.status().lines[1].outside
            let seen = try await lab.edges {
                try lab.set(1, high)
                try await Task.sleep(for: .milliseconds(milliseconds * 40 + 500))
                #expect(try lab.status().lines[1].high == high, "it settles")
            }
            let events = try lab.events(after: last)
            let levels = events.count { if case .level(1, _, .fault) = $0.kind { true } else { false } }
            let interrupts = events.count { if case .interrupt(1) = $0.kind { true } else { false } }
            print("chatter every \(milliseconds) ms: \(levels) changes, \(interrupts) interrupts, gpiomon saw \(seen.count), \(zip(seen, seen.dropFirst()).count { $0 == $1 }) twice the same way")
            #expect(levels == 40)
            try lab.clear(fault)
        }
        try lab.set(1, false)
    }

    /// Both buses are busy, and a line is waited for, while the VM is paused, restarted by force and stopped.
    private func together(_ lab: Lab) async throws {
        let guest = lab.guest
        let busy = """
            nohup sh -c 'while :; do i2ctransfer -y \(lab.bus) w1@0x48 0x00 r2; done' >/dev/null 2>&1 </dev/null &
            nohup gpiomon -c \(Lab.chip) SENSE >/dev/null 2>&1 </dev/null & sleep 1
            """
        let i2c = try lab.arm(.i2c(address: 0x48, .replace(Data([1, 2])), from: 1, count: nil))
        let chatter = try lab.arm(.gpio(line: 1, .chatter(times: 20, milliseconds: 100)))
        try await guest.sh(busy)
        try lab.set(1, true)
        try await Task.sleep(for: .milliseconds(450))
        _ = try DriverControl.send(.init(op: .pause), instanceDir: guest.dir)
        refuses("the VM is paused or stopping") { try lab.clear(i2c) }
        let paused = try lab.status().lastEvent
        try await Task.sleep(for: .seconds(1))
        #expect(try lab.status().lastEvent == paused, "it stands still")
        _ = try DriverControl.send(.init(op: .resume), instanceDir: guest.dir)
        try await Task.sleep(for: .seconds(5))
        #expect(try lab.status().lines[1].high)

        // In the middle of a change that settles.
        try lab.set(1, false)
        try await guest.restart("echo b > /proc/sysrq-trigger")
        #expect(try lab.status().faults.map(\.fault) == [i2c, chatter], "they outlive the guest's restart")
        #expect(try await guest.findBus() == lab.bus)
        #expect(try await lab.i2c("w1@0x48 0x00 r2") == ["0x01 0x02"])
        try await guest.sh(busy)
        try lab.set(1, true)
        try await guest.stop()
        try await guest.start()
        _ = try await guest.findBus()
        #expect(try lab.status().faults.isEmpty)
        #expect(try await lab.i2c("w1@0x48 0x00 r2") == ["0x0c 0x80"])
    }
}
