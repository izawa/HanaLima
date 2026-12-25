import Foundation

/// What a person does to a stopped VM's virtual board (docs/30, stage 3C). The definition is a
/// file in the instance folder and lima.yaml names it, so the order matters: whenever this ends,
/// lima.yaml never names a definition that isn't there.
public enum BoardSetup: Sendable {
    case attach(BoardDefinition), replace(BoardDefinition), remove

    public enum Failure: Error, Equatable, Sendable {
        /// Started, hibernated, attached or removed by something else since the person looked.
        case vmChanged
        /// Lima's `_config` gives the VM a board, or hides the one in lima.yaml.
        case setOutsideVM
        /// lima.yaml was written, but Lima reports something else, or nothing.
        case notConfirmed
    }

    /// `instance` is the VM as the person saw it when they began. The caller keeps everything else away from the VM meanwhile. `log` gets limactl's output.
    public func apply(to instance: LimaInstance, client: LimaClient, log: @escaping @Sendable (LogEntry) async -> Void = { _ in }) async throws {
        guard let now = try await Self.state(of: instance, client: client), now.instance.status == .stopped, now.instance.usesHanaLimaDriver,
              !SavedState.exists(instanceDir: instance.instanceDir) else { throw Failure.vmChanged }
        guard now.written == now.used else { throw Failure.setOutsideVM }
        let dir = now.instance.instanceDir

        /// Points lima.yaml at `board`. Deletes the definition `id` once nothing names it, also
        /// after a failure: limactl can fail before or after it wrote lima.yaml.
        func edit(_ board: JSONValue?, definition id: UUID?) async throws {
            var config = now.config
            config.board = board
            var failure: (any Error)?
            do {
                for try await entry in client.edit(instance.name, set: config.setExpressions(comparedTo: now.config)) { await log(entry) }
            } catch {
                failure = error
            }
            let after = try? await Self.state(of: instance, client: client)
            if let after, after.written == nil, after.used == nil, let id { try Self.delete(instanceDir: dir, id: id) }
            if let failure { throw failure }
            guard let after, after.written == board, after.used == board else { throw Failure.notConfirmed }
        }

        switch self {
        case .attach(let definition):
            guard now.used == nil, now.config.disposable != true else { throw Failure.vmChanged }
            let id = UUID()
            // First: `limactl edit` has the driver read it.
            try definition.save(instanceDir: dir, id: id, replacing: false)
            try await edit(.string(id.uuidString.lowercased()), definition: id)
        case .replace(let definition):
            guard let id = now.instance.boardID, id == instance.boardID else { throw Failure.vmChanged }
            try definition.save(instanceDir: dir, id: id, replacing: true)
        case .remove:
            guard now.used != nil, now.instance.boardID == instance.boardID else { throw Failure.vmChanged }
            try await edit(nil, definition: now.instance.boardID)
        }
    }

    /// `written` is what lima.yaml says and `used` what Lima makes of it. Nil when the VM is gone.
    private static func state(of instance: LimaInstance, client: LimaClient) async throws
        -> (instance: LimaInstance, config: InstanceConfig, written: JSONValue?, used: JSONValue?)? {
        guard let current = try await client.list().first(where: { $0.name == instance.name }), current.dir == instance.dir,
              let effective = current.config else { return nil }
        func board(_ config: JSONValue) -> JSONValue? { config["vmOpts"]?["hanalima"]?["board"] }
        let raw = try JSONValue.parseYAML(client.configYAML(of: current))
        return (current, InstanceConfig(raw: raw, effective: effective), board(raw), board(effective))
    }

    private static func delete(instanceDir: URL, id: UUID) throws {
        try BoardRecording.remove(instanceDir: instanceDir)
        guard unlink(BoardDefinition.url(instanceDir: instanceDir, id: id).path) == 0 || errno == ENOENT else { throw CheckedFile.systemError() }
    }
}
