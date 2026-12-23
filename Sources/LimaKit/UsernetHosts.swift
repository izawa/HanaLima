import Foundation

/// The host names a VM gives usernet's DNS, as Lima's own drivers do: `host.lima.internal` and
/// those in `hostResolver.hosts` like it, namely the docker template's `host.docker.internal`.
///
/// usernet answers NXDOMAIN for every other name in a zone it has. Lima makes the last label the
/// zone, so `mirror.example.org` hides all of `org`, and `internal` hides a VPN's
/// `db.corp.internal`. Here only names directly under `lima.internal` and `docker.internal` are
/// taken, with those as the zones; other names are left to the Mac's resolver.
public enum UsernetHosts {
    /// Zone (`docker.internal.`) to its records, name to IPv4 address.
    public static func zones(hosts: [String: String], gateway: String) -> [String: [String: String]] {
        var all = hosts
        all["host.lima.internal"] = gateway
        var zones: [String: [String: String]] = [:]
        for host in all.keys {
            guard let match = host.wholeMatch(of: /([A-Za-z0-9_-]+)\.((?:lima|docker)\.internal)/),
                  let address = address(of: host, in: all) else { continue }
            zones["\(match.2).", default: [:]][String(match.1)] = address
        }
        return zones
    }

    /// Follows names to an IPv4 address (usernet serves only A records); nil for anything else,
    /// a dangling name or a loop. One address usernet can't parse would lose the whole zone.
    private static func address(of host: String, in hosts: [String: String]) -> String? {
        var name = host
        for _ in 0...hosts.count {
            guard let value = hosts[name] else { return nil }
            if isIPv4(value) { return value }
            name = value
        }
        return nil
    }

    /// Four plain decimal numbers. inet_pton and Network also take leading zeros, Go doesn't.
    private static func isIPv4(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { part in UInt8(part).map { String($0) == part } ?? false }
    }
}
