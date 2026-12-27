import Foundation

/// Whether a frame gets through, and the rates worth trying. Signals are in dBm.
public enum RadioModel {
    /// The guests don't tell theirs.
    static let transmitPower = 20.0
    /// Of a 20 MHz channel, with a common receiver's own noise.
    static let noise = -95.0

    /// The frequency that losses are given for, in MHz.
    public static let referenceFrequency: UInt32 = 2412

    /// What arrives. The same way costs a higher frequency more, as in free space: about 7 dB at
    /// 5 GHz. The one place that knows, so that data, acknowledgements, beacons and what is shown agree.
    public static func signal(loss: Double, frequency: UInt32) -> Double {
        transmitPower - loss - 20 * log10(Double(frequency) / Double(referenceFrequency))
    }

    /// The chance that one try of a frame arrives.
    static func chance(signal: Double, _ rate: PHYRate, bytes: Int) -> Double {
        let snr = signal - (noise + 10 * log10(Double(rate.width) / 20))
        // Steep, as with real error correction: 2 dB either way decide. Longer frames fail more.
        return pow(1 / (1 + exp(-2 * (snr - rate.neededSNR))), max(Double(bytes) / 1000, 0.1))
    }

    /// Whether a radio notices an access point: whether it receives most of the beacons.
    public static func isAudible(signal: Double, frequency: UInt32) -> Bool {
        WiFiBand(frequency: frequency).map { chance(signal: signal, $0.guestRates[0], bytes: 300) > 0.5 } ?? false
    }

    /// Picks from `rates` as a Wi-Fi chip's firmware does, but knowing the signal: the rate that
    /// carries the most, then one that hardly fails, then the most robust, a few tries each.
    static func choice(from rates: [PHYRate], signal: Double, bytes: Int = 1500) -> [PHYRate] {
        func goodput(_ r: PHYRate) -> Double { chance(signal: signal, r, bytes: bytes) / r.airtime(bytes: bytes) }
        guard let best = rates.max(by: { goodput($0) < goodput($1) }),
              let robust = rates.min(by: { ($0.neededSNR + 10 * log10(Double($0.width))) < ($1.neededSNR + 10 * log10(Double($1.width))) }) else { return [] }
        let safe = rates.filter { chance(signal: signal, $0, bytes: bytes) > 0.97 }.max { $0.mbps < $1.mbps } ?? robust
        return [best, safe, robust]
    }
    static let triesForEachChoice = 4
}

/// A small generator with a seed, so that a test can repeat its draws.
struct SplitMix64: RandomNumberGenerator, Sendable {
    private var state: UInt64
    private static let step: UInt64 = 0x9e37_79b9_7f4a_7c15
    init(seed: UInt64) { state = seed }

    /// The number that comes after `index` others, without making those.
    static func number(_ index: Int, seed: UInt64) -> UInt64 {
        var generator = SplitMix64(seed: seed &+ UInt64(index) &* step)
        return generator.next()
    }

    mutating func next() -> UInt64 {
        state &+= Self.step
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
    }
}
