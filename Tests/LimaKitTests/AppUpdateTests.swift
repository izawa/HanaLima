import CryptoKit
import Foundation
import Testing
@testable import LimaKit

@Suite struct AppUpdateTests {
    @Test func versions() {
        typealias V = AppUpdate.Version
        #expect(V("0.10.0")! > V("0.9.12")!)
        #expect(V("v0.22.0")! == V("0.22.0")!)
        #expect(V("1.0.0")! > V("0.99.99")!)
        for bad in ["0.22", "0.22.0.1", "0.22.0-beta", "", "a.b.c", "0..1", "٠.1.0"] { #expect(V(bad) == nil, "\(bad)") }
    }

    private func json(tag: String = "v0.22.0", name: String? = nil, digest: String? = "sha256:" + String(repeating: "ab", count: 32),
                      url: String? = nil) -> Data {
        let asset = name ?? "HanaLima-0.22.0.dmg"
        var a: [String: Any] = ["name": asset, "size": 123,
                                "browser_download_url": url ?? "https://github.com/izawa/HanaLima/releases/download/\(tag)/\(asset)"]
        if let digest { a["digest"] = digest }
        return try! JSONSerialization.data(withJSONObject: ["tag_name": tag, "body": "## What's new\n- x",
                                                            "published_at": "2026-12-10T01:02:03Z", "assets": [a]])
    }

    @Test func notesForTheAppLanguage() {
        let both = "## What's new\n\n- A\n\n## Install\n\n1. Open\n\n---\n\n## 日本語\n\n### 新しくなったこと\n\n- あ\n"
        #expect(AppUpdate.notes(both, japanese: true) == "### 新しくなったこと\n\n- あ")
        #expect(AppUpdate.notes(both, japanese: false) == "## What's new\n\n- A\n\n## Install\n\n1. Open")
        // Without the heading, or with an empty half, the notes are shown whole.
        #expect(AppUpdate.notes("Fixes.", japanese: true) == "Fixes.")
        #expect(AppUpdate.notes("## 日本語\n\n直し", japanese: false) == "## 日本語\n\n直し")
        #expect(AppUpdate.notes("Fixes\n\n## 日本語\n", japanese: true) == "Fixes\n\n## 日本語\n")
        // GitHub may send CRLF.
        #expect(AppUpdate.notes("New\r\n\r\n---\r\n\r\n## 日本語\r\n\r\n新しい\r\n- あ\r\n", japanese: true) == "新しい\n- あ")
        #expect(AppUpdate.notes("New\r\n\r\n---\r\n\r\n## 日本語\r\n\r\n新しい\r\n", japanese: false) == "New")
        // Only a line that is exactly the heading splits the notes.
        #expect(AppUpdate.notes("See ## 日本語 below", japanese: true) == "See ## 日本語 below")
    }

    @Test func releaseFromGitHub() throws {
        let r = try AppUpdate.release(fromJSON: json())
        #expect(r.version.description == "0.22.0")
        #expect(r.dmg.size == 123)
        #expect(r.dmg.sha256 == String(repeating: "ab", count: 32))
        #expect(r.page.absoluteString == "https://github.com/izawa/HanaLima/releases/tag/v0.22.0")
        #expect(r.published != nil)
        // The page uses the tag as published (with or without "v").
        #expect(try AppUpdate.release(fromJSON: json(tag: "0.22.0")).page.absoluteString == "https://github.com/izawa/HanaLima/releases/tag/0.22.0")
        // No DMG of that version, no digest, a foreign host, a bad tag: not installable.
        #expect(throws: AppUpdate.Failure.self) { try AppUpdate.release(fromJSON: json(name: "HanaLima-0.21.0.dmg")) }
        #expect(throws: AppUpdate.Failure.self) { try AppUpdate.release(fromJSON: json(digest: nil)) }
        #expect(throws: AppUpdate.Failure.self) { try AppUpdate.release(fromJSON: json(digest: "sha256:xyz")) }
        #expect(throws: AppUpdate.Failure.self) { try AppUpdate.release(fromJSON: json(url: "https://example.com/HanaLima-0.22.0.dmg")) }
        #expect(throws: AppUpdate.Failure.self) { try AppUpdate.release(fromJSON: json(url: "http://github.com/x.dmg")) }
        #expect(throws: AppUpdate.Failure.self) { try AppUpdate.release(fromJSON: json(tag: "nightly")) }
        #expect(throws: AppUpdate.Failure.self) { try AppUpdate.release(fromJSON: Data("{}".utf8)) }
    }

    @Test func downloadIsCheckedBySizeAndDigest() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "upd-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        let data = Data("dmg bytes".utf8)
        try data.write(to: file)
        let hex = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let url = URL(string: "https://github.com/x")!
        try AppUpdate.verifyDownload(file, against: .init(url: url, size: Int64(data.count), sha256: hex))
        #expect(throws: AppUpdate.Failure.self) {
            try AppUpdate.verifyDownload(file, against: .init(url: url, size: Int64(data.count) + 1, sha256: hex))
        }
        #expect(throws: AppUpdate.Failure.self) {
            try AppUpdate.verifyDownload(file, against: .init(url: url, size: Int64(data.count), sha256: String(repeating: "0", count: 64)))
        }
    }

    @Test func onlyApplicationsCopiesUpdateThemselves() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "upd-home-\(UUID().uuidString)")
        let apps = home.appending(path: "Applications")
        try FileManager.default.createDirectory(at: apps.appending(path: "HanaLima.app"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appending(path: "build/HanaLima.app"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(AppUpdate.installBlocker(bundle: apps.appending(path: "HanaLima.app"), home: home) == nil)
        #expect(AppUpdate.installBlocker(bundle: home.appending(path: "build/HanaLima.app"), home: home) == .notInApplications)
        #expect(AppUpdate.installBlocker(bundle: URL(filePath: "/private/var/folders/x/AppTranslocation/y/d/HanaLima.app"), home: home) == .notInApplications)
    }

    @Test func stagedCopyIsSwappedInAndLeftoversGo() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "upd-swap-\(UUID().uuidString)")
        let fm = FileManager.default
        defer { try? fm.removeItem(at: dir) }
        let installed = dir.appending(path: "HanaLima.app")
        let new = dir.appending(path: "new/HanaLima.app")
        for (app, mark) in [(installed, "old"), (new, "new")] {
            try fm.createDirectory(at: app.appending(path: "Contents"), withIntermediateDirectories: true)
            try Data(mark.utf8).write(to: app.appending(path: "Contents/mark"))
        }
        let staged = try AppUpdate.stage(new, beside: installed)
        #expect(staged.lastPathComponent.hasPrefix(AppUpdate.stagingPrefix))
        try AppUpdate.swap(staged, with: installed)
        #expect(try String(contentsOf: installed.appending(path: "Contents/mark"), encoding: .utf8) == "new")
        #expect(try String(contentsOf: staged.appending(path: "Contents/mark"), encoding: .utf8) == "old")
        AppUpdate.removeStaged(beside: installed)
        #expect(fm.fileExists(atPath: staged.path))  // this process's copy stays while it runs
        AppUpdate.removeStaged(beside: installed, isAlive: { _ in false })
        #expect(!fm.fileExists(atPath: staged.path))
        #expect(fm.fileExists(atPath: installed.path))
    }

    /// The published 0.21.0 DMG (kept in build/ by release.sh), if it is here: the real checks.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: "build/HanaLima-0.21.0.dmg")))
    func publishedDMGPassesTheChecks() throws {
        let dmg = URL(filePath: FileManager.default.currentDirectoryPath).appending(path: "build/HanaLima-0.21.0.dmg")
        try AppUpdate.verifyDMG(dmg, team: "FJYY683YHH")
        #expect(throws: AppUpdate.Failure.self) { try AppUpdate.verifyDMG(dmg, team: "AAAAAAAAAA") }
        let work = FileManager.default.temporaryDirectory.appending(path: "upd-dmg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let point = try AppUpdate.mount(dmg, in: work)
        defer { AppUpdate.detach(point) }
        let app = try AppUpdate.appInDMG(point)
        try AppUpdate.verifyApp(app, team: "FJYY683YHH", expected: AppUpdate.Version("0.21.0")!)
        #expect(throws: AppUpdate.Failure.self) { try AppUpdate.verifyApp(app, team: "FJYY683YHH", expected: AppUpdate.Version("0.22.0")!) }
        #expect(throws: AppUpdate.Failure.self) { try AppUpdate.verifyApp(app, team: "AAAAAAAAAA", expected: AppUpdate.Version("0.21.0")!) }
    }

    /// An ad hoc signed app with HanaLima's identifier and the expected version is refused.
    @Test func adHocBuildIsRefused() throws {
        let fm = FileManager.default
        let app = fm.temporaryDirectory.appending(path: "upd-adhoc-\(UUID().uuidString)/HanaLima.app")
        defer { try? fm.removeItem(at: app.deletingLastPathComponent()) }
        try fm.createDirectory(at: app.appending(path: "Contents/MacOS"), withIntermediateDirectories: true)
        try fm.copyItem(at: URL(filePath: "/usr/bin/true"), to: app.appending(path: "Contents/MacOS/HanaLima"))
        let plist: [String: Any] = ["CFBundleIdentifier": "org.izawa.HanaLima", "CFBundleExecutable": "HanaLima",
                                    "CFBundlePackageType": "APPL", "CFBundleShortVersionString": "0.21.0"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: app.appending(path: "Contents/Info.plist"))
        let sign = Process()
        sign.executableURL = URL(filePath: "/usr/bin/codesign")
        sign.arguments = ["--force", "-s", "-", "--identifier", "org.izawa.HanaLima", app.path]
        try sign.run()
        sign.waitUntilExit()
        try #require(sign.terminationStatus == 0)
        #expect(throws: AppUpdate.Failure.self) { try AppUpdate.verifyApp(app, team: "FJYY683YHH", expected: AppUpdate.Version("0.21.0")!) }
    }

    @Test func stagedCopiesOfLiveProcessesStay() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "upd-left-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let installed = dir.appending(path: "HanaLima.app")
        let live = "\(AppUpdate.stagingPrefix)111-\(UUID().uuidString).app"
        let ended = "\(AppUpdate.stagingPrefix)222-\(UUID().uuidString).app"
        let foreign = "\(AppUpdate.stagingPrefix)backup.app"  // not a name the updater makes: kept
        let link = "\(AppUpdate.stagingPrefix)333-\(UUID().uuidString).app"  // a link, even with our name: kept
        for name in ["HanaLima.app", live, ended, foreign] {
            try FileManager.default.createDirectory(at: dir.appending(path: name), withIntermediateDirectories: true)
        }
        try FileManager.default.createSymbolicLink(atPath: dir.appending(path: link).path, withDestinationPath: "/nonexistent")
        AppUpdate.removeStaged(beside: installed, isAlive: { $0 == 111 })
        let left = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        #expect(left == [live, foreign, link, "HanaLima.app"].sorted())
        // Download folders follow the same rule.
        let work = dir.appending(path: "\(AppUpdate.workPrefix)111-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        AppUpdate.removeAbandonedWork(in: dir, isAlive: { $0 == 111 })
        #expect(FileManager.default.fileExists(atPath: work.path))
        AppUpdate.removeAbandonedWork(in: dir, isAlive: { _ in false })
        #expect(!FileManager.default.fileExists(atPath: work.path))
    }

    @Test func noDriverRunsFromAnUnknownBundle() {
        #expect(AppUpdate.driverProcesses(in: URL(filePath: "/nonexistent/HanaLima.app")).isEmpty)
    }
}
