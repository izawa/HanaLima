import Foundation
import Testing
@testable import LimaKit

@Suite struct VMArchiveTests {
    static func manifest(diskSize: Int64 = 64 << 20, allocated: Int64 = 4 << 20, efiSize: Int64 = 131_072) -> VMArchive.Manifest {
        VMArchive.Manifest(
            formatVersion: 1, exportedAt: Date(timeIntervalSince1970: 1_800_000_000), name: "web-1",
            producer: .init(hanalima: "0.25.0", lima: "2.3.1", macOS: "27.2.1"),
            vmType: "hanalima", arch: "aarch64", cpus: 2, memory: 4 << 30, diskSize: diskSize, diskCapacity: diskSize, diskAllocated: allocated,
            efiSize: efiSize, user: .init(name: "alice", uid: 1234, home: "/home/alice.guest", shell: "/bin/bash", comment: "Alice A"),
            containerdSystem: false, containerdUser: false, display: "none", usernet: true, sshOverVsock: nil,
            creationImage: "ubuntu-26.04", observedOS: "Ubuntu 26.04 LTS", omitted: .init())
    }

    @Test func exportRefusesFaultDiskAndBoard() throws {
        let json = #"{"name":"vm","status":"Stopped","dir":"/tmp","vmType":"hanalima","arch":"aarch64"}"#
        var vm = try JSONDecoder().decode(LimaInstance.self, from: Data(json.utf8))
        #expect(VMArchive.exportProblem(vm) == nil)
        vm.config = try JSONValue.parseYAML("vmOpts: {hanalima: {faultDisk: '\(UUID().uuidString)'}}")
        #expect(VMArchive.exportProblem(vm) == .faultDisk)
        vm.config = try JSONValue.parseYAML("vmOpts: {hanalima: {board: '\(UUID().uuidString)'}}")
        #expect(VMArchive.exportProblem(vm) == .board)
    }

    @Test func validManifestPasses() throws {
        try VMArchive.validate(Self.manifest())
    }

    @Test func manifestRejectsWhatAShellOrYAMLCouldRead() {
        func bad(_ field: String, _ change: (inout VMArchive.Manifest) -> Void) {
            var m = Self.manifest()
            change(&m)
            #expect(throws: VMArchive.Problem.badManifest(field)) { try VMArchive.validate(m) }
        }
        bad("user.name") { $0.user.name = "alice; rm -rf /" }
        bad("user.name") { $0.user.name = "Alice" }
        bad("user.uid") { $0.user.uid = 0 }
        bad("user.home") { $0.user.home = "/home/../etc" }
        bad("user.home") { $0.user.home = "/home/a b" }
        bad("user.home") { $0.user.home = "relative" }
        bad("user.shell") { $0.user.shell = "/bin/sh -c x" }
        bad("user.comment") { $0.user.comment = "a\nb: c" }
        bad("user.comment") { $0.user.comment = "a:b" }
        bad("vmType") { $0.vmType = "qemu" }
        bad("arch") { $0.arch = "x86_64" }
        bad("cpus") { $0.cpus = 0 }
        bad("memory") { $0.memory = 1 }
        bad("diskSize") { $0.diskSize = 9 << 40; $0.diskCapacity = 9 << 40 }
        bad("diskAllocated") { $0.diskAllocated = $0.diskSize + 1 }
        bad("diskCapacity") { $0.diskCapacity = $0.diskSize - 1 }
        bad("efiSize") { $0.efiSize = 65 << 20 }
        bad("display") { $0.display = "none\nmounts: [{location: /}]" }
        bad("usernet") { $0.vmType = "vz"; $0.usernet = false }
        bad("name") { $0.name = "../x" }
        bad("observedOS") { $0.observedOS = "a\u{0}b" }
    }

    @Test func newerFormatIsNamed() {
        var m = Self.manifest()
        m.formatVersion = 2
        #expect(throws: VMArchive.Problem.newerFormat(2)) { try VMArchive.validate(m) }
    }

    @Test func yamlHasOnlyWhatTheManifestSays() throws {
        var m = Self.manifest()
        m.usernet = false
        let yaml = try JSONValue.parseYAML(VMArchive.limaYAML(m))
        #expect(yaml["vmType"]?.stringValue == "hanalima")
        #expect(yaml["memory"]?.stringValue == "4GiB")
        #expect(yaml["disk"]?.stringValue == "64MiB")
        #expect(yaml["ssh"] == nil)
        m.sshOverVsock = false
        #expect(try JSONValue.parseYAML(VMArchive.limaYAML(m))["ssh"]?["overVsock"]?.boolValue == false)
        m.diskCapacity = 20 << 30  // grown in lima.yaml, not started since
        #expect(try JSONValue.parseYAML(VMArchive.limaYAML(m))["disk"]?.stringValue == "20GiB")
        #expect(yaml["mounts"]?.arrayValue == [])
        #expect(yaml["user"]?["name"]?.stringValue == "alice")
        #expect(yaml["user"]?["uid"]?.intValue == 1234)
        #expect(yaml["user"]?["home"]?.stringValue == "/home/alice.guest")
        #expect(yaml["vmOpts"]?["hanalima"]?["usernet"]?.boolValue == false)
        #expect(yaml["provision"] == nil && yaml["portForwards"] == nil && yaml["networks"] == nil)
        m.usernet = true
        #expect(try JSONValue.parseYAML(VMArchive.limaYAML(m))["vmOpts"] == nil)
    }

    @Test func byteSizes() {
        #expect(VMArchive.byteSize(100 << 30) == "100GiB")
        #expect(VMArchive.byteSize(1536 << 20) == "1536MiB")
        #expect(VMArchive.byteSize(1000) == "1000")
    }

    // MARK: Files

    /// A folder with a sparse `disk` (data at the start and near the end) and a `vz-efi`.
    private func makeInstance(in root: URL, diskSize: Int64 = 64 << 20) throws -> URL {
        let dir = root.appending(path: "src", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let disk = dir.appending(path: "disk")
        FileManager.default.createFile(atPath: disk.path, contents: nil)
        let handle = try FileHandle(forWritingTo: disk)
        try handle.write(contentsOf: Data((0..<200_000).map { UInt8($0 % 251) }))
        try handle.seek(toOffset: UInt64(diskSize) - 300_000)
        try handle.write(contentsOf: Data(repeating: 7, count: 100_000))
        try handle.truncate(atOffset: UInt64(diskSize))
        try handle.close()
        try Data(repeating: 3, count: 131_072).write(to: dir.appending(path: "vz-efi"))
        return dir
    }

    private func scratch() throws -> URL {
        // Short: a VM's folder must leave room for its socket paths (104 bytes).
        let root = URL(filePath: "/tmp/hlva-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test func roundTripKeepsContentsAndHoles() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let src = try makeInstance(in: root)
        let home = root.appending(path: "home", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let archive = root.appending(path: "web-1.hanalima")
        let manifest = Self.manifest(allocated: StorageReport.allocatedSize(of: src.appending(path: "disk")))
        try await VMArchive.export(instanceDir: src, manifest: manifest, to: archive) { _ in }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == ["home", "src", "web-1.hanalima"])


        #expect(try await VMArchive.readManifest(archive: archive) == manifest)
        // Owner only: the disk holds whatever the guest holds.
        #expect(try FileManager.default.attributesOfItem(atPath: archive.path)[.posixPermissions] as? Int == 0o600)
        // Over a file that was there when the place was chosen, and still owner only after it.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: archive.path)
        try await VMArchive.export(instanceDir: src, manifest: manifest, to: archive) { _ in }
        #expect(try FileManager.default.attributesOfItem(atPath: archive.path)[.posixPermissions] as? Int == 0o600)
        // Not over a file that appeared after the place was chosen, nor one that changed since.
        let nothing = VMArchive.Place(root.appending(path: "absent"))
        await #expect(throws: VMArchive.Problem.destinationExists) {
            try await VMArchive.export(instanceDir: src, manifest: manifest, to: archive, chosen: nothing) { _ in }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == ["home", "src", "web-1.hanalima"])

        // One flipped bit in the middle of the file: gzip's checksum catches it, and no VM appears.
        var bytes = try Data(contentsOf: archive)
        bytes[bytes.count / 2] ^= 0x10
        let broken = root.appending(path: "broken.hanalima")
        try bytes.write(to: broken)
        do {
            _ = try await VMArchive.importVM(archive: broken, manifest: manifest, name: "broken", limaHome: home, limaVersion: "2.3.1") { _ in }
            Issue.record("a damaged file was imported")
        } catch {}
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.path) == [])
        try FileManager.default.removeItem(at: broken)
        let dir = try await VMArchive.importVM(archive: archive, manifest: manifest, name: "web-2", limaHome: home,
                                               limaVersion: "2.3.1") { _ in }
        #expect(dir.lastPathComponent == "web-2")
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.path) == ["web-2"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
                == ["disk", "hanalima-vm.json", "lima-version", "lima.yaml", "vz-efi"])
        #expect(FileManager.default.contentsEqual(atPath: dir.appending(path: "disk").path, andPath: src.appending(path: "disk").path))
        #expect(FileManager.default.contentsEqual(atPath: dir.appending(path: "vz-efi").path, andPath: src.appending(path: "vz-efi").path))
        // The holes came back: no more than the 300 kB of data, rounded to blocks.
        #expect(StorageReport.allocatedSize(of: dir.appending(path: "disk")) < 1 << 20)
        #expect(try String(contentsOf: dir.appending(path: "lima-version"), encoding: .utf8) == "2.3.1")
        let record = try #require(InstanceMetadata.load(instanceDir: dir))
        #expect(record.instanceDir == dir.path(percentEncoded: false) && record.creationImage == "ubuntu-26.04")

        // The name is taken now; nothing is left behind by the refusal.
        await #expect(throws: VMArchive.Problem.nameTaken) {
            _ = try await VMArchive.importVM(archive: archive, manifest: manifest, name: "web-2", limaHome: home, limaVersion: "2.3.1") { _ in }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.path) == ["web-2"])
    }

    /// Data in many small pieces: left to tar's own extraction this came back 2.4 times as large.
    @Test func scatteredDataTakesNoMoreSpaceAfterImport() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let src = root.appending(path: "src", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        let disk = src.appending(path: "disk")
        FileManager.default.createFile(atPath: disk.path, contents: nil)
        let handle = try FileHandle(forWritingTo: disk)
        let size: UInt64 = 256 << 20
        var generator = SystemRandomNumberGenerator()
        var data: Int64 = 0
        for _ in 0..<500 {
            try handle.seek(toOffset: UInt64.random(in: 0..<(size / 4096 - 4), using: &generator) * 4096)
            try handle.write(contentsOf: Data(repeating: 0x5A, count: 12_000))
            data += 12_288
        }
        try handle.truncate(atOffset: size)
        try handle.close()
        try Data(repeating: 3, count: 131_072).write(to: src.appending(path: "vz-efi"))
        let allocated = StorageReport.allocatedSize(of: disk)
        let manifest = Self.manifest(diskSize: Int64(size), allocated: allocated)
        let archive = root.appending(path: "a.hanalima")
        try await VMArchive.export(instanceDir: src, manifest: manifest, to: archive) { _ in }
        let dir = try await VMArchive.importVM(archive: archive, manifest: manifest, name: "in", limaHome: root.appending(path: "home"),
                                               limaVersion: "2.3.1") { _ in }
        #expect(FileManager.default.contentsEqual(atPath: dir.appending(path: "disk").path, andPath: disk.path))
        // The source itself took far more than its data (APFS reserves space around each
        // piece); the import takes only the data.
        let imported = StorageReport.allocatedSize(of: dir.appending(path: "disk"))
        #expect(imported < data * 2, "source \(allocated), data \(data), imported \(imported)")
    }

    @Test func externalDiskIsArchivedFromWhereItIs() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let src = try makeInstance(in: root)
        let away = root.appending(path: "away", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: away, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: src.appending(path: "disk"), to: away.appending(path: "disk"))
        try FileManager.default.createSymbolicLink(at: src.appending(path: "disk"), withDestinationURL: away.appending(path: "disk"))
        let home = root.appending(path: "home", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let archive = root.appending(path: "a.hanalima")
        try await VMArchive.export(instanceDir: src, manifest: Self.manifest(), to: archive) { _ in }
        let dir = try await VMArchive.importVM(archive: archive, manifest: Self.manifest(), name: "in", limaHome: home, limaVersion: "2.3.1") { _ in }
        let values = try dir.appending(path: "disk").resourceValues(forKeys: [.isRegularFileKey])
        #expect(values.isRegularFile == true)
        #expect(FileManager.default.contentsEqual(atPath: dir.appending(path: "disk").path, andPath: away.appending(path: "disk").path))
    }

    /// Writes `manifest` as an archive's first member would be, into `dir`.
    private func writeManifest(_ manifest: VMArchive.Manifest, in dir: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(manifest).write(to: dir.appending(path: "manifest.json"))
    }

    private func tar(_ arguments: [String], in dir: URL) throws {
        let p = Process()
        p.executableURL = URL(filePath: "/usr/bin/tar")
        p.arguments = arguments
        p.currentDirectoryURL = dir
        try p.run()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
    }

    /// An archive whose `disk` is a link out of the folder, followed by a real `disk`: the file
    /// the link names must stay as it was, and no VM appears.
    @Test func linkMembersDoNotWriteOutside() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let victim = root.appending(path: "victim")
        try Data("keep".utf8).write(to: victim)
        let a = root.appending(path: "a", directoryHint: .isDirectory), b = root.appending(path: "b", directoryHint: .isDirectory)
        for d in [a, b] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        try Data(repeating: 3, count: 131_072).write(to: a.appending(path: "vz-efi"))
        try FileManager.default.createSymbolicLink(at: a.appending(path: "disk"), withDestinationURL: victim)
        try Data(repeating: 9, count: 1 << 20).write(to: b.appending(path: "disk"))
        let archive = root.appending(path: "evil.hanalima")
        let m = Self.manifest(diskSize: 1 << 20, allocated: 1 << 20)
        try writeManifest(m, in: a)
        try tar(["-czf", archive.path, "-C", a.path, "manifest.json", "vz-efi", "disk", "-C", b.path, "disk"], in: root)
        let home = root.appending(path: "home", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        _ = try? await VMArchive.importVM(archive: archive, manifest: m, name: "x", limaHome: home, limaVersion: "2.3.1") { _ in }
        #expect(try Data(contentsOf: victim) == Data("keep".utf8))

        // Only the link: refused, and nothing is left.
        let only = root.appending(path: "only.hanalima")
        try tar(["-czf", only.path, "-C", a.path, "manifest.json", "vz-efi", "disk"], in: root)
        await #expect(throws: VMArchive.Problem.wrongContents("disk")) {
            _ = try await VMArchive.importVM(archive: only, manifest: m, name: "y", limaHome: home, limaVersion: "2.3.1") { _ in }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.path).filter { $0 != "x" } == [])
    }

    @Test func aDiskLargerThanItSaidIsStopped() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appending(path: "a", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: a, withIntermediateDirectories: true)
        try Data(repeating: 3, count: 131_072).write(to: a.appending(path: "vz-efi"))
        try Data(repeating: 0xAA, count: 2 << 20).write(to: a.appending(path: "disk"))
        let home = root.appending(path: "home", directoryHint: .isDirectory)
        func archive(_ manifest: VMArchive.Manifest, _ name: String) throws -> URL {
            try writeManifest(manifest, in: a)
            let url = root.appending(path: name)
            try tar(["-czf", url.path, "-C", a.path, "manifest.json", "vz-efi", "disk"], in: root)
            return url
        }
        // Within the length it gives, but far more data than it said it held.
        let dense = Self.manifest(diskSize: 2 << 20, allocated: 0).with { $0.diskAllocated = 0; $0.diskSize = 200 << 20; $0.diskCapacity = 200 << 20 }
        let padded = a.appending(path: "disk")
        try FileHandle(forWritingTo: padded).truncate(atOffset: 200 << 20)
        let handle = try FileHandle(forWritingTo: padded)
        try handle.write(contentsOf: Data(repeating: 0xAA, count: 100 << 20))
        try handle.close()
        let denseArchive = try archive(dense, "dense.hanalima")
        await #expect(throws: VMArchive.Problem.tooLarge) {
            _ = try await VMArchive.importVM(archive: denseArchive, manifest: dense, name: "x", limaHome: home, limaVersion: "2.3.1") { _ in }
        }
        // Says 1 MiB; holds 200 MiB.
        let short = Self.manifest(diskSize: 1 << 20, allocated: 1 << 20)
        let shortArchive = try archive(short, "short.hanalima")
        await #expect(throws: VMArchive.Problem.wrongContents("disk")) {
            _ = try await VMArchive.importVM(archive: shortArchive, manifest: short, name: "x", limaHome: home, limaVersion: "2.3.1") { _ in }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.path) == [])
    }

    @Test func sparseWriterLeavesZeroBlocksAsHoles() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "disk")
        var data = Data(repeating: 0, count: 8 << 20)
        data.replaceSubrange(4096..<8192, with: Data(repeating: 1, count: 4096))
        data.replaceSubrange((6 << 20)..<(6 << 20) + 10, with: Data(repeating: 2, count: 10))
        let writer = try VMArchive.SparseWriter(url, length: Int64(data.count) + 100, dataLimit: 1 << 20)
        // In pieces that don't line up with blocks.
        var at = 0
        while at < data.count { let n = min(100_003, data.count - at); try writer.write(data.subdata(in: at..<at + n)); at += n }
        try writer.write(Data(repeating: 0, count: 100))
        try writer.finish()
        #expect(try Data(contentsOf: url) == data + Data(repeating: 0, count: 100))
        #expect(StorageReport.allocatedSize(of: url) <= 4 * 4096)

        let short = try VMArchive.SparseWriter(root.appending(path: "short"), length: 10_000, dataLimit: 1 << 20)
        try short.write(Data(repeating: 1, count: 9_000))
        #expect(throws: VMArchive.Problem.wrongContents("disk")) { try short.finish() }
        let long = try VMArchive.SparseWriter(root.appending(path: "long"), length: 10_000, dataLimit: 1 << 20)
        #expect(throws: VMArchive.Problem.wrongContents("disk")) { try long.write(Data(repeating: 1, count: 10_001)) }
    }

    @Test func aFileReplacedAfterItWasReadIsRefused() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let src = try makeInstance(in: root)
        let home = root.appending(path: "home", directoryHint: .isDirectory)
        let archive = root.appending(path: "a.hanalima")
        try await VMArchive.export(instanceDir: src, manifest: Self.manifest(), to: archive) { _ in }
        var shown = Self.manifest()
        shown.user.name = "bob"
        await #expect(throws: VMArchive.Problem.changedSinceRead) {
            _ = try await VMArchive.importVM(archive: archive, manifest: shown, name: "x", limaHome: home, limaVersion: "2.3.1") { _ in }
        }
        // The Lima home didn't exist: it was made, and nothing else.
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.path) == [])
        // A manifest older than the disk is refused at export.
        await #expect(throws: VMArchive.Problem.changedWhileExporting) {
            try await VMArchive.export(instanceDir: src, manifest: Self.manifest(diskSize: 32 << 20), to: root.appending(path: "b.hanalima")) { _ in }
        }
    }

    @Test func isolationIsReadFromWhatLimaWouldRun() {
        #expect(VMArchive.keepsIsolation(filledYAML: "vmType: hanalima\nvmOpts:\n  hanalima:\n    usernet: false\n"))
        // override.yaml changed the driver, replaced the table, or wrote something Lima reads as a string.
        #expect(!VMArchive.keepsIsolation(filledYAML: "vmType: vz\nvmOpts:\n  hanalima:\n    usernet: false\n"))
        #expect(!VMArchive.keepsIsolation(filledYAML: "vmType: hanalima\nvmOpts:\n  hanalima:\n    clipboard: false\n"))
        #expect(!VMArchive.keepsIsolation(filledYAML: "vmType: hanalima\nvmOpts:\n  hanalima:\n    usernet: \"off\"\n"))
        #expect(!VMArchive.keepsIsolation(filledYAML: "vmType: hanalima\n"))
    }

    @Test func namesThatWouldNotFitASocketPath() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(VMArchive.nameProblem("ok", limaHome: root) == nil)
        #expect(VMArchive.nameProblem(String(repeating: "a", count: 76), limaHome: root) == .nameTooLong)
        #expect(VMArchive.nameProblem("../x", limaHome: root) == .nameTaken)
    }

    @Test func notAnArchive() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "x.hanalima")
        try Data("hello".utf8).write(to: file)
        await #expect(throws: VMArchive.Problem.notAnArchive) { _ = try await VMArchive.readManifest(archive: file) }
    }

    @Test func staleWorkFoldersOfDeadProcessesGo() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID().uuidString
        let dead = root.appending(path: "\(VMArchive.workPrefix)999999-\(id)"), mine = root.appending(path: "\(VMArchive.workPrefix)\(getpid())-\(id)")
        // Not a name the import makes: someone's own folder, kept.
        let other = root.appending(path: "\(VMArchive.workPrefix)20261216-backup"), vm = root.appending(path: "vm")
        for d in [dead, mine, other, vm] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        VMArchive.removeStaleWork(limaHome: root)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
                == [mine.lastPathComponent, other.lastPathComponent, "vm"].sorted())
    }
}

private extension VMArchive.Manifest {
    func with(_ change: (inout Self) -> Void) -> Self {
        var copy = self
        change(&copy)
        return copy
    }
}
