extension PHYGeneration {
    /// 802.11ax (Wi-Fi 6).
    static let he = PHYGeneration(name: "802.11ax") { elements, band, role in
        // HE Capabilities: 6 bytes about the MAC, 11 about the radio, then the MCS sets for
        // receiving and sending: up to 80 MHz, and once more for 160 MHz if the radio has that.
        guard let e = elements.extendedElement(35, atLeast: 21) else { return nil }
        let widths = e[6]
        func mcs(at i: Int) -> [Int] { PHYCapability.highestMCS(map: e.le16(role == .receives ? i : i + 2), meanings: [7, 9, 11]) }
        let narrow = mcs(at: 17)
        guard !narrow.isEmpty else { return nil }
        var highest = [20: narrow]
        if band == .ghz2 {
            if widths & 1 << 1 != 0 { highest[40] = narrow }
        } else if widths & 1 << 2 != 0 {
            highest[40] = narrow
            highest[80] = narrow
            if widths & 1 << 3 != 0, e.count >= 25 { highest[160] = mcs(at: 21) }
        }
        return PHYCapability(highestMCS: highest)
    } operatingWidth: { elements, _ in
        // HE Operation only sets a width at 6 GHz; elsewhere the older elements do. The optional parts come in this order.
        guard let e = elements.extendedElement(36, atLeast: 6) else { return nil }
        let flags = UInt32(e[0]) | UInt32(e[1]) << 8 | UInt32(e[2]) << 16
        guard flags & 1 << 17 != 0 else { return nil }
        let at = 6 + (flags & 1 << 14 != 0 ? 3 : 0) + (flags & 1 << 15 != 0 ? 1 : 0)
        guard e.count >= at + 5 else { return nil }
        return 20 << Int(e[at + 1] & 3)
    } rates: { c in
        // The shortest guard interval, 0.8 microseconds.
        PHYRate.ladder("802.11ax", c, carriers: [20: 234, 40: 468, 80: 980, 160: 1960], symbol: { _ in 13.6 })
    }
}
