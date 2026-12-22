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
        // Twice the cache, so a lying cut can meet a write-back for room (docs/27 chapter 13).
        let id = try FaultDiskImage.create(instanceDir: dir, bytes: 128 << 20)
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
        func arm(_ kind: DiskFaultSpec.Kind, seconds: Int? = nil, delayMilliseconds: Int? = nil) throws {
            let arm = FaultDiskArm(runID: runID, requestID: UUID().uuidString,
                                   fault: .init(kind: kind, seconds: seconds, delayMilliseconds: delayMilliseconds))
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

        // Delay (docs/27 chapter 10): each request waits on its own deadline, so parallel reads don't add up.
        /// Five direct reads, shortest first.
        func timedReads() async throws -> [Double] {
            let lines = try await sh("""
                for i in 1 2 3 4 5; do
                    read -r before rest < /proc/uptime
                    \(directRead)
                    read -r after rest < /proc/uptime
                    echo "$before $after"
                done
                """).split(separator: "\n")
            let times = lines.compactMap { line -> Double? in
                let parts = line.split(separator: " ").compactMap { Double($0) }
                return parts.count == 2 ? parts[1] - parts[0] : nil
            }.sorted()
            try #require(times.count == 5, "\(lines)")
            return times
        }
        func medianRead() async throws -> Double { try await timedReads()[2] }
        let base = try await medianRead()
        try arm(.delay, seconds: 60, delayMilliseconds: 500)
        let delayed = try await medianRead()
        #expect(delayed >= 0.45 && delayed < 1.5, "base \(base), delayed \(delayed)")
        let parallel = try await sh("""
            read -r before rest < /proc/uptime
            pids=
            for i in 0 1 2 3; do \(dd) if=\(device) of=/dev/null bs=4K skip=$i count=1 iflag=direct status=none & pids="$pids $!"; done
            for p in $pids; do wait $p; done
            read -r after rest < /proc/uptime
            echo "$before $after"
            """).split(separator: " ").compactMap { Double($0) }
        try #require(parallel.count == 2)
        let together = parallel[1] - parallel[0]
        #expect(together >= 0.45 && together < 1.0, "four parallel reads took \(together) s")
        let delayedCount = try status(dir).counts.delayed
        #expect(delayedCount >= 9, "delayed \(delayedCount)")
        try DriverControl.send(.init(op: .faultClear, faultClear: .init(runID: runID)), instanceDir: dir)
        let recovered = try await medianRead()
        print("delay: base \(base) s, delayed \(delayed) s, parallel \(parallel[1] - parallel[0]) s, after clear \(recovered) s")
        #expect(recovered < 0.3, "base \(base), after clear \(recovered)")
        #expect(try status(dir).pending == 0)
        // Clearing releases a request that is still waiting, long before its own deadline.
        try arm(.delay, seconds: 60, delayMilliseconds: 10_000)
        async let waiting = timedReads()
        var queued = false
        for _ in 0..<50 where !queued {
            try await Task.sleep(for: .milliseconds(100))
            queued = try status(dir).pending > 0
        }
        try #require(queued, "the read never reached the disk")
        try DriverControl.send(.init(op: .faultClear, faultClear: .init(runID: runID)), instanceDir: dir)
        let released = try await waiting
        print("delay: a 10 s delay cleared while waiting, reads \(released) s")
        #expect(released.last! < 6, "a cleared delay kept its requests waiting: \(released) s")
        #expect(try status(dir).pending == 0)
        #expect(try events(.delay).map(\.kind).suffix(3) == [.armed, .fired, .cleared])

        // Scenarios (docs/27 chapter 11): faults in order, run by the driver.
        func startScenario(_ yaml: String) throws -> String {
            let scenario = try FaultScenario.parse(yaml: yaml, flushNegotiated: true)
            let id = UUID().uuidString
            // The current run: the last scenario starts after the VM restarted.
            let run = try status(dir).runID
            _ = try DriverControl.send(.init(op: .faultScenarioStart, faultScenario: .init(runID: run, requestID: id, scenario: scenario)),
                                       instanceDir: dir)
            return id
        }
        func scenarioResult(_ id: String, within seconds: Int) async throws -> FaultScenarioRun.Result? {
            for _ in 0..<(seconds * 4) {
                if let scenario = try status(dir).scenario, scenario.id == id, let result = scenario.result { return result }
                try await Task.sleep(for: .milliseconds(250))
            }
            return nil
        }
        // An I/O error, a quiet wait, then a delay: the guest's reads fail, pass, then slow down.
        let switching = try startScenario("""
            steps:
              - kind: ioError
                seconds: 3
              - waitSeconds: 3
              - kind: delay
                delayMilliseconds: 500
                seconds: 3
            """)
        let reads = try await sh("""
            end=$(( $(cut -d. -f1 /proc/uptime) + 10 ))
            while [ "$(cut -d. -f1 /proc/uptime)" -lt "$end" ]; do
                read -r before rest < /proc/uptime
                if \(directRead) 2>/dev/null; then result=ok; else result=err; fi
                read -r after rest < /proc/uptime
                echo "$before $after $result"
                sleep 0.2
            done
            """).split(separator: "\n").compactMap { line -> String? in
                let parts = line.split(separator: " ")
                guard parts.count == 3, let before = Double(parts[0]), let after = Double(parts[1]) else { return nil }
                return parts[2] == "err" ? "err" : after - before >= 0.45 ? "slow" : "ok"
            }
        // Collapse repeats: the phases in the order the guest saw them.
        let phases = reads.reduce(into: [String]()) { if $0.last != $1 { $0.append($1) } }
        print("scenario: guest saw \(phases)")
        #expect(phases.starts(with: ["err", "ok", "slow"]), "\(reads)")
        #expect(try await scenarioResult(switching, within: 10) == .finished)
        let tagged = try events(.delay).last { $0.kind == .fired }
        #expect(tagged?.scenario?.id == switching && tagged?.scenario?.step == 3 && tagged?.scenario?.total == 3)

        // Requests a hold kept don't count toward the next step's trigger.
        let counting = try startScenario("""
            steps:
              - kind: hold
                seconds: 2
              - kind: ioError
                afterWrites: 1
                seconds: 5
            """)
        // One 4 KiB request each: a larger write could be split, and its later parts would fail.
        let write4K = "\(dd) if=/dev/urandom of=\(device) bs=4K count=1 seek=768 oflag=direct conv=notrunc status=none"
        _ = try await sh(write4K)  // held, then released
        var next = try status(dir)
        #expect(next.phase == .armed && next.remaining == 1 && next.scenario?.step == 2)
        _ = try await sh(write4K)  // this one fires the I/O error
        #expect(try await sh("if \(directRead) 2>/dev/null; then echo ok; else echo err; fi") == "err")
        #expect(try await scenarioResult(counting, within: 10) == .finished)

        // Cancelling releases a held read, and the power cut after it never arms.
        let cancelled = try startScenario("""
            steps:
              - kind: hold
                seconds: 60
              - kind: powerCut
            """)
        try await startHeldRead()
        // A cancel for another scenario, and a clear for a single fault, are refused.
        for other in [UUID().uuidString, nil] {
            #expect(throws: DriverControl.Failure.self) {
                try DriverControl.send(.init(op: .faultClear, faultClear: .init(runID: runID, scenarioID: other)), instanceDir: dir)
            }
        }
        try DriverControl.send(.init(op: .faultClear, faultClear: .init(runID: runID, scenarioID: cancelled)), instanceDir: dir)
        try await Task.sleep(for: .seconds(1))
        #expect(try await sh("cat /run/held.exit") == "0")
        next = try status(dir)
        #expect(next.scenario?.result == .cancelled && next.phase == .idle)

        // While paused, a step that ends starts no new one until the resume.
        let pausing = try startScenario("""
            steps:
              - waitSeconds: 2
              - kind: ioError
                seconds: 2
            """)
        _ = try DriverControl.send(.init(op: .pause), instanceDir: dir)
        try await Task.sleep(for: .seconds(4))
        next = try status(dir)
        #expect(next.scenario?.step == 1 && next.phase == .idle)
        _ = try DriverControl.send(.init(op: .resume), instanceDir: dir)
        next = try status(dir)
        #expect(next.scenario?.step == 2 && next.phase == .active)
        #expect(try await scenarioResult(pausing, within: 10) == .finished)

        // Bad sectors (docs/27 chapter 9) on MiB 4 to 6, which nothing above touched.
        func sectors(_ edit: (BadSectorTable, String) -> FaultSectorsEdit) throws -> BadSectorTable {
            let current = try DriverControl.send(.init(op: .faultSectors), instanceDir: dir)
            let table = try #require(current.badSectors)
            let request = edit(table, try #require(current.faultStatus).runID)
            return try #require(try DriverControl.send(.init(op: .faultEditSectors, faultEditSectors: request), instanceDir: dir).badSectors)
        }
        func add(_ kind: BadSectorEntry.Kind, _ start: UInt64, _ count: UInt64) throws -> BadSectorTable {
            try sectors { table, run in
                FaultSectorsEdit(runID: run, requestID: UUID().uuidString, diskID: id, expectedRevision: table.revision,
                                 add: BadSectorEntry(kind: kind, ranges: [SectorRange(start: start, count: count)]))
            }
        }
        func fails(_ block: Int) async throws -> Bool {
            try await sh("if \(dd) if=\(device) of=/dev/null bs=4K skip=\(block) count=1 iflag=direct status=none 2>/dev/null; then echo ok; else echo failed; fi") == "failed"
        }
        _ = try add(.unreadable, 8200, 8)  // 4 MiB + 4 KiB
        #expect(try await fails(1025))
        #expect(try await !fails(1024))
        #expect(try await !fails(1026))
        #expect((try status(dir).badSectors?.stats.failedReads ?? 0) > 0)

        // Write A, lose the second 4 KiB, write B: B everywhere but that block, which keeps A.
        _ = try await writeMiB(at: 5, flush: true)
        try await sh("cp /run/source /run/a")
        _ = try add(.writeLost, 10248, 8)  // 5 MiB + 4 KiB
        _ = try await writeMiB(at: 5, flush: true)
        for (skip, file, fileSkip) in [(1281, "/run/a", 1), (1280, "/run/source", 0), (1282, "/run/source", 2)] {
            let expected = try await sh("\(dd) if=\(file) bs=4K skip=\(fileSkip) count=1 status=none | sha256sum | cut -d' ' -f1")
            let actual = try await sh("\(dd) if=\(device) bs=4K skip=\(skip) count=1 iflag=direct status=none | sha256sum | cut -d' ' -f1")
            #expect(actual == expected, "block \(skip)")
        }

        // Rewriting the middle block heals only that block; the entry keeps both ends.
        let healing = try add(.repairOnWrite, 12288, 24)  // 6 MiB, three blocks
        for block in 1536...1538 { #expect(try await fails(block), "block \(block)") }
        try await sh("\(dd) if=/dev/urandom of=\(device) bs=4K seek=1537 count=1 oflag=direct conv=notrunc,fsync status=none")
        #expect(try await !fails(1537))
        for block in [1536, 1538] { #expect(try await fails(block), "block \(block)") }
        let healed = try #require(try DriverControl.send(.init(op: .faultSectors), instanceDir: dir).badSectors)
        let entry = try #require(healed.entries.first { $0.kind == .repairOnWrite })
        #expect(entry.ranges == [SectorRange(start: 12288, count: 8), SectorRange(start: 12304, count: 8)])
        #expect(healed.revision == healing.revision + 1)
        do {
            _ = try sectors { table, run in
                FaultSectorsEdit(runID: run, requestID: UUID().uuidString, diskID: id, expectedRevision: table.revision - 1, removeAll: true)
            }
            Issue.record("The driver accepted a stale bad-sector edit")
        } catch let failure as DriverControl.Failure {
            #expect(failure.description.contains("the bad-sector table has changed"), "\(failure)")
        }

        // While paused, the driver refuses additions and accepts removals (BadSectorAccess).
        let lostID = try #require(healed.entries.first { $0.kind == .writeLost }?.id)
        _ = try DriverControl.send(.init(op: .pause), instanceDir: dir)
        do {
            _ = try add(.unreadable, 16384, 8)
            Issue.record("The driver added bad sectors to a paused VM")
        } catch let failure as DriverControl.Failure {
            #expect(failure.description.contains("the VM is paused"), "\(failure)")
        }
        let removed = try sectors { table, run in
            FaultSectorsEdit(runID: run, requestID: UUID().uuidString, diskID: id, expectedRevision: table.revision, remove: lostID)
        }
        #expect(!removed.entries.contains { $0.id == lostID })
        _ = try DriverControl.send(.init(op: .resume), instanceDir: dir)

        // A scenario adds bad sectors at its turn (docs/27 chapter 12), against the table it was checked with.
        func startSectorScenario(_ scenario: FaultScenario, revision: UInt64? = nil) throws -> String {
            let current = try #require(try DriverControl.send(.init(op: .faultSectors), instanceDir: dir).badSectors)
            let requestID = UUID().uuidString
            _ = try DriverControl.send(.init(op: .faultScenarioStart, faultScenario: .init(
                runID: try status(dir).runID, requestID: requestID, scenario: scenario,
                diskID: id, expectedRevision: revision ?? current.revision)), instanceDir: dir)
            return requestID
        }
        let adding = try FaultScenario.parse(yaml: """
            steps:
              - waitSeconds: 2
              - addBadSectors: {kind: unreadable, ranges: [{start: 18432, count: 8}]}
            """, flushNegotiated: true)  // 9 MiB, untouched so far
        #expect(try await !fails(2304))
        let staleRevision = try #require(try DriverControl.send(.init(op: .faultSectors), instanceDir: dir).badSectors).revision - 1
        do {
            _ = try startSectorScenario(adding, revision: staleRevision)
            Issue.record("The driver started a scenario checked against an old table")
        } catch let failure as DriverControl.Failure {
            #expect(failure.description.contains("the bad-sector table has changed"), "\(failure)")
        }
        let addingID = try startSectorScenario(adding)
        #expect(try await !fails(2304))  // still waiting
        #expect(try await scenarioResult(addingID, within: 10) == .finished)
        #expect(try await fails(2304))
        // The entry stays after the end, and its record carries the scenario's step.
        let added = try Data(contentsOf: dir.appending(path: "hanalima-fault-events.jsonl")).split(separator: 10).last {
            $0.contains(Data("sectorsAdded".utf8))
        }
        #expect(String(decoding: try #require(added), as: UTF8.self).contains(addingID))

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
        // The table outlives the power cut and the new run.
        for block in [1025, 1536] { #expect(try await fails(block), "block \(block)") }
        try await drain(client.stop(vm))

        // A damaged table refuses the start rather than silently dropping the bad sectors.
        let tableFile = BadSectorStore.url(instanceDir: dir, id: id)
        let saved = try Data(contentsOf: tableFile)
        try Data("{".utf8).write(to: tableFile)
        var refused = false
        do { try await drain(client.start(vm)) } catch { refused = true }
        #expect(refused)
        #expect(try Data(contentsOf: tableFile) == Data("{".utf8))
        // Refused for the table, not for a lock still held by the previous driver.
        let log = ["ha.stderr.log", "driver.stderr.log"].map {
            (try? String(contentsOf: dir.appending(path: $0), encoding: .utf8)) ?? ""
        }.joined()
        #expect(log.contains("\(tableFile.lastPathComponent): "), "the start was refused for another reason: \(log.suffix(1500))")
        try? await drain(client.stop(vm, force: true))
        try saved.write(to: tableFile)

        // Stage 5B: pick bad sectors from a guest file on ext4, first on the whole disk, then on a partition.
        try FileManager.default.removeItem(at: tableFile)
        try await drain(client.start(vm))
        let serial = FaultDiskRequest.serial(for: id)
        func probe(_ path: String) async throws -> GuestFileExtents {
            let script = try #require(GuestFileExtents.script(path: path, serial: serial))
            var lines: [String] = []
            for try await line in client.runScript(in: vm, script: script, asRoot: false) {
                if case .stdout(let text) = line { lines.append(text) }
            }
            return try GuestFileExtents.parse(lines)
        }
        func fileFails(block: Int) async throws -> Bool {
            try await sh("if \(dd) if=/mnt/f/data.bin of=/dev/null bs=4K skip=\(block) count=1 iflag=direct status=none 2>/dev/null; then echo ok; else echo failed; fi") == "failed"
        }
        try await sh("""
            if command -v apk >/dev/null; then apk add --no-cache e2fsprogs e2fsprogs-extra sfdisk; fi
            mkfs.ext4 -q -F \(device)
            mkdir -p /mnt/f
            mount \(device) /mnt/f
            """)
        for partitioned in [false, true] {
            try await sh("""
                head -c 1048576 /dev/urandom > /mnt/f/data.bin
                chmod 644 /mnt/f/data.bin
                sync
                """)
            let file = try await probe("/mnt/f/data.bin")
            #expect((file.partition != nil) == partitioned)
            #expect(file.partitionStart == (partitioned ? 2048 : 0))
            let ranges = try file.ranges(offset: 0, length: 4096)
            #expect(ranges.count == 1 && ranges.first?.count == 8)
            _ = try sectors { table, run in
                FaultSectorsEdit(runID: run, requestID: UUID().uuidString, diskID: id, expectedRevision: table.revision,
                                 add: BadSectorEntry(kind: .unreadable, ranges: ranges, label: "/mnt/f/data.bin"))
            }
            #expect(try await fileFails(block: 0), "partitioned: \(partitioned)")
            #expect(try await !fileFails(block: 1), "partitioned: \(partitioned)")
            // Written but not synced: usually not placed yet, but writeback may have placed it.
            try await sh("head -c 100 /dev/urandom > /mnt/f/fresh.bin; chmod 644 /mnt/f/fresh.bin")
            let fresh = try await probe("/mnt/f/fresh.bin")
            do {
                _ = try fresh.ranges(offset: 0, length: 100)
            } catch {
                #expect(error == .notAllocated(.notPlaced))
            }
            // The boot disk is refused.
            await #expect(throws: GuestFileExtents.Failure.notOnFaultDisk) { _ = try await probe("/etc/hostname") }
            // A scenario's step names the file's second 4 KiB; the app turns it into sectors before the start.
            let draft = try FaultScenarioDraft.parse(yaml: """
                steps:
                  - addBadSectors: {kind: unreadable, file: {path: /mnt/f/data.bin, offset: 4096, length: 4096}}
                """, flushNegotiated: true)
            let fromFile = try draft.resolved { kind, selection in
                BadSectorEntry(kind: kind, ranges: try file.ranges(offset: selection.offset, length: selection.length ?? .max))
            }
            #expect(try await !fileFails(block: 1))
            #expect(try await scenarioResult(try startSectorScenario(fromFile), within: 10) == .finished)
            #expect(try await fileFails(block: 1), "partitioned: \(partitioned)")
            #expect(try await !fileFails(block: 2), "partitioned: \(partitioned)")
            _ = try sectors { table, run in
                FaultSectorsEdit(runID: run, requestID: UUID().uuidString, diskID: id, expectedRevision: table.revision, removeAll: true)
            }
            if !partitioned {
                try await sh("""
                    umount /mnt/f
                    printf 'start=2048, size=81920, type=83\\n' | sfdisk -q \(device)
                    sleep 1
                    if command -v mdev >/dev/null; then mdev -s || true; fi
                    disk=$(readlink -f \(device))
                    part=${disk}1; [ -b "$part" ] || part=${disk}p1
                    mkfs.ext4 -q -F "$part"
                    mount "$part" /mnt/f
                    """)
            }
        }
        let lineDecoder = JSONDecoder()
        lineDecoder.dateDecodingStrategy = .iso8601
        // The flush-lying power cut (docs/27 chapter 13), on MiB 12, which nothing above touched.
        try await sh("umount /mnt/f")
        func onMac(_ mib: Int) throws -> String {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            try handle.seek(toOffset: UInt64(mib) << 20)
            return Self.sha256(try #require(try handle.read(upToCount: 1 << 20)))
        }
        func waitStopped() async throws {
            for _ in 0..<60 {
                if try await client.list().first(where: { $0.name == vm })?.status == .stopped { return }
                try await Task.sleep(for: .seconds(1))
            }
            Issue.record("the VM did not stop within 60 seconds")
        }
        let synced = try await writeMiB(at: 12, flush: true)
        #expect(try onMac(12) == synced)
        // A lie answers the flush: the guest's fsync succeeds and reads B, the file keeps A.
        let lying = try startScenario("steps:\n  - {kind: powerCut, afterFlushes: 1000, lieOnFlush: {}}")
        let lied1 = try await writeMiB(at: 12, flush: true)
        #expect(try await readMiB(at: 12) == lied1)
        #expect(try onMac(12) == synced)
        let lied = try status(dir)
        let perWrite = lied.counts.liedFlushes  // flushes one `dd ... conv=fsync` sends
        try #require(perWrite >= 1)
        #expect(lied.liedSinceSync == true)
        #expect(lied.lieOnFlush == .init() && lied.armedFault?.liesOnFlush == true)
        // Cancelling ends the lie without writing back; the next flush writes everything.
        _ = try DriverControl.send(.init(op: .faultClear, faultClear: .init(runID: lied.runID, scenarioID: lying)), instanceDir: dir)
        #expect(try onMac(12) == synced)
        #expect(try status(dir).liedSinceSync == true)
        _ = try await writeMiB(at: 13, flush: true)
        #expect(try onMac(12) == lied1)
        #expect(try status(dir).liedSinceSync == false)

        // A single lying cut: one write lied about, the next one cuts. After the restart the guest reads B, not C.
        let lieRun = try status(dir).runID
        _ = try DriverControl.send(.init(op: .faultArm, faultArm: .init(
            runID: lieRun, requestID: UUID().uuidString,
            fault: .init(kind: .powerCut, trigger: .afterFlushes(perWrite + 1), lieOnFlush: .init()))), instanceDir: dir)
        let lied2 = try await writeMiB(at: 12, flush: true)
        #expect(try await readMiB(at: 12) == lied2)
        #expect(try onMac(12) == lied1)
        // Start it a second later in the background: the cut can close this SSH session.
        _ = try? await sh("nohup sh -c 'sleep 1; \(dd) if=/dev/urandom of=\(device) bs=1M seek=12 count=1 oflag=direct conv=notrunc,fsync' >/dev/null 2>&1 &")
        try await waitStopped()
        let lieCut = try #require(try Data(contentsOf: dir.appending(path: "hanalima-fault-events.jsonl")).split(separator: 10)
            .map { try lineDecoder.decode(DiskFaultEvent.self, from: $0) }.last { $0.runID == lieRun && $0.kind == .powerCut })
        #expect(lieCut.lieOnFlush == .init())
        #expect(lieCut.counts.liedFlushes == perWrite + 1)
        #expect(lieCut.armedCache?.pressureFlushes == lieCut.pressureFlushes)
        try await drain(client.start(vm))
        #expect(try await readMiB(at: 12) == lied1)
        #expect(try onMac(12) == lied1)

        // Stage 8B: the seed picks which 4 KiB blocks a lying cut keeps. A covers blocks 3071–3076,
        // B 3072–3075; the expected picks are the fixed table in docs/27 chapter 13, not computed here.
        func blockHashes(_ file: String, count: Int, from first: Int = 0, flags: String = "") async throws -> [String] {
            try await sh("""
                for i in $(seq \(first) \(first + count - 1)); do
                    \(dd) if=\(file) bs=4K skip=$i count=1 \(flags) status=none | sha256sum | cut -d' ' -f1
                done
                """)
                .split(separator: "\n").map(String.init)
        }
        func macBlocks() throws -> [String] {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            try handle.seek(toOffset: 3071 * 4096)
            let data = try #require(try handle.read(upToCount: 6 * 4096))
            return (0..<6).map { Self.sha256(data[data.startIndex + $0 * 4096 ..< data.startIndex + ($0 + 1) * 4096]) }
        }
        func lastCut(_ run: String) throws -> DiskFaultEvent {
            try #require(try Data(contentsOf: dir.appending(path: "hanalima-fault-events.jsonl")).split(separator: 10)
                .map { try lineDecoder.decode(DiskFaultEvent.self, from: $0) }.last { $0.runID == run && $0.kind == .powerCut })
        }
        /// Write A and sync, arm, then run `writes` in the background (the cut closes SSH), and restart.
        func cutRun(_ kept: [Bool], writes: String, arm: (String) throws -> Void) async throws -> DiskFaultEvent {
            try await sh("""
                \(dd) if=/dev/urandom of=/run/a bs=4K count=6 status=none
                \(dd) if=/dev/urandom of=/run/b bs=4K count=4 status=none
                \(dd) if=/run/a of=\(device) bs=4K seek=3071 oflag=direct conv=notrunc,fsync status=none
                """)
            let a = try await blockHashes("/run/a", count: 6), b = try await blockHashes("/run/b", count: 4)
            #expect(try macBlocks() == a)
            let run = try status(dir).runID
            try arm(run)
            _ = try? await sh("nohup sh -c 'sleep 1; \(writes)' >/dev/null 2>&1 &")
            try await waitStopped()
            let event = try lastCut(run)
            let expected = [a[0]] + (0..<4).map { kept[$0] ? b[$0] : a[$0 + 1] } + [a[5]]
            #expect(try macBlocks() == expected)
            try await drain(client.start(vm))
            #expect(try await blockHashes(device, count: 6, from: 3071, flags: "iflag=direct") == expected)
            return event
        }
        func armLie(_ seed: UInt32) -> (String) throws -> Void {
            { run in
                _ = try DriverControl.send(.init(op: .faultArm, faultArm: .init(
                    runID: run, requestID: UUID().uuidString,
                    fault: .init(kind: .powerCut, trigger: .afterFlushes(perWrite), lieOnFlush: .init(keepPercent: 50, seed: seed)))),
                    instanceDir: dir)
            }
        }
        let writeB = "\(dd) if=/run/b of=\(device) bs=4K seek=3072 oflag=direct conv=notrunc,fsync status=none"
        let seed42 = try await cutRun([true, true, false, true], writes: writeB, arm: armLie(42))
        #expect(seed42.cut?.writeBack == .succeeded)
        #expect(seed42.cut.map { ($0.candidateBytes, $0.selectedBytes, $0.persistedBytes) } ?? (0, 0, nil) == (16384, 12288, 12288))
        #expect(seed42.droppedBytes == 4096)
        let seed43 = try await cutRun([true, false, true, false], writes: writeB, arm: armLie(43))
        #expect(seed43.cut?.candidateDigest == seed42.cut?.candidateDigest)
        #expect(seed43.cut?.selectedDigest != seed42.cut?.selectedDigest)
        // The same blocks written one by one, last first, then a flush: the same pick and digests.
        let reversed = (0..<4).reversed().map {
            "\(dd) if=/run/b of=\(device) bs=4K skip=\($0) seek=\(3072 + $0) count=1 oflag=direct conv=notrunc status=none"
        }.joined(separator: "; ") + "; \(dd) if=/run/b of=\(device) bs=4K seek=3072 count=1 oflag=direct conv=notrunc,fsync status=none"
        let again = try await cutRun([true, true, false, true], writes: reversed, arm: armLie(42))
        #expect(again.cut?.candidateDigest == seed42.cut?.candidateDigest)
        #expect(again.cut?.selectedDigest == seed42.cut?.selectedDigest)

        // In a scenario after a hold and a lost-write entry on block 3073: the entry wins over the pick.
        let combined = try await cutRun([true, false, false, true], writes: writeB) { _ in
            _ = try startSectorScenario(try FaultScenario.parse(yaml: """
                steps:
                  - {kind: hold, seconds: 2}
                  - addBadSectors: {kind: writeLost, ranges: [{start: 24584, count: 8}]}
                  - {kind: powerCut, afterFlushes: \(perWrite), lieOnFlush: {keepPercent: 50, seed: 42}}
                """, flushNegotiated: true))
            // The background write must meet the last step, not the hold.
            for _ in 0..<40 where try status(dir).scenario?.step != 3 { Thread.sleep(forTimeInterval: 0.25) }
            try #require(try status(dir).scenario?.step == 3)
        }
        #expect(combined.scenario?.step == 3)
        _ = try sectors { table, run in
            FaultSectorsEdit(runID: run, requestID: UUID().uuidString, diskID: id, expectedRevision: table.revision, removeAll: true)
        }

        // A full cache is written back even while flushes lie: 64 MiB on MiB 64–127 fills it, the next
        // 4 KiB write sends it all to the file first, and only that 4 KiB is lost at the cut.
        let big = try await sh("""
            \(dd) if=/dev/urandom of=/tmp/big bs=1M count=64 iflag=fullblock status=none
            sha256sum /tmp/big | cut -d' ' -f1
            """)
        let keptBlock = try macBlocks()[1]
        let pressureRun = try status(dir).runID
        try #require(try status(dir).dirtyBytes == 0)
        _ = try DriverControl.send(.init(op: .faultArm, faultArm: .init(
            runID: pressureRun, requestID: UUID().uuidString,
            fault: .init(kind: .powerCut, trigger: .afterFlushes(perWrite), lieOnFlush: .init()))), instanceDir: dir)
        try await sh("\(dd) if=/tmp/big of=\(device) bs=1M seek=64 oflag=direct conv=notrunc status=none")
        #expect(try status(dir).dirtyBytes == 64 << 20)
        _ = try? await sh("nohup sh -c 'sleep 1; \(dd) if=/dev/urandom of=\(device) bs=4K seek=3072 count=1 oflag=direct conv=notrunc,fsync status=none' >/dev/null 2>&1 &")
        try await waitStopped()
        let pressureCut = try lastCut(pressureRun)
        #expect(pressureCut.pressureFlushes.map { $0 - (pressureCut.armedCache?.pressureFlushes ?? 0) } == 1)
        #expect(pressureCut.droppedBytes == 4096)
        let bigOnMac: String = try {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            try handle.seek(toOffset: 64 << 20)
            return Self.sha256(try #require(try handle.read(upToCount: 64 << 20)))
        }()
        #expect(bigOnMac == big)
        #expect(try macBlocks()[1] == keptBlock)
        try await drain(client.start(vm))

        // A scenario's last step cuts the power; the run's end is logged before the VM stops.
        // Short reads with gaps between them, so the cut comes as a request is received: freeing that
        // request unreturned ended the driver before the VM stopped (docs/27 chapter 16).
        try await sh("""
            for i in 1 2 3; do
                nohup sh -c 'while :; do \(directRead); sleep 0.01; done' </dev/null >/dev/null 2>&1 &
            done
            """)
        let readsBefore = try status(dir).counts.requests
        try await Task.sleep(for: .seconds(2))
        #expect(try status(dir).counts.requests > readsBefore + 20, "the reads reach the disk")
        _ = try startScenario("steps:\n  - waitSeconds: 1\n  - kind: powerCut")
        for _ in 0..<60 {
            if try await client.list().first(where: { $0.name == vm })?.status == .stopped { break }
            try await Task.sleep(for: .seconds(1))
        }
        if try await client.list().first(where: { $0.name == vm })?.status != .stopped {
            let lima = try await client.list().first(where: { $0.name == vm })
            let pgrep = Process()
            pgrep.executableURL = URL(filePath: "/usr/bin/pgrep")
            pgrep.arguments = ["-fl", "lima-driver-hanalima"]
            let pipe = Pipe()
            pgrep.standardOutput = pipe
            try? pgrep.run()
            let drivers = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            print("scenario: not stopped; Lima \(String(describing: lima?.status)), drivers \(drivers); status \(String(describing: try? status(dir)))")
            let log = (try? String(contentsOf: dir.appending(path: "hanalima-fault-events.jsonl"), encoding: .utf8)) ?? ""
            print(log.split(separator: "\n").suffix(6).joined(separator: "\n"))
            let driverLog = (try? String(contentsOf: dir.appending(path: "driver.stderr.log"), encoding: .utf8)) ?? ""
            print("driver log:\n" + driverLog.split(separator: "\n").suffix(25).joined(separator: "\n"))
        }
        try #require(try await client.list().first { $0.name == vm }?.status == .stopped)
        let lastLines = try Data(contentsOf: dir.appending(path: "hanalima-fault-events.jsonl")).split(separator: 10).suffix(2)
        let tail = try lastLines.map { try lineDecoder.decode(DiskFaultEvent.self, from: $0) }
        #expect(tail.map(\.kind) == [.powerCut, .scenarioEnded])
        #expect(tail.last?.scenario?.result == .powerCut && tail.first?.scenario?.step == 2)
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
