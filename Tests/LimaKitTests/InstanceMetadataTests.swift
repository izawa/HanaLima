import Foundation
import Testing
@testable import LimaKit

@Suite struct InstanceMetadataTests {
    private func temp() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "hanalima-meta-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func vm(_ root: URL, _ name: String) throws -> (name: String, dir: URL) {
        let dir = root.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (name, dir)
    }

    /// While a terminal runs `limactl delete` the app keeps reading the list: a record written into the
    /// folder then would keep it from being removed.
    @Test func writesNothingIntoAFolderBeingDeleted() throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try vm(root, "a")
        try InstanceMetadata(instanceDir: a.dir).save()
        for file in ["disk", "lima.yaml"] { try Data().write(to: a.dir.appending(path: file)) }
        var unwritten: [String: InstanceMetadata.Unwritten] = [:]
        for file in [InstanceMetadata.fileName, "disk", "lima.yaml"] {
            try FileManager.default.removeItem(at: a.dir.appending(path: file))
            #expect(InstanceMetadata.reconcile([a], unwritten: &unwritten)["a"] != nil)
        }
        #expect(rmdir(a.dir.path(percentEncoded: false)) == 0)
    }

    /// A new VM has its record at once, the same one that is written when its folder is quiet.
    @Test func writesANewRecordWhenTheFolderIsQuiet() throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try vm(root, "a")
        var unwritten: [String: InstanceMetadata.Unwritten] = [:]
        let record = try #require(InstanceMetadata.reconcile([a], unwritten: &unwritten)["a"])
        // Also when a command worked on the VM meanwhile.
        #expect(InstanceMetadata.reconcile([a], busy: ["a"], unwritten: &unwritten).isEmpty)
        #expect(InstanceMetadata.reconcile([a], unwritten: &unwritten)["a"] == record)
        #expect(InstanceMetadata.load(instanceDir: a.dir) == nil)
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-4)], ofItemAtPath: a.dir.path(percentEncoded: false))
        #expect(InstanceMetadata.reconcile([a], unwritten: &unwritten)["a"] == record)
        #expect(InstanceMetadata.load(instanceDir: a.dir) == record)
        #expect(unwritten.isEmpty)
    }

    @Test func aVMMadeAnewDoesNotGetTheWaitingRecord() throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try vm(root, "a")
        var unwritten: [String: InstanceMetadata.Unwritten] = [:]
        let record = try #require(InstanceMetadata.reconcile([a], unwritten: &unwritten)["a"])
        try FileManager.default.removeItem(at: a.dir)
        _ = try vm(root, "a")
        let new = try #require(InstanceMetadata.reconcile([a], unwritten: &unwritten)["a"])
        #expect(new.id != record.id)
    }

    @Test func givesNewVMsARecord() throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try vm(root, "a")
        let records = InstanceMetadata.reconcile([a])
        #expect(records["a"]?.parent == nil)
        #expect(InstanceMetadata.load(instanceDir: a.dir) == records["a"])
        #expect(InstanceMetadata.reconcile([a]) == records)  // stable
    }

    /// limactl clone copies hanalima-vm.json too: the copy gets a new id with the original as parent.
    @Test func cliCloneBecomesACopy() throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try vm(root, "a"), b = try vm(root, "b")
        let original = InstanceMetadata(instanceDir: a.dir, note: "base")
        try original.save()
        try FileManager.default.copyItem(at: InstanceMetadata.url(instanceDir: a.dir), to: InstanceMetadata.url(instanceDir: b.dir))
        let records = InstanceMetadata.reconcile([b, a])  // order must not matter
        #expect(records["a"] == original)
        #expect(records["b"]?.id != original.id)
        #expect(records["b"]?.parent?.id == original.id)
        #expect(records["b"]?.parent?.name == "a")
        #expect(records["b"]?.note == "")
        #expect(InstanceLineage(records).children(of: "a") == ["b"])
        #expect(InstanceLineage(records).parentName(of: "b") == "a")
    }

    /// A CLI clone of a VM that a command is working on (starting, say): the busy VM's record is
    /// read, not rewritten, but still holds the id, so the clone becomes its copy; it must not
    /// take the id as if it were a rename (the snapshots and lineage would move to the clone).
    @Test func cliCloneOfABusyVMBecomesACopy() throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try vm(root, "a"), b = try vm(root, "b")
        var original = InstanceMetadata(instanceDir: a.dir, note: "base")
        original.group = "lab"
        original.pendingIsolation = true
        try original.save()
        try FileManager.default.copyItem(at: InstanceMetadata.url(instanceDir: a.dir), to: InstanceMetadata.url(instanceDir: b.dir))
        let records = InstanceMetadata.reconcile([b, a], busy: ["a"])
        #expect(records["a"] == nil, "a busy VM's record is the caller's to keep")
        #expect(records["b"]?.id != original.id)
        #expect(records["b"]?.parent?.id == original.id)
        #expect(records["b"]?.group == "lab")
        #expect(records["b"]?.pendingIsolation == true, "the copy has NIC 0 too")
        #expect(InstanceMetadata.load(instanceDir: a.dir) == original, "the busy VM's file is left alone")
        // Once the command is done, a keeps its id and b stays its copy (b sorts first).
        let after = InstanceMetadata.reconcile([b, a])
        #expect(after["a"] == original)
        #expect(after["b"] == records["b"])
    }

    /// A copy stays in its source's group (docs/12 3.3); a rename keeps the group.
    @Test func groupFollowsCopiesAndRenames() throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try vm(root, "a"), b = try vm(root, "b")
        var original = InstanceMetadata(instanceDir: a.dir)
        original.group = "lab"
        try original.save()
        try FileManager.default.copyItem(at: InstanceMetadata.url(instanceDir: a.dir), to: InstanceMetadata.url(instanceDir: b.dir))
        let records = InstanceMetadata.reconcile([a, b])
        #expect(records["b"]?.parent?.id == original.id)
        #expect(records["b"]?.group == "lab")
        let renamed = root.appending(path: "renamed", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: a.dir, to: renamed)
        let after = InstanceMetadata.reconcile([("renamed", renamed), b])
        #expect(after["renamed"]?.id == original.id)
        #expect(after["renamed"]?.group == "lab")
    }

    @Test func renameKeepsTheIDAndLineage() throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try vm(root, "a")
        let records = InstanceMetadata.reconcile([a])
        let copy = try vm(root, "copy")
        try InstanceMetadata(instanceDir: copy.dir, parent: .init(id: records["a"]!.id, name: "a", copiedAt: .now)).save()
        let renamed = root.appending(path: "renamed", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: a.dir, to: renamed)
        let after = InstanceMetadata.reconcile([("renamed", renamed), copy])
        #expect(after["renamed"]?.id == records["a"]?.id)
        #expect(ExternalDisk.samePath(URL(filePath: after["renamed"]!.instanceDir), renamed))
        #expect(InstanceLineage(after).parentName(of: "copy") == "renamed")
    }

    @Test func deletedParentKeepsItsName() throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let copy = try vm(root, "copy")
        try InstanceMetadata(instanceDir: copy.dir, parent: .init(id: UUID(), name: "gone", copiedAt: .now)).save()
        let records = InstanceMetadata.reconcile([copy])
        #expect(InstanceLineage(records).parentName(of: "copy") == nil)
        #expect(records["copy"]?.parent?.name == "gone")
    }

    @Test func recordsTheSnapshotACopyCameFrom() throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let copy = try vm(root, "copy")
        try InstanceMetadata(instanceDir: copy.dir, parent: .init(id: UUID(), name: "a", copiedAt: .now, snapshot: "before")).save()
        #expect(InstanceMetadata.load(instanceDir: copy.dir)?.parent?.snapshot == "before")
    }

    @Test func handSetMACsAreDropped() {
        #expect(InstanceCopy.cloneExpressions(sourceConfig: "networks:\n- vzNAT: true\n  macAddress: \"52:55:55:12:34:56\"\n")
            == ["del(.networks[].macAddress)"])
        #expect(InstanceCopy.cloneExpressions(sourceConfig: "networks:\n- vzNAT: true\n").isEmpty)
    }

    // MARK: OS (docs/20)

    @Test func theObservedOSFollowsARenameButNotACopy() throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try vm(root, "a"), b = try vm(root, "b")
        var original = InstanceMetadata(instanceDir: a.dir)
        original.creationImage = "ubuntu-24.04"
        original.lastObservedOS = .init(name: "Ubuntu 26.04 LTS")
        try original.save()
        try FileManager.default.copyItem(at: InstanceMetadata.url(instanceDir: a.dir), to: InstanceMetadata.url(instanceDir: b.dir))
        let records = InstanceMetadata.reconcile([a, b])
        #expect(records["a"]?.lastObservedOS?.name == "Ubuntu 26.04 LTS")
        #expect(records["b"]?.lastObservedOS == nil && records["b"]?.creationImage == nil)  // a CLI clone
        let renamed = root.appending(path: "renamed", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: a.dir, to: renamed)
        let after = InstanceMetadata.reconcile([("renamed", renamed), b])
        #expect(after["renamed"]?.lastObservedOS?.name == "Ubuntu 26.04 LTS")
        #expect(after["renamed"]?.creationImage == "ubuntu-24.04")
    }

    @Test func recordsWithoutTheOSFieldsStillLoad() throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try vm(root, "a")
        let json = #"{"id":"9C9FC359-4B8B-4E1C-A335-2E0E0DB4995C","instanceDir":"\#(a.dir.path)/","note":"","template":"ubuntu-lts"}"#
        try Data(json.utf8).write(to: InstanceMetadata.url(instanceDir: a.dir))
        let meta = try #require(InstanceMetadata.load(instanceDir: a.dir))
        #expect(meta.template == "ubuntu-lts" && meta.creationImage == nil && meta.lastObservedOS == nil)
    }

    @Test func aCopyLeavesTheSourcesLogAloneAndHasNoBoardRecording() async throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let copy = try vm(root, "copy")
        let log = root.appending(path: "hanalima-fault-events.jsonl")
        try Data("event".utf8).write(to: log)
        try FileManager.default.createSymbolicLink(at: copy.dir.appending(path: log.lastPathComponent), withDestinationURL: log)
        let recording = BoardRecording.url(instanceDir: copy.dir)
        try Data("what the guest read".utf8).write(to: recording)
        _ = try await InstanceCopy.finish(copyDir: copy.dir, name: "copy", source: nil, sourceName: "src", note: "") { _ in }
        #expect(try Data(contentsOf: log) == Data("event".utf8))
        #expect(!FileManager.default.fileExists(atPath: recording.path))
    }

    @Test func aCopyMadeByHanaLimaStartsUnobserved() async throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let copy = try vm(root, "copy")
        var source = InstanceMetadata(instanceDir: root.appending(path: "src"))
        source.lastObservedOS = .init(name: "Alpine Linux v3.22")
        let log = copy.dir.appending(path: "hanalima-fault-events.jsonl")
        try Data("event".utf8).write(to: log)
        let meta = try await InstanceCopy.finish(copyDir: copy.dir, name: "copy", source: source, sourceName: "src", note: "") { _ in }
        #expect(meta.lastObservedOS == nil)
        #expect(try Data(contentsOf: log).isEmpty)
    }
}

extension InstanceMetadata {
    /// For tests whose folders nobody else changes: writes new records at once.
    static func reconcile(_ instances: [(name: String, dir: URL)], busy: Set<String> = []) -> [String: InstanceMetadata] {
        var unwritten: [String: InstanceMetadata.Unwritten] = [:]
        return reconcile(instances, busy: busy, unwritten: &unwritten, quiet: -1)
    }
}
