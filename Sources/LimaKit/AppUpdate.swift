import CryptoKit
import Foundation
import Darwin
import Security

/// Updating HanaLima by hand ("Check for Updates…"): the latest release on GitHub, compared with
/// the running app; on the person's request the DMG is downloaded, checked (size, SHA-256, the
/// DMG's Developer ID signature and notarization, the app's signature, identifier and version),
/// and the app is staged next to the installed one, then swapped in at quit. Nothing runs on its
/// own: no checks at launch or on a timer.
public enum AppUpdate {
    public static let repository = "izawa/HanaLima"
    public static let latestURL = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    public static let bundleIdentifier = "org.izawa.HanaLima"
    /// Sent instead of URLSession's default, which carries the app's name and build number.
    static let userAgent = "HanaLima-update-check"
    /// The prefix of the staged copy beside the installed app.
    public static let stagingPrefix = ".HanaLima-update-"

    public struct Failure: Error, LocalizedError, Equatable {
        public let message: String
        public init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    // MARK: - Versions and releases

    /// major.minor.patch, compared numerically (0.10.0 > 0.9.12). Anything else isn't a version.
    public struct Version: Comparable, CustomStringConvertible, Sendable {
        public let parts: [Int]
        public init?(_ text: String) {
            let trimmed = text.hasPrefix("v") ? String(text.dropFirst()) : text
            let pieces = trimmed.split(separator: ".", omittingEmptySubsequences: false)
            guard pieces.count == 3 else { return nil }
            var parts: [Int] = []
            for piece in pieces {
                guard !piece.isEmpty, piece.allSatisfy(\.isASCII), piece.allSatisfy(\.isNumber), let n = Int(piece) else { return nil }
                parts.append(n)
            }
            self.parts = parts
        }
        public static func < (a: Version, b: Version) -> Bool { a.parts.lexicographicallyPrecedes(b.parts) }
        public var description: String { parts.map(String.init).joined(separator: ".") }
    }

    public struct Release: Sendable, Equatable {
        public let version: Version
        public let notes: String
        public let page: URL
        public let published: Date?
        public let dmg: Asset

        public struct Asset: Sendable, Equatable {
            public let url: URL
            public let size: Int64
            /// Lowercase hex.
            public let sha256: String
        }

        public static func == (a: Release, b: Release) -> Bool { a.version == b.version && a.dmg == b.dmg }
    }

    /// The heading that starts the Japanese half of a release's notes (docs/13: English first,
    /// then the same in Japanese).
    public static let japaneseNotesHeading = "## 日本語"

    /// The half of the notes for the app's language: what follows the Japanese heading, or what
    /// precedes it (without the rule above the heading). Notes without that heading, or whose
    /// half for this language is empty, are returned whole.
    public static func notes(_ markdown: String, japanese: Bool) -> String {
        // GitHub may send CRLF, which Swift treats as one character: split on any newline.
        let lines = markdown.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        guard let heading = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == japaneseNotesHeading }) else {
            return markdown
        }
        var half = Array(japanese ? lines[(heading + 1)...] : lines[..<heading])
        func isBlank(_ line: String) -> Bool { line.trimmingCharacters(in: .whitespaces).isEmpty }
        while let last = half.last, isBlank(last) || (!japanese && last.trimmingCharacters(in: .whitespaces) == "---") { half.removeLast() }
        while let first = half.first, isBlank(first) { half.removeFirst() }
        return half.isEmpty ? markdown : half.joined(separator: "\n")
    }

    /// The release from GitHub's `releases/latest` JSON. The DMG must be `HanaLima-<version>.dmg`
    /// with a SHA-256 digest; without one the release can't be installed here.
    public static func release(fromJSON data: Data) throws -> Release {
        struct Raw: Decodable {
            let tag_name: String
            let body: String?
            let published_at: String?
            let assets: [RawAsset]
        }
        struct RawAsset: Decodable {
            let name: String
            let size: Int64
            let browser_download_url: String
            let digest: String?
        }
        let raw: Raw
        do { raw = try JSONDecoder().decode(Raw.self, from: data) } catch { throw Failure("GitHub's answer couldn't be read.") }
        guard let version = Version(raw.tag_name) else { throw Failure("The latest release has an unexpected tag: \(raw.tag_name)") }
        let name = "HanaLima-\(version).dmg"
        guard let asset = raw.assets.first(where: { $0.name == name }),
              let url = URL(string: asset.browser_download_url), isGitHub(url) else {
            throw Failure("The latest release has no \(name).")
        }
        guard let digest = asset.digest, digest.hasPrefix("sha256:") else { throw Failure("\(name) has no SHA-256 digest on GitHub.") }
        let hex = String(digest.dropFirst("sha256:".count)).lowercased()
        guard hex.count == 64, hex.allSatisfy(\.isHexDigit) else { throw Failure("\(name) has an unexpected digest.") }
        let page = URL(string: "https://github.com/\(repository)/releases/tag/")!.appending(path: raw.tag_name)
        return Release(version: version, notes: raw.body ?? "", page: page,
                       published: raw.published_at.flatMap { ISO8601DateFormatter().date(from: $0) },
                       dmg: .init(url: url, size: asset.size, sha256: hex))
    }

    /// GitHub's HTTPS download host. A Debug build also takes a local file (the update's E2E
    /// serves a notarized test DMG from disk).
    static func isGitHub(_ url: URL) -> Bool {
        #if DEBUG
        if url.isFileURL { return true }
        #endif
        return url.scheme == "https" && (url.host() == "github.com" || url.host()?.hasSuffix(".githubusercontent.com") == true)
    }

    /// A session without cookies or credentials, sending a fixed User-Agent (no version).
    public static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["User-Agent": userAgent, "Accept": "application/vnd.github+json"]
        config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config)
    }

    /// The latest release. `feed` replaces GitHub's URL in tests (a Debug build may set it).
    public static func latest(feed: URL = latestURL, session: URLSession = session()) async throws -> Release {
        let data: Data
        let response: URLResponse
        do { (data, response) = try await session.data(from: feed) } catch {
            throw Failure("GitHub couldn't be reached (\(error.localizedDescription)).")
        }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            if http.statusCode == 403 || http.statusCode == 429 { throw Failure("GitHub's rate limit was reached. Try again later.") }
            throw Failure("GitHub answered \(http.statusCode).")
        }
        return try release(fromJSON: data)
    }

    // MARK: - The download

    /// Checks a downloaded DMG against the release's size and SHA-256.
    public static func verifyDownload(_ file: URL, against asset: Release.Asset) throws {
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? -1
        guard size == asset.size else { throw Failure("The download has \(size) bytes, not \(asset.size).") }
        guard let handle = try? FileHandle(forReadingFrom: file) else { throw Failure("The download can't be read.") }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard hex == asset.sha256 else { throw Failure("The download's SHA-256 doesn't match the release.") }
    }

    // MARK: - Signatures

    /// A Developer ID Application signature of `team` (Apple's anchor, the Developer ID
    /// intermediate and leaf marks).
    static func developerID(team: String) -> String {
        #"anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "\#(team)""#
    }

    /// The running app's team, if it is signed with Developer ID (nil for ad hoc and local builds:
    /// those aren't updated in place).
    public static func runningTeam() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String else { return nil }
        return (try? check(code: staticCode, requirement: developerID(team: team) + #" and identifier "\#(bundleIdentifier)""#, flags: [])) != nil ? team : nil
    }

    /// The DMG: Developer ID of `team`, notarized (its stapled ticket). Its signature covers the
    /// whole image, so the app inside is the notarized one.
    public static func verifyDMG(_ dmg: URL, team: String) throws {
        try check(dmg, requirement: developerID(team: team) + " and notarized", flags: [], what: "The DMG")
    }

    /// The app in the DMG (or staged): Developer ID of `team`, HanaLima's identifier, every nested
    /// helper valid, and the version `expected`.
    public static func verifyApp(_ app: URL, team: String, expected: Version) throws {
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        try check(app, requirement: developerID(team: team) + #" and identifier "\#(bundleIdentifier)""#, flags: flags, what: "The new app")
        let info = NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == bundleIdentifier else { throw Failure("The new app isn't HanaLima.") }
        guard let text = info?["CFBundleShortVersionString"] as? String, Version(text) == expected else {
            throw Failure("The new app isn't version \(expected).")
        }
        if let minimum = info?["LSMinimumSystemVersion"] as? String {
            let numbers = minimum.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
            guard (1...3).contains(numbers.count), !numbers.contains(nil) else {
                throw Failure("The new app has an unreadable minimum macOS version (\(minimum)).")
            }
            let parts = numbers.compactMap { $0 } + [0, 0]
            let needed = OperatingSystemVersion(majorVersion: parts[0], minorVersion: parts[1], patchVersion: parts[2])
            guard ProcessInfo.processInfo.isOperatingSystemAtLeast(needed) else {
                throw Failure("The new app needs macOS \(minimum) or later.")
            }
        }
    }

    private static func check(_ url: URL, requirement: String, flags: SecCSFlags, what: String) throws {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else {
            throw Failure("\(what) has no code signature.")
        }
        do { try check(code: code, requirement: requirement, flags: flags) } catch let error as Failure {
            throw Failure("\(what) failed the signature check: \(error.message)")
        }
    }

    private static func check(code: SecStaticCode, requirement text: String, flags: SecCSFlags) throws {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess else { throw Failure("bad requirement") }
        var error: Unmanaged<CFError>?
        let status = SecStaticCodeCheckValidityWithErrors(code, flags, requirement, &error)
        guard status == errSecSuccess else {
            let reason = error?.takeRetainedValue().localizedDescription ?? (SecCopyErrorMessageString(status, nil) as String? ?? "\(status)")
            throw Failure(reason)
        }
    }

    // MARK: - Where the update goes

    /// Why a copy can't be replaced in place.
    public enum Placement: Equatable, Sendable {
        /// Not in /Applications or ~/Applications (by its real path: a translocated copy isn't).
        case notInApplications
        /// In Applications, but the person can't write the folder or the app.
        case notWritable(folder: String)
    }

    /// Why the app at `bundle` can't be updated in place, or nil. Only a copy in /Applications or
    /// ~/Applications (the real path; not translocated) whose folder the person can write.
    public static func installBlocker(bundle: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Placement? {
        let real = bundle.resolvingSymlinksInPath().standardizedFileURL
        let parent = real.deletingLastPathComponent().path
        let allowed = ["/Applications", home.appending(path: "Applications").resolvingSymlinksInPath().standardizedFileURL.path]
        guard allowed.contains(parent), real.pathExtension == "app" else {
            return .notInApplications
        }
        guard FileManager.default.isWritableFile(atPath: parent), FileManager.default.isWritableFile(atPath: real.path) else {
            return .notWritable(folder: parent)
        }
        return nil
    }

    // MARK: - The DMG and the staged copy

    /// Mounts `dmg` read-only at a fresh folder in `workDir`; returns the mount point.
    public static func mount(_ dmg: URL, in workDir: URL) throws -> URL {
        let point = workDir.appending(path: "mount-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: point, withIntermediateDirectories: true)
        try run("/usr/sbin/diskutil", ["image", "attach", "--readOnly", "--nobrowse", "--mountPoint", point.path, dmg.path])
        return point
    }

    /// Unmounts and removes the (then empty) mount folder; rmdir never reaches into a mount.
    public static func detach(_ point: URL) {
        if (try? run("/usr/sbin/diskutil", ["eject", point.path])) == nil { try? run("/usr/sbin/diskutil", ["eject", "force", point.path]) }
        rmdir(point.path)
    }

    /// The app at the top of a mounted DMG (a real folder, not a link).
    public static func appInDMG(_ point: URL) throws -> URL {
        let app = point.appending(path: "HanaLima.app", directoryHint: .isDirectory)
        let values = try? app.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard values?.isDirectory == true, values?.isSymbolicLink != true else { throw Failure("The DMG has no HanaLima.app.") }
        return app
    }

    /// Copies `app` next to `installed` (same volume, so the swap is one rename).
    public static func stage(_ app: URL, beside installed: URL) throws -> URL {
        let staged = installed.deletingLastPathComponent()
            .appending(path: "\(stagingPrefix)\(getpid())-\(UUID().uuidString).app", directoryHint: .isDirectory)
        do { try run("/usr/bin/ditto", [app.path, staged.path]) } catch {
            try? FileManager.default.removeItem(at: staged)
            throw Failure("The new app couldn't be copied next to the installed one (\(error.localizedDescription)).")
        }
        return staged
    }

    /// Swaps `staged` and `installed` in one rename: on success the old app is at `staged`.
    public static func swap(_ staged: URL, with installed: URL) throws {
        guard renamex_np(staged.path, installed.path, UInt32(RENAME_SWAP)) == 0 else {
            throw Failure("The app couldn't be replaced (\(String(cString: strerror(errno)))).")
        }
    }

    /// Staged copies left beside `installed` by a HanaLima that has ended (a crash, a quit without
    /// installing). The name carries the staging process's ID; a live one keeps its copy.
    public static func removeStaged(beside installed: URL, isAlive: (pid_t) -> Bool = isAlive) {
        removeAbandoned(in: installed.deletingLastPathComponent(), prefix: stagingPrefix, suffix: ".app", isAlive: isAlive) {
            try? FileManager.default.removeItem(at: $0)
        }
    }

    /// A fresh folder for one download (the DMG and its mount), named like a staged copy.
    public static func newWorkDir(in parent: URL = FileManager.default.temporaryDirectory) -> URL {
        parent.appending(path: "\(workPrefix)\(getpid())-\(UUID().uuidString)", directoryHint: .isDirectory)
    }
    static let workPrefix = "HanaLima-update-"

    /// Download folders (a DMG still mounted too) left by a HanaLima that ended mid-way.
    public static func removeAbandonedWork(in parent: URL = FileManager.default.temporaryDirectory, isAlive: (pid_t) -> Bool = isAlive) {
        removeAbandoned(in: parent, prefix: workPrefix, suffix: "", isAlive: isAlive, remove: cleanUp(workDir:))
    }

    public static func isAlive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 || errno == EPERM }

    /// Removes entries named `<prefix><pid>-<UUID><suffix>` whose process has ended (this process
    /// counts as alive); anything else with the prefix isn't ours and stays, links too.
    private static func removeAbandoned(in parent: URL, prefix: String, suffix: String, isAlive: (pid_t) -> Bool, remove: (URL) -> Void) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []
        for name in names where name.hasPrefix(prefix) && name.hasSuffix(suffix) {
            let core = name.dropFirst(prefix.count).dropLast(suffix.count)
            guard let dash = core.firstIndex(of: "-"), let owner = pid_t(core[..<dash]), owner > 0,
                  UUID(uuidString: String(core[core.index(after: dash)...])) != nil else { continue }
            let url = parent.appending(path: name)
            guard !isAlive(owner), !isLink(url) else { continue }
            remove(url)
        }
    }

    private static func isLink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
    }

    /// The file's identity (device and inode): tells whether a path still names the same item.
    public static func fileID(_ url: URL) -> [Int]? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path),
              let dev = a[.systemNumber] as? Int, let ino = a[.systemFileNumber] as? Int else { return nil }
        return [dev, ino]
    }

    /// Mounts an earlier step left in `workDir` (a quit while verifying), then the folder itself.
    public static func cleanUp(workDir: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: workDir.path)) ?? []
        for name in names where name.hasPrefix("mount-") && !isLink(workDir.appending(path: name)) { detach(workDir.appending(path: name)) }
        try? FileManager.default.removeItem(at: workDir)
    }

    /// Processes running an executable from inside `bundle`'s HanaLima driver (VMs on HanaLima's
    /// driver, started from the app or a terminal, and the hosted boots). Found by the
    /// executable's path, so a stale VM list can't hide one.
    public static func driverProcesses(in bundle: URL) -> [pid_t] {
        let driver = bundle.resolvingSymlinksInPath().appending(path: "Contents/Helpers/HanaLimaDriver.app").path + "/"
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return pids.prefix(Int(max(n, 0))).filter { pid in
            guard pid > 0, proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return false }
            return String(cString: buffer).hasPrefix(driver)
        }
    }

    @discardableResult
    private static func run(_ tool: String, _ arguments: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(filePath: tool)
        p.arguments = arguments
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        guard p.terminationStatus == 0 else {
            throw Failure("\((tool as NSString).lastPathComponent) failed: \(text.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        return text
    }
}
