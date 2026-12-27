/// 802.11a, and 802.11g, which is the same at 2.4 GHz.
enum OFDM {
    static let rates = zip([6, 9, 12, 18, 24, 36, 48, 54], [5, 6, 8, 11, 14, 18, 22, 24]).map { mbps, snr in
        PHYRate(name: "802.11a/g \(Int(mbps)) Mbit/s", mbps: mbps, neededSNR: snr, width: 20, overhead: 34 + 67.5 + 20 + 16 + 28, isAggregated: false)
    }

    static func name(in band: WiFiBand) -> String { band == .ghz2 ? "802.11g" : "802.11a" }

    /// Whether the supported rates (in units of 500 kbit/s) include one of these; the top bit marks those that all must know.
    static func isAnnounced(by elements: WiFiElements) -> Bool {
        [1, 50].flatMap { elements.element($0, atLeast: 1) ?? [] }.contains { byte in rates.contains { $0.mbps * 2 == Double(byte & 0x7f) } }
    }
}
