import Foundation
import Testing
@testable import LimaKit

/// Sends a folder to a VM without shares, checks the guest side, fetches a file back, and
/// cancels a large copy (no scp may be left running). Alpine on vz, one boot, a few minutes.
/// Run with `HANALIMA_E2E=1 swift test --filter FileTransferEndToEnd`.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HANALIMA_E2E"] == "1"))
struct FileTransferEndToEndTests {
    let vm = "hanalima-e2e-xfer"
    let client = LimaClient(limactlURL: LimaClient.locate()!)

    @Test(.timeLimit(.minutes(15)))
    func sendCheckFetchAndCancel() async throws {
        _ = try? await drain(client.delete(vm, force: true))
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("hanalima-e2e-xfer-\(UUID().uuidString)")
        defer {
            E2ECleanup.deleteInstances([vm])
            try? fm.removeItem(at: work)
        }
        let folder = work.appendingPathComponent("my project")
        try fm.createDirectory(at: folder.appendingPathComponent("sub dir"), withIntermediateDirectories: true)
        try Data("hello\n".utf8).write(to: folder.appendingPathComponent("sub dir/x y.txt"))

        _ = try await drain(client.create(CreateOptions(name: vm, template: "alpine", cpus: 1, memoryGiB: 1,
                                                        diskGiB: 10, vmType: .vz, mountNone: true)))
        _ = try await drain(client.start(vm))

        // Before the send the name is free; a missing folder is reported as such.
        #expect(try await client.probeGuest(in: vm, path: "~/", itemName: "my project").state == .free)
        #expect(try await client.probeGuest(in: vm, path: "~/nowhere", itemName: "my project").state == .folderMissing)

        try await copy(folder.path, FileTransfer.guestOperand(instance: vm, path: "~/"))
        #expect(try await client.probeGuest(in: vm, path: "~/", itemName: "my project").state == .exists)
        // A fetch's source is found and made real in the guest (busybox readlink -f).
        let source = try await client.probeGuest(in: vm, path: "~/my project/./sub dir", itemName: nil)
        #expect(source.state == .found)
        #expect(source.realPath?.hasSuffix("/my project/sub dir") == true, "\(String(describing: source.realPath))")
        #expect(try await client.probeGuest(in: vm, path: "~/nothing", itemName: nil).state == .missing)
        #expect(try await guest(#"cat "$HOME/my project/sub dir/x y.txt""#) == "hello")

        // Fetch one file with spaces in its guest path (the default rsync backend failed on this).
        let back = work.appendingPathComponent("back")
        try fm.createDirectory(at: back, withIntermediateDirectories: true)
        try await copy(FileTransfer.guestOperand(instance: vm, path: "~/my project/sub dir/x y.txt"), back.path)
        #expect(try String(contentsOf: back.appendingPathComponent("x y.txt"), encoding: .utf8) == "hello\n")

        // Interrupt a copy that can't finish in time: the output ends only once limactl has
        // exited, and limactl must take its scp child down with it.
        let big = work.appendingPathComponent("big")
        #expect(fm.createFile(atPath: big.path, contents: nil))
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: 20 << 30)  // sparse
        try handle.close()
        let bigCopy = client.copy(source: big.path, target: FileTransfer.guestOperand(instance: vm, path: "/dev/null"))
        let reader = Task { for try await _ in bigCopy.lines {} }
        try await Task.sleep(for: .seconds(3))
        #expect(scpProcesses(for: big.path) > 0)
        bigCopy.interrupt()
        _ = await reader.result
        #expect(scpProcesses(for: big.path) == 0)
    }

    private func copy(_ source: String, _ target: String) async throws {
        for try await _ in client.copy(source: source, target: target).lines {}
    }

    private func guest(_ script: String) async throws -> String {
        var out: [String] = []
        for try await line in client.runScript(in: vm, script: script, asRoot: false) {
            if case .stdout(let s) = line { out.append(s) }
        }
        return out.joined(separator: "\n")
    }

    /// scp children only: limactl's own command line ("copy --backend=scp -r <path>") has no
    /// "bin/scp ".
    private func scpProcesses(for path: String) -> Int {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-f", "bin/scp .*\(path)"]
        let out = Pipe()
        p.standardOutput = out
        try? p.run()
        p.waitUntilExit()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return text.split(separator: "\n").count
    }
}

@discardableResult
private func drain(_ s: AsyncThrowingStream<LogEntry, Error>) async throws -> [LogEntry] {
    var out: [LogEntry] = []
    for try await e in s { out.append(e) }
    return out
}
