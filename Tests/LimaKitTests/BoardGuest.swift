import Foundation
import Testing
@testable import LimaKit

/// A throwaway VM with a virtual board (docs/30), for the end-to-end tests of its devices.
/// Alpine by default; `HANALIMA_E2E_TEMPLATE` changes it.
struct BoardGuest: Sendable {
    static let template = ProcessInfo.processInfo.environment["HANALIMA_E2E_TEMPLATE"] ?? "alpine"
    static let drivers = URL(filePath: FileManager.default.currentDirectoryPath)
        .appending(path: "build/HanaLima.app/Contents/Helpers/HanaLimaDriver.app/Contents/MacOS")

    let vm: String
    let dir: URL
    let client: LimaClient
    private let boardID: UUID

    /// Creates the VM and boots it with the board. The caller deletes it (`E2ECleanup`), and has
    /// to be ready for that before this returns.
    init(_ vm: String, board: BoardDefinition, environment: [String: String] = [:]) async throws {
        try #require(FileManager.default.isExecutableFile(atPath: Self.drivers.appending(path: "lima-driver-hanalima").path),
                     "run scripts/build-app.sh first")
        self.vm = vm
        client = LimaClient(limactlURL: LimaClient.locate()!,
                            environment: ProcessInfo.processInfo.environment.merging(environment) { $1 }.merging(["LIMA_DRIVERS_PATH": Self.drivers.path]) { $1 })
        try? await Self.drain(client.delete(vm, force: true))
        try await Self.drain(client.create(CreateOptions(name: vm, template: Self.template, cpus: 2, memoryGiB: 2, diskGiB: 10,
                                                         vmType: .hanalima, mountNone: true)))
        let created = try #require(try await client.list().first { $0.name == vm })
        dir = created.instanceDir

        let client = client
        await #expect(throws: (any Error).self, "a board without its definition is refused") {
            try await Self.drain(client.edit(vm, set: [#".vmOpts.hanalima.board = "\#(UUID().uuidString)""#]))
        }
        try await BoardSetup.attach(board).apply(to: created, client: client)
        boardID = try #require(try await client.list().first { $0.name == vm }?.boardID)
        try await start()
    }

    /// The definition the next start reads.
    func write(_ board: BoardDefinition) throws {
        try board.save(instanceDir: dir, id: boardID, replacing: true)
    }

    static func delete(_ vm: String) {
        E2ECleanup.deleteInstances([vm], environment: ["LIMA_DRIVERS_PATH": drivers.path])
    }

    func start() async throws { try await Self.drain(client.start(vm)) }
    func stop(force: Bool = false) async throws { try await Self.drain(client.stop(vm, force: force)) }

    func instance() async throws -> LimaInstance {
        try #require(try await client.list().first { $0.name == vm })
    }

    /// Runs a script as root.
    @discardableResult
    func sh(_ script: String) async throws -> String {
        let result = try await client.runner.run(["shell", vm, "sudo", "sh", "-c", "set -e\n" + script])
        return result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Installs the package of a command that the image doesn't have.
    func install(command: String, apk: String, apt: String) async throws {
        try await sh("""
            if command -v \(command) >/dev/null; then :
            elif command -v apk >/dev/null; then apk add --no-cache \(apk)
            else apt-get update -q && apt-get install -q -y \(apt); fi >&2
            """)
    }

    func findBus() async throws -> String {
        try await sh("""
            modprobe i2c-dev
            name=$(grep -l '^i2c_virtio' /sys/bus/i2c/devices/i2c-*/name)
            echo "$name" | sed 's|.*/i2c-\\([0-9]*\\)/name|\\1|'
            """)
    }

    /// Runs `command`, which restarts the guest, and waits until it is back.
    func restart(_ command: String) async throws {
        let bootID = "cat /proc/sys/kernel/random/boot_id"
        let previous = try await sh(bootID)
        let back = try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask {
                // In the background: a restart can leave the SSH session open until a timeout.
                _ = try? await sh("nohup sh -c 'sleep 1; \(command)' >/dev/null 2>&1 </dev/null &")
                while !Task.isCancelled {
                    if let id = try? await sh(bootID), UUID(uuidString: id) != nil, id != previous { return true }
                    try await Task.sleep(for: .seconds(1))
                }
                return false
            }
            group.addTask { try await Task.sleep(for: .seconds(180)); return false }
            defer { group.cancelAll() }
            return try await group.next() == true
        }
        try #require(back, "the guest didn't come back")
    }

    private static func drain(_ stream: AsyncThrowingStream<LogEntry, Error>) async throws {
        for try await _ in stream {}
    }
}
