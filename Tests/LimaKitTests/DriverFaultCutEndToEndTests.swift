import CryptoKit
import Foundation
import Testing
@testable import LimaKit

/// Recorded power cuts of the fault disk on a real VM (docs/28). Run scripts/build-app.sh first.
/// Alpine by default (`HANALIMA_E2E_TEMPLATE` changes it). Can run beside `DriverFaultDiskEndToEndTests`.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HANALIMA_E2E"] == "1"),
       .enabled(if: ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27,
                "Custom virtio devices require macOS 27 or later"))
struct DriverFaultCutEndToEndTests {
    static let drivers = URL(filePath: FileManager.default.currentDirectoryPath)
        .appending(path: "build/HanaLima.app/Contents/Helpers/HanaLimaDriver.app/Contents/MacOS")

    @Test(.timeLimit(.minutes(15)))
    func recordsPowerCuts() async throws {
        let lab = try await FaultCutLab(name: "hanalima-e2e-fault-cut", drivers: Self.drivers)
        defer { lab.delete() }
        let perWrite = lab.flushesPerWrite

        // The picks and digests are the fixed ones of docs/27 chapter 13 and FaultCutRecordTests.
        let seed42 = try await lab.cutRun([true, true, false, true]) {
            try lab.arm(.init(kind: .powerCut, trigger: .afterFlushes(perWrite), lieOnFlush: .init(keepPercent: 50, seed: 42), recordCut: true))
        }
        let first = try lab.record(of: seed42)
        #expect(first.entries == [true, true, false, true].enumerated().map { .init(block: 3072 + Int64($0), dirtyMask: 255, keep: $1) })
        #expect(first.result?.candidateDigest == "ce8345011b62b1f41a7d0f62167a7a3bc9179a45191be03a6cd71dcd892c8a76")
        #expect(first.result?.selectedDigest == "e237113af6c298487f9119d215771c52e46d6c0fcc6305bd94a4667b52e9395a")
        #expect(first.result == seed42.cut && first.runID == seed42.runID && first.diskID == lab.diskID)
        #expect(first.situation.liedFlushes == perWrite && first.situation.armedDirtyBytes == 0)
        #expect(first.driverVersion.wholeMatch(of: /\d+\.\d+\.\d+ \([1-9]\d*\)/) != nil, "\(first.driverVersion)")

        // The last step of a scenario.
        let seed43 = try await lab.cutRun([true, false, true, false]) {
            try lab.startScenario("""
                steps:
                  - waitSeconds: 1
                  - {kind: powerCut, afterFlushes: \(perWrite), lieOnFlush: {keepPercent: 50, seed: 43}, recordCut: true}
                """)
        }
        let second = try lab.record(of: seed43)
        #expect(second.scenario?.step == 2)
        #expect(second.result?.selectedDigest == "903dbb6f484ae98312576bedf498331f65d162faa8327dc4751b8cd4efb0b0f5")

        // Named blocks: everything else is written back.
        let named = try await lab.cutRun([true, true, false, true]) {
            try lab.arm(.init(kind: .powerCut, trigger: .afterFlushes(perWrite), lieOnFlush: .init(discardBlocks: [3074])))
        }
        #expect(named.lieOnFlush == nil && named.cut?.algorithm == "listed")
        #expect(try lab.record(of: named).condition.selection == .init(method: .discardBlocks, discardBlocks: [3074]))

        // By the place in a file (0–3: false, false, true, true): turning the blocks round turns the
        // pick round, and the two blocks not named stay with the rule by block number.
        #expect(try lab.status().fileBlocksVersion == 1)
        for (blocks, kept) in [([3072, 3073, 3074, 3075], [false, false, true, true]), ([3075, 3074, 3073, 3072], [true, true, false, false]),
                               ([3073, 3072], [false, false, true, false])] as [([Int64], [Bool])] {
            let file = DiskFaultSpec.LieOnFlush.FileBlocks(name: "target", first: 0, blocks: blocks)
            let placed = try await lab.cutRun(kept) {
                try lab.arm(.init(kind: .powerCut, trigger: .afterFlushes(perWrite), lieOnFlush: .init(keepPercent: 50, seed: 43, fileBlocks: file)))
            }
            #expect(placed.cut?.algorithm == "hlf1" && placed.lieOnFlush == .init(keepPercent: 50, seed: 43))
            #expect(try lab.record(of: placed).condition.selection == .init(method: .fileBlocks, keepPercent: 50, seed: 43, fileBlocks: file))
        }

        // The recorded decisions, for the same blocks written the other way round, in a scenario.
        // The record is read once, on arming: that its file is gone by the cut doesn't matter.
        let source = try #require(seed42.cutInfo?.recordID), hash = try #require(seed42.cutInfo?.sha256)
        let sourceFile = FaultCutStore.url(instanceDir: lab.dir, id: source), aside = lab.dir.appending(path: "aside.json")
        let replayed = try await lab.cutRun([true, true, false, true], writes: lab.writeBReversed) {
            try lab.startScenario("steps:\n  - {kind: powerCut, afterFlushes: \(perWrite), replayCut: {source: \"\(source)\", flush: lie}}", replaySHA256: hash)
            try FileManager.default.moveItem(at: sourceFile, to: aside)
        }
        try FileManager.default.moveItem(at: aside, to: sourceFile)
        let again = try lab.record(of: replayed)
        #expect(again.cutID != first.cutID && again.condition.selection.source == source)
        let difference = try first.compared(to: again)
        #expect(difference.sameSectors && difference.runs.allSatisfy(\.isSame))

        // Called off: nothing is lost, the VM runs on, and the next honest flush saves everything.
        let replay = first.replay(as: source)
        #expect(throws: (any Error).self) { try lab.arm(replay, replaySHA256: String(repeating: "0", count: 64)) }
        #expect(throws: (any Error).self) { try lab.arm(first.replay(as: UUID()), replaySHA256: hash) }
        #expect(throws: (any Error).self) { try lab.arm(.init(kind: .powerCut, trigger: .afterFlushes(1), lieOnFlush: .init(discardBlocks: [1 << 40]))) }
        for (fault, sha, writes, expected) in [
            (replay, hash, "\(lab.dd) if=/run/b of=\(lab.device) bs=4K seek=3071 count=1 oflag=direct conv=notrunc status=none; " + lab.writeB,
             "0 blocks not written, 1 more written, 0 with other sectors (0 sectors missing, 8 added)"),
            (DiskFaultSpec(kind: .powerCut, trigger: .afterFlushes(perWrite), lieOnFlush: .init(discardBlocks: [3074, 100])), nil, lab.writeB,
             "1 blocks not written, 0 more written, 0 with other sectors (0 sectors missing, 0 added)"),
            (DiskFaultSpec(kind: .powerCut, trigger: .afterFlushes(perWrite), lieOnFlush: .init(
                keepPercent: 50, seed: 43, fileBlocks: .init(name: "target", first: 0, blocks: [3072, 100, 3071]))), nil,
             "\(lab.dd) if=/run/b of=\(lab.device) bs=512 seek=\(3071 * 8) count=1 oflag=direct conv=notrunc status=none; " + lab.writeB,
             "1 blocks not written, 0 more written, 1 with other sectors (15 sectors missing, 0 added)"),
        ] {
            try await lab.writeAB()
            let run = try lab.status().runID, before = try lab.macBlocks()
            try lab.arm(fault, replaySHA256: sha)
            #expect(try lab.status().armRequestID != nil)
            try await lab.sh(writes)
            let status = try lab.status()
            #expect(status.runID == run && status.phase == .idle && status.liedSinceSync == true && status.armRequestID == nil)
            #expect(status.lastEvent?.kind == .cleared && status.lastEvent?.cutInfo?.mismatch?.description.hasSuffix(expected) == true)
            #expect(try lab.record(of: try #require(status.lastEvent)).result == nil)
            #expect(try lab.macBlocks() == before)
            try await lab.sh("\(lab.dd) if=/dev/zero of=\(lab.device) bs=4K count=1 oflag=direct conv=notrunc,fsync status=none")
            let saved = try lab.macBlocks(), b = try await lab.blockHashes("/run/b", count: 4)
            #expect(Array(saved[1...4]) == b)
            #expect(try await lab.blockHashes(lab.device, count: 6, from: 3071, flags: "iflag=direct") == saved)
            #expect(try lab.status().liedSinceSync == false)
        }
        // Clearing frees the plan, and names the request it means.
        try lab.arm(replay, replaySHA256: hash)
        let armed = try lab.status()
        #expect(armed.armedFault == replay.summary)
        #expect(throws: (any Error).self) { try lab.clear(.init(runID: armed.runID, armRequestID: "another")) }
        try lab.clear(.init(runID: armed.runID, armRequestID: armed.armRequestID))
        #expect(try lab.status().phase == .idle)

        // A plain cut of two sectors nobody flushed.
        for sector in [2, 5] {
            try await lab.sh("\(lab.dd) if=/dev/urandom of=\(lab.device) bs=512 seek=\(3072 * 8 + sector) count=1 oflag=direct conv=notrunc status=none")
        }
        let plain = try await lab.cut { try lab.arm(.init(kind: .powerCut, recordCut: true)) }
        let third = try lab.record(of: plain)
        #expect(third.entries == [.init(block: 3072, dirtyMask: 36, keep: false)])
        #expect(third.condition.flush == .normal && third.result?.writeBack == FaultDiskCutResult.WriteBack.none && plain.droppedBytes == 1024)
        try await lab.start()
        let immediate = third.replay(as: third.cutID), plainHash = try #require(plain.cutInfo?.sha256)
        // Nothing cached: the request itself fails.
        #expect(throws: (any Error).self) { try lab.arm(immediate, replaySHA256: plainHash) }
        #expect(try lab.status().phase == .idle)
        for sector in [5, 2] {
            try await lab.sh("\(lab.dd) if=/dev/urandom of=\(lab.device) bs=512 seek=\(3072 * 8 + sector) count=1 oflag=direct conv=notrunc status=none")
        }
        let plainAgain = try await lab.cut { try lab.arm(immediate, replaySHA256: plainHash) }
        #expect(plainAgain.droppedBytes == 1024 && plainAgain.armedFault?.liesOnFlush == false)

        // A full cache, without and with the record.
        for recorded in [false, true] {
            try await lab.start()
            try await lab.sh("\(lab.dd) if=/dev/urandom of=\(lab.device) bs=1M seek=64 count=64 iflag=fullblock oflag=direct conv=notrunc,fsync status=none")
            try lab.arm(.init(kind: .powerCut, trigger: .afterFlushes(perWrite), lieOnFlush: .init(keepPercent: 50, seed: 42),
                              recordCut: recorded ? true : nil))
            let full = try await lab.cut(writes: "\(lab.dd) if=/dev/zero of=\(lab.device) bs=1M seek=64 count=64 oflag=direct conv=notrunc,fsync status=none") {}
            #expect(full.cut?.candidateBlocks == 16_384 && full.pressureFlushes == full.armedCache?.pressureFlushes)
            if recorded { #expect(try lab.record(of: full).entries.count == 16_384) } else { #expect(full.cutInfo == nil) }
            print("full cache, recorded \(recorded): write-back \(full.cut?.writeBackMilliseconds ?? -1) ms, "
                  + "stopped \(String(format: "%.1f", Date().timeIntervalSince(full.date))) s after the cut (polled); "
                  + "\(lab.driverLog("recorded").last ?? "no record")")
        }
    }
}

/// The disk kept after a power cut (docs/28 chapter 7). A suite of its own, to run beside the others.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HANALIMA_E2E"] == "1"),
       .enabled(if: ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27,
                "Custom virtio devices require macOS 27 or later"))
struct DriverFaultImageEndToEndTests {
    static let drivers = DriverFaultCutEndToEndTests.drivers

    /// Two disks from one power cut: the recovery of the one leaves the image and the other as they were.
    @Test(.timeLimit(.minutes(10))) func startsARecoveryAgainFromTheSameDisk() async throws {
        let lab = try await FaultCutLab(name: "hanalima-e2e-fault-image", drivers: Self.drivers)
        defer { lab.delete() }
        try await lab.sh("""
            command -v mkfs.ext4 >/dev/null || apk add --no-cache e2fsprogs >/dev/null
            mkfs.ext4 -q \(lab.device); mkdir -p /mnt/f; mount \(lab.device) /mnt/f; echo old > /mnt/f/x; sync
            """)
        let cut = try await lab.cut(writes: "echo new > /mnt/f/y; sync; echo newer > /mnt/f/z; sync") {
            // Everything since the last honest flush goes, so what stays is the file system as it was then.
            try lab.arm(.init(kind: .powerCut, trigger: .afterFlushes(3), lieOnFlush: .init(), keepImage: true))
        }
        #expect(cut.armedFault?.keepsImage == true && (cut.cut?.candidateBlocks ?? 0) > 0 && cut.cut?.persistedBytes == 0)
        let image = try #require(FaultCutImage.list(instanceDir: lab.dir).first)
        #expect(image.id == cut.cutInfo?.recordID && image.bytes == 128 << 20)
        let last = try #require(DiskFaultEvent.read(instanceDir: lab.dir, limit: 1).first)
        #expect(last.kind == .cutImage && last.cutInfo?.imageID == image.id && last.cutInfo?.imageError == nil)
        func hash(_ url: URL) throws -> String { CheckedFile.sha256(try Data(contentsOf: url, options: .alwaysMapped)) }
        let kept = FaultCutImage.url(instanceDir: lab.dir, id: image.id), original = try hash(kept)
        #expect(try hash(lab.file) == original)

        let disks = try [FaultCutImage.createDisk(instanceDir: lab.dir, from: image.id), FaultCutImage.createDisk(instanceDir: lab.dir, from: image.id)]
        for (index, disk) in disks.enumerated() {
            try await lab.attach(disk)
            try await lab.start()
            let device = "/dev/disk/by-id/virtio-\(FaultDiskRequest.serial(for: disk))"
            #expect(try await lab.sh("sha256sum \(device) | cut -d' ' -f1") == original)
            try await lab.sh("mkdir -p /mnt/f; mount \(device) /mnt/f; test \"$(cat /mnt/f/x)\" = old; test ! -e /mnt/f/y; test ! -e /mnt/f/z; echo \(index) > /mnt/f/who; umount /mnt/f; sync")
            try await lab.stop()
            #expect(try hash(FaultDiskImage.url(instanceDir: lab.dir, id: disk)) != original)
            #expect(try hash(kept) == original)
            if index == 0 { #expect(try hash(FaultDiskImage.url(instanceDir: lab.dir, id: disks[1])) == original) }
        }
        // `limactl clone` copes with the read-only file; the app then takes it out of the copy.
        let copy = "hanalima-e2e-fault-image-copy"
        defer { E2ECleanup.deleteInstances([copy], environment: ["LIMA_DRIVERS_PATH": Self.drivers.path]) }
        _ = try await lab.client.runner.run(["clone", "--tty=false", lab.vm, copy])
        let copyDir = lab.dir.deletingLastPathComponent().appending(path: copy)
        #expect(FaultCutImage.list(instanceDir: copyDir).map(\.id) == [image.id])
        _ = try await InstanceCopy.finish(copyDir: copyDir, name: copy, source: nil, sourceName: lab.vm, note: "") { _ in }
        #expect(FaultCutImage.list(instanceDir: copyDir).isEmpty && FaultCutStore.list(instanceDir: copyDir).isEmpty)
        #expect(FaultDiskImage.list(instanceDir: copyDir).count == 3)
        #expect(FaultCutImage.list(instanceDir: lab.dir).count == 1)
    }
}

/// A VM with an empty 128 MiB fault disk, and what the power cut tests do with it.
struct FaultCutLab {
    let vm: String
    let drivers: URL
    let client: LimaClient
    let dir: URL
    let diskID: UUID
    let dd: String
    /// Flushes one `dd … conv=fsync` sends.
    let flushesPerWrite: Int

    var device: String { "/dev/disk/by-id/virtio-\(FaultDiskRequest.serial(for: diskID))" }
    var file: URL { FaultDiskImage.url(instanceDir: dir, id: diskID) }

    init(name: String, drivers: URL) async throws {
        try #require(FileManager.default.isExecutableFile(atPath: drivers.appending(path: "lima-driver-hanalima").path),
                     "run scripts/build-app.sh first")
        vm = name
        self.drivers = drivers
        client = LimaClient(limactlURL: LimaClient.locate()!,
                            environment: ProcessInfo.processInfo.environment.merging(["LIMA_DRIVERS_PATH": drivers.path]) { $1 })
        try? await Self.drain(client.delete(vm, force: true))
        do {
            try await Self.drain(client.create(CreateOptions(
                name: vm, template: ProcessInfo.processInfo.environment["HANALIMA_E2E_TEMPLATE"] ?? "alpine", cpus: 2, memoryGiB: 2,
                diskGiB: 10, vmType: .hanalima, mountNone: true)))
            dir = try #require(try await client.list().first { $0.name == name }).instanceDir
            diskID = try FaultDiskImage.create(instanceDir: dir, bytes: 128 << 20)
            try await Self.drain(client.edit(vm, set: [#".vmOpts.hanalima.faultDisk = "\#(diskID.uuidString)""#]))
            try await Self.drain(client.start(vm))
            // uutils dd (Ubuntu 26.04) fails some O_DIRECT reads; Ubuntu also ships GNU dd as gnudd.
            dd = try await Self.sh(client, vm, "if command -v apk >/dev/null; then apk add --no-cache coreutils >/dev/null; fi; command -v gnudd || echo dd")
            let flushes = { [dir] in
                try #require(try DriverControl.send(.init(op: .faultStatus), instanceDir: dir).faultStatus).counts.successfulFlushes
            }
            let before = try flushes()
            let device = "/dev/disk/by-id/virtio-\(FaultDiskRequest.serial(for: diskID))"
            try await Self.sh(client, vm, "\(dd) if=/dev/zero of=\(device) bs=4K count=1 oflag=direct conv=notrunc,fsync status=none")
            flushesPerWrite = try flushes() - before
            try #require(flushesPerWrite >= 1)
        } catch {
            E2ECleanup.deleteInstances([name], environment: ["LIMA_DRIVERS_PATH": drivers.path])
            throw error
        }
    }

    func delete() { E2ECleanup.deleteInstances([vm], environment: ["LIMA_DRIVERS_PATH": drivers.path]) }

    func status() throws -> FaultDiskStatus {
        try #require(try DriverControl.send(.init(op: .faultStatus), instanceDir: dir).faultStatus)
    }

    func arm(_ fault: DiskFaultSpec, replaySHA256: String? = nil) throws {
        _ = try DriverControl.send(.init(op: .faultArm, faultArm: .init(runID: try status().runID, requestID: UUID().uuidString, fault: fault,
                                                                   replaySHA256: replaySHA256)), instanceDir: dir)
    }

    func clear(_ clear: FaultDiskClear) throws { _ = try DriverControl.send(.init(op: .faultClear, faultClear: clear), instanceDir: dir) }

    /// Starts it and waits for the last step, which the writes must meet.
    func startScenario(_ yaml: String, replaySHA256: String? = nil) throws {
        let scenario = try FaultScenario.parse(yaml: yaml, flushNegotiated: true)
        _ = try DriverControl.send(.init(op: .faultScenarioStart, faultScenario: .init(
            runID: try status().runID, requestID: UUID().uuidString, scenario: scenario, replaySHA256: replaySHA256)), instanceDir: dir)
        for _ in 0..<40 where try status().scenario?.step != scenario.steps.count { Thread.sleep(forTimeInterval: 0.25) }
        try #require(try status().scenario?.step == scenario.steps.count)
    }

    func start() async throws { try await Self.drain(client.start(vm)) }
    func stop() async throws { try await Self.drain(client.stop(vm)) }
    func attach(_ disk: UUID) async throws {
        try await Self.drain(client.edit(vm, set: [#".vmOpts.hanalima.faultDisk = "\#(disk.uuidString)""#]))
    }

    /// Arms, runs `writes` in the background (the cut closes SSH), waits for the VM to stop, and returns the cut's event.
    func cut(writes: String? = nil, arm: () throws -> Void) async throws -> DiskFaultEvent {
        let run = try status().runID
        try arm()
        if let writes { _ = try? await sh("nohup sh -c 'sleep 1; \(writes)' >/dev/null 2>&1 &") }
        for _ in 0..<60 {
            if try await client.list().first(where: { $0.name == vm })?.status == .stopped {
                return try #require(DiskFaultEvent.read(instanceDir: dir, limit: .max).first { $0.runID == run && $0.kind == .powerCut })
            }
            try await Task.sleep(for: .seconds(1))
        }
        throw DriverControl.Failure("the VM did not stop within 60 seconds")
    }

    /// Writes A to blocks 3071–3076 and syncs, arms, writes B to 3072–3075, and checks that the
    /// blocks of `kept` hold B after the cut, on the Mac and in the restarted guest.
    func cutRun(_ kept: [Bool], writes: String? = nil, arm: () throws -> Void) async throws -> DiskFaultEvent {
        try await writeAB()
        let a = try await blockHashes("/run/a", count: 6), b = try await blockHashes("/run/b", count: 4)
        #expect(try macBlocks() == a)
        let event = try await cut(writes: writes ?? writeB, arm: arm)
        let expected = [a[0]] + (0..<4).map { kept[$0] ? b[$0] : a[$0 + 1] } + [a[5]]
        #expect(try macBlocks() == expected)
        try await start()
        #expect(try await blockHashes(device, count: 6, from: 3071, flags: "iflag=direct") == expected)
        return event
    }

    func writeAB() async throws {
        try await sh("""
            \(dd) if=/dev/urandom of=/run/a bs=4K count=6 status=none
            \(dd) if=/dev/urandom of=/run/b bs=4K count=4 status=none
            \(dd) if=/run/a of=\(device) bs=4K seek=3071 oflag=direct conv=notrunc,fsync status=none
            """)
    }

    var writeB: String { "\(dd) if=/run/b of=\(device) bs=4K seek=3072 oflag=direct conv=notrunc,fsync status=none" }

    var writeBReversed: String {
        [3, 2, 1, 0].map { "\(dd) if=/run/b of=\(device) bs=4K skip=\($0) seek=\(3072 + $0) count=1 oflag=direct conv=notrunc\($0 == 0 ? ",fsync" : "") status=none" }
            .joined(separator: "; ")
    }

    func blockHashes(_ file: String, count: Int, from first: Int = 0, flags: String = "") async throws -> [String] {
        try await sh("""
            for i in $(seq \(first) \(first + count - 1)); do
                \(dd) if=\(file) bs=4K skip=$i count=1 \(flags) status=none | sha256sum | cut -d' ' -f1
            done
            """).split(separator: "\n").map(String.init)
    }

    func macBlocks() throws -> [String] {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        try handle.seek(toOffset: 3071 * 4096)
        let data = try #require(try handle.read(upToCount: 6 * 4096))
        return (0..<6).map { CheckedFile.sha256(data[data.startIndex + $0 * 4096 ..< data.startIndex + ($0 + 1) * 4096]) }
    }

    /// The saved record the event names, whose hash must be the event's.
    func record(of event: DiskFaultEvent) throws -> FaultCutRecord {
        #expect(event.cutInfo?.saveError == nil)
        let loaded = try FaultCutStore.load(instanceDir: dir, id: try #require(event.cutInfo?.recordID))
        #expect(loaded.sha256 == event.cutInfo?.sha256)
        return loaded.record
    }

    func driverLog(_ word: String) -> [Substring] {
        ((try? String(contentsOf: dir.appending(path: "driver.stderr.log"), encoding: .utf8)) ?? "").split(separator: "\n").filter { $0.contains(word) }
    }

    @discardableResult
    func sh(_ script: String) async throws -> String { try await Self.sh(client, vm, script) }

    @discardableResult
    private static func sh(_ client: LimaClient, _ vm: String, _ script: String) async throws -> String {
        let result = try await client.runner.run(["shell", vm, "sudo", "sh", "-c", "set -e\n(set -o pipefail) 2>/dev/null && set -o pipefail\n" + script])
        return result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func drain(_ stream: AsyncThrowingStream<LogEntry, Error>) async throws {
        for try await _ in stream {}
    }
}
