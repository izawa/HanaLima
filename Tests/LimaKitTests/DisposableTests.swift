import Foundation
import Testing
@testable import LimaKit

@Suite struct DisposableTests {
    @Test func settingIsWrittenAndRemoved() throws {
        let raw = try JSONValue.parseYAML("vmType: hanalima\nvmOpts:\n  hanalima:\n    disposable: true\n")
        let original = InstanceConfig(raw: raw, effective: nil)
        #expect(original.disposable == true)
        var off = original
        off.disposable = nil
        #expect(off.setExpressions(comparedTo: original) == [".vmOpts.hanalima.disposable = false"])
        #expect(original.setExpressions(comparedTo: off) == [".vmOpts.hanalima.disposable = true"])
        // false and nil both mean off: no edit between them.
        var unset = off
        off.disposable = false
        unset.disposable = nil
        #expect(off.setExpressions(comparedTo: unset).isEmpty)
    }

    private func instance() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("disposable-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("base disk".utf8).write(to: dir.appending(path: "disk"))
        try Data("base efi".utf8).write(to: dir.appending(path: "vz-efi"))
        return dir
    }

    @Test func bootsOnClonesAndLeavesTheBase() throws {
        let dir = try instance()
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = try Disposable.prepare(instanceDir: dir)
        // Lima's clone skips these names, and its rename leaves them behind.
        #expect(files.disk.lastPathComponent.hasSuffix(".tmp") && files.efi.lastPathComponent.hasSuffix(".tmp"))
        try Data("guest wrote".utf8).write(to: files.disk)
        try Data("guest wrote".utf8).write(to: files.efi)
        #expect(try String(contentsOf: dir.appending(path: "disk"), encoding: .utf8) == "base disk")
        #expect(try String(contentsOf: dir.appending(path: "vz-efi"), encoding: .utf8) == "base efi")
        Disposable.discard(files)
        #expect(Disposable.leftovers(instanceDir: dir).isEmpty)
    }

    @Test func aCrashLeftoverIsReplaced() throws {
        let dir = try instance()
        defer { try? FileManager.default.removeItem(at: dir) }
        let crashed = try Disposable.prepare(instanceDir: dir)
        try Data("dirty".utf8).write(to: crashed.disk)
        let next = try Disposable.prepare(instanceDir: dir)
        #expect(try String(contentsOf: next.disk, encoding: .utf8) == "base disk")
        // The earlier boot's driver, ending late, must not delete the new boot's files.
        Disposable.discard(crashed)
        #expect(Disposable.leftovers(instanceDir: dir).count == 2)
        Disposable.discard(next)
        #expect(Disposable.leftovers(instanceDir: dir).isEmpty)
    }

    @Test func refusesABaseThatHasNotBooted() throws {
        let dir = try instance()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.removeItem(at: dir.appending(path: "vz-efi"))
        #expect(throws: ExternalDisk.Failure.self) { try Disposable.prepare(instanceDir: dir) }
        #expect(Disposable.leftovers(instanceDir: dir).isEmpty)
    }

    @Test func leftoversAreRemovedOnRequest() throws {
        let dir = try instance()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try Disposable.prepare(instanceDir: dir)
        Disposable.removeLeftovers(instanceDir: dir)
        #expect(Disposable.leftovers(instanceDir: dir).isEmpty)
        #expect(FileManager.default.fileExists(atPath: dir.appending(path: "disk").path))
    }

    @Test func refusesADiskOnAnotherDriveOrNone() throws {
        let dir = try instance()
        defer { try? FileManager.default.removeItem(at: dir) }
        let elsewhere = dir.appending(path: "moved")
        try FileManager.default.moveItem(at: dir.appending(path: "disk"), to: elsewhere)
        try FileManager.default.createSymbolicLink(at: dir.appending(path: "disk"), withDestinationURL: elsewhere)
        #expect(throws: ExternalDisk.Failure.self) { try Disposable.prepare(instanceDir: dir) }
        try FileManager.default.removeItem(at: dir.appending(path: "disk"))
        #expect(throws: ExternalDisk.Failure.self) { try Disposable.prepare(instanceDir: dir) }
        #expect(Disposable.leftovers(instanceDir: dir).isEmpty)
    }
}
