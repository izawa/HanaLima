import CryptoKit
import Foundation
import Testing
@testable import LimaKit

/// Fault injection on a custom virtio-blk disk alongside Lima's additional disk (docs/27).
/// Run scripts/build-app.sh first. Alpine by default (`HANALIMA_E2E_TEMPLATE` changes it);
/// Alpine needs network access to install GNU dd.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HANALIMA_E2E"] == "1"),
       .enabled(if: ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27,
                "Custom virtio devices require macOS 27 or later"))
struct DriverFaultDiskEndToEndTests {
    let vm = "hanalima-e2e-fault-disk"
    let disk = "hanalima-e2e-fd1"
    let template = ProcessInfo.processInfo.environment["HANALIMA_E2E_TEMPLATE"] ?? "alpine"
    private var device = ""
    /// uutils dd (Ubuntu 26.04) fails some O_DIRECT reads with EINVAL; Ubuntu also ships GNU dd as gnudd.
    private var dd = "dd"
    static let drivers = URL(filePath: FileManager.default.currentDirectoryPath)
        .appending(path: "build/HanaLima.app/Contents/Helpers/HanaLimaDriver.app/Contents/MacOS")
    let client = LimaClient(limactlURL: LimaClient.locate()!,
                            environment: ProcessInfo.processInfo.environment.merging(["LIMA_DRIVERS_PATH": drivers.path]) { $1 })

    @Test(.timeLimit(.minutes(15)))
    mutating func injectFaults() async throws {
        try #require(FileManager.default.isExecutableFile(atPath: Self.drivers.appending(path: "lima-driver-hanalima").path),
                     "run scripts/build-app.sh first")
        try? await drain(client.delete(vm, force: true))
        try? await drain(client.deleteDisk(disk))
        defer {
            E2ECleanup.deleteInstances([vm], environment: ["LIMA_DRIVERS_PATH": Self.drivers.path])
            E2ECleanup.deleteDisks([disk])
        }
        try await drain(client.createDisk(disk, size: "1G", format: "raw"))
        try await drain(client.create(CreateOptions(
            name: vm, template: template, cpus: 2, memoryGiB: 2, diskGiB: 10, vmType: .hanalima, mountNone: true,
            setExpressions: [#".additionalDisks = [{"name": "\#(disk)"}]"#])))
        let instance = try #require(try await client.list().first { $0.name == vm })
        let dir = instance.instanceDir
        let id = try FaultDiskImage.create(instanceDir: dir, bytes: 64 << 20)
        device = "/dev/disk/by-id/virtio-\(FaultDiskRequest.serial(for: id))"
        let file = FaultDiskImage.url(instanceDir: dir, id: id)
        try await drain(client.edit(vm, set: [#".vmOpts.hanalima.faultDisk = "\#(id.uuidString)""#]))
        try await drain(client.start(vm))

        // Alpine can race the appearance of vdb1 in Lima's boot script (DriverEndToEndTests).
        let mount = "/mnt/lima-\(disk)"
        try await sh("""
            if command -v apk >/dev/null; then apk add --no-cache coreutils; fi
            if ! grep -q ' \(mount) ' /proc/mounts; then
                if command -v mdev >/dev/null; then mdev -s || true; fi
                mkdir -p \(mount)
                mount /dev/vdb1 \(mount)
            fi
            test -b \(device)
            """)
        try #require(try await sh("awk '$2 == \"\(mount)\" {print $1}' /proc/mounts") == "/dev/vdb1")
        dd = try await sh("command -v gnudd || echo dd")
        let initial = try await writeMiB(at: 0, flush: true)
        #expect(try await readMiB(at: 0) == initial)
        let handle = try FileHandle(forReadingFrom: file)
        let bytes = try #require(try handle.read(upToCount: 1 << 20))
        try handle.close()
        #expect(Self.sha256(bytes) == initial)

        let runID = try status(dir).runID
        func arm(_ kind: DiskFaultSpec.Kind, seconds: Int? = nil) throws {
            let arm = FaultDiskArm(runID: runID, requestID: UUID().uuidString, fault: .init(kind: kind, seconds: seconds))
            _ = try DriverControl.send(.init(op: .faultArm, faultArm: arm), instanceDir: dir)
        }
        func events(_ kind: DiskFaultSpec.Kind) throws -> [DiskFaultEvent] {
            let log = try Data(contentsOf: dir.appending(path: "hanalima-fault-events.jsonl"))
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try log.split(separator: 10).map { try decoder.decode(DiskFaultEvent.self, from: $0) }
                .filter { $0.runID == runID && $0.fault?.kind == kind }
        }

        try arm(.ioError, seconds: 5)
        let error = try await sh("if LC_ALL=C \(directRead) 2>&1; then exit 1; fi")
        #expect(error.contains("I/O error") || error.contains("Input/output error"), "\(error)")
        try await Task.sleep(for: .seconds(5))
        try await sh(directRead)
        #expect(try status(dir).counts.errors > 0)
        #expect(try events(.ioError).map(\.kind) == [.armed, .fired, .expired])

        try arm(.hold, seconds: 10)
        try await startHeldRead()
        try await sh("""
            timeout 15 sh -c 'until test -s /run/held.exit; do sleep 1; done'
            test "$(cat /run/held.exit)" = 0
            """)
        #expect(try status(dir).phase == .idle)
        #expect(try events(.hold).last?.kind == .expired)

        try arm(.hold, seconds: 120)
        try await startHeldRead()
        try await reboot()
        #expect(try events(.hold).last?.kind == .endedByReset)
        #expect(try await readMiB(at: 0) == initial)

        // send throws for both a refusal and a broken connection. Check the driver's reason.
        do {
            _ = try DriverControl.send(.init(op: .hibernate), instanceDir: dir)
            Issue.record("The driver accepted hibernation with a fault disk")
        } catch let failure as DriverControl.Failure {
            #expect(failure.description.contains("fault disk can't be hibernated"), "\(failure)")
        }
        try #require(try await client.list().first { $0.name == vm }?.status == .running)

        // Use untouched ranges. Both must be readable before the cut, including the cached B.
        let a = try await writeMiB(at: 1, flush: true)
        let b = try await writeMiB(at: 2, flush: false)
        #expect(try await readMiB(at: 1) == a)
        #expect(try await readMiB(at: 2) == b)
        let before = try status(dir)
        try #require(before.dirtyBytes > 0)
        try #require(before.pressureFlushes == 0)
        do {
            try arm(.powerCut)
        } catch let failure as DriverControl.Failure
            where failure.description == "the driver closed the connection" || failure.description.hasPrefix("no answer from the driver") {
            // The driver can exit before the reply arrives. Require both the stop and the event below.
        }
        for _ in 0..<60 {
            if try await client.list().first(where: { $0.name == vm })?.status == .stopped { break }
            try await Task.sleep(for: .seconds(1))
        }
        try #require(try await client.list().first { $0.name == vm }?.status == .stopped)
        let cut = try #require(try events(.powerCut).last { $0.kind == .powerCut })
        #expect((cut.droppedBytes ?? 0) > 0)
        try await drain(client.start(vm))
        #expect(try await readMiB(at: 1) == a)
        #expect(try await readMiB(at: 2) == Self.sha256(Data(count: 1 << 20)))
        try await drain(client.stop(vm))
    }

    private func status(_ dir: URL) throws -> FaultDiskStatus {
        try #require(try DriverControl.send(.init(op: .faultStatus), instanceDir: dir).faultStatus)
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func writeMiB(at offset: Int, flush: Bool) async throws -> String {
        try await sh("""
            \(dd) if=/dev/urandom of=/run/source bs=1M count=1 iflag=fullblock status=none
            \(dd) if=/run/source of=\(device) bs=1M seek=\(offset) oflag=direct conv=notrunc\(flush ? ",fsync" : "") status=none
            sha256sum /run/source | cut -d' ' -f1
            """)
    }

    private func readMiB(at offset: Int) async throws -> String {
        try await sh("\(dd) if=\(device) bs=1M skip=\(offset) count=1 iflag=direct status=none | sha256sum | cut -d' ' -f1")
    }

    private var directRead: String { "\(dd) if=\(device) of=/dev/null bs=4K count=1 iflag=direct status=none" }

    private func startHeldRead() async throws {
        // Keep the parent shell alive to collect this dd's exit status after SSH disconnects.
        try await sh("""
            rm -f /run/held.pid /run/held.exit
            nohup sh -c '
                \(directRead) &
                pid=$!
                echo "$pid" > /run/held.pid
                wait "$pid"
                echo "$?" > /run/held.exit
            ' </dev/null >/run/held.log 2>&1 &
            """)
        try await Task.sleep(for: .seconds(3))
        try #require(try await sh("awk '{print $3}' /proc/$(cat /run/held.pid)/stat") == "D")
    }

    private func reboot() async throws {
        let bootID = "cat /proc/sys/kernel/random/boot_id"
        let previous = try await sh(bootID)
        try #require(UUID(uuidString: previous) != nil)
        let rebooted = try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask {
                // Force it: systemd's clean shutdown waits for the held I/O. Start it in the
                // background, since a forced reboot can leave this SSH session open until a timeout.
                _ = try? await sh("""
                    nohup sh -c 'sleep 1; systemctl reboot -ff 2>/dev/null || reboot -f' >/dev/null 2>&1 &
                    """)
                while !Task.isCancelled {
                    if let id = try? await sh(bootID), UUID(uuidString: id) != nil, id != previous { return true }
                    try await Task.sleep(for: .seconds(1))
                }
                return false
            }
            group.addTask { try await Task.sleep(for: .seconds(90)); return false }
            defer { group.cancelAll() }
            return try await group.next() == true
        }
        try #require(rebooted, "SSH did not return with a new boot ID within 90 seconds")
    }

    @discardableResult
    /// Older dash (Debian 12) has no pipefail; a failed dd still shows as a hash mismatch there.
    private func sh(_ script: String) async throws -> String {
        let result = try await client.runner.run(["shell", vm, "sudo", "sh", "-c", "set -e\n(set -o pipefail) 2>/dev/null && set -o pipefail\n" + script])
        return result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func drain(_ stream: AsyncThrowingStream<LogEntry, Error>) async throws {
        for try await _ in stream {}
    }
}
