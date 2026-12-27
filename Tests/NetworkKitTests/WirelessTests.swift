import Foundation
import Testing
@testable import NetworkKit

/// Elements as an AP or a station of each generation announces them.
private enum Elements {
    static let ht40: [UInt8] = [45, 26, 0x62, 0x00, 0, 0xff, 0xff, 0xff, 0xff] + [UInt8](repeating: 0, count: 19)
    static let ht20: [UInt8] = [45, 26, 0x20, 0x00, 0, 0xff] + [UInt8](repeating: 0, count: 22)
    static let htOperation40: [UInt8] = [61, 22, 36, 0x05] + [UInt8](repeating: 0, count: 20)
    static let htOperation20: [UInt8] = [61, 22, 1, 0x00] + [UInt8](repeating: 0, count: 20)
    static let vht: [UInt8] = [191, 12, 0x20, 0, 0, 0, 0xfa, 0xff, 0, 0, 0xfa, 0xff, 0, 0]
    static let vhtOperation80: [UInt8] = [192, 5, 1, 42, 0, 0, 0]
    static let he: [UInt8] = [255, 22, 35] + [0, 0, 0, 0, 0, 0] + [0x04, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0] + [0xfa, 0xff, 0xfa, 0xff]
    /// An element of a generation that doesn't exist yet.
    static let future: [UInt8] = [255, 5, 200, 1, 2, 3, 4]
}

private let ap = MACBytes([2, 0, 0, 0, 0, 1])!, station = MACBytes([2, 0, 0, 0, 0, 2])!, other = MACBytes([2, 0, 0, 0, 0, 3])!
private let everyone = MACBytes([UInt8](repeating: 0xff, count: 6))!

private func frame(_ control: [UInt8], to: MACBytes, from: MACBytes, bssid: MACBytes = ap, body: [UInt8]) -> [UInt8] {
    control + [0, 0] + to.bytes + from.bytes + bssid.bytes + [0, 0] + body
}
private func beacon(_ elements: [UInt8]) -> [UInt8] { frame([0x80, 0], to: everyone, from: ap, body: [UInt8](repeating: 0, count: 12) + elements) }
private func association(_ elements: [UInt8], from: MACBytes = station) -> [UInt8] { frame([0, 0], to: ap, from: from, body: [0, 0, 0, 0] + elements) }
/// 802.11 data with a QoS field: to the AP when `from` is a station.
private func data(from: MACBytes, to: MACBytes, bytes: Int = 1500, tag: UInt8 = 0) -> [UInt8] {
    frame([0x88, from == ap ? 2 : 1], to: to, from: from, body: [UInt8](repeating: tag, count: bytes - 24))
}

private func sent(_ frame: [UInt8], cookie: UInt64 = 1, attempts: [HwsimMessage.Attempt] = [.init(index: 0, count: 4)],
                  frequency: UInt32 = 5180, radio: MACBytes = Air.firstRadio) -> HwsimMessage.Transmission {
    .init(radio: radio, frame: frame, flags: 0, attempts: attempts, cookie: cookie.littleEndianBytes, frequency: frequency)
}

/// The attributes of a message, by number.
func attributes(_ m: [UInt8]) -> [UInt16: [UInt8]] {
    var out: [UInt16: [UInt8]] = [:], at = 20
    while at + 4 <= m.count {
        let n = Int(m.le16(at))
        out[m.le16(at + 2)] = Array(m[(at + 4)..<(at + n)])
        at += (n + 3) & ~3
    }
    return out
}
/// #expect can't call a mutating function itself.
private func joins(_ port: Int, _ nic: UUID, _ air: inout Air) -> Bool { air.connect(port, nic: nic) }
private func isAcknowledged(_ o: Air.Output) -> Bool { attributes(o.message)[4]!.le32(0) & 4 != 0 }

@Suite struct HwsimMessageTests {
    /// As the guest writes it: an empty header, then attributes in the kernel's order.
    static func encoded(_ t: HwsimMessage.Transmission) -> [UInt8] {
        var m: [UInt8] = [UInt8](repeating: 0, count: 16) + [2, 1, 0, 0]
        func put(_ id: UInt16, _ v: [UInt8]) {
            m += UInt16(v.count + 4).littleEndianBytes + id.littleEndianBytes + v
            while m.count % 4 != 0 { m.append(0) }
        }
        put(2, t.radio.bytes); put(3, t.frame); put(4, t.flags.littleEndianBytes); put(19, t.frequency.littleEndianBytes)
        put(7, (0..<4).flatMap { i in i < t.attempts.count ? [UInt8(bitPattern: Int8(t.attempts[i].index)), UInt8(t.attempts[i].count)] : [0xff, 0] })
        put(8, t.cookie)
        return m
    }

    @Test func readsATransmission() throws {
        let attempts: [HwsimMessage.Attempt] = [.init(index: 3, count: 2), .init(index: 0, count: 5), .init(index: -1, count: 0), .init(index: -1, count: 0)]
        let t = sent(data(from: station, to: ap, bytes: 101), cookie: 0x1122_3344_5566_7788, attempts: attempts)
        #expect(HwsimMessage.transmission(Self.encoded(t)) == t)
        #expect(t.wantsAck)
    }

    @Test func answersWithTheCookieAndTheTries() {
        let t = sent(data(from: station, to: ap), cookie: 77)
        let m = HwsimMessage.result(of: t, acknowledged: true, attempts: [.init(index: 5, count: 3)], signal: -60)
        #expect(m.le32(0) == UInt32(m.count) && m[16] == 3)
        let a = attributes(m)
        #expect(a[8] == t.cookie && a[2] == t.radio.bytes)
        #expect(a[4]!.le32(0) == 4)
        #expect(a[7] == [5, 3, 0xff, 0, 0xff, 0, 0xff, 0])
        #expect(Int32(bitPattern: a[6]!.le32(0)) == -60)
    }

    /// The guest isn't trusted: cut short or changed anywhere, a message must not stop the helper.
    @Test func survivesBrokenMessages() {
        let whole = Self.encoded(sent(association(Elements.ht40 + Elements.vht + Elements.he)))
        for n in 0..<whole.count { _ = HwsimMessage.transmission(Array(whole[..<n])) }
        var random = SplitMix64(seed: 1)
        var air = Air(seed: 1)
        #expect(joins(1, UUID(), &air) && joins(2, UUID(), &air))
        var now = 0.0
        for _ in 0..<20_000 {
            var m = whole
            for _ in 0..<Int.random(in: 1...4, using: &random) { m[Int.random(in: 0..<m.count, using: &random)] = UInt8.random(in: 0...255, using: &random) }
            if let t = HwsimMessage.transmission(m) { _ = air.submit(t, from: 1, now: now) }
            now += 1000
            _ = air.advance(to: now)
        }
        for n in 0..<120 { _ = WiFiElements(Array((Elements.he + Elements.vht).prefix(n))) }
    }
}

@Suite struct PHYGenerationTests {
    private func best(ap: [UInt8], station: [UInt8]?, _ band: WiFiBand = .ghz5) -> PHYRate? {
        let a = WiFiElements(ap)
        return PHYGeneration.rates(from: station.map { WiFiElements($0) } ?? a, to: a, ap: a, band: band).max { $0.mbps < $1.mbps }
    }
    private let ac = Elements.ht40 + Elements.htOperation40 + Elements.vht + Elements.vhtOperation80

    /// The highest rates of the standard for two streams.
    @Test func reachesTheRatesOfTheStandard() throws {
        let n20 = try #require(best(ap: Elements.ht40 + Elements.htOperation20, station: Elements.ht40, .ghz2))
        #expect(abs(n20.mbps - 144.4) < 0.1)
        let n40 = try #require(best(ap: Elements.ht40 + Elements.htOperation40, station: Elements.ht40))
        #expect(abs(n40.mbps - 300) < 0.1)
        let ac80 = try #require(best(ap: ac, station: ac))
        #expect(abs(ac80.mbps - 866.7) < 0.1 && ac80.name == "802.11ac 80 MHz MCS9 x2")
        let ax80 = try #require(best(ap: ac + Elements.he, station: ac + Elements.he))
        #expect(abs(ax80.mbps - 1201) < 0.1 && ax80.name == "802.11ax 80 MHz MCS11 x2")
    }

    @Test func usesTheNewestThatBothSidesKnow() throws {
        #expect(try #require(best(ap: ac + Elements.he, station: ac)).name.hasPrefix("802.11ac"))
        let old = try #require(best(ap: ac + Elements.he, station: Elements.ht20))
        #expect(old.name == "802.11n 20 MHz MCS7 x1")
        // A generation the air doesn't know changes nothing.
        #expect(best(ap: ac + Elements.he + Elements.future, station: ac + Elements.he + Elements.future) == best(ap: ac + Elements.he, station: ac + Elements.he))
        // An 802.11g station.
        #expect(best(ap: ac, station: []) == nil)
    }

    @Test func readsWhatOnlyTheOlderElementSays() {
        // Receives two streams but sends one: "sending set defined, not equal, one stream".
        var ht = Elements.ht40
        ht[2 + 15] = 3
        let one = WiFiElements(ht + Elements.htOperation40), full = WiFiElements(Elements.ht40 + Elements.htOperation40)
        func streams(_ a: WiFiElements, _ b: WiFiElements) -> Set<Substring> { Set(PHYGeneration.rates(from: a, to: b, ap: full, band: .ghz5).map { $0.name.suffix(2) }) }
        #expect(streams(one, full) == ["x1"] && streams(full, one) == ["x1", "x2"])
        // 802.11ac at 20 MHz without the short guard interval, which HT Capabilities would announce.
        ht = Elements.ht40
        ht[2] = 0x02
        let long = WiFiElements(ht + Elements.vht)
        let best = PHYGeneration.rates(from: long, to: long, ap: long, band: .ghz5).max { $0.mbps < $1.mbps }!
        #expect(best.name == "802.11ac 20 MHz MCS8 x2" && abs(best.mbps - 156) < 0.1)
    }

    @Test func readsTheWidthAt6GHz() throws {
        // HE Operation with its 6 GHz part: 80 MHz, or 160.
        func operation(_ width: UInt8) -> [UInt8] { [255, 12, 36, 0, 0, 0x02, 0, 0, 0, 1, width, 7, 0, 0] }
        #expect(try #require(best(ap: Elements.he + operation(2), station: Elements.he, .ghz6)).width == 80)
        #expect(try #require(best(ap: Elements.he + operation(0), station: Elements.he, .ghz6)).width == 20)
    }

    /// 160 MHz has its own MCS set, and each direction has one.
    @Test func readsTheMCSSetForTheWidthAndTheDirection() throws {
        func he(_ sets: [UInt8]) -> [UInt8] { [255, UInt8(18 + sets.count), 35, 0, 0, 0, 0, 0, 0, 0x0c, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0] + sets }
        let wide: [UInt8] = [192, 5, 1, 42, 50, 0, 0]
        // Two streams to MCS11 up to 80 MHz; at 160 MHz only one, to MCS7.
        let limited = WiFiElements(he([0xfa, 0xff, 0xfa, 0xff, 0xfc, 0xff, 0xfc, 0xff]) + wide)
        let rates = PHYGeneration.rates(from: limited, to: limited, ap: limited, band: .ghz5)
        #expect(rates.filter { $0.width == 160 }.map(\.name).last == "802.11ax 160 MHz MCS7 x1")
        #expect(rates.contains { $0.name == "802.11ax 80 MHz MCS11 x2" })
        // Receives two streams, sends one.
        let oneWay = WiFiElements(he([0xfa, 0xff, 0xfe, 0xff])), full = WiFiElements(ac + Elements.he)
        func streams(_ a: WiFiElements, _ b: WiFiElements) -> Set<Substring> { Set(PHYGeneration.rates(from: a, to: b, ap: full, band: .ghz5).map { $0.name.suffix(2) }) }
        #expect(streams(oneWay, full) == ["x1"] && streams(full, oneWay) == ["x1", "x2"])
    }

    @Test func slowsDownAsTheSignalWeakens() {
        let ax = WiFiElements(ac + Elements.he), rates = PHYGeneration.rates(from: ax, to: ax, ap: ax, band: .ghz5)
        let chosen = stride(from: -30.0, through: -90, by: -5).map { RadioModel.choice(from: rates, signal: $0)[0].mbps }
        #expect(chosen == chosen.sorted(by: >))
        #expect(chosen.first! > 1000 && chosen.last! < 30)
        #expect(RadioModel.choice(from: rates, signal: -70).last!.mbps < 10)
    }
}

@Suite struct AirTests {
    private let nics = (1...3).map { _ in UUID() }

    /// An AP on port 1 and stations on ports 2 and 3, all known to the air.
    private func network(_ elements: [UInt8] = Elements.ht40 + Elements.htOperation40 + Elements.vht + Elements.vhtOperation80, loss: Double = 50, seed: UInt64 = 1) -> Air {
        var air = Air(losses: try! LossTable(defaultLoss: loss), seed: seed)
        for (i, nic) in nics.enumerated() { #expect(joins(i + 1, nic, &air)) }
        for (port, f) in [(1, beacon(elements)), (2, association(elements)), (3, association(elements, from: other))] {
            _ = air.submit(sent(f), from: port, now: 0)
        }
        _ = air.advance(to: 1e6)
        return air
    }

    /// Sends `count` frames and returns what came out and when it was over.
    private func send(_ count: Int, from: Int = 2, _ f: [UInt8]? = nil, in air: inout Air, now: Double = 2e6) -> (out: [Air.Output], end: Double) {
        var out: [Air.Output] = [], end = now
        for i in 0..<count { out += air.submit(sent(f ?? data(from: station, to: ap), cookie: UInt64(i)), from: from, now: now) }
        while let due = air.nextDue { end = due; out += air.advance(to: due) }
        return (out, end)
    }

    /// Whatever becomes of a frame, the guest gets one answer to it.
    @Test(arguments: [50.0, 95, 104, 113, 140]) func answersEachFrameOnce(loss: Double) {
        var air = network()
        try! air.change([.init(.init(from: nics[1], to: nics[0]), dB: loss), .init(.init(from: nics[0], to: nics[1]), dB: loss)])
        let count = Air.queueLimit + 200
        let out = send(count, in: &air).out
        let cookies = out.filter { $0.kind == .result && $0.port == 2 }.map { attributes($0.message)[8]! }
        #expect(cookies.count == count && Set(cookies).count == count)
        let received = out.filter { $0.kind == .frame }
        #expect(received.allSatisfy { $0.port == 1 })
        if loss == 50 { #expect(received.count == Air.queueLimit + 1) }  // One was on the air already; the rest found no room.
        if loss == 140 { #expect(received.isEmpty) }
    }

    /// With only the way back broken, every try arrives and none is acknowledged: the AP gets the frame once.
    @Test func deliversARepeatedFrameOnce() {
        var air = network()
        try! air.change([.init(.init(from: nics[0], to: nics[1]), dB: 200)])
        let link = LossTable.Direction(from: nics[1], to: nics[0]), before = air.statistics[link]!
        let out = send(1, in: &air).out
        #expect(out.count == 2)
        #expect(out.first.map { $0.kind == .result && !isAcknowledged($0) } == true)
        #expect(out.filter { $0.kind == .frame }.count == 1)
        let after = air.statistics[link]!
        #expect(after.frames - before.frames == 1 && after.failed - before.failed == 1 && after.tries - before.tries == 12)
    }

    @Test func eachDirectionHasItsOwnLoss() throws {
        var air = network()
        try air.change([.init(.init(from: nics[1], to: nics[0]), dB: 95)])
        let up = send(1, in: &air).out.first { $0.kind == .frame }
        let down = send(1, from: 1, data(from: ap, to: station), in: &air).out.first { $0.kind == .frame }
        #expect(Int32(bitPattern: try #require(up.map { attributes($0.message)[6]! }).le32(0)) == -75)
        #expect(Int32(bitPattern: try #require(down.map { attributes($0.message)[6]! }).le32(0)) == -30)
        #expect(down?.port == 2)
    }

    /// A new loss counts for the frames that still wait, not only for those sent later.
    @Test func aChangeReachesWaitingFrames() throws {
        var air = network(), out: [Air.Output] = []
        for i in 0..<100 { out += air.submit(sent(data(from: station, to: ap), cookie: UInt64(i)), from: 2, now: 2e6) }
        for _ in 0..<10 { out += air.advance(to: air.nextDue!) }
        try air.change([.init(.init(from: nics[1], to: nics[0]), dB: 200)])
        while let due = air.nextDue { out += air.advance(to: due) }
        // The eleventh was on the air when the loss changed.
        #expect(out.filter { $0.kind == .result && isAcknowledged($0) }.count == 11)
        #expect(throws: LossTable.OutOfRange.self) {
            try air.change([.init(.init(from: nics[0], to: nics[1]), dB: 60), .init(.init(from: nics[1], to: nics[0]), dB: 201)])
        }
        #expect(air.losses[nics[0], nics[1]] == 50)
        #expect(throws: LossTable.OutOfRange.self) { try LossTable(defaultLoss: .infinity) }
    }

    /// One guest with a long queue doesn't hold up another: they take turns.
    @Test func sendersTakeTurns() {
        var air = network(), order: [Int] = []
        for i in 0..<100 { _ = air.submit(sent(data(from: station, to: ap), cookie: UInt64(i)), from: 2, now: 2e6) }
        for i in 0..<10 { _ = air.submit(sent(data(from: other, to: ap), cookie: UInt64(i)), from: 3, now: 2e6) }
        while let due = air.nextDue { order += air.advance(to: due).filter { $0.kind == .result }.map(\.port) }
        #expect(order.count == 110)
        #expect(order.prefix(21).filter { $0 == 3 }.count == 10)
    }

    /// The frames of one frequency share the time; another frequency has its own.
    @Test func eachFrequencyIsSeparate() {
        var one = network()
        let alone = send(100, in: &one).end - 2e6
        var air = network()
        for i in 0..<100 { _ = air.submit(sent(data(from: other, to: ap), cookie: UInt64(i), frequency: 5500), from: 3, now: 2e6) }
        var end = 0.0
        for i in 0..<100 { _ = air.submit(sent(data(from: station, to: ap), cookie: UInt64(i)), from: 2, now: 2e6) }
        while let due = air.nextDue { if air.advance(to: due).contains(where: { $0.port == 2 }) { end = due } }
        #expect(abs(end - 2e6 - alone) < alone * 0.05)
        var both = network()
        for i in 0..<100 { _ = both.submit(sent(data(from: other, to: ap), cookie: UInt64(i)), from: 3, now: 2e6) }
        #expect(abs(send(100, in: &both).end - 2e6 - 2 * alone) < alone * 0.05)
    }

    @Test func groupFramesReachWhoCanHear() throws {
        var air = network()
        try air.change([.init(.init(from: nics[0], to: nics[2]), dB: 150)])
        let out = send(1, from: 1, beacon(Elements.ht40), in: &air).out
        #expect(out.filter { $0.kind == .frame }.map(\.port) == [2])
        #expect(out.filter { $0.kind == .result }.count == 1)
    }

    /// 802.11b/g goes at the guest's rate and tells it which of its tries worked.
    @Test func olderNetworksKeepTheGuestsRate() {
        var air = network([])
        let attempts: [HwsimMessage.Attempt] = [.init(index: 7, count: 2), .init(index: 0, count: 3)]
        try! air.change([.init(.init(from: nics[1], to: nics[0]), dB: 104)])  // Enough for 6 Mbit/s, not for 54.
        let t = sent(data(from: station, to: ap), attempts: attempts)
        _ = air.submit(t, from: 2, now: 2e6)
        let result = air.advance(to: 3e6).first { $0.kind == .result }!
        let report = attributes(result.message)[7]!
        #expect(isAcknowledged(result) && report[0] == 7 && report[1] == 2 && report[2] == 0 && report[3] >= 1)
        #expect(air.statistics[.init(from: nics[1], to: nics[0])]?.rate == "802.11a/g 6 Mbit/s")
    }

    /// Data before the AP was heard goes at the slowest rate, whatever number the guest gave.
    @Test func survivesARestartInTheMiddle() {
        var air = Air(seed: 1)
        #expect(joins(1, nics[0], &air) && joins(2, nics[1], &air))
        _ = air.submit(sent(data(from: ap, to: station)), from: 1, now: 0)
        _ = air.advance(to: 1e6)
        #expect(send(1, in: &air).out.contains { $0.kind == .result && isAcknowledged($0) })
        #expect(air.statistics[.init(from: nics[1], to: nics[0])]?.mbps == 6)
        _ = air.submit(sent(beacon(Elements.ht40 + Elements.htOperation40)), from: 1, now: 3e6)
        _ = air.advance(to: 4e6)
        _ = send(1, in: &air, now: 5e6)
        #expect(air.statistics[.init(from: nics[1], to: nics[0])]?.rate == "802.11n 40 MHz MCS7 x2")
    }

    /// hwsim makes two radios unless told otherwise. Frames go to the one that has the address.
    @Test func aGuestMayHaveTwoRadios() {
        var air = network()
        let second = MACBytes([0x42, 0, 0, 0, 1, 0])!, address = MACBytes([2, 0, 0, 0, 1, 2])!
        _ = air.submit(sent(association(Elements.ht40, from: address), radio: second), from: 2, now: 2e6)
        _ = air.advance(to: 3e6)
        func radios(_ out: [Air.Output]) -> [[UInt8]] { out.filter { $0.kind == .frame && $0.port == 2 }.map { attributes($0.message)[1]! } }
        #expect(radios(send(1, from: 1, data(from: ap, to: address), in: &air, now: 4e6).out) == [second.bytes])
        #expect(radios(send(1, from: 1, data(from: ap, to: station), in: &air, now: 5e6).out) == [Air.firstRadio.bytes])
        var unanswered = sent(data(from: ap, to: address))
        unanswered.flags = 2
        _ = air.submit(unanswered, from: 1, now: 5.5e6)
        #expect(radios(air.advance(to: 6e6)) == [second.bytes])
        // Sent once, at the air's rate, and counted.
        #expect(air.statistics[.init(from: nics[0], to: nics[1])].map { $0.frames == 3 && $0.failed == 0 && $0.bytes == 4500 } == true)
        #expect(radios(send(1, from: 1, beacon([]), in: &air, now: 6e6).out) == [Air.firstRadio.bytes, second.bytes])
    }

    @Test func aNICConnectsOnce() {
        var air = network()
        #expect(!joins(4, nics[1], &air))
        for i in 0..<10 { _ = air.submit(sent(data(from: station, to: ap), cookie: UInt64(i)), from: 2, now: 2e6) }
        air.disconnect(2)
        var out: [Air.Output] = []
        while let due = air.nextDue { out += air.advance(to: due) }
        #expect(out.allSatisfy { $0.port != 2 })
        #expect(joins(4, nics[1], &air))
        // Its old address leads nowhere until it is used again.
        #expect(send(1, from: 1, data(from: ap, to: station), in: &air, now: 9e6).out.allSatisfy { $0.kind == .result && !isAcknowledged($0) })
    }

    /// An AP hears nothing on another channel.
    @Test func anAPStaysOnItsChannel() {
        var air = network()
        _ = air.submit(sent(data(from: station, to: ap), frequency: 2412), from: 2, now: 2e6)
        let out = air.advance(to: 3e6)
        #expect(out.count == 1 && !isAcknowledged(out[0]))
    }

    /// The limit is for the guest, however many channels it names.
    @Test func manyChannelsDontMakeTheQueueLonger() {
        var air = network(), refused = 0
        for i in 0..<3000 { refused += air.submit(sent(data(from: station, to: ap), cookie: UInt64(i), frequency: UInt32(5000 + i % 900)), from: 2, now: 2e6).count }
        #expect(refused == 3000 - 900 - Air.queueLimit)
    }

    /// A guest that scans with a new address each time stays reachable at the one it talks with.
    @Test func scanningDoesNotForgetTheAddressInUse() {
        var air = network(), now = 2e6
        for i in 0..<200 {
            for from in [station, MACBytes([2, 0, 0, 1, 0, UInt8(i)])!] {
                _ = air.submit(sent(data(from: from, to: ap)), from: 2, now: now)
                now += 1e5
            }
        }
        #expect(air.addresses[nics[1]]!.count == 64)
        #expect(send(1, from: 1, data(from: ap, to: station), in: &air, now: now + 1e6).out.contains { $0.kind == .frame && $0.port == 2 })
    }

    /// A port's number may be used again while a frame of the one before is on the air.
    @Test(arguments: [1, 2]) func aNewNICGetsNothingOfTheOneBefore(gone: Int) {
        var air = network()
        _ = air.submit(sent(data(from: station, to: ap)), from: 2, now: 2e6)
        air.disconnect(gone)
        #expect(joins(gone, UUID(), &air))
        #expect(air.advance(to: 3e6).allSatisfy { $0.port != gone })
    }

    /// The rate chosen while the station wasn't there yet must not stay.
    @Test func aStationThatAppearsGetsItsRate() {
        var air = Air(seed: 1)
        #expect(joins(1, nics[0], &air) && joins(2, nics[1], &air))
        let elements = Elements.ht40 + Elements.htOperation40
        for (port, f) in [(1, beacon(elements)), (1, data(from: ap, to: station)), (2, data(from: station, to: ap)), (1, data(from: ap, to: station))] {
            _ = air.submit(sent(f), from: port, now: 0)
            _ = air.advance(to: 1e6)
        }
        #expect(air.statistics[.init(from: nics[0], to: nics[1])]?.rate == "802.11n 40 MHz MCS7 x2")
    }

    /// The caller may be late: a frame still starts when it was sent, and what ends first comes out first.
    @Test func keepsTheTimeWhenTheCallerIsLate() {
        var air = network()
        #expect(air.submit(sent(data(from: station, to: ap), cookie: 1), from: 2, now: 2e6).isEmpty)
        #expect(air.submit(sent(data(from: station, to: ap), cookie: 2), from: 2, now: 3e6).count == 2)
        #expect(air.nextDue! > 3e6)
        for i in 0..<40 {
            _ = air.submit(sent(data(from: station, to: ap, bytes: 1500), cookie: UInt64(100 + i)), from: 2, now: 4e6)
            _ = air.submit(sent(data(from: other, to: ap, bytes: 700), cookie: UInt64(200 + i), frequency: 5500), from: 3, now: 4e6)
        }
        var step = air, late: [Air.Output] = [], onTime: [Air.Output] = []
        late = air.advance(to: 5e6)
        while let due = step.nextDue { onTime += step.advance(to: due) }
        #expect(late == onTime)
    }

    @Test func theSameSeedGivesTheSameDraws() {
        func run(_ seed: UInt64) -> [Air.Output] { var air = network(loss: 100, seed: seed); return send(200, in: &air).out }
        #expect(run(7) == run(7))
        #expect(run(7) != run(8))
    }

    /// The goodput the prototype showed with real guests (docs/35), without TCP: 802.11ac 80 MHz.
    @Test func isAsFastAsTheRateAllows() {
        var air = network()
        let end = send(1000, in: &air).end
        let mbps = 1000 * 1500 * 8 / (end - 2e6)
        #expect(mbps > 600 && mbps < 800)
    }
}
