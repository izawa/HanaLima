/// 802.11a, and 802.11g, which is the same at 2.4 GHz.
enum OFDM {
    static let rates = zip([6, 9, 12, 18, 24, 36, 48, 54], [5, 6, 8, 11, 14, 18, 22, 24]).map { mbps, snr in
        PHYRate(name: "802.11a/g \(Int(mbps)) Mbit/s", mbps: mbps, neededSNR: snr, width: 20, overhead: 34 + 67.5 + 20 + 16 + 28, isAggregated: false)
    }
}
