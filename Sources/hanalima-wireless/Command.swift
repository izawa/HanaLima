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
    case run(network: String, file: String)
    case stop(network: String)
    /// `number` counts from the newest run, which is 1.
    case record(network: String, number: Int, csv: Bool)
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
          hanalima-wireless run NETWORK FILE        change the losses over time, as FILE says; they
                                                    go back when it is over
          hanalima-wireless stop NETWORK            end that early
          hanalima-wireless record NETWORK [NUMBER] [--csv]
                                                    who got or lost a connection in the last run,
                                                    or in the one before with 2, and so on
          hanalima-wireless save NETWORK            keep the losses as they are now
          hanalima-wireless delete NETWORK

        FILE is YAML. Each point is [seconds, dB]; the loss goes in a straight line from one to the
        next, and jumps between two at the same time:

          tracks:
            - between: [ap, phone]      # both ways; or from: ap and to: phone
              loss: [[0, 50], [30, 110], [40, 110], [40, 60], [60, 50]]
              variation: 3              # optional: up to 3 dB more or less, at random,
              interval: 0.5             # with a new value every 0.5 seconds
          seed: 1                       # optional: the same seed gives the same variation
        """

    init(_ arguments: [String]) throws(UsageError) {
        var words = arguments.filter { $0 != "--one-way" && $0 != "--csv" }
        let oneWay = arguments.contains("--one-way"), csv = arguments.contains("--csv")
        if let option = words.first(where: { $0.hasPrefix("--") && $0 != "--help" }) { throw UsageError(message: "unknown option \(option)") }
        if words.isEmpty || words.contains("--help") || words.contains("-h") { words = ["help"] }
        if oneWay, words[0] != "loss" { throw UsageError(message: "--one-way is only for loss") }
        if csv, words[0] != "record" { throw UsageError(message: "--csv is only for record") }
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
        case ("run", 3): self = .run(network: words[1], file: words[2])
        case ("stop", 2): self = .stop(network: words[1])
        case ("record", 2): self = .record(network: words[1], number: 1, csv: csv)
        case ("record", 3):
            guard let number = Int(words[2]), number > 0 else { throw UsageError(message: "\(words[2]) is not the number of a run") }
            self = .record(network: words[1], number: number, csv: csv)
        case ("save", 2): self = .save(network: words[1])
        case ("delete", 2): self = .delete(network: words[1])
        case ("create", _), ("list", _), ("show", _), ("attach", _), ("detach", _), ("loss", _), ("run", _), ("stop", _), ("record", _), ("save", _), ("delete", _):
            throw UsageError(message: "wrong number of arguments for \(words[0])")
        default: throw UsageError(message: "unknown command \(words[0])")
        }
    }
}
