import Foundation
import Synchronization
import Testing
@testable import LimaKit

/// Real I2C parts in a guest (docs/30, stage 5C). Run scripts/build-app.sh first.
///
/// Ends no guest program that waits for I2C by a signal: some kernels corrupt their memory then
/// (docs/30 chapter 10). The restarts here give the guest no time to send any.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HANALIMA_E2E"] == "1"),
       .enabled(if: ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27,
                "Custom virtio devices require macOS 27 or later"))
struct DriverUSBBoardEndToEndTests {
    private struct Lab: Sendable {
        let guest: BoardGuest
        let bus: String
        static let board = BoardDefinition(i2c: [.init(address: 0x48, celsius: 25)],
                                           gpio: .init(lines: ["LED", "BUTTON", "OUT", "SENSE"],
                                                       pins: ["LED": .gp14, "BUTTON": .gp15, "OUT": .gp26, "SENSE": .gp27]))

        /// A VM with one simulated sensor that uses the USB board `serial`, by a table of its own
        /// in place of the person's.
        init(_ vm: String, serial: String, board: BoardDefinition = Self.board, routes folder: URL, environment: [String: String] = [:]) async throws {
            let environment = environment.merging(["HANALIMA_BOARD_ROUTES": folder.path]) { $1 }
            guest = try await BoardGuest(vm, board: board, environment: environment)
            try await guest.install(command: "i2ctransfer", apk: "i2c-tools", apt: "i2c-tools")
            try await guest.install(command: "gpiomon", apk: "libgpiod", apt: "gpiod")
            try await guest.stop()
            var routes = BoardRoutes()
            routes.assign(serial, to: try #require(USBTarget(instanceDir: guest.dir)))
            try routes.save(support: folder)
            try await guest.start()
            bus = try await guest.findBus()
            for _ in 0..<50 where try status().hardware?.state != .connected { try await Task.sleep(for: .milliseconds(100)) }
            try #require(try status().hardware == .init(serial: serial, state: .connected))
        }

        /// A fault on the real part, for one transfer.
        func arm(_ kind: BoardFault.I2CKind, at address: UInt8 = 0x6B) throws {
            let fault = BoardFault(.i2c(address: address, kind, from: 1, count: 1))
            _ = try DriverControl.send(.init(op: .boardArm, boardRun: status().runID, boardFault: fault), instanceDir: guest.dir)
        }

        func ask(_ op: DriverControl.Op, tape: BoardTapeCommand? = nil) throws -> DriverControl.Response {
            let run = op == .boardStatus ? nil : try status().runID
            return try DriverControl.send(.init(op: op, boardRun: run, boardTape: tape), instanceDir: guest.dir, timeout: 30)
        }

        func status() throws -> BoardStatus { try #require(DriverControl.send(.init(op: .boardStatus), instanceDir: guest.dir).board) }

        /// i2ctransfer ends with 0 also when Linux sent only a part of the messages.
        func transfer(_ messages: String) async throws -> String { try await guest.sh("i2ctransfer -y \(bus) \(messages) 2>&1 || true") }

        /// What the guest's gpiomon sees of `line` while `body` runs, one word for each edge.
        func edges(of line: String, _ options: String = "", _ body: () async throws -> Void) async throws -> [String] {
            try await guest.sh("""
                nohup gpiomon -c $(gpiodetect | awk '/virtio/{print $1}') \(options) --format=%e \(line) > /run/edges 2>&1 </dev/null &
                echo $! > /run/gpiomon; sleep 1
                """)
            try await body()
            return try await guest.sh("sleep 0.5; kill $(cat /run/gpiomon); sleep 0.5; cat /run/edges").split(separator: "\n").map(String.init)
        }

        /// Runs `gpioset` until `body` is done. `options` can have it change the lines by itself.
        func holding(_ lines: String, _ options: String = "", _ body: () async throws -> Void) async throws {
            try await guest.sh("""
                nohup gpioset \(options) -c $(gpiodetect | awk '/virtio/{print $1}') \(lines) > /run/gpioset.log 2>&1 </dev/null &
                echo $! > /run/gpioset; sleep 0.5
                """)
            try await body()
            try await guest.sh("kill $(cat /run/gpioset) || true; sleep 0.3")
        }

        func get(_ line: String) async throws -> String {
            try await guest.sh("gpioget --numeric -c $(gpiodetect | awk '/virtio/{print $1}') \(line) 2>&1 || true")
        }

        func line(_ index: Int) throws -> BoardStatus.Line { try status().lines[index] }

        func readsBoth() async throws {
            #expect(try await transfer("w1@0x6b 0x00 r1") == "0x05")
            #expect(try await transfer("w1@0x48 0x0f r2") == "0x01 0x17")
        }
    }

    private static func folder() -> URL { FileManager.default.temporaryDirectory.appending(path: "board-routes-\(UUID().uuidString)") }

    private static func crashes() -> Set<String> {
        let reports = URL.homeDirectory.appending(path: "Library/Logs/DiagnosticReports")
        return Set((try? FileManager.default.contentsOfDirectory(atPath: reports.path))?.filter { $0.hasPrefix("lima-driver-hanalima") } ?? [])
    }

    /// The definition stays with a part that is marked, and the USB board's answers (docs/33).
    @Test(.timeLimit(.minutes(10)))
    func aMarkedPartIsTheRealOne() async throws {
        let vm = "hanalima-e2e-marked-\(BoardGuest.template)"
        let fake = try FakeUSBBoard(), folder = Self.folder()
        defer {
            BoardGuest.delete(vm)
            try? FileManager.default.removeItem(at: folder)
            fake.close()
        }
        func board(real: [UInt8]?) throws -> BoardDefinition {
            BoardDefinition(i2c: [.init(address: 0x48, celsius: 25), .init(address: 0x49, celsius: 25)], parts: [try BME280.definition()], real: real)
        }
        let lab = try await Lab(vm, serial: FakeUSBBoard.serial, board: board(real: [0x49, 0x76]), routes: folder, environment: ["HANALIMA_BOARD_PORT": fake.path])
        #expect(try lab.status().sensors.map(\.address) == [0x48] && lab.status().parts == [])
        #expect(try await lab.transfer("w1@0x48 0x0f r2") == "0x01 0x17")
        #expect(try await lab.transfer("w1@0x49 0x0f r2") == "0x05 0x05")
        #expect(try await lab.transfer("w1@0x76 0xd0 r1") == "0x05")
        #expect(try lab.status().faultableParts == [0x48, 0x49, 0x76])

        try await lab.guest.stop()
        try lab.guest.write(board(real: nil))
        try await lab.guest.start()
        _ = try await lab.guest.findBus()  // Loads i2c-dev again.
        let simulated = [try await lab.transfer("w1@0x49 0x0f r2"), try await lab.transfer("w1@0x76 0xd0 r1")]
        #expect(simulated == ["0x01 0x17", "0x60"])
    }

    /// A real BME280 at the RP2040-Zero with the serial number `HANALIMA_ZERO_BME280` (docs/31, chapter 3), then its
    /// definition, read by the same driver. Alpine has no such driver.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HANALIMA_ZERO_BME280"] != nil && BoardGuest.template != "alpine"), .timeLimit(.minutes(10)))
    func switchesFromARealBME280() async throws {
        let serial = try #require(ProcessInfo.processInfo.environment["HANALIMA_ZERO_BME280"])
        let vm = "hanalima-e2e-realpart-\(BoardGuest.template)", folder = Self.folder()
        defer {
            BoardGuest.delete(vm)
            try? FileManager.default.removeItem(at: folder)
        }
        func board(real: [UInt8]?) throws -> BoardDefinition { BoardDefinition(i2c: [], parts: [try BME280.definition()], real: real) }
        let lab = try await Lab(vm, serial: serial, board: board(real: [0x76]), routes: folder)
        /// °C, hPa and % as the driver computes them.
        func read() async throws -> [Double] {
            let text = try await lab.guest.sh("""
                modprobe bmp280-i2c
                echo bme280 0x76 > /sys/bus/i2c/devices/i2c-\(lab.bus)/new_device
                udevadm settle; sleep 1
                cd /sys/bus/i2c/devices/\(lab.bus)-0076/iio:device*; cat in_temp_input in_pressure_input in_humidityrelative_input
                """)
            let numbers = text.split(separator: "\n").compactMap { Double($0) }
            try #require(numbers.count == 3, "\(text)")
            return [numbers[0] / 1000, numbers[1] * 10, numbers[2] / 1000]
        }
        #expect(try lab.status().parts == [])
        _ = try lab.ask(.boardTape, tape: .record)
        let real = try await read()
        _ = try lab.ask(.boardTape, tape: .save)
        let recording = try BoardRecording.load(BoardRecording.url(instanceDir: lab.guest.dir))
        let compared = try #require(recording.comparisons(with: board(real: nil)).first)
        print("real: \(real)\ncompared \(compared.compared) of \(compared.messages), expected \(compared.expected), other \(compared.rows)")
        #expect(real != [25, 1013, 50] && (0...50).contains(real[0]) && (850...1100).contains(real[1]) && (0...100).contains(real[2]))
        #expect(compared.compared == compared.messages && compared.rows.isEmpty)

        try await lab.guest.stop()
        try lab.guest.write(board(real: nil))
        try await lab.guest.start()
        #expect(try await lab.guest.findBus() == lab.bus)
        let simulated = try await read()
        print("simulated: \(simulated)")
        #expect(zip(simulated, [25, 1013, 50]).allSatisfy { abs($0 - $1) <= 0.02 })
    }

    /// A real BH1750 at the board (of either kind) with the serial number `HANALIMA_ZERO_BH1750`, read by Linux's own driver, against
    /// its definition. It needs a steady light of 10 to 14000 lx, where nothing stops at 0xFFFF, and the board for itself: no other test of a Zero with it.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HANALIMA_ZERO_BH1750"] != nil && BoardGuest.template != "alpine"), .timeLimit(.minutes(10)))
    func comparesARealBH1750() async throws {
        let serial = try #require(ProcessInfo.processInfo.environment["HANALIMA_ZERO_BH1750"])
        let vm = "hanalima-e2e-reallight-\(BoardGuest.template)", folder = Self.folder()
        defer {
            BoardGuest.delete(vm)
            try? FileManager.default.removeItem(at: folder)
        }
        let part = try I2CPartDefinition.load(BME280.file.deletingLastPathComponent().appending(path: "BH1750.yaml"))
        let lab = try await Lab(vm, serial: serial, board: BoardDefinition(i2c: [], parts: [part], real: [0x23]), routes: folder)
        #expect(try lab.status().parts == [])
        _ = try lab.ask(.boardTape, tape: .record)
        // lx at each integration time that the simulated part is read with too. The last one is what the part starts with: it stays.
        let text = try await lab.guest.sh("""
            modprobe bh1750
            echo bh1750 0x23 > /sys/bus/i2c/devices/i2c-\(lab.bus)/new_device
            udevadm settle
            cd /sys/bus/i2c/devices/\(lab.bus)-0023/iio:device*
            for time in 0.053940 0.441960 0.120060; do
              echo $time > in_illuminance_integration_time
              for n in 1 2 3; do echo $(cat in_illuminance_raw in_illuminance_scale); done
            done
            """)
        _ = try lab.ask(.boardTape, tape: .save)
        let lux = text.split(separator: "\n").map { $0.split(separator: " ").compactMap { Double($0) }.reduce(1, *) }
        let recording = try BoardRecording.load(BoardRecording.url(instanceDir: lab.guest.dir))
        let compared = try #require(recording.comparisons(with: BoardDefinition(parts: [part])).first)
        for entry in recording.entries { print(Double(entry.time) / 1e6, entry.item) }
        print("real: \(text)\n\(lux) lx\ncompared \(compared.compared) of \(compared.messages), expected \(compared.expected), other \(compared.rows)")
        try #require(lux.count == 9)
        // The light may flicker, but a wrong time or scale is a factor of 2 or 4.
        #expect(lux.allSatisfy { $0 > 10 && $0 < lux[8] * 1.3 && $0 > lux[8] * 0.7 })
        #expect(compared.compared == compared.messages && compared.rows.isEmpty)
        #expect(try lab.status().hardware?.partAddresses.contains(0x23) == true)
    }

    /// The board passes every address on: a fault can be about a part that has answered the
    /// guest, and ends when the board was away.
    @Test(.timeLimit(.minutes(10)))
    func learnsTheParts() async throws {
        let vm = "hanalima-e2e-parts-\(BoardGuest.template)"
        let fake = try FakeUSBBoard(), folder = Self.folder()
        defer {
            BoardGuest.delete(vm)
            try? FileManager.default.removeItem(at: folder)
            fake.close()
        }
        let lab = try await Lab(vm, serial: FakeUSBBoard.serial, routes: folder, environment: ["HANALIMA_BOARD_PORT": fake.path])
        fake.missing.withLock { $0 = [0x4A] }
        #expect(try await lab.transfer("w1@0x4a 0x00 r1").contains("only 0/2"))
        #expect(throws: (any Error).self) { try lab.arm(.fail) }
        #expect(try lab.status().hardware?.partAddresses == [])
        try await lab.readsBoth()
        #expect(try lab.status().faultableParts == [0x48, 0x6B])
        // Real parts don't stop with the VM.
        #expect(throws: DriverControl.Failure.self) { try lab.ask(.pause) }

        func reconnect() async throws {
            for (behavior, state) in [(FakeUSBBoard.Behavior.dead, USBBoard.State.unusable), (.answers, .connected)] {
                fake.behavior.withLock { $0 = behavior }
                for _ in 0..<100 where try lab.status().hardware?.state != state { try await Task.sleep(for: .milliseconds(50)) }
                try #require(try lab.status().hardware?.state == state)
            }
        }
        try lab.arm(.fail)
        #expect(try lab.status().faults.count == 1)
        try await reconnect()
        #expect(try lab.status().faults.isEmpty && lab.status().hardware?.partAddresses == [])
        #expect(try #require(lab.ask(.boardTrace).boardEvents).contains { if case .cleared = $0.kind { true } else { false } })
        try await lab.readsBoth()

        // Nor does it keep a recording from starting, when nobody has asked for anything since.
        try lab.arm(.fail)
        let run = try lab.status().runID, hellos = fake.hellos.withLock(\.self)
        fake.behavior.withLock { $0 = .dead }
        try await Task.sleep(for: .seconds(2))
        fake.behavior.withLock { $0 = .answers }
        for _ in 0..<100 where fake.hellos.withLock(\.self) == hellos { try await Task.sleep(for: .milliseconds(50)) }
        let answer = try DriverControl.send(.init(op: .boardTape, boardRun: run, boardTape: .record), instanceDir: lab.guest.dir, timeout: 30)
        #expect(answer.board?.tape.state == .recording && answer.board?.faults.isEmpty == true)
    }

    /// The pins of the board, with a wire from GPIO 26 (OUT) to 27 (SENSE).
    @Test(.timeLimit(.minutes(15)))
    func drivesPins() async throws {
        let vm = "hanalima-e2e-pins-\(BoardGuest.template)"
        let fake = try FakeUSBBoard(), crashes = Self.crashes(), folder = Self.folder()
        defer {
            BoardGuest.delete(vm)
            try? FileManager.default.removeItem(at: folder)
            fake.close()
        }
        let lab = try await Lab(vm, serial: FakeUSBBoard.serial, routes: folder, environment: ["HANALIMA_BOARD_PORT": fake.path])
        func outputs() -> [Int: Bool] { fake.outputs.withLock(\.self) }
        func waitForRelease() async throws {
            for _ in 0..<300 where !outputs().isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            #expect(outputs() == [:])
        }
        try await Self.drivesWiredPins(lab)
        try await lab.holding("OUT=1 LED=1") { #expect(outputs() == [0: true, 2: true]) }
        #expect(outputs() == [:])
        // Not the pins that only parts may drive, from the guest or by a person.
        #expect(try await lab.guest.sh("gpioset -t 0 -c $(gpiodetect | awk '/virtio/{print $1}') BUTTON=1 2>&1 && echo set || true") != "set")
        let run = try lab.status().runID
        for line in 0..<4 {
            #expect(throws: DriverControl.Failure.self) {
                try DriverControl.send(.init(op: .boardSet, boardRun: run, boardChange: .outside(line: line, high: true)), instanceDir: lab.guest.dir)
            }
        }

        // While a change waits for the board: the driver answers others, and an interrupt gets
        // through. A recording can't begin.
        let seen = try await lab.edges(of: "BUTTON") {
            fake.behavior.withLock { $0 = .waits(0.9) }
            async let held: Void = lab.holding("OUT=1") {}
            try await fake.waitForTransfer()
            let start = ContinuousClock.now, before = try lab.status()
            #expect(before.runID == run)
            fake.change(1)
            try await Task.sleep(for: .milliseconds(100))
            let events = try #require(DriverControl.send(.init(op: .boardTrace, boardRun: run, boardAfter: before.lastEvent), instanceDir: lab.guest.dir).boardEvents)
            #expect(events.map(\.kind).contains(.interrupt(line: 1)))
            #expect(throws: DriverControl.Failure.self) { try lab.ask(.boardTape, tape: .record) }
            #expect(ContinuousClock.now - start < .milliseconds(400))
            try await held
            try await waitForRelease()
            fake.behavior.withLock { $0 = .answers }
            // Linux reads the level to tell which edge it was, and that waits for the change too.
            try await Task.sleep(for: .milliseconds(300))
            fake.change(1)
        }
        #expect(seen == ["1", "2"])

        // A replay gives the guest the same, and leaves the pins alone.
        _ = try lab.ask(.boardTape, tape: .record)
        let toggle = "-t 100ms,100ms,100ms,0"
        try await lab.holding("OUT=1", toggle) { try await Task.sleep(for: .seconds(1)) }
        _ = try lab.ask(.boardTape, tape: .save)
        let drives = fake.drives.withLock(\.self)
        _ = try lab.ask(.boardTape, tape: .replay)
        try await lab.holding("OUT=1", toggle) { try await Task.sleep(for: .seconds(1)) }
        let replayed = try lab.status().tape
        #expect(replayed.mismatch == nil && replayed.done == replayed.total && fake.drives.withLock(\.self) == drives)
        _ = try lab.ask(.boardTape, tape: .endReplay)

        // The board is lost while a line is an output, and the guest goes on changing it: nothing
        // drives the pin again before the guest takes the line anew.
        try await lab.holding("OUT=1", "-t 700ms") {
            #expect(!outputs().isEmpty)
            fake.behavior.withLock { $0 = .dead }
            try await waitForRelease()
            fake.behavior.withLock { $0 = .answers }
            for _ in 0..<100 where try lab.status().hardware?.state != .connected { try await Task.sleep(for: .milliseconds(50)) }
            let sent = fake.drives.withLock(\.self)
            try await Task.sleep(for: .seconds(2))
            #expect(outputs() == [:] && fake.drives.withLock(\.self) == sent)
        }
        print("gpioset after the board was lost: \(try await lab.guest.sh("cat /run/gpioset.log"))")
        try await Self.drivesWiredPins(lab)
        #expect(try await lab.transfer("w1@0x6b 0x00 r1") == "0x05")

        // The guest restarts, or the VM stops, with an output.
        let hold = "nohup gpioset -c $(gpiodetect | awk '/virtio/{print $1}') OUT=1 LED=1 >/dev/null 2>&1 </dev/null & sleep 0.5"
        try await lab.guest.sh(hold)
        #expect(outputs().count == 2)
        try await lab.guest.restart("echo b > /proc/sysrq-trigger")
        #expect(outputs() == [:])
        // Also while a change is on its way.
        try await lab.guest.sh("nohup sh -c 'while :; do gpioset -t 0 -c $(gpiodetect | cut -d\" \" -f1 | tail -1) OUT=1; done' >/dev/null 2>&1 </dev/null &")
        fake.behavior.withLock { $0 = .waits(0.7) }
        try await lab.guest.restart("echo b > /proc/sysrq-trigger")
        fake.behavior.withLock { $0 = .answers }
        try await waitForRelease()
        try await lab.guest.sh(hold)
        let goodbyes = fake.goodbyes.withLock(\.self)
        try await lab.guest.stop()
        #expect(outputs() == [:] && fake.goodbyes.withLock(\.self) == goodbyes + 1)
        #expect(Self.crashes() == crashes)

        // The driver is killed: the board notices by itself.
        try await lab.guest.start()
        try await lab.guest.sh(hold)
        #expect(outputs().count == 2)
        let driver = try #require(DriverControl.driverPID(instanceDir: lab.guest.dir))
        #expect(kill(driver, SIGKILL) == 0)
        let start = ContinuousClock.now
        try await waitForRelease()
        print("the outputs ended \(ContinuousClock.now - start) after the driver")
    }

    /// Two RP2040-Zeros, wired as in docs/30, chapter 4: `HANALIMA_ZERO_SERIAL` is the serial number
    /// of the one at the Mac. The other has the firmware of the test part. With
    /// `HANALIMA_ZERO_SHOW` it goes slowly, for a person who looks at the LEDs.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HANALIMA_ZERO_SERIAL"] != nil), .timeLimit(.minutes(20)))
    func usesWiredParts() async throws {
        let serial = try #require(ProcessInfo.processInfo.environment["HANALIMA_ZERO_SERIAL"])
        let isShown = ProcessInfo.processInfo.environment["HANALIMA_ZERO_SHOW"] != nil
        let vm = "hanalima-e2e-wired-\(BoardGuest.template)", folder = Self.folder()
        defer {
            BoardGuest.delete(vm)
            try? FileManager.default.removeItem(at: folder)
        }
        func show(_ text: String) async throws {
            guard isShown else { return }
            print(text)
            fflush(nil)
            try await Task.sleep(for: .seconds(3))
        }
        let lab = try await Lab(vm, serial: serial, board: .init(i2c: [], gpio: Lab.board.gpio), routes: folder)
        func read(_ register: String) async throws -> String { try await lab.transfer("w1@0x48 \(register) r2") }
        func write(_ register: String, _ value: String) async throws {
            #expect(try await lab.transfer("w3@0x48 \(register) \(value)") == "", "\(register)")
        }

        // Stage 1 with one part. It keeps its registers from the last time.
        try await write("0x01", "0x00 0x02")
        try await write("0xf1", "0x0c 0x80")
        #expect(try await read("0xf0") == "0x48 0x4c")
        #expect(try await read("0x0f") == "0x01 0x17")
        #expect(try await read("0x00") == "0x0c 0x80")
        let found = try await lab.guest.sh("i2cdetect -y -q \(lab.bus) 0x48 0x4b | grep '^40:'")
        #expect(found.split(separator: " ") == ["40:", "48", "--", "--", "--"], "\(found)")
        #expect(try await lab.transfer("w1@0x48 0x00 r2@0x10 r2@0x48").contains("only 1/3"))
        if try await lab.guest.sh("modinfo -n tmp117 2>/dev/null || true") != "" {
            let device = "/sys/bus/i2c/devices/\(lab.bus)-0048"
            try await lab.guest.sh("echo tmp117 0x48 > /sys/bus/i2c/devices/i2c-\(lab.bus)/new_device; udevadm settle")
            #expect(try await lab.guest.sh("cat \(device)/iio:device*/in_temp_raw") == "3200")
            try await lab.guest.sh("echo 128 > $(echo \(device)/iio:device*/in_temp_calibbias)")
            #expect(try await lab.guest.sh("cat \(device)/iio:device*/in_temp_raw") == "3328")
            try await lab.guest.sh("echo 0x48 > /sys/bus/i2c/devices/i2c-\(lab.bus)/delete_device")
        } else {
            try await write("0x07", "0x00 0x80")
        }
        #expect(try await read("0x00") == "0x0d 0x00")
        let result = try await lab.guest.sh("""
            n=0 bad=0
            while [ $n -lt 3000 ]; do
                [ "$(i2ctransfer -y \(lab.bus) w1@0x48 0x0f r2 2>&1)" = "0x01 0x17" ] || bad=$((bad + 1))
                n=$((n + 1))
            done
            echo $n $bad
            """)
        #expect(result == "3000 0")

        // A fault changes what the guest gets, never what the part has.
        try await write("0x02", "0x60 0x00")
        try lab.arm(.fail, at: 0x48)
        #expect(try await lab.transfer("w3@0x48 0x02 0x12 0x34").contains("only 0/1"))
        #expect(try await read("0x02") == "0x60 0x00")
        try lab.arm(.replace(Data([0x12, 0x34])), at: 0x48)
        #expect(try await read("0x02") == "0x12 0x34")
        #expect(try await read("0x02") == "0x60 0x00")

        // Stage 2 with one wire.
        try await Self.drivesWiredPins(lab)

        try await show("The part answers once a second: cyan for a moment")
        for _ in 0..<(isShown ? 5 : 0) {
            #expect(try await read("0x0f") == "0x01 0x17")
            try await Task.sleep(for: .seconds(1))
        }

        // The part's own failures. The one that holds SDA goes on for 5 seconds.
        let failures: [(name: String, code: String, byte: Int?, failure: I2CAnswer.Failure?)] = [
            ("doesn't answer", "0x01", 0, nil), ("refuses the second byte", "0x22", 2, nil),
            ("holds the clock", "0x03", nil, .clockHeld), ("holds SDA", "0x04", nil, .lineStuck),
        ]
        for (name, code, byte, failure) in failures {
            try await show("The part \(name): red for half a second")
            try await write("0xf2", "0xa5 \(code)")
            let before = try lab.status()
            #expect(try await lab.transfer("w3@0x48 0x02 0x12 0x34").contains("only 0/1"), "\(name)")
            let events = try #require(DriverControl.send(.init(op: .boardTrace, boardRun: before.runID, boardAfter: before.lastEvent), instanceDir: lab.guest.dir).boardEvents)
            let messages = events.compactMap { if case .i2c(let record) = $0.kind { record.messages.first } else { nil } }
            #expect(messages.map(\.refusedByte) == [byte] && messages.map(\.failure) == [failure], "\(name)")
            if code == "0x04" { try await Task.sleep(for: .seconds(6)) }
            #expect(try await read("0x00") == "0x0d 0x00", "after it \(name)")
        }

        // The driver is killed with an output.
        try await lab.guest.sh("nohup gpioset -c $(gpiodetect | awk '/virtio/{print $1}') LED=1 >/dev/null 2>&1 </dev/null & sleep 0.5")
        #expect(try lab.status().lines[0].high)
        try await show("The LED at GPIO 14 is on. In 3 seconds the driver is killed: it goes out within a second, and the board's own LED blinks red")
        let driver = try #require(DriverControl.driverPID(instanceDir: lab.guest.dir))
        #expect(kill(driver, SIGKILL) == 0)
        try await show("The driver is gone")
    }

    /// A line that is the clock of the board's bus: nothing for the bus may get to the board.
    @Test(.timeLimit(.minutes(10)))
    func keepsTheBusOffALine() async throws {
        let vm = "hanalima-e2e-clockline-\(BoardGuest.template)"
        let fake = try FakeUSBBoard(kind: USBBoard.Kind.atomS3Lite.rawValue), folder = Self.folder()
        defer {
            BoardGuest.delete(vm)
            fake.close()
            try? FileManager.default.removeItem(at: folder)
        }
        let board = BoardDefinition(i2c: [.init(address: 0x48, celsius: 25)], gpio: .init(lines: ["KEY", "OUT"], pins: ["KEY": .atomG1, "OUT": .atomG5]))
        let lab = try await Lab(vm, serial: FakeUSBBoard.serial, board: board, routes: folder, environment: ["HANALIMA_BOARD_PORT": fake.path])
        #expect(try await lab.transfer("w1@0x6b 0x00 r1").contains("only 0/2"))
        #expect(try await lab.transfer("w1@0x48 0x0f r2") == "0x01 0x17")
        #expect(fake.transfers.withLock(\.self) == 0)
        // The lines are the board's all the same.
        fake.change(0)
        try await lab.holding("OUT=1") {
            let lines = try lab.status().lines
            #expect(lines[0].outside && fake.outputs.withLock(\.self) == [2: true])
        }
    }

    /// The AtomS3 Lite with the serial number `HANALIMA_ATOM_SERIAL` (docs/32, stage 5), and a
    /// person who presses a button five times each time the test says so. In its socket is a BH1750,
    /// or with `HANALIMA_ATOM_KEY=1` a button, which makes a line of the bus's clock.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HANALIMA_ATOM_SERIAL"] != nil), .timeLimit(.minutes(30)))
    func usesAnAtomS3Lite() async throws {
        let serial = try #require(ProcessInfo.processInfo.environment["HANALIMA_ATOM_SERIAL"])
        let hasKey = ProcessInfo.processInfo.environment["HANALIMA_ATOM_KEY"] != nil
        let vm = "hanalima-e2e-atom-\(BoardGuest.template)", folder = Self.folder()
        defer {
            BoardGuest.delete(vm)
            try? FileManager.default.removeItem(at: folder)
        }
        let socket: [(String, BoardDefinition.Pin)] = hasKey ? [("KEY", .atomG1)] : []
        let pins = Dictionary(uniqueKeysWithValues: [("BUTTON", .atomG41), ("OUT", .atomG5), ("IN", .atomG6)] + socket)
        let lab = try await Lab(vm, serial: serial, board: .init(i2c: [.init(address: 0x48, celsius: 25)], gpio: .init(lines: pins.keys.sorted(), pins: pins)), routes: folder)
        func outside(_ name: String) throws -> Bool? { try lab.status().lines.first { $0.name == name }?.outside }

        // At rest, and with the one output.
        #expect(try outside("BUTTON") == true && outside("IN") == false)
        for value in ["1", "0", "1"] {
            try await lab.holding("OUT=\(value)") {
                let isHigh = try lab.status().lines.first { $0.name == "OUT" }?.high
                #expect(isHigh == (value == "1"))
            }
        }
        #expect(try await lab.guest.sh("gpioset -t 0 -c $(gpiodetect | awk '/virtio/{print $1}') IN=1 2>&1 || echo refused").contains("refused"))

        // The simulated part is there in any case, and the socket's only without the button.
        #expect(try await lab.transfer("w1@0x48 0x0f r2") == "0x01 0x17")
        let found = try await lab.transfer("w1@0x23 0x01")
        #expect(hasKey ? found.contains("only 0/1") : found == "", "\(found)")

        for name in hasKey ? ["BUTTON", "KEY"] : ["BUTTON"] {
            // Linux takes out the bounces of the contacts.
            let edges = try await lab.edges(of: name, "-p 20ms") {
                print("PRESS \(name) five times")
                fflush(nil)
                let end = ContinuousClock.now + .seconds(600)
                while ContinuousClock.now < end, try await Int(lab.guest.sh("wc -l < /run/edges")) ?? 0 < 10 {
                    // Transfers at the same time.
                    if !hasKey { #expect(try await lab.transfer("w1@0x23 0x10") == "") }
                    try await Task.sleep(for: .milliseconds(200))
                }
            }
            print("\(name): \(edges)")
            #expect(edges == Array(repeating: ["2", "1"], count: 5).flatMap(\.self))
        }
    }

    private static func drivesWiredPins(_ lab: Lab) async throws {
        #expect(try await lab.get("SENSE") == "0")
        try await lab.holding("OUT=1") {
            let seen = try await lab.get("SENSE"), lines = try lab.status().lines
            #expect(seen == "1" && lines[2].high && lines[3].outside)
        }
        #expect(try await lab.get("SENSE") == "0")
        let edges = try await lab.edges(of: "SENSE") {
            try await lab.holding("OUT=1", "-t 100ms,100ms,100ms,100ms,100ms,0") { try await Task.sleep(for: .seconds(1)) }
        }
        #expect(edges == ["1", "2", "1", "2", "1", "2"])
    }

    /// A board that answers late or not at all, while the guest reads, restarts and stops.
    @Test(.timeLimit(.minutes(15)))
    func survivesASlowBoard() async throws {
        let vm = "hanalima-e2e-slowboard-\(BoardGuest.template)"
        let fake = try FakeUSBBoard(), crashes = Self.crashes(), folder = Self.folder()
        defer {
            BoardGuest.delete(vm)
            try? FileManager.default.removeItem(at: folder)
            fake.close()
        }
        let lab = try await Lab(vm, serial: FakeUSBBoard.serial, routes: folder, environment: ["HANALIMA_BOARD_PORT": fake.path])
        try await lab.readsBoth()

        // Real and simulated parts in one transfer: nothing is sent.
        let before = fake.transfers.withLock(\.self)
        #expect(try await lab.transfer("w1@0x6b 0x00 r2@0x48").contains("only 0/2"))
        #expect(fake.transfers.withLock(\.self) == before)

        // A fault on the real part. Of a transfer that fails the board gets nothing, of one whose
        // answer is changed on the way back it gets all; what became of either it is told
        // afterwards, for its LED.
        try lab.arm(.fail)
        // Not of one that the board wouldn't pass on, for its length: the fault waits for one that would get to the part.
        #expect(try await lab.transfer("r600@0x6b").contains("only 0/1"))
        #expect(try lab.status().faults.map { [$0.seen, $0.struck] } == [[0, 0]])
        #expect(try await lab.transfer("w1@0x6b 0x00 r1").contains("only 0/2"))
        #expect(fake.transfers.withLock(\.self) == before)
        try lab.arm(.replace(Data([0x77])))
        #expect(try await lab.transfer("w1@0x6b 0x00 r1") == "0x77")
        try await lab.readsBoth()
        #expect(fake.transfers.withLock(\.self) == before + 2)
        #expect(fake.strikes.withLock(\.self) == [[1, 0x6B, 3], [2, 0x6B, 3]])
        #expect(try lab.status().faults.map { [$0.seen, $0.struck] } == [[1, 1]])
        let injected = try #require(lab.ask(.boardTrace).boardEvents).compactMap { event -> [I2CRecord.Injected?]? in
            guard case .i2c(let record) = event.kind, record.isInjected else { return nil }
            return record.messages.map(\.injected)
        }
        #expect(injected == [[.failure, nil], [nil, .bytes(original: Data([5]))]])

        // A stop tells the board, which doesn't take the Mac for lost then.
        let goodbyes = fake.goodbyes.withLock(\.self)
        try await lab.guest.stop()
        #expect(fake.goodbyes.withLock(\.self) == goodbyes + 1)
        try await lab.guest.start()
        #expect(try await lab.guest.findBus() == lab.bus)
        try await lab.readsBoth()

        // Meanwhile the driver answers others, and the next transfer waits its turn.
        fake.behavior.withLock { $0 = .waits(0.9) }
        async let slow = lab.transfer("w1@0x6b 0x00 r1")
        async let next = lab.transfer("w1@0x48 0x0f r2")
        try await fake.waitForTransfer()
        for _ in 0..<5 {
            let start = ContinuousClock.now
            _ = try lab.status()
            #expect(ContinuousClock.now - start < .milliseconds(200))
            #expect(fake.isBusy.withLock { $0 })
        }
        #expect(try await slow == "0x05")
        #expect(try await next == "0x01 0x17")

        // No answer: the guest gets a failure, once, and the bus goes on.
        fake.behavior.withLock { $0 = .swallows }
        let sent = fake.transfers.withLock(\.self)
        #expect(try await lab.transfer("w1@0x6b 0x00 r1").contains("only 0/2"))
        #expect(fake.transfers.withLock(\.self) == sent + 1)
        #expect(try await lab.transfer("w1@0x48 0x0f r2") == "0x01 0x17")
        fake.behavior.withLock { $0 = .answers }
        try await Task.sleep(for: .seconds(1))
        try await lab.readsBoth()
        let events = try #require(lab.ask(.boardTrace).boardEvents)
        #expect(events.contains { if case .i2c(let record) = $0.kind { record.messages.map(\.failure) == [.unknown, .unknown] } else { false } })

        // An interrupt while the guest waits for a transfer, a pulse, and one that comes back
        // different after the board was away.
        fake.behavior.withLock { $0 = .waits(0.9) }
        let seen = try await lab.edges(of: "BUTTON") {
            async let slow = lab.transfer("w1@0x6b 0x00 r1")
            try await fake.waitForTransfer()
            fake.change(1)
            #expect(try await slow == "0x05")
            try await Task.sleep(for: .milliseconds(300))
            #expect(try lab.line(1).high)
            fake.behavior.withLock { $0 = .swallows }
            _ = try await lab.transfer("w1@0x6b 0x00 r1")
            fake.change(1)
            fake.behavior.withLock { $0 = .answers }
            try await Task.sleep(for: .seconds(1.5))
        }
        #expect(seen == ["1", "2"])
        #expect(try await lab.edges(of: "SENSE", "-e rising") { fake.change(3, edges: 2) } == ["1"])

        // The recording takes the place of the real parts too.
        _ = try lab.ask(.boardTape, tape: .record)
        try await lab.readsBoth()
        _ = try lab.ask(.boardTape, tape: .save)
        _ = try lab.ask(.boardTape, tape: .replay)
        let recorded = fake.transfers.withLock(\.self)
        try await lab.readsBoth()
        let replayed = try lab.status().tape
        #expect(replayed.done == 2 && replayed.mismatch == nil)
        #expect(fake.transfers.withLock(\.self) == recorded)
        // Also of their lines, which follow the parts again when it is over.
        fake.change(3)
        try await Task.sleep(for: .milliseconds(300))
        #expect(try !lab.line(3).outside)
        _ = try lab.ask(.boardTape, tape: .endReplay)
        try await Task.sleep(for: .seconds(1))
        #expect(try lab.line(3).outside)
        // A restart ends it too.
        _ = try lab.ask(.boardTape, tape: .replay)
        try await lab.guest.restart("echo b > /proc/sysrq-trigger")
        #expect(try lab.status().tape.lastEnd == .guestRestarted)
        #expect(try await lab.guest.findBus() == lab.bus)
        let afterReplay = fake.transfers.withLock(\.self)
        try await lab.readsBoth()
        #expect(fake.transfers.withLock(\.self) == afterReplay + 1)

        // Restarts and stops with a transfer under way nearly all the time.
        fake.behavior.withLock { $0 = .waits(0.7) }
        let sentBefore = fake.transfers.withLock(\.self), lastEvent = try lab.status().lastEvent
        let reads = "nohup sh -c 'while :; do i2ctransfer -y \(lab.bus) w1@0x6b 0x00 r1; done' >/dev/null 2>&1 </dev/null &"
        for _ in 0..<3 {
            try await lab.guest.sh(reads)
            try await lab.guest.restart("echo b > /proc/sysrq-trigger")
            #expect(try await lab.guest.findBus() == lab.bus)
            try await lab.readsBoth()
        }
        // Those that a restart overtook have no answer in the trace.
        let trace = try DriverControl.send(.init(op: .boardTrace, boardRun: lab.status().runID, boardAfter: lastEvent), instanceDir: lab.guest.dir)
        let answered = try #require(trace.boardEvents).count { if case .i2c(let record) = $0.kind { record.messages.first?.address == 0x6B } else { false } }
        let overtaken = fake.transfers.withLock(\.self) - sentBefore - answered
        print("restarts during a transfer: \(overtaken) of 3")
        #expect((1...3).contains(overtaken))

        try await lab.guest.sh(reads)
        try await Task.sleep(for: .seconds(2))
        try await fake.waitForTransfer()
        try await lab.guest.stop(force: true)
        try await lab.guest.start()
        #expect(try await lab.guest.findBus() == lab.bus)
        try await lab.readsBoth()
        // The guest powers off by itself.
        try await lab.guest.sh(reads)
        try await Task.sleep(for: .seconds(1))
        try await fake.waitForTransfer()
        try await lab.guest.sh("nohup sh -c 'sleep 0.3; echo o > /proc/sysrq-trigger' >/dev/null 2>&1 </dev/null &")
        for _ in 0..<60 where try await lab.guest.instance().status != .stopped { try await Task.sleep(for: .seconds(1)) }
        #expect(try await lab.guest.instance().status == .stopped)
        #expect(Self.crashes() == crashes)
    }
}
