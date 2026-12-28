import Foundation
import Testing
@testable import LimaKit

@Suite struct FileTransferTests {
    @Test func guestPaths() {
        for ok in ["/", "/tmp", "~", "~/", "~/a b", "/var/log/nginx/"] { #expect(FileTransfer.isValidGuestPath(ok), "\(ok)") }
        for bad in ["", "tmp", "./x", "~user/x", "~x"] { #expect(!FileTransfer.isValidGuestPath(bad), "\(bad)") }
    }

    @Test func patternCharacters() {
        for p in ["~/logs/*.log", "/tmp/f?", "/tmp/[ab]", #"/tmp/a\b.txt"#, "/tmp/*\u{20E3}"] {
            #expect(FileTransfer.hasPatternCharacters(p), "\(p)")
        }
        #expect(!FileTransfer.hasPatternCharacters("~/a b/$(x)"))
    }

    @Test func shares() {
        let home = ["/Users/me"]
        #expect(FileTransfer.touchesShare("/Users/me/Downloads/x", mountPoints: home, orContains: false))
        #expect(FileTransfer.touchesShare("/Users/me/", mountPoints: home, orContains: false))
        #expect(!FileTransfer.touchesShare("/Users/meme", mountPoints: home, orContains: false))
        #expect(!FileTransfer.touchesShare("/home/me.linux/x", mountPoints: home, orContains: true))
        // A fetched folder that holds a share is refused, a sent item's folder is not.
        #expect(FileTransfer.touchesShare("/Users", mountPoints: home, orContains: true))
        #expect(!FileTransfer.touchesShare("/Users", mountPoints: home, orContains: false))
        #expect(FileTransfer.touchesShare("/", mountPoints: home, orContains: true))
        #expect(FileTransfer.touchesShare("/x", mountPoints: ["/"], orContains: false))
        #expect(FileTransfer.touchesShare("/Users/me/\u{301}x", mountPoints: home, orContains: false))
    }

    @Test func hostPathsWithColonAreRejected() {
        #expect(FileTransfer.isValidHostPath("/Users/me/a b"))
        #expect(!FileTransfer.isValidHostPath("/Users/me/a:b.txt"))
        #expect(!FileTransfer.isValidHostPath("/Users/me/a:\u{301}b.txt"))
    }

    @Test func guestNames() {
        #expect(FileTransfer.guestName("/var/log/nginx/") == "nginx")
        #expect(FileTransfer.guestName("/etc/os-release") == "os-release")
        #expect(FileTransfer.guestName("~/a dir//") == "a dir")
        #expect(FileTransfer.guestName("/tmp/~") == "~")
        // A name starting with a combining mark: Swift joins it with the "/" before it.
        #expect(FileTransfer.guestName("/tmp/\u{301}x") == "\u{301}x")
        for none in ["/", "//", "~", "~/", "/tmp/..", "/tmp/."] { #expect(FileTransfer.guestName(none) == nil, "\(none)") }
    }

    @Test func destinations() {
        #expect(FileTransfer.guestDestination(folder: "~/", name: "my project") == "~/my project")
        #expect(FileTransfer.guestDestination(folder: "/tmp", name: "f.txt") == "/tmp/f.txt")
    }

    @Test func copyUsesScpRecursively() {
        #expect(FileTransfer.copyArguments(source: "/a b", target: "vm:~/")
                == ["copy", "--backend=scp", "-r", "/a b", "vm:~/"])
        // MCP's fetch_file: one file, so scp refuses a folder.
        #expect(FileTransfer.copyArguments(source: "vm:/etc/x", target: "/tmp", recursive: false)
                == ["copy", "--backend=scp", "vm:/etc/x", "/tmp"])
        #expect(FileTransfer.guestOperand(instance: "vm", path: "~/x y") == "vm:~/x y")
        // limactl passes the path to scp in a URI: what scp would decode is encoded.
        #expect(FileTransfer.guestOperand(instance: "vm", path: "/a+b/%2A") == "vm:/a%2Bb/%252A")
    }

    /// Runs the guest probe with the Mac's /bin/sh, with `home` as $HOME.
    private func probe(_ path: String, item: String?, home: URL) throws -> FileTransfer.GuestProbe? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-s"]
        p.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
        let input = Pipe()
        let output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        try p.run()
        input.fileHandleForWriting.write(Data(FileTransfer.probeScript(path: path, itemName: item).utf8))
        try input.fileHandleForWriting.close()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
        return FileTransfer.probe(stdout: text.split(separator: "\n").map(String.init))
    }

    @Test func guestProbe() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("ft-\(UUID().uuidString)")
        try fm.createDirectory(at: home.appendingPathComponent("a dir/it's"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: home.appendingPathComponent("dangling").path, withDestinationPath: "/nonexistent")
        try fm.createSymbolicLink(atPath: home.appendingPathComponent("via").path, withDestinationPath: "a dir")
        defer { try? fm.removeItem(at: home) }

        func state(_ path: String, _ item: String?) throws -> FileTransfer.GuestState? { try probe(path, item: item, home: home)?.state }
        #expect(try state("~/", "a dir") == .exists)
        #expect(try state("~", "new") == .free)
        #expect(try state("~/a dir", "it's") == .exists)
        #expect(try state("~/a dir/", "$(touch pwned)") == .free)
        #expect(try state("~/", "dangling") == .link)
        #expect(try state("~/missing", "x") == .folderMissing)
        #expect(try state(home.path, "a dir") == .exists)
        #expect(!fm.fileExists(atPath: home.appendingPathComponent("a dir/pwned").path))
        // A quote followed by a combining mark is one Character but still a quote for sh.
        #expect(try state("~/", "x'\u{301}; touch pwned2; '") == .free)
        #expect(!fm.fileExists(atPath: home.appendingPathComponent("pwned2").path))
        #expect(!fm.fileExists(atPath: "pwned2"))

        #expect(try state("~/a dir/it's", nil) == .found)
        #expect(try state("~/nothing", nil) == .missing)
        // The real path resolves links, so a share reached through one is still seen.
        let real = try #require(try probe("~/via/./it's", item: nil, home: home)?.realPath)
        #expect(real.hasSuffix("/a dir/it's"), "\(real)")
        #expect(!real.contains("/via/"))
        let folder = try #require(try probe("~/via", item: "x", home: home)?.realPath)
        #expect(folder.hasSuffix("/a dir"), "\(folder)")
    }

    @Test func probeOutput() {
        #expect(FileTransfer.probe(stdout: ["free", "/home/u"]) == .init(state: .free, realPath: "/home/u"))
        #expect(FileTransfer.probe(stdout: ["missing"]) == .init(state: .missing, realPath: nil))
        #expect(FileTransfer.probe(stdout: ["found"]) == nil)
        #expect(FileTransfer.probe(stdout: ["bogus", "/x"]) == nil)
        #expect(FileTransfer.probe(stdout: []) == nil)
        // A real path with a line break in it is ambiguous.
        #expect(FileTransfer.probe(stdout: ["found", "/a", "b"]) == nil)
        #expect(FileTransfer.probe(stdout: ["missing", "x"]) == nil)
    }

    @Test func symlinksInFolder() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("ft-\(UUID().uuidString)")
        try fm.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: dir.appendingPathComponent("real"))
        try fm.createSymbolicLink(atPath: dir.appendingPathComponent("sub/out").path, withDestinationPath: "/etc/hosts")
        try fm.createSymbolicLink(atPath: dir.appendingPathComponent("loop").path, withDestinationPath: ".")
        defer { try? fm.removeItem(at: dir) }

        let found = FileTransfer.symlinks(in: dir)
        #expect(Set(found.paths) == ["sub/out → /etc/hosts", "loop → ."])
        #expect(!found.more)
        #expect(FileTransfer.symlinks(in: dir, limit: 1).more)
        #expect(FileTransfer.symlinks(in: dir.appendingPathComponent("real")).paths.isEmpty)
        // The item itself being a link is reported too.
        #expect(FileTransfer.symlinks(in: dir.appendingPathComponent("sub/out")).paths == ["out → /etc/hosts"])
    }

    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "hanalima-transfer-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func foldersGuestsCanWrite() throws {
        let fm = FileManager.default, root = try scratch()
        defer { try? fm.removeItem(at: root) }
        for path in ["share/project", "own/linked", "own/plain", "far/deep"] {
            try fm.createDirectory(at: root.appending(path: path), withIntermediateDirectories: true)
        }
        // own/linked → far → share: only by following both links.
        try fm.createSymbolicLink(at: root.appending(path: "own/linked/a"), withDestinationURL: root.appending(path: "far"))
        try fm.createSymbolicLink(atPath: root.appending(path: "far/deep/b").path, withDestinationPath: "../../share")
        try fm.createSymbolicLink(at: root.appending(path: "far/deep/loop"), withDestinationURL: root.appending(path: "far"))
        try fm.createSymbolicLink(at: root.appending(path: "own/plain/gone"), withDestinationURL: root.appending(path: "nowhere"))
        try fm.createSymbolicLink(at: root.appending(path: "alias"), withDestinationURL: root.appending(path: "share"))
        let shares = [root.appending(path: "share")]
        func reaches(_ path: String) -> Bool { FileTransfer.reaches(shares, from: root.appending(path: path)) }
        #expect(reaches("share") && reaches("share/project") && reaches("alias/project") && reaches("own/linked"))
        #expect(reaches(""), "holds the share")
        #expect(!reaches("own/plain"))
        // A link in the share that leads out of it: the guest can point it elsewhere meanwhile.
        try fm.createSymbolicLink(at: root.appending(path: "share/out"), withDestinationURL: root.appending(path: "own/plain"))
        try fm.createDirectory(at: root.appending(path: "own/via"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: root.appending(path: "own/via/1"), withDestinationURL: root.appending(path: "own/plain"))
        try fm.createSymbolicLink(atPath: root.appending(path: "own/via/2").path, withDestinationPath: "../../share/out")
        #expect(reaches("share/out") && reaches("own/via"))
        #expect(FileTransfer.isInside(shares, folder: root.appending(path: "share/out")))
        // Through a link in the share that leads nowhere yet, and one whose name joins the "/" before it.
        try fm.createSymbolicLink(atPath: root.path + "/share/none", withDestinationPath: "/nowhere")
        try fm.removeItem(atPath: root.path + "/own/via/2")
        try fm.createSymbolicLink(atPath: root.path + "/own/via/2", withDestinationPath: "../../share/none")
        #expect(reaches("own/via"))
        // Straight to a file the guest hasn't made yet.
        try fm.removeItem(atPath: root.path + "/own/via/2")
        try fm.createSymbolicLink(atPath: root.path + "/own/via/2", withDestinationPath: "../../share/new/file")
        #expect(reaches("own/via"))
        try fm.createSymbolicLink(atPath: root.path + "/share/\u{301}x", withDestinationPath: "../own/plain")
        try fm.removeItem(atPath: root.path + "/own/via/2")
        try fm.createSymbolicLink(atPath: root.path + "/own/via/2", withDestinationPath: "../../share/\u{301}x")
        #expect(reaches("own/via"))
        #expect(!FileTransfer.isInside(shares, folder: root.appending(path: "own/via/1")))
        #expect(!FileTransfer.reaches([], from: root))
        #expect(FileTransfer.isInside(shares, folder: root.appending(path: "alias/project")))
        #expect(!FileTransfer.isInside(shares, folder: root), "a guest can't write next to its share")
    }

    @Test func fetchStage() throws {
        let fm = FileManager.default, root = try scratch()
        defer { try? fm.removeItem(at: root) }
        let stage = try FetchStage(in: root)
        #expect((try fm.attributesOfItem(atPath: stage.url.path)[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        #expect(throws: (any Error).self, "nothing arrived") { try stage.place("a") }
        try Data("new".utf8).write(to: stage.url.appending(path: "a"))
        try Data().write(to: stage.url.appending(path: ".zshrc"))
        #expect(throws: (any Error).self, "more than was asked for") { try stage.place("a") }
        try fm.removeItem(at: stage.url.appending(path: ".zshrc"))
        #expect(throws: (any Error).self, "another name") { try stage.place("b") }
        // Something with that name came meanwhile, here a link that would be written through.
        let victim = root.appending(path: "victim")
        try Data("old".utf8).write(to: victim)
        try fm.createSymbolicLink(at: root.appending(path: "a"), withDestinationURL: victim)
        #expect(throws: (any Error).self) { try stage.place("a") }
        #expect(try String(contentsOf: victim, encoding: .utf8) == "old")
        try fm.removeItem(at: root.appending(path: "a"))
        try stage.place("a")
        #expect(try String(contentsOf: root.appending(path: "a"), encoding: .utf8) == "new")
        // The way for volumes that can't move exclusively.
        try fm.createDirectory(at: stage.url.appending(path: "d/sub"), withIntermediateDirectories: true)
        try Data("newer".utf8).write(to: stage.url.appending(path: "a"))
        func move(_ name: String) -> Int32? { FetchStage.moveByReserving(stage.url.appending(path: name).path, root.appending(path: name).path) }
        #expect(move("a") == EEXIST && move("d") == nil && fm.fileExists(atPath: root.appending(path: "d/sub").path))
        #expect(try String(contentsOf: root.appending(path: "a"), encoding: .utf8) == "new")
        try fm.removeItem(at: root.appending(path: "a"))
        #expect(try move("a") == nil && String(contentsOf: root.appending(path: "a"), encoding: .utf8) == "newer")
        stage.discard()
        #expect(!fm.fileExists(atPath: stage.url.path))
    }

    @Test func probeStopsReadingAGuestThatKeepsWriting() async throws {
        func output(_ lines: [OutputLine], finish: Bool = true) -> AsyncThrowingStream<OutputLine, Error> {
            AsyncThrowingStream { c in lines.forEach { c.yield($0) }; if finish { c.finish() } }
        }
        #expect(try await FileTransfer.probe(output([.stderr("hi"), .stdout("found"), .stdout("/a")])).realPath == "/a")
        await #expect(throws: (any Error).self) { try await FileTransfer.probe(output([.stdout("found"), .stdout("/a"), .stdout("x")], finish: false)) }
        await #expect(throws: (any Error).self) { try await FileTransfer.probe(output([.stderr(String(repeating: "x", count: 9000))], finish: false)) }
        await #expect(throws: (any Error).self) { try await FileTransfer.probe(output([], finish: false), deadline: .milliseconds(50)) }
    }
}
