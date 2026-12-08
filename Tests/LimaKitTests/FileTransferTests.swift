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
}
