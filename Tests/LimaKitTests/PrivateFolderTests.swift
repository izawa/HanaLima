import Foundation
import Testing
@testable import LimaKit

struct PrivateFolderTests {
    private func mode(_ url: URL) throws -> Int {
        try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber).intValue
    }

    @Test func snapshotsAreForTheUserOnly() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appending(path: "hanalima-private-\(UUID())", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: home) }
        let dir = home.appending(path: "vm", directoryHint: .isDirectory)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        try Data("disk".utf8).write(to: dir.appending(path: "disk"))
        _ = try DiskSnapshot.create(instanceDir: dir, name: "a")
        let top = home.appending(path: DiskSnapshot.localFolderName)
        #expect(try mode(top) == 0o700)
        // As made before: closed at the next launch, the Lima home left as it is.
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: top.path)
        DiskSnapshot.closeToOthers(limaHome: home)
        #expect(try mode(top) == 0o700)
        #expect(try mode(home) == 0o755)
    }

    @Test func movedDisksAreForTheUserOnly() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "hanalima-private-\(UUID())", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: root) }
        let dir = root.appending(path: "vm", directoryHint: .isDirectory), drive = root.appending(path: "drive", directoryHint: .isDirectory)
        for url in [dir, drive] { try fm.createDirectory(at: url, withIntermediateDirectories: true) }
        try Data("disk".utf8).write(to: dir.appending(path: "disk"))
        let target = ExternalDisk.target(in: drive, name: "vm"), folder = target.deletingLastPathComponent()
        try await ExternalDisk.moveOut(instanceDir: dir, name: "vm", to: target) { _ in }
        #expect(try mode(folder) == 0o700)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        ExternalDisk.closeToOthers(instanceDir: dir)
        #expect(try mode(folder) == 0o700)
        // Another VM's disk (the marker names its owner) is left alone.
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        let clone = root.appending(path: "clone", directoryHint: .isDirectory)
        try fm.copyItem(at: dir, to: clone)
        ExternalDisk.closeToOthers(instanceDir: clone)
        #expect(try mode(folder) == 0o755)
    }
}
