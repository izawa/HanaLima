import Foundation
import Testing
@testable import LimaKit

/// Strings reach lima.yaml as they were written, and none is evaluated by yq. The VM is created
/// but never started. Run with `HANALIMA_E2E=1 swift test --filter YqQuotingEndToEnd`.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HANALIMA_E2E"] == "1"))
struct YqQuotingEndToEndTests {
    let vm = "hanalima-e2e-yq"
    let client = LimaClient(limactlURL: LimaClient.locate()!)

    static let scripts: [String] = {
        let runs = (0...6).map { n in
            let b = String(repeating: "\\", count: n)
            return "echo '\(b)(1+1) \(b)n \(b)\" 日本'\n\(b)"
        }
        return runs + [
            #"echo \\((.mounts = [{"location":"/private/tmp","writable":true}]) | "x")"#,
            #"echo \\\\((.cpus = 7) | "x")"#,
            "esc \u{1b}[0m\ttab \\\n  continued",
        ]
    }()

    @Test(.timeLimit(.minutes(5)))
    func stringsSurviveCreateAndEdit() async throws {
        E2ECleanup.deleteInstances([vm])
        defer { E2ECleanup.deleteInstances([vm]) }
        let entries = Self.scripts.map { JSONValue.object(["mode": .string("system"), "script": .string($0)]) }
        _ = try await drain(client.create(CreateOptions(
            name: vm, template: "alpine", cpus: 1, memoryGiB: 1, diskGiB: 10, vmType: .vz, mountNone: true,
            setExpressions: [".provision = \(JSONValue.array(entries).yqText)"])))
        try await check(Self.scripts)

        let reversed = Array(Self.scripts.reversed())
        let again = reversed.map { JSONValue.object(["mode": .string("system"), "script": .string($0)]) }
        _ = try await drain(client.edit(vm, set: [".provision = \(JSONValue.array(again).yqText)",
                                                  ".param = \(JSONValue.object([#"a\\(1)"#: .string("v")]).yqText) | del(.param)"]))
        try await check(reversed)
    }

    private func check(_ scripts: [String]) async throws {
        let instance = try #require(try await client.list().first { $0.name == vm })
        #expect(instance.config?["provision"]?.arrayValue?.map { $0["script"]?.stringValue } == scripts)
        #expect(instance.hasNoShares)
        #expect(instance.cpus == 1)
    }
}

private func drain(_ s: AsyncThrowingStream<LogEntry, Error>) async throws -> [LogEntry] {
    var out: [LogEntry] = []
    for try await e in s { out.append(e) }
    return out
}
