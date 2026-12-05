import Foundation
import Testing
@testable import LimaKit

/// Turns deletion protection on and off the way HanaLima's switch does, on a VM that is created
/// but never started. Run with `HANALIMA_E2E=1 swift test --filter ProtectEndToEnd`.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HANALIMA_E2E"] == "1"))
struct ProtectEndToEndTests {
    let vm = "hanalima-e2e-protect"
    let client = LimaClient(limactlURL: LimaClient.locate()!)

    @Test(.timeLimit(.minutes(5)))
    func protectionBlocksForcedDeleteUntilLifted() async throws {
        E2ECleanup.deleteInstances([vm], unprotect: true)
        defer { E2ECleanup.deleteInstances([vm], unprotect: true) }
        _ = try await drain(client.create(CreateOptions(name: vm, template: "alpine", cpus: 1, memoryGiB: 1,
                                                        diskGiB: 10, vmType: .vz, mountNone: true)))

        try await client.setProtected(vm, enabled: true)
        #expect(try await client.list().first { $0.name == vm }?.protected == true)
        await #expect(throws: (any Error).self) { _ = try await drain(client.delete(vm, force: true)) }
        #expect(try await client.list().contains { $0.name == vm })

        try await client.setProtected(vm, enabled: false)
        #expect(try await client.list().first { $0.name == vm }?.protected != true)
        _ = try await drain(client.delete(vm, force: true))
        #expect(try await !client.list().contains { $0.name == vm })
    }
}

private func drain(_ s: AsyncThrowingStream<LogEntry, Error>) async throws -> [LogEntry] {
    var out: [LogEntry] = []
    for try await e in s { out.append(e) }
    return out
}
