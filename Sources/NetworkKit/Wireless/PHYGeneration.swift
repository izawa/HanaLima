import Foundation

/// A generation of Wi-Fi as the air needs to know it. Each has a file of its own in `Generations`
/// that reads what radios announce and lists the rates; nothing outside that file names it.
/// To add one: write the file, and put it first in `newestFirst`.
public struct PHYGeneration: Sendable {
    /// As in "802.11ax".
    let name: String
    /// What one side announces for sending or for receiving, or nil when it doesn't know this generation.
    let capability: @Sendable (WiFiElements, WiFiBand, PHYCapability.Role) -> PHYCapability?
    /// The channel width in MHz the AP's beacon sets up in this generation's own terms, or nil
    /// when it leaves that to an older generation's element.
    let operatingWidth: @Sendable (WiFiElements, WiFiBand) -> Int?
    /// Every rate two sides with this common capability can use.
    let rates: @Sendable (PHYCapability) -> [PHYRate]

    /// The generations whose rate the air chooses. 802.11a, b and g are not here: their frames go
    /// at the rate the guest asked for (`WiFiBand.guestRates`).
    static let newestFirst: [PHYGeneration] = [.he, .vht, .ht]

    /// The rates from one side to the other in the network that `ap` announces: those of the newest
    /// generation that both sides and the air know. Empty when there is none, which leaves the guest's own rates.
    static func rates(from sender: WiFiElements, to receiver: WiFiElements, ap: WiFiElements, band: WiFiBand) -> [PHYRate] {
        newest(from: sender, to: receiver, ap: ap, band: band)?.rates ?? []
    }

    fileprivate static func newest(from sender: WiFiElements, to receiver: WiFiElements, ap: WiFiElements, band: WiFiBand) -> (generation: PHYGeneration, rates: [PHYRate])? {
        for (i, generation) in newestFirst.enumerated() {
            guard let sends = generation.capability(sender, band, .sends),
                  let receives = generation.capability(receiver, band, .receives) else { continue }
            let operating = newestFirst[i...].lazy.compactMap { $0.operatingWidth(ap, band) }.first ?? 20
            let rates = generation.rates(sends.common(with: receives, upTo: operating))
            if !rates.isEmpty { return (generation, rates) }
        }
        return nil
    }
}

/// The standard a station and its access point use, as people name it.
public struct PHYProfile: Equatable, Codable, Sendable {
    /// As in "802.11ax".
    public var standard: String
    /// The widest channel in MHz that they use when the signal allows it.
    public var width: Int

    init(standard: String, width: Int) { self.standard = standard; self.width = width }

    init(station: WiFiElements, ap: WiFiElements, band: WiFiBand) {
        if let (generation, rates) = PHYGeneration.newest(from: station, to: ap, ap: ap, band: band) {
            standard = generation.name
            width = rates.map(\.width).max()!
        } else {
            let hasOFDM = band != .ghz2 || (OFDM.isAnnounced(by: station) && OFDM.isAnnounced(by: ap))
            standard = hasOFDM ? OFDM.name(in: band) : DSSS.name
            width = 20
        }
    }
}

/// What a radio can do within one generation.
struct PHYCapability: Equatable, Sendable {
    enum Role: Sendable { case sends, receives }

    /// For each channel width in MHz, the highest MCS for one stream, two streams, and so on.
    /// HanaLima's radio has two antennas.
    var highestMCS: [Int: [Int]]
    /// The widths with the short guard interval.
    var shortGuard: Set<Int> = []

    static let antennas = 2

    init(highestMCS: [Int: [Int]], shortGuard: Set<Int> = []) {
        self.highestMCS = highestMCS.mapValues { Array($0.prefix(Self.antennas)) }
        self.shortGuard = shortGuard
    }

    func common(with other: Self, upTo width: Int) -> Self {
        var both: [Int: [Int]] = [:]
        for (w, mine) in highestMCS where w <= width {
            if let theirs = other.highestMCS[w] { both[w] = zip(mine, theirs).map(min) }
        }
        return Self(highestMCS: both, shortGuard: shortGuard.intersection(other.shortGuard))
    }

    /// Reads the 802.11ac and ax form of the MCS set: two bits for each stream, 3 for "not this many".
    static func highestMCS(map: UInt16, meanings: [Int]) -> [Int] {
        (0..<8).map { Int(map >> (2 * $0) & 3) }.prefix { $0 < 3 }.map { meanings[$0] }
    }
}

/// One way to send a frame. The needed signal is a value chosen for the simulation, close to what
/// receivers need in practice; the standard only sets a floor.
public struct PHYRate: Equatable, Sendable {
    public var name: String
    public var mbps: Double
    /// The signal over noise in dB at which half of the 1000-byte frames get through.
    var neededSNR: Double
    /// The channel width in MHz: a wider channel lets in more noise.
    var width: Int
    /// Microseconds that sending costs besides the frame's own bits.
    var overhead: Double
    /// Whether many frames go out in one go and share the overhead (A-MPDU).
    var isAggregated: Bool

    /// Microseconds on the air for one try.
    func airtime(bytes: Int) -> Double {
        let payload = Double(bytes) * 8 / mbps
        guard isAggregated else { return overhead + payload }
        // As many frames as block acknowledgement covers, or as fit the longest transmission.
        return payload + overhead / min(64, max(1, 5484 / payload))
    }

    /// The modulations and codings 802.11n to ax share: data bits for each carrier, and the signal needed.
    static let modulations: [(bits: Double, snr: Double)] = [
        (0.5, 5), (1, 8), (1.5, 11), (2, 14), (3, 18), (4, 22), (4.5, 24), (5, 26), (6, 30), (20.0 / 3, 32), (7.5, 35), (25.0 / 3, 38),
    ]

    /// The rates of 802.11n and newer.
    /// - Parameters:
    ///   - carriers: data carriers for each width in MHz.
    ///   - symbol: the time of a symbol in microseconds with its guard interval, by width.
    static func ladder(_ generation: String, _ c: PHYCapability, carriers: KeyValuePairs<Int, Double>, symbol: (Int) -> Double,
                       allows: (_ width: Int, _ mcs: Int) -> Bool = { _, _ in true }) -> [PHYRate] {
        var out: [PHYRate] = []
        for (width, count) in carriers {
            for (i, highest) in (c.highestMCS[width] ?? []).enumerated() {
                for mcs in 0...min(highest, modulations.count - 1) where allows(width, mcs) {
                    let streams = Double(i + 1), m = modulations[mcs]
                    out.append(PHYRate(name: "\(generation) \(width) MHz MCS\(mcs) x\(i + 1)", mbps: count * m.bits * streams / symbol(width),
                                       // The power is shared among the streams.
                                       neededSNR: m.snr + 10 * log10(streams), width: width,
                                       // DIFS, half of the first contention window, preamble, SIFS, block acknowledgement.
                                       overhead: 34 + 67.5 + 40 + 16 + 32, isAggregated: true))
                }
            }
        }
        return out
    }
}

public enum WiFiBand: Equatable, Sendable {
    case ghz2, ghz5, ghz6

    /// Nil for a frequency (in MHz) the air doesn't simulate.
    public init?(frequency: UInt32) {
        switch frequency {
        case 2400..<2500: self = .ghz2
        case 4900..<5950: self = .ghz5
        case 5950..<7130: self = .ghz6
        default: return nil
        }
    }

    /// The 802.11a/b/g rates in the order Linux numbers them in this band.
    var guestRates: [PHYRate] {
        switch self {
        case .ghz2: Self.rates2
        case .ghz5, .ghz6: OFDM.rates
        }
    }
    private static let rates2 = DSSS.rates + OFDM.rates
}
