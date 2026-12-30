import Foundation
import Testing
@testable import LimaKit

@Suite struct GuestClockTests {
    /// An empty store as Virtualization makes it, up to what `EFIVariableStore` reads.
    private func emptyStore(size: Int = 0x4000) -> Data {
        var bytes = [UInt8](repeating: 0xFF, count: size + 0x48)
        let id: [UInt8] = [0x78, 0x2C, 0xF3, 0xAA, 0x7B, 0x94, 0x9A, 0x43, 0xA1, 0x80, 0x2E, 0x14, 0x4E, 0xC3, 0x77, 0x92]
        bytes.replaceSubrange(0x48..<0x58, with: id)
        bytes.replaceSubrange(0x58..<0x5C, with: withUnsafeBytes(of: UInt32(size).littleEndian, Array.init))
        bytes.replaceSubrange(0x5C..<0x5E, with: [0x5A, 0xFE])
        return Data(bytes)
    }

    @Test func onlyTheTriedDivisorsAreTaken() {
        #expect(GuestClock.divisor(nil) == 1 && GuestClock.divisor(.int(1)) == 1 && GuestClock.divisor(.int(10)) == 10)
        #expect(GuestClock.divisor(.int(3)) == nil && GuestClock.divisor(.int(0)) == nil && GuestClock.divisor(.string("2")) == nil)
    }

    @Test func onlyDatesTheMachineCanHaveAreTaken() throws {
        #expect(try GuestClock.start(nil) == nil && GuestClock.start(.string("")) == nil)
        #expect(try GuestClock.start(.string("2038-01-19T03:10:00Z")) == GuestClock.before2038)
        #expect(GuestClock.text(GuestClock.before2038) == "2038-01-19T03:10:00Z" && GuestClock.text(nil).isEmpty)
        for value: JSONValue in [.string("2038"), .string("2038-02-29T03:10:00Z"), .string("2038-01-19T03:14:07.999Z"), .string("2038-01-19T03:10:00Z x"), .string("2038-01-19T12:10:00+09:00"), .string("2100-01-01T00:00:00Z"), .string("1969-12-31T23:59:59Z"), .int(1), .null] {
            #expect(throws: (any Error).self) { try GuestClock.start(value) }
        }
        let both = JSONValue.object(["clockDivisor": .int(2), "clockStart": .string("2038-01-19T03:10:00Z")])
        #expect(GuestClock.setting(both) == .init(divisor: 2, start: GuestClock.before2038))
        #expect(GuestClock.setting(nil)?.isTheMacs == true)
        #expect(GuestClock.setting(.object(["clockStart": .int(0)])) == nil && GuestClock.setting(.object(["clockDivisor": .int(3)])) == nil)
    }

    @Test func variablesAreReadBack() throws {
        var store = try EFIVariableStore(emptyStore())
        try store.append("Boot0000", Data([1, 2, 3]))
        try store.append("BootOrder", Data([0, 0]))
        let again = try EFIVariableStore(store.data)
        #expect(again.value("Boot0000") == Data([1, 2, 3]) && again.value("BootOrder") == Data([0, 0]) && again.value("Boot") == nil)
        #expect(throws: (any Error).self) { try store.append("BootOrder", Data([1, 0])) }
        // Another vendor's variable of the same name is another one.
        #expect(again.value("BootOrder", vendor: EFIVariableStore.ownID) == nil)
    }

    @Test func anUnknownStoreIsRefused() throws {
        var other = emptyStore()
        other[0x48] = 0
        for data in [Data(), Data(count: 0x5000), other, emptyStore().prefix(0x200)] {
            #expect(throws: (any Error).self) { try EFIVariableStore(data) }
        }
        var small = try EFIVariableStore(emptyStore(size: 0x80))
        #expect(throws: (any Error).self) { try small.append("Boot0000", Data(count: 200)) }
    }

    /// A disk whose second partition is the EFI one.
    private func gptDisk() -> Data {
        var bytes = [UInt8](repeating: 0, count: 8192)
        bytes.replaceSubrange(512..<520, with: "EFI PART".utf8)
        bytes[512 + 72] = 2
        bytes[512 + 80] = 4
        bytes[512 + 84] = 128
        let type: [UInt8] = [0x28, 0x73, 0x2A, 0xC1, 0x1F, 0xF8, 0xD2, 0x11, 0xBA, 0x4B, 0, 0xA0, 0xC9, 0x3E, 0xC9, 0x3B]
        bytes.replaceSubrange(1024 + 128..<1024 + 128 + 48, with: type + (1...16) + [9, 0, 0, 0, 0, 0, 0, 0, 12, 0, 0, 0, 0, 0, 0, 0])
        return Data(bytes)
    }

    @Test func theEFIPartitionIsFound() throws {
        let disk = FileManager.default.temporaryDirectory.appending(path: "gpt-\(UUID())")
        defer { try? FileManager.default.removeItem(at: disk) }
        try gptDisk().write(to: disk)
        let partition = try #require(try ClockBootDisk.efiPartition(of: disk))
        #expect(partition.id == Data(1...16) && partition.start == 9 && partition.end == 12)
    }

    @Test func theBootEntryNamesThePartitionOnTheDisk() {
        let image = [UInt8](ClockBootDisk.image(program: Data(count: 9), clock: .init(divisor: 2), partition: Data(count: 16)))
        let entry = [UInt8](ClockBootDisk.bootEntry), node = entry.firstRange(of: [4, 1, 42, 0])!.lowerBound
        #expect(entry[node + 24..<node + 28] == image[440..<444], "the disk's signature")
        #expect(entry[node + 8..<node + 12] == image[454..<458] && entry[node + 16..<node + 20] == image[458..<462], "start and size")
        #expect(image.count == (64 + 2048) * 512)
    }

    @Test func filesAreMadeAndOnlyTheirOwnDeleted() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "slow-clock-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let disk = dir.appending(path: "disk")
        try gptDisk().write(to: disk)
        let old = try GuestClock.prepare(instanceDir: dir, disk: disk, clock: .init(divisor: 2)) { try emptyStore().write(to: $0) }
        #expect(GuestClock.failure(old) == nil)
        let new = try GuestClock.prepare(instanceDir: dir, disk: disk, clock: .init(divisor: 10)) { try emptyStore().write(to: $0) }
        GuestClock.discard(old)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).count == 3, "a later boot's files stay")
        var store = try EFIVariableStore(Data(contentsOf: new.store))
        try store.append("HanaLimaClock", vendor: EFIVariableStore.ownID, Data([7]))
        try store.data.write(to: new.store)
        #expect(GuestClock.failure(new)?.contains("power button") == true)
        GuestClock.removeLeftovers(instanceDir: dir)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["disk"])
        // A store of another format, a disk without a GPT: nothing is left behind.
        #expect(throws: (any Error).self) { try GuestClock.prepare(instanceDir: dir, disk: disk, clock: .init(divisor: 2)) { try Data(count: 9).write(to: $0) } }
        try Data(count: 4096).write(to: disk)
        #expect(throws: (any Error).self) { try GuestClock.prepare(instanceDir: dir, disk: disk, clock: .init(divisor: 2)) { try emptyStore().write(to: $0) } }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["disk"])
    }

    /// macOS itself reads the disk.
    @Test func theDiskIsAFATVolume() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "slow-clock-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let program = try #require(Data(base64Encoded: ClockBootProgram.base64, options: .ignoreUnknownCharacters))
        #expect(program.prefix(2) == Data("MZ".utf8))
        let image = dir.appending(path: "clock.img"), mount = dir.appending(path: "mnt")
        // Without its MBR: an EFI partition isn't mounted by itself.
        try ClockBootDisk.image(program: program, clock: .init(divisor: 10, start: GuestClock.before2038), partition: Data(1...16)).dropFirst(64 * 512).write(to: image)
        func hdiutil(_ arguments: [String]) throws -> Int32 {
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/hdiutil")
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        }
        try #require(try hdiutil(["attach", "-readonly", "-nobrowse", "-imagekey", "diskimage-class=CRawDiskImage", "-mountpoint", mount.path, image.path]) == 0)
        defer { _ = try? hdiutil(["detach", mount.path]) }
        #expect(try Data(contentsOf: mount.appending(path: "EFI/BOOT/BOOTAA64.EFI")) == program)
        #expect(try Data(contentsOf: mount.appending(path: "CLOCK.BIN")) == Data([10, 0, 0, 0]) + Data(1...16) + Data([0x08, 0xFF, 0xFF, 0x7F]))
    }

    @Test func theSettingIsWrittenAndTakenBack() throws {
        let raw = try JSONValue.parseYAML("vmType: hanalima\nvmOpts:\n  hanalima:\n    clockDivisor: 10\n")
        let slow = InstanceConfig(raw: raw, effective: raw)
        #expect(slow.clockDivisor == 10)
        var normal = slow
        normal.clockDivisor = 1
        #expect(normal.setExpressions(comparedTo: slow) == [".vmOpts.hanalima.clockDivisor = 1"])
        #expect(slow.setExpressions(comparedTo: normal) == [".vmOpts.hanalima.clockDivisor = 10"])
        var unset = slow
        unset.clockDivisor = nil
        #expect(normal.setExpressions(comparedTo: unset).isEmpty)

        var later = unset
        later.clockStart = GuestClock.text(GuestClock.before2038)
        #expect(later.setExpressions(comparedTo: unset) == [".vmOpts.hanalima.clockStart = \"2038-01-19T03:10:00Z\""])
        #expect(unset.setExpressions(comparedTo: later) == [".vmOpts.hanalima.clockStart = \"\""])
        // Without quotes, as someone may write it by hand.
        let yaml = try JSONValue.parseYAML("vmOpts:\n  hanalima:\n    clockStart: 2038-01-19T03:10:00Z\n")
        #expect(InstanceConfig(raw: yaml, effective: yaml).clock?.start == GuestClock.before2038)

        // Not a number, and from `_config`: written over, with the rest of what is inherited kept.
        let inherited = InstanceConfig(raw: try JSONValue.parseYAML("vmType: hanalima\n"),
                                       effective: try JSONValue.parseYAML("vmType: hanalima\nvmOpts:\n  hanalima:\n    usernet: false\n    clockDivisor: \"2\"\n"))
        var repaired = inherited
        repaired.clockDivisor = 1
        let written = repaired.setExpressions(comparedTo: inherited)
        #expect(written.count == 2 && written[0].contains("usernet") && written[1] == ".vmOpts.hanalima.clockDivisor = 1")
    }
}
