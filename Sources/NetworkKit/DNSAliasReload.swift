import Foundation

/// Saving a change to a guest-only network's DNS aliases alone without restarting its helper
/// (which would cut its VMs' links until they restart): the running helper re-reads them.
public enum DNSAliasReload {
    public enum Outcome: Equatable, Sendable {
        case saved
        /// The helper can't take the aliases in place (the agent isn't on this build's helper,
        /// or isn't registered): save the usual way, which restarts it. Nothing was changed.
        case needsRestart
        /// The running helper didn't take them. The file was put back; `restored` tells whether
        /// the helper confirmed it reads the old aliases again.
        case failed(reason: String, restored: Bool)
    }

    /// Whether `new` differs from `old` in the DNS aliases only.
    public static func changesOnlyAliases(from old: VirtualNetwork, to new: VirtualNetwork) -> Bool {
        var same = old
        same.dnsAliases = new.dnsAliases
        return old != new && same == new
    }

    /// Writes `networks` and has the helper of `name` re-read its aliases. `previous` is the list
    /// to put back on failure; `helper` this build's netd (nil: none bundled).
    public static func save(_ networks: [VirtualNetwork], previous: [VirtualNetwork], network name: String, helper: URL?,
                            agents: LaunchAgentManager = LaunchAgentManager()) -> Outcome {
        // The agent must be on this build's helper, which reads the aliased entry.
        guard let helper, let current = try? HelperInstaller.installIfNeeded(from: helper),
              agents.registeredProgram(of: name) == current.path else { return .needsRestart }
        switch agents.state(of: name) {
        case .running, .waiting: break
        case .notLoaded, .failed: return .needsRestart
        }
        do {
            try NetworkStore.save(networks)
        } catch {
            return .failed(reason: error.localizedDescription, restored: true)
        }
        // Looked at after the save: a helper that starts from now on reads the new file.
        switch agents.state(of: name) {
        case .running: break
        case .waiting: return .saved
        case .notLoaded, .failed:
            try? NetworkStore.save(previous)
            return .needsRestart
        }
        let reason: String
        do {
            let reply = try reload(name)
            if reply.ok { return .saved }
            reason = reply.error ?? ""
        } catch {
            reason = error.localizedDescription
        }
        // The helper may have taken the new aliases and lost only its reply: put the file back
        // and have it read that, so both say the same.
        let restored = (try? NetworkStore.save(previous)) != nil && (try? reload(name))?.ok == true
        return .failed(reason: reason, restored: restored)
    }

    private static func reload(_ name: String) throws -> NetdControl.Response {
        try NetdControl.send(.init(op: .reloadDNSAliases), to: NetworkPaths.control(for: name).path)
    }
}
