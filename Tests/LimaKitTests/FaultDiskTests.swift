import Foundation
import Testing
@testable import LimaKit

@Suite struct FaultDiskTests {
    private func directory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        return dir
    }

    @Test func sparseImage() throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        for size: Int64 in [-512, 0, 511] {
            #expect(throws: POSIXError.self) { try FaultDiskImage.create(instanceDir: dir, bytes: size) }
        }
        let size: Int64 = 2 << 30
        let id = try FaultDiskImage.create(instanceDir: dir, bytes: size)
        let file = FaultDiskImage.url(instanceDir: dir, id: id)
        #expect(file.lastPathComponent == "hanalima-fault-\(id.uuidString.lowercased()).raw")
        var info = stat()
        try #require(lstat(file.path, &info) == 0)
        #expect(info.st_mode & 0o777 == 0o600)
        #expect(info.st_blocks * 512 < size)
        #expect(FaultDiskImage.list(instanceDir: dir) == [.init(id: id, bytes: size)])
        try FaultDiskImage.delete(instanceDir: dir, id: id)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func onlyCanonicalRegularFiles() throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let other = dir.appending(path: "hanalima-fault-invalid.raw")
        try Data([1]).write(to: other)
        let link = UUID(), folder = UUID(), upper = try #require(UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"))
        try FileManager.default.createSymbolicLink(at: FaultDiskImage.url(instanceDir: dir, id: link), withDestinationURL: other)
        try FileManager.default.createDirectory(at: FaultDiskImage.url(instanceDir: dir, id: folder), withIntermediateDirectories: false)
        try Data().write(to: dir.appending(path: "hanalima-fault-\(upper.uuidString).raw"))
        #expect(FaultDiskImage.list(instanceDir: dir).isEmpty)
        for id in [link, folder, upper] {
            #expect(throws: POSIXError.self) { try FaultDiskImage.delete(instanceDir: dir, id: id) }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).count == 4)
    }

    @Test func effectiveIDAndInheritedOptions() throws {
        let id = UUID()
        var vm = try JSONDecoder().decode(LimaInstance.self, from: Data(#"{"name":"vm","status":"Stopped","dir":"/tmp","vmType":"hanalima"}"#.utf8))
        for invalid in [JSONValue.bool(true), .int(1), .string(id.uuidString + ".raw")] {
            vm.config = .object(["vmOpts": .object(["hanalima": .object(["faultDisk": invalid])])])
            #expect(vm.faultDiskID == nil)
        }
        vm.config = try JSONValue.parseYAML("vmOpts: {hanalima: {usernet: false, faultDisk: '\(id.uuidString)'}}")
        #expect(vm.faultDiskID == id)
        vm.vmType = "vz"
        #expect(vm.faultDiskID == nil)

        let original = InstanceConfig(raw: .object([:]), effective: vm.config)
        var draft = original
        draft.faultDiskID = nil
        #expect(draft.setExpressions(comparedTo: original) == [
            ".vmOpts.hanalima = {\"faultDisk\":\"\(id.uuidString)\",\"usernet\":false}", "del(.vmOpts.hanalima.faultDisk)"
        ])
        let local = InstanceConfig(raw: try JSONValue.parseYAML("vmOpts: {hanalima: {clipboard: true}}"), effective: nil)
        draft = local
        draft.faultDiskID = id
        #expect(draft.setExpressions(comparedTo: local) == [".vmOpts.hanalima.faultDisk = \"\(id.uuidString.lowercased())\""])
    }

    @Test func overrideDoesNotDetachReferencedFiles() throws {
        let local = UUID(), override = UUID()
        let raw = try JSONValue.parseYAML("vmOpts: {hanalima: {faultDisk: '\(local.uuidString)'}}")
        let hidden = try JSONValue.parseYAML("vmOpts: {hanalima: {clipboard: true}}")
        let replaced = try JSONValue.parseYAML("vmOpts: {hanalima: {faultDisk: '\(override.uuidString)'}}")
        #expect(FaultDiskImage.referencedIDs(raw: raw, effective: hidden) == [local])
        #expect(FaultDiskImage.referencedIDs(raw: raw, effective: replaced) == [local, override])
        #expect(FaultDiskImage.referencedIDs(raw: hidden, effective: replaced) == [override])
    }

    @Test func refusals() {
        let disk = UUID()
        for action: FaultDiskPolicy in [.hibernate, .snapshotCreate, .snapshotApply, .copyFromSnapshot, .export, .disposable, .switchDriver] {
            #expect(action.refused(with: disk))
            #expect(!action.refused(with: nil))
        }
        #expect(!FaultDiskPolicy.snapshotDelete.refused(with: disk))
    }

    @Test func conflictingSettings() throws {
        func conflict(_ driver: String, _ options: String) throws -> FaultDiskPolicy? {
            let raw = try JSONValue.parseYAML("vmType: \(driver)\nvmOpts: {hanalima: {\(options)}}")
            return FaultDiskPolicy.conflict(in: InstanceConfig(raw: raw, effective: nil))
        }
        let key = "faultDisk: '\(UUID().uuidString)'"
        #expect(try conflict("hanalima", key) == nil)
        #expect(try conflict("hanalima", key + ", disposable: true") == .disposable)
        #expect(try conflict("vz", key) == .switchDriver)
        #expect(try conflict("vz", "") == nil)
    }

    @Test func inheritedDriverAndUnvalidatedYAML() throws {
        let disk = "faultDisk: '\(UUID().uuidString)'"
        let inherited = try JSONValue.parseYAML("vmOpts: {hanalima: {\(disk)}}")
        #expect(FaultDiskPolicy.conflict(in: InstanceConfig(raw: inherited, effective: nil)) == nil)
        #expect(FaultDiskPolicy.conflict(in: inherited, replacing: inherited) == nil)
        #expect(FaultDiskPolicy.conflict(in: inherited, replacing: nil) == nil)
        // Dropping an explicit vmType would let _config or Lima's default pick another driver.
        let explicit = try JSONValue.parseYAML("vmType: hanalima\nvmOpts: {hanalima: {\(disk)}}")
        #expect(FaultDiskPolicy.conflict(in: inherited, replacing: explicit) == .switchDriver)
        #expect(FaultDiskPolicy.conflict(in: explicit, replacing: explicit) == nil)
        let null = try JSONValue.parseYAML("vmType: null\nvmOpts: {hanalima: {\(disk)}}")
        #expect(FaultDiskPolicy.conflict(in: null, replacing: null) == nil)
        #expect(FaultDiskPolicy.conflict(in: inherited, replacing: null) == nil)

        let raw = try JSONValue.parseYAML("cpus: 1e30\nvmOpts: {hanalima: {\(disk), disposable: true}}")
        #expect(FaultDiskPolicy.conflict(in: raw, replacing: nil) == .disposable)
        let switched = try JSONValue.parseYAML("vmType: vz\nvmOpts: {hanalima: {\(disk)}}")
        #expect(FaultDiskPolicy.conflict(in: switched, replacing: nil) == .switchDriver)
    }

    @Test func newestCompleteEvents() throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(DiskFaultEvent.read(instanceDir: dir, limit: 1).isEmpty)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        func line(_ n: Int) throws -> Data {
            try encoder.encode(DiskFaultEvent(runID: "\(n)", date: Date(timeIntervalSince1970: Double(n)), kind: .cleared,
                                              fault: nil, counts: .init(), droppedBytes: nil, pressureFlushes: nil, hostError: nil))
        }
        var data = try line(1)
        data.append(contentsOf: [10, 0xff, 10])
        try data.append(line(2))
        data.append(contentsOf: "\nbroken\n".utf8)
        try data.append(line(3)) // Even valid JSON needs the terminating newline.
        try data.write(to: dir.appending(path: "hanalima-fault-events.jsonl"))
        #expect(DiskFaultEvent.read(instanceDir: dir, limit: 10).map(\.runID) == ["2", "1"])
        #expect(DiskFaultEvent.read(instanceDir: dir, limit: 1).map(\.runID) == ["2"])
        #expect(DiskFaultEvent.read(instanceDir: dir, limit: 0).isEmpty)
    }
}
