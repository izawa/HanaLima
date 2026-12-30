import Foundation
import Testing
@testable import LimaKit

/// A slow clock (docs/36, `GuestClock`): the guest's clocks run at each speed there is, its time services stay stopped, a restart inside the guest keeps the speed, the power
/// button works, `vz-efi` isn't written, nothing is left behind, hibernation is refused, and a
/// boot at the Mac's speed is a normal one again.
///
/// Needs `scripts/build-app.sh` first. About 8 minutes;
/// `HANALIMA_E2E_TEMPLATE=fedora` for the other guest it is for.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HANALIMA_E2E"] == "1"))
struct DriverGuestClockEndToEndTests {
    let template = ProcessInfo.processInfo.environment["HANALIMA_E2E_TEMPLATE"] ?? "ubuntu-lts"
    var vm: String { "hanalima-e2e-slow-\(template)" }
    static let drivers = URL(filePath: FileManager.default.currentDirectoryPath)
        .appending(path: "build/HanaLima.app/Contents/Helpers/HanaLimaDriver.app/Contents/MacOS")
    let client = LimaClient(limactlURL: LimaClient.locate()!,
                            environment: ProcessInfo.processInfo.environment.merging(["LIMA_DRIVERS_PATH": drivers.path]) { $1 })

    @Test(.timeLimit(.minutes(20)))
    func theGuestsClockIsSlow() async throws {
        try #require(FileManager.default.isExecutableFile(atPath: Self.drivers.appending(path: "lima-driver-hanalima").path),
                     "run scripts/build-app.sh first")
        _ = try? await drain(client.delete(vm, force: true))
        defer { E2ECleanup.deleteInstances([vm], environment: ["LIMA_DRIVERS_PATH": Self.drivers.path]) }
        _ = try await drain(client.create(CreateOptions(name: vm, template: template, cpus: 2, memoryGiB: 2, diskGiB: 10,
                                                        vmType: .hanalima, mountNone: true)))
        let dir = URL(filePath: try #require(try await client.list().first { $0.name == vm }).dir, directoryHint: .isDirectory)
        _ = try await drain(client.start(vm))
        let services = try await timeServices()
        #expect(services.contains("active"), "the guest normally sets its time")
        _ = try await drain(client.stop(vm))
        let store = try Data(contentsOf: dir.appending(path: "vz-efi"))

        for divisor in GuestClock.divisors.reversed() {
            // The last time in disposable mode as well, whose own variable store is another one.
            _ = try await drain(client.edit(vm, set: ["\(GuestClock.setExpression) = \(divisor)", "\(Disposable.setExpression) = \(divisor == 2)"]))
            let starting = Date()
            _ = try await drain(client.start(vm))
            print("1/\(divisor): ready after \(Int(-starting.timeIntervalSinceNow)) s")
            #expect(files(dir).count == 2)
            #expect(Disposable.leftovers(instanceDir: dir).count == (divisor == 2 ? 2 : 0))
            #expect(try await sh("tr -d '\\0' </proc/device-tree/model") == GuestClock.model)
            #expect(!(try await timeServices()).contains("active"))
            try await expectSpeed(1 / Double(divisor))
            let refusal = #expect(throws: DriverControl.Failure.self) { try DriverControl.send(DriverControl.Request(op: .hibernate), instanceDir: dir) }
            #expect(refusal?.description.contains("clock of its own") == true)
            if divisor == 2 {
                let boot = try await sh("cat /proc/sys/kernel/random/boot_id")
                _ = try? await sh("sudo systemctl reboot")
                var again = boot
                for _ in 0..<60 where again == boot || again.isEmpty {
                    try await Task.sleep(for: .seconds(2))
                    again = (try? await sh("cat /proc/sys/kernel/random/boot_id")) ?? ""
                }
                try #require(again != boot && !again.isEmpty, "the guest came back")
                try await expectSpeed(0.5)
            }
            let stopping = Date()
            _ = try await drain(client.stop(vm))
            print("1/\(divisor): stopped after \(Int(-stopping.timeIntervalSinceNow)) s")
            #expect(files(dir).isEmpty)
            #expect(try Data(contentsOf: dir.appending(path: "vz-efi")) == store)
            #expect(!(try String(contentsOf: dir.appending(path: "driver.stderr.log"), encoding: .utf8)).contains("didn't stop in"), "the power button works")
        }

        _ = try await drain(client.edit(vm, set: ["\(GuestClock.setExpression) = 1", "\(Disposable.setExpression) = false"]))
        _ = try await drain(client.start(vm))
        #expect(files(dir).isEmpty)
        #expect(try await timeServices() == services)
        try await expectSpeed(1)
        let now = try #require(Double(try await sh("date +%s")))
        #expect(abs(now - Date().timeIntervalSince1970) < 5, "the time is right again")
    }

    /// Another date: the guest starts at it, keeps it past the second at which a signed 32-bit time
    /// ends, through a restart inside the guest and at half the speed; a start that can't have it
    /// fails and says why; and the Mac's date is back afterwards. About 4 minutes.
    @Test(.timeLimit(.minutes(12)))
    func theGuestStartsAtAnotherDate() async throws {
        let vm = vm + "-date"
        _ = try? await drain(client.delete(vm, force: true))
        defer { E2ECleanup.deleteInstances([vm], environment: ["LIMA_DRIVERS_PATH": Self.drivers.path]) }
        _ = try await drain(client.create(CreateOptions(name: vm, template: template, cpus: 2, memoryGiB: 2, diskGiB: 10,
                                                        vmType: .hanalima, mountNone: true)))
        let dir = URL(filePath: try #require(try await client.list().first { $0.name == vm }).dir, directoryHint: .isDirectory)
        _ = try await drain(client.start(vm))
        let services = try await timeServices(in: vm)
        _ = try await drain(client.stop(vm))
        let store = try Data(contentsOf: dir.appending(path: "vz-efi"))
        func set(_ start: String, divisor: Int = 1) async throws {
            _ = try await drain(client.edit(vm, set: ["\(GuestClock.startExpression) = \"\(start)\"", "\(GuestClock.setExpression) = \(divisor)"]))
        }
        func date() async throws -> Double { try #require(Double(try await sh("date +%s.%N", in: vm))) }
        let end = 2_147_483_648.0, start = end - 48  // 03:13:20

        try await set("2038-01-19T03:13:20Z")
        _ = try await drain(client.start(vm))
        #expect((start..<end + 60).contains(try await date()))
        #expect(files(dir).count == 2)
        #expect(!(try await timeServices(in: vm)).contains("active"))
        // Longer than Lima's agent takes to set the time (every 10 s), and past the end.
        let lines = try await sh("for i in $(seq 70); do echo \"$(date +%s) $(cut -d. -f1 /proc/uptime)\"; sleep 1; done; sudo touch /root/then; sudo stat -c '%Y 0' /root/then; sudo hwclock -r --utc | cut -c1-16 >&2; cat /sys/class/rtc/rtc0/since_epoch | sed 's/$/ 0/'", in: vm)
            .split(separator: "\n").map { $0.split(separator: " ").compactMap { Double($0) } }
        try #require(lines.count == 72 && lines.allSatisfy { $0.count == 2 })
        let offsets = lines.prefix(70).map { $0[0] - $0[1] }
        #expect(offsets.max()! - offsets.min()! <= 1, "the date went on with the uptime")
        #expect(lines[0][0] >= start && lines[69][0] > end)
        #expect(lines[70][0] > end && abs(lines[71][0] - lines[70][0]) < 5, "a file's time and the machine's clock")

        let boot = try await sh("cat /proc/sys/kernel/random/boot_id", in: vm), before = try await date()
        _ = try? await sh("sudo systemctl reboot", in: vm)
        var again = boot
        for _ in 0..<60 where again == boot || again.isEmpty {
            try await Task.sleep(for: .seconds(2))
            again = (try? await sh("cat /proc/sys/kernel/random/boot_id", in: vm)) ?? ""
        }
        try #require(again != boot && !again.isEmpty, "the guest came back")
        #expect((before..<before + 120).contains(try await date()), "it goes on from where it was")
        let refusal = #expect(throws: DriverControl.Failure.self) { try DriverControl.send(DriverControl.Request(op: .hibernate), instanceDir: dir) }
        #expect(refusal?.description.contains("clock of its own") == true)
        _ = try await drain(client.stop(vm))
        #expect(files(dir).isEmpty)
        #expect(try Data(contentsOf: dir.appending(path: "vz-efi")) == store)

        // A rescue boot runs the same boot scripts, with the Mac's date: they leave it alone.
        let rescue = try HostedBoot(dir: dir, options: [])
        #expect(await rescue.waitUntilRunning(), "\(rescue.logText.suffix(300))")
        try await Task.sleep(for: .seconds(25))
        #expect(rescue.isRunning, "not powered off by the boot script")
        rescue.stop()
        #expect(await rescue.waitForExit() == 0)

        // Each start of the VM begins at the date again; at half the speed too.
        try await set("2038-01-19T03:13:20Z", divisor: 2)
        _ = try await drain(client.start(vm))
        #expect((start..<end + 30).contains(try await date()))
        try await expectSpeed(0.5, in: vm)
        _ = try await drain(client.stop(vm))

        // Later than the guest's systemd takes: the start fails, soon and with the reason.
        try await set("2060-01-01T00:00:00Z")
        let starting = Date()
        await #expect(throws: (any Error).self) { try await drain(client.start(vm)) }
        #expect(-starting.timeIntervalSinceNow < 90)
        #expect(try String(contentsOf: dir.appending(path: "ha.stderr.log"), encoding: .utf8).contains("the guest changed its date"))
        for _ in 0..<50 where !files(dir).isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        #expect(files(dir).isEmpty)
        try await set("2020-01-01T00:00:00Z")
        await #expect(throws: (any Error).self, "has passed") { try await drain(client.start(vm)) }
        await #expect(throws: (any Error).self, "not a date") { try await set("2038") }
        await #expect(throws: (any Error).self, "Lima runs no boot scripts for a plain VM") {
            try await drain(client.edit(vm, set: ["\(GuestClock.startExpression) = \"2038-01-19T03:10:00Z\"", ".plain = true"]))
        }

        try await set("")
        _ = try await drain(client.start(vm))
        #expect(abs(try await date() - Date().timeIntervalSince1970) < 5, "the time is right again")
        #expect(try await timeServices(in: vm) == services)
        #expect(try await sh("systemctl --failed --no-legend --plain", in: vm).isEmpty)
        _ = try await drain(client.stop(vm))
    }

    /// Without NIC 0 the only way in is sshd on vsock, which systemd doesn't set up by itself on
    /// this boot. A minute and a half: cloud-init waits 30 s of the guest's time for the NIC.
    @Test(.timeLimit(.minutes(10)))
    func anIsolatedVMIsReachable() async throws {
        let vm = vm + "-alone"
        _ = try? await drain(client.delete(vm, force: true))
        defer { E2ECleanup.deleteInstances([vm], environment: ["LIMA_DRIVERS_PATH": Self.drivers.path]) }
        _ = try await drain(client.create(CreateOptions(name: vm, template: template, cpus: 2, memoryGiB: 2, diskGiB: 10,
                                                        vmType: .hanalima, mountNone: true)))
        _ = try await drain(client.start(vm))
        _ = try await drain(client.stop(vm))
        _ = try await drain(client.edit(vm, set: ["\(GuestClock.setExpression) = 2", ".vmOpts.hanalima.usernet = false"]))
        _ = try await drain(client.start(vm))
        #expect(try await sh("tr -d '\\0' </proc/device-tree/model; ip -4 -br a show eth0", in: vm) == GuestClock.model)
    }

    /// The boot program gives up when the EFI partition is empty; Start fails with its reason. A
    /// speed that wasn't tried is refused.
    @Test(.timeLimit(.minutes(5)))
    func whatCannotBootSaysWhy() async throws {
        let vm = vm + "-empty"
        _ = try? await drain(client.delete(vm, force: true))
        defer { E2ECleanup.deleteInstances([vm], environment: ["LIMA_DRIVERS_PATH": Self.drivers.path]) }
        _ = try await drain(client.create(CreateOptions(name: vm, template: template, cpus: 2, memoryGiB: 2, diskGiB: 10,
                                                        vmType: .hanalima, mountNone: true)))
        let dir = URL(filePath: try #require(try await client.list().first { $0.name == vm }).dir, directoryHint: .isDirectory)
        _ = try await drain(client.edit(vm, set: ["\(GuestClock.setExpression) = 2"]))
        await #expect(throws: (any Error).self, "not before its first boot") { try await drain(client.start(vm)) }
        try Data(count: 128 << 10).write(to: dir.appending(path: "vz-efi"))  // only its presence counts here
        let url = dir.appending(path: "disk")
        let partition = try #require(try ClockBootDisk.efiPartition(of: url))
        let disk = try FileHandle(forWritingTo: url)
        try disk.seek(toOffset: partition.start * 512)
        try disk.write(contentsOf: Data(count: 1 << 20))
        try disk.close()
        let starting = Date()
        await #expect(throws: (any Error).self) { try await drain(client.start(vm)) }
        #expect(-starting.timeIntervalSinceNow < 60)
        let log = try String(contentsOf: dir.appending(path: "ha.stderr.log"), encoding: .utf8)
        #expect(log.contains("no boot loader was found on the guest's disk"))
        // The driver tidies up after limactl has returned.
        for _ in 0..<50 where !files(dir).isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        #expect(files(dir).isEmpty)
        await #expect(throws: (any Error).self) { try await drain(client.edit(vm, set: ["\(GuestClock.setExpression) = 3"])) }
    }

    private func files(_ dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.contains("hanalima-clock") }
    }

    /// Both the time since the boot and the date, over 20 s.
    private func expectSpeed(_ speed: Double, in vm: String? = nil) async throws {
        func read() async throws -> (Date, [Double]) {
            let text = try await sh("cut -d' ' -f1 /proc/uptime; date +%s.%N", in: vm)
            return (Date(), text.split(separator: "\n").compactMap { Double($0) })
        }
        let first = try await read()
        try await Task.sleep(for: .seconds(20))
        let second = try await read()
        try #require(first.1.count == 2 && second.1.count == 2)
        for i in 0..<2 {
            let measured = (second.1[i] - first.1[i]) / second.0.timeIntervalSince(first.0)
            print("clock \(i): \(measured) of the Mac's")
            #expect(abs(measured - speed) < 0.05 * speed + 0.005, "clock \(i)")
        }
    }

    private func timeServices(in vm: String? = nil) async throws -> [String] {
        try await sh("for s in chrony chronyd systemd-timesyncd; do systemctl is-active $s; done; true", in: vm).split(separator: "\n").map(String.init)
    }

    private func sh(_ script: String, in name: String? = nil) async throws -> String {
        var out: [String] = []
        for try await line in client.runScript(in: name ?? vm, script: script, asRoot: false) {
            if case .stdout(let text) = line { out.append(text) }
        }
        return out.joined(separator: "\n")
    }
}

private func drain(_ s: AsyncThrowingStream<LogEntry, Error>) async throws -> [LogEntry] {
    var out: [LogEntry] = []
    for try await e in s { out.append(e) }
    return out
}
