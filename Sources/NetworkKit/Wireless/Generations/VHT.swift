extension PHYGeneration {
    /// 802.11ac (Wi-Fi 5).
    static let vht = PHYGeneration(name: "802.11ac") { elements, band, role in
        // VHT Capabilities. A standard for 5 GHz; Linux announces it at 2.4 GHz too, with the widths found there.
        guard band != .ghz6, let e = elements.element(191, atLeast: 12) else { return nil }
        let info = e.le32(0)
        var short = shortGuard(elements)
        if info & 1 << 5 != 0 { short.insert(80) }
        if info & 1 << 6 != 0 { short.insert(160) }
        let mcs = PHYCapability.highestMCS(map: e.le16(role == .receives ? 4 : 8), meanings: [7, 8, 9])
        guard !mcs.isEmpty else { return nil }
        let widths = band == .ghz2 ? [20, 40] : info >> 2 & 3 != 0 ? [20, 40, 80, 160] : [20, 40, 80]
        return PHYCapability(highestMCS: Dictionary(uniqueKeysWithValues: widths.map { ($0, mcs) }), shortGuard: short)
    } operatingWidth: { elements, _ in
        // VHT Operation: 0 leaves the width to HT Operation. A second centre means 160 MHz, unless it is far away (80+80).
        guard let e = elements.element(192, atLeast: 3), e[0] != 0 else { return nil }
        return e[0] == 1 && e[2] == 0 ? 80 : 160
    } rates: { c in
        PHYRate.ladder("802.11ac", c, carriers: [20: 52, 40: 108, 80: 234, 160: 468], symbol: { c.shortGuard.contains($0) ? 3.6 : 4 },
                       allows: { width, mcs in width > 20 || mcs < 9 })
    }
}
