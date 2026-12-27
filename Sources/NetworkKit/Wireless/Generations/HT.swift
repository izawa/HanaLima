extension PHYGeneration {
    /// 802.11n (Wi-Fi 4).
    static let ht = PHYGeneration(name: "802.11n") { elements, band, _ in
        // HT Capabilities. Not used at 6 GHz.
        guard band != .ghz6, let e = elements.element(45, atLeast: 19) else { return nil }
        let info = e.le16(0)
        // One byte of MCS for each stream.
        let streams = e[3..<7].prefix { $0 == 0xff }.count
        guard streams > 0 else { return nil }
        let mcs = Array(repeating: 7, count: streams)
        return PHYCapability(highestMCS: info & 1 << 1 != 0 ? [20: mcs, 40: mcs] : [20: mcs],
                             shortGuard: Set([(20, 5), (40, 6)].filter { info & 1 << $0.1 != 0 }.map(\.0)))
    } operatingWidth: { elements, _ in
        // HT Operation: where the second channel is, if there is one.
        elements.element(61, atLeast: 2).map { $0[1] & 3 != 0 ? 40 : 20 }
    } rates: { c in
        PHYRate.ladder("802.11n", c, carriers: [20: 52, 40: 108], symbol: { c.shortGuard.contains($0) ? 3.6 : 4 })
    }
}
