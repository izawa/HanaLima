/// 802.11b.
enum DSSS {
    static let name = "802.11b"
    static let rates = zip([1, 2, 5.5, 11], [-1, 2, 5, 8]).map { mbps, snr in
        // DIFS, half of the contention window, a short preamble, SIFS, the acknowledgement.
        PHYRate(name: "802.11b \(mbps) Mbit/s", mbps: mbps, neededSNR: snr, width: 20, overhead: 50 + 310 + 96 + 10 + 152, isAggregated: false)
    }
}
