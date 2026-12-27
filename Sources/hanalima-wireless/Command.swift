import Foundation

struct UsageError: Error { var message: String }

/// What the user typed.
enum Command: Equatable {
    case help
    case create(name: String)
    case list
    case show(network: String)
    case attach(network: String, vm: String)
    case detach(vm: String)
    /// `dB` nil is the network's default.
    case loss(network: String, from: String, to: String, dB: Double?, oneWay: Bool)
    case save(network: String)
    case delete(network: String)

    static let usage = """
        Simulated Wi-Fi networks for HanaLima's VMs. NETWORK is a name or a UUID.

          hanalima-wireless create NAME
          hanalima-wireless list
          hanalima-wireless show NETWORK
          hanalima-wireless attach NETWORK VM       the VM must be stopped
          hanalima-wireless detach VM               the VM must be stopped
          hanalima-wireless loss NETWORK VM1 VM2 DB [--one-way]
                                                    0 to 200, or "default"; at once, both ways
                                                    or only from VM1 to VM2; until the network's
                                                    helper ends
          hanalima-wireless save NETWORK            keep the losses as they are now
          hanalima-wireless delete NETWORK
        """

    init(_ arguments: [String]) throws(UsageError) {
        var words = arguments.filter { $0 != "--one-way" }
        let oneWay = words.count < arguments.count
        if let option = words.first(where: { $0.hasPrefix("--") && $0 != "--help" }) { throw UsageError(message: "unknown option \(option)") }
        if words.isEmpty || words.contains("--help") || words.contains("-h") { words = ["help"] }
        if oneWay, words[0] != "loss" { throw UsageError(message: "--one-way is only for loss") }
        switch (words[0], words.count) {
        case ("help", _): self = .help
        case ("create", 2): self = .create(name: words[1])
        case ("list", 1): self = .list
        case ("show", 2): self = .show(network: words[1])
        case ("attach", 3): self = .attach(network: words[1], vm: words[2])
        case ("detach", 2): self = .detach(vm: words[1])
        case ("loss", 5):
            let dB = Double(words[4])
            guard dB != nil || words[4] == "default" else { throw UsageError(message: "\(words[4]) is not a number of dB") }
            self = .loss(network: words[1], from: words[2], to: words[3], dB: dB, oneWay: oneWay)
        case ("save", 2): self = .save(network: words[1])
        case ("delete", 2): self = .delete(network: words[1])
        case ("create", _), ("list", _), ("show", _), ("attach", _), ("detach", _), ("loss", _), ("save", _), ("delete", _):
            throw UsageError(message: "wrong number of arguments for \(words[0])")
        default: throw UsageError(message: "unknown command \(words[0])")
        }
    }
}
