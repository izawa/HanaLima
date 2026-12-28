import Foundation
import Testing
@testable import NetworkKit

/// Elements as an AP or a station of each generation announces them.
enum Elements {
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
    @Test func limitsAFrameAsTheGuestsKernelDoes() {
        func read(_ bytes: Int, _ tries: Int) -> HwsimMessage.Transmission? {
            HwsimMessage.transmission(Self.encoded(sent(data(from: station, to: ap, bytes: bytes), attempts: [.init(index: 0, count: tries)])))
        }
        #expect(read(HwsimMessage.longestFrame, 11)?.attempts.first?.count == 11)
        #expect(read(1500, 255)?.attempts.first?.count == HwsimMessage.maxTries)
        #expect(read(HwsimMessage.longestFrame + 1, 1) == nil)
    }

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
        try! air.change([.init(.init(from: nics[1], to: nics[0]), dB: loss), .init(.init(from: nics[0], to: nics[1]), dB: loss)], at: 0)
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
        try! air.change([.init(.init(from: nics[0], to: nics[1]), dB: 200)], at: 0)
        let link = Air.Link(.init(from: nics[1], to: nics[0]), frequency: 5180), before = air.statistics[link]!
        let out = send(1, in: &air).out
        #expect(out.count == 2)
        #expect(out.first.map { $0.kind == .result && !isAcknowledged($0) } == true)
        #expect(out.filter { $0.kind == .frame }.count == 1)
        let after = air.statistics[link]!
        #expect(after.frames - before.frames == 1 && after.failed - before.failed == 1 && after.tries - before.tries == 12)
    }

    @Test func eachDirectionHasItsOwnLoss() throws {
        var air = network()
        try air.change([.init(.init(from: nics[1], to: nics[0]), dB: 95)], at: 0)
        let up = send(1, in: &air).out.first { $0.kind == .frame }
        let down = send(1, from: 1, data(from: ap, to: station), in: &air).out.first { $0.kind == .frame }
        #expect(Int32(bitPattern: try #require(up.map { attributes($0.message)[6]! }).le32(0)) == -82)  // 5 GHz arrives 7 dB weaker than the loss says.
        #expect(Int32(bitPattern: try #require(down.map { attributes($0.message)[6]! }).le32(0)) == -37)
        #expect(down?.port == 2)
    }

    /// The same way costs 5 GHz more, so far away only 2.4 GHz is left.
    @Test func aHigherFrequencyReachesLessFar() {
        #expect(RadioModel.signal(loss: 50, frequency: 2412) == -30)
        #expect(abs(RadioModel.signal(loss: 50, frequency: 5180) + 36.6) < 0.1)
        func isAudible(_ loss: Double, _ frequency: UInt32) -> Bool { RadioModel.isAudible(signal: RadioModel.signal(loss: loss, frequency: frequency), frequency: frequency) }
        #expect(isAudible(108, 2412) && !isAudible(108, 5180) && isAudible(95, 5180))
    }

    /// A new loss counts for the frames that still wait, not only for those sent later.
    @Test func aChangeReachesWaitingFrames() throws {
        var air = network(), out: [Air.Output] = []
        for i in 0..<100 { out += air.submit(sent(data(from: station, to: ap), cookie: UInt64(i)), from: 2, now: 2e6) }
        for _ in 0..<10 { out += air.advance(to: air.nextDue!) }
        try air.change([.init(.init(from: nics[1], to: nics[0]), dB: 200)], at: 0)
        while let due = air.nextDue { out += air.advance(to: due) }
        // The eleventh was on the air when the loss changed.
        #expect(out.filter { $0.kind == .result && isAcknowledged($0) }.count == 11)
        #expect(throws: LossTable.OutOfRange.self) {
            try air.change([.init(.init(from: nics[0], to: nics[1]), dB: 60), .init(.init(from: nics[1], to: nics[0]), dB: 201)], at: 0)
        }
        #expect(air.losses[nics[0], nics[1]] == 50)
        #expect(throws: LossTable.OutOfRange.self) { try LossTable(defaultLoss: .infinity) }
    }

    private func scenario(_ points: [(Int, Double)], _ from: Int = 1, _ to: Int = 0, more: [LossScenario.Track] = []) throws -> LossScenario {
        try LossScenario(tracks: [.init([.init(from: nics[from], to: nics[to])], points.map { .init(tenths: $0.0, dB: $0.1) })] + more)
    }

    @Test func aScenarioMovesTheLossInStraightLines() throws {
        var air = network()
        let there = LossTable.Direction(from: nics[1], to: nics[0])
        let short = LossScenario.Track([there.reversed], [.init(tenths: 0, dB: 70), .init(tenths: 20, dB: 80)])
        try air.run(scenario([(0, 50), (100, 100), (100, 60), (103, 60), (200, 40)], more: [short]), at: 5e6)
        func loss(_ direction: LossTable.Direction, _ seconds: Double) -> Double? {
            air.scenario(at: 5e6 + seconds * 1e6)?.losses.first { $0.direction == direction }?.dB
        }
        #expect(loss(there, 0) == 50 && loss(there, 5) == 75 && loss(there, 9.98)! > 99.8)
        #expect(loss(there, 10) == 60 && loss(there, 10.2) == 60 && loss(there, 15.15) == 50)
        // The shorter track keeps its last loss until the longer one is over; then neither has a say.
        #expect(loss(there.reversed, 1) == 75 && loss(there.reversed, 2) == 80 && loss(there.reversed, 19.9) == 80)
        #expect(air.scenario(at: 25e6) == nil && air.scenario(at: 4.9e6) == nil && air.scenarioEnd == 25e6)
        #expect(air.scenario(at: 6e6)?.elapsed == 1 && air.scenario(at: 6e6)?.duration == 20)
    }

    /// The time at which a frame starts decides, whenever the helper gets to it.
    @Test func framesGoWithTheLossOfTheirTime() throws {
        var air = network()
        try air.run(scenario([(0, 50), (10, 50), (10, 200), (20, 200)]), at: 2e6)
        func signal(_ time: Double) -> Int32? {
            send(1, in: &air, now: time).out.first { $0.kind == .frame }.flatMap { attributes($0.message)[6] }.map { Int32(bitPattern: $0.le32(0)) }
        }
        #expect(signal(2.5e6) == -37 && signal(3.5e6) == nil)
        // Over: as before, without anyone's help.
        #expect(signal(4.5e6) == -37 && air.losses == LossTable())
        // Sent before the jump, but one after another: those that start after it are lost.
        var jump = network()
        try jump.run(scenario([(0, 50), (1, 50), (1, 200), (20, 200)]), at: 2e6)
        let sentThen = send(100, in: &jump, now: 2.1e6 - 1000)
        let arrived = sentThen.out.filter { $0.kind == .result && isAcknowledged($0) }.count
        #expect(arrived > 0 && arrived < 100, "\(arrived)")
    }

    @Test func nothingElseChangesTheLossesMeanwhile() throws {
        var air = network()
        let change = LossTable.Change(.init(from: nics[0], to: nics[2]), dB: 60)
        try air.run(scenario([(0, 90), (10, 100)]), at: 1e6)
        #expect(throws: Air.ScenarioRunning.self) { try air.change([change], at: 1.5e6) }
        #expect(throws: Air.ScenarioRunning.self) { try air.run(scenario([(0, 90), (10, 100)]), at: 1.5e6) }
        air.stopScenario(at: 1.5e6)
        #expect(air.scenario(at: 1.5e6) == nil && air.scenarioEnd == 1.5e6 && air.losses == LossTable())
        try air.change([change], at: 1.5e6)
        try air.run(scenario([(0, 90), (10, 100)]), at: 1.6e6)
        try air.run(scenario([(0, 90), (10, 100)]), at: 2.6e6)
        #expect(air.scenario(at: 2.7e6) != nil && air.losses[nics[0], nics[2]] == 60)
    }

    @Test func refusesScenariosThatMakeNoSense() throws {
        for points in [[], [(1, 50.0), (2, 50)], [(0, 50)], [(0, 50), (20, 60), (10, 50)], [(0, 50), (10, 201)], [(0, 50), (10, 1), (10, 2), (10, 3)]] {
            #expect(throws: LossScenario.Problem.self) { try scenario(points) }
        }
        #expect(throws: LossScenario.Problem.self) { try LossScenario(tracks: []) }
        #expect(throws: LossScenario.Problem.self) { try scenario([(0, 1), (9, 1)], 1, 1) }
        #expect(throws: LossScenario.Problem(track: 2, .repeated)) {
            try scenario([(0, 1), (9, 1)], more: try scenario([(0, 1), (9, 1)]).tracks)
        }
        // From the socket too.
        let bad = String(decoding: try JSONEncoder().encode(scenario([(0, 50), (10, 60)])), as: UTF8.self).replacing("[10,60]", with: "[10,900]")
        #expect(throws: (any Error).self) { try JSONDecoder().decode(LossScenario.self, from: Data(bad.utf8)) }
    }

    /// Five pairs for an hour, at the longest that YAML can say: the helper reads it in one request, and finds its way quickly.
    /// Within its limits, the same for both ways and for the same seed, another for another track or seed.
    @Test func variesTheSameWayEachTime() throws {
        let way = LossTable.Direction(from: nics[0], to: nics[1]), aside = LossTable.Direction(from: nics[0], to: nics[2])
        let points: [LossScenario.Point] = [.init(tenths: 0, dB: 50), .init(tenths: 1000, dB: 100)]
        func losses(_ seed: UInt32, variation: Double = 3, at times: [Double]) throws -> [[Double]] {
            let run = ScenarioRun(try LossScenario(tracks: [.init([way, way.reversed], points, variation: variation, interval: 4), .init([aside], points, variation: variation, interval: 4)], seed: seed), at: 7)
            return times.map { t in [way, way.reversed, aside].map { run.loss($0, at: 7 + t * 1e6)! } }
        }
        let times = (0..<990).map { Double($0) / 10 }, first = try losses(1, at: times)
        #expect(first.allSatisfy { $0[0] == $0[1] })
        #expect(try losses(1, at: times.reversed()) == first.reversed())
        // As other builds have to give it too.
        #expect(first[0].map { ($0 * 1000).rounded() / 1000 } == [49.209, 49.209, 49.802])
        for other in [try losses(2, at: times).map { $0[0] }, first.map { $0[2] }] { #expect(zip(first, other).filter { abs($0[0] - $1) > 0.01 }.count > 900) }
        let strays = zip(times, first).map { $1[0] - (50 + $0 / 2) }
        #expect(strays.allSatisfy { abs($0) <= 3 } && strays.max()! > 2.5 && strays.min()! < -2.5 && abs(strays.reduce(0, +) / 990) < 0.5)
        // A straight line between two values 0.4 s apart, without a jump.
        #expect(abs(strays[4] + strays[8] - 2 * strays[6]) < 1e-9 && zip(strays, strays.dropFirst()).allSatisfy { abs($0 - $1) < 6 / 4 + 1e-9 })
        // Never outside what a loss can be.
        let edge = ScenarioRun(try LossScenario(tracks: [.init([way], [.init(tenths: 0, dB: 0), .init(tenths: 1000, dB: 0)], variation: 20)]), at: 0)
        let low = times.map { edge.loss(way, at: $0 * 1e6)! }
        #expect(low.min() == 0 && low.max()! > 10)
        for (variation, interval) in [(20.1, 5), (-1, 5), (.nan, 5), (3, 0), (3, 601)] {
            #expect(throws: LossScenario.Problem.self) { try LossScenario(tracks: [.init([way], points, variation: variation, interval: interval)]) }
        }
    }

    @Test func theLongestScenarioFitsInARequest() throws {
        let tracks = (0..<5).map { _ in
            let there = LossTable.Direction(from: UUID(), to: UUID())
            return LossScenario.Track([there, there.reversed], (0..<4000).map { .init(tenths: $0 * 2_000_000, dB: 100 + Double($0 % 1000) / 1000) })
        }
        let scenario = try LossScenario(tracks: tracks), line = try JSONEncoder().encode(WirelessControl.Request(scenario: scenario))
        #expect(line.count < WirelessControl.requestLimit, "\(line.count)")
        #expect(try JSONDecoder().decode(WirelessControl.Request.self, from: line).scenario == scenario)
        #expect(throws: LossScenario.Problem.self) { try LossScenario(tracks: tracks + [.init([.init(from: nics[0], to: nics[1])], [.init(tenths: 0, dB: 1)])]) }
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
        try air.change([.init(.init(from: nics[0], to: nics[2]), dB: 150)], at: 0)
        let out = send(1, from: 1, beacon(Elements.ht40), in: &air).out
        #expect(out.filter { $0.kind == .frame }.map(\.port) == [2])
        #expect(out.filter { $0.kind == .result }.count == 1)
    }

    /// 802.11b/g goes at the guest's rate and tells it which of its tries worked.
    @Test func olderNetworksKeepTheGuestsRate() {
        var air = network([])
        let attempts: [HwsimMessage.Attempt] = [.init(index: 7, count: 2), .init(index: 0, count: 3)]
        try! air.change([.init(.init(from: nics[1], to: nics[0]), dB: 97)], at: 0)  // Enough for 6 Mbit/s, not for 54.
        let t = sent(data(from: station, to: ap), attempts: attempts)
        _ = air.submit(t, from: 2, now: 2e6)
        let result = air.advance(to: 3e6).first { $0.kind == .result }!
        let report = attributes(result.message)[7]!
        #expect(isAcknowledged(result) && report[0] == 7 && report[1] == 2 && report[2] == 0 && report[3] >= 1)
        #expect(air.statistics[.init(.init(from: nics[1], to: nics[0]), frequency: 5180)]?.rate == "802.11a/g 6 Mbit/s")
    }

    /// Data before the AP was heard goes at the slowest rate, whatever number the guest gave.
    @Test func survivesARestartInTheMiddle() {
        var air = Air(seed: 1)
        #expect(joins(1, nics[0], &air) && joins(2, nics[1], &air))
        _ = air.submit(sent(data(from: ap, to: station)), from: 1, now: 0)
        _ = air.advance(to: 1e6)
        #expect(send(1, in: &air).out.contains { $0.kind == .result && isAcknowledged($0) })
        #expect(air.statistics[.init(.init(from: nics[1], to: nics[0]), frequency: 5180)]?.mbps == 6)
        _ = air.submit(sent(beacon(Elements.ht40 + Elements.htOperation40)), from: 1, now: 3e6)
        _ = air.advance(to: 4e6)
        _ = send(1, in: &air, now: 5e6)
        #expect(air.statistics[.init(.init(from: nics[1], to: nics[0]), frequency: 5180)]?.rate == "802.11n 40 MHz MCS7 x2")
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
        #expect(air.statistics[.init(.init(from: nics[0], to: nics[1]), frequency: 5180)].map { $0.frames == 3 && $0.failed == 0 && $0.bytes == 4500 } == true)
        #expect(radios(send(1, from: 1, beacon([]), in: &air, now: 6e6).out) == [Air.firstRadio.bytes, second.bytes])
    }

    @Test func aNICConnectsOnce() {
        var air = network()
        #expect(!joins(4, nics[1], &air))
        for i in 0..<10 { _ = air.submit(sent(data(from: station, to: ap), cookie: UInt64(i)), from: 2, now: 2e6) }
        air.disconnect(2, at: 0)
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

    /// A guest gets frames on a few frequencies at a time, and those it is done with are free again.
    @Test func aGuestCantFillTheBands() {
        var air = network(), now = 2e6
        func refused(_ air: inout Air) -> Int {
            (0..<900).reduce(0) { n, i in n + air.submit(sent(data(from: station, to: ap), cookie: UInt64(i), frequency: UInt32(5000 + i)), from: 2, now: now).count }
        }
        #expect(refused(&air) == 900 - Air.frequencyLimit)
        // Another guest has its own.
        #expect(air.submit(sent(data(from: other, to: ap)), from: 3, now: now).isEmpty)
        while let due = air.nextDue { now = due; _ = air.advance(to: due) }
        now += 1
        #expect(refused(&air) == 900 - Air.frequencyLimit)
    }

    /// The longest frame at the lowest rate, to nobody: the next guest's turn comes soon.
    @Test func aFrameHoldsItsFrequencyOnlySoLong() throws {
        var air = network()
        let long = sent(data(from: station, to: MACBytes([2, 9, 9, 9, 9, 9])!, bytes: HwsimMessage.longestFrame),
                        attempts: .init(repeating: .init(index: 0, count: 255), count: 4), frequency: 2412)
        _ = air.submit(long, from: 2, now: 2e6)
        let due = try #require(air.nextDue)
        #expect((Air.frameLifetime..<(Air.frameLifetime + 1e5)).contains(due - 2e6))
    }

    @Test func anAddressStaysWithItsNIC() {
        var air = network()
        func hears(_ port: Int, _ now: Double) -> Bool {
            var copy = air
            return send(1, from: 2, in: &copy, now: now).out.contains { $0.kind == .frame && $0.port == port }
        }
        pass(beacon(ax), from: 1, &air, at: 2e6)
        // Refused, or on the air: neither takes the access point's address.
        for frequency in [UInt32(0), 5180] { pass(beacon(ax), from: 3, &air, at: 3e6, frequency: frequency) }
        #expect(hears(1, 4e6) && !hears(3, 4e6))
        // The NIC that had it is silent.
        pass(beacon(ax), from: 3, &air, at: 2e6 + Air.addressHold)
        #expect(hears(3, 14e6) && !hears(1, 14e6))
    }

    /// An association that arrives after its station's address has been forgotten.
    @Test func noConnectionForAForgottenAddress() {
        var air = joining()
        _ = air.submit(sent(response(status: 0)), from: 1, now: 3e6)
        air.disconnect(2, at: 3e6)
        #expect(joins(2, nics[1], &air))
        _ = air.advance(to: 4e6)
        pass(association(Elements.ht40), from: 2, &air, at: 5e6)
        #expect(air.stations(at: 6e6).isEmpty)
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
        air.disconnect(gone, at: 0)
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
        #expect(air.statistics[.init(.init(from: nics[0], to: nics[1]), frequency: 5180)]?.rate == "802.11n 40 MHz MCS7 x2")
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

    // MARK: - Who is connected

    /// Ends a frame's time on the air, and returns when.
    private func pass(_ f: [UInt8], from port: Int, _ air: inout Air, at now: Double, frequency: UInt32 = 5180) {
        _ = air.submit(sent(f, frequency: frequency), from: port, now: now)
        _ = air.advance(to: now + 1e5)
    }
    private func management(_ kind: UInt8, from: MACBytes, to: MACBytes, body: [UInt8] = [], protected: Bool = false) -> [UInt8] {
        frame([kind, protected ? 0x40 : 0], to: to, from: from, body: body)
    }
    private func response(status: UInt8) -> [UInt8] { management(0x10, from: ap, to: station, body: [0x11, 0, status, 0, 1, 0xc0]) }
    private func protected(from: MACBytes = station) -> [UInt8] {
        var f = data(from: from, to: from == ap ? station : ap)
        f[1] |= 0x40
        return f
    }
    private func protectedBeacon(_ elements: [UInt8]) -> [UInt8] {
        var f = beacon(elements)
        f[34] = 0x10
        return f
    }
    private var ax: [UInt8] { Elements.ht40 + Elements.htOperation40 + Elements.vht + Elements.vhtOperation80 + Elements.he }

    /// An AP that encrypts and a station that has just authenticated, at 2 s.
    private func joining() -> Air {
        var air = Air(seed: 1)
        #expect(joins(1, nics[0], &air) && joins(2, nics[1], &air))
        pass(protectedBeacon(ax), from: 1, &air, at: 1e6)
        pass(management(0xb0, from: station, to: ap), from: 2, &air, at: 2e6)
        return air
    }
    private func connected() -> Air {
        var air = joining()
        pass(association(Elements.ht40), from: 2, &air, at: 2.1e6)
        pass(response(status: 0), from: 1, &air, at: 2.2e6)
        pass(protected(), from: 2, &air, at: 2.3e6)
        return air
    }

    @Test func followsAConnection() throws {
        var air = joining()
        func state(_ now: Double) -> Air.Station? { air.stations(at: now).first }
        #expect(state(3e6)?.state == .joining)
        pass(association(Elements.ht40), from: 2, &air, at: 3e6)
        // "Come back later", as with protected management frames.
        pass(response(status: 30), from: 1, &air, at: 3.2e6)
        pass(protected(), from: 2, &air, at: 3.4e6)
        #expect(state(4e6)?.state == .joining)
        pass(response(status: 0), from: 1, &air, at: 4e6)
        // The keys are exchanged without encryption, and fail here if the password is wrong.
        pass(data(from: station, to: ap), from: 2, &air, at: 4.2e6)
        #expect(state(5e6)?.state == .joining)
        pass(protected(), from: 2, &air, at: 5e6)
        #expect(state(6e6) == Air.Station(nic: nics[1], address: station.description, state: .connected, accessPoint: ap.description, frequency: 5180,
                                          profile: PHYProfile(station: WiFiElements(Elements.ht40), ap: WiFiElements(ax), band: .ghz5)))
        #expect(state(6e6)?.profile?.standard == "802.11n" && state(6e6)?.profile?.width == 40)
        #expect(state(1e9)?.state == .connected)
        let all = air.accessPoints(at: 3e6)
        #expect(all.map(\.nic) == [nics[0]] && all.first?.profile.standard == "802.11ax" && all.first?.profile.width == 80)
        // It hasn't been heard for long.
        #expect(air.accessPoints(at: 9e6).isEmpty)
    }

    /// Either side may end it, one by one or all at once, encrypted or not. Data still on its way doesn't bring it back.
    @Test func noticesTheEnd() {
        for (port, f) in [(2, management(0xc0, from: station, to: ap, protected: true)), (1, management(0xa0, from: ap, to: station)),
                          (1, management(0xc0, from: ap, to: everyone))] {
            var air = connected()
            pass(f, from: port, &air, at: 5e6)
            pass(protected(), from: 2, &air, at: 6e6)
            pass(protected(from: ap), from: 1, &air, at: 7e6)
            #expect(air.stations(at: 8e6).map(\.state) == [.disconnected])
        }
        var air = connected()
        // Of another network, or with a refusal, nothing ends.
        pass(frame([0xc0, 0], to: everyone, from: other, bssid: other, body: []), from: 1, &air, at: 5e6)
        #expect(air.stations(at: 6e6).map(\.state) == [.connected])
        // The access point's VM stops.
        air.disconnect(1, at: 6.5e6)
        #expect(air.stations(at: 7e6).isEmpty)
    }

    /// A station that loses its access point says so only by trying again.
    @Test func givesUpOnAStationThatGetsNoAnswer() throws {
        var air = connected()
        try air.change([.init(.init(from: nics[1], to: nics[0]), dB: 200)], at: 0)
        pass(management(0xb0, from: station, to: ap), from: 2, &air, at: 5e6)
        #expect(air.stations(at: 6e6).map(\.state) == [.joining])
        #expect(air.stations(at: 16e6).map(\.state) == [.disconnected])
        // An answer that never arrives lets nobody in.
        try air.change([.init(.init(from: nics[1], to: nics[0]), dB: 50), .init(.init(from: nics[0], to: nics[1]), dB: 200)], at: 0)
        pass(management(0xb0, from: station, to: ap), from: 2, &air, at: 20e6)
        pass(response(status: 0), from: 1, &air, at: 20.2e6)
        pass(protected(), from: 2, &air, at: 20.4e6)
        #expect(air.stations(at: 21e6).map(\.state) == [.joining])
    }

    /// Who was connected, every change with its time, and one end; nothing before or after.
    @Test func recordsWhatHappensInARun() throws {
        func lines(_ air: inout Air) -> [String] {
            air.takeRecord().map { line in
                if let end = line.end { return "\(end.time) \(end.wasStopped ? "stopped" : "completed")" }
                let c = line.connection!
                #expect(c.station == nics[1] && c.accessPoint == nics[0] && c.stationAddress == station.description && c.frequency == 5180)
                return "\((c.time * 10).rounded() / 10) \(c.isConnected ? "up" : "down") \(c.signal)"
            }
        }
        let steps = try scenario([(0, 60), (100, 60), (200, 80)], 0, 1)
        var air = connected()
        #expect(air.takeRecord().isEmpty)
        try air.run(steps, at: 5e6)
        #expect(lines(&air) == ["0.0 up -46.6"])
        // Seen when it tries anew, and up again only with encrypted data. All in one go, as when the helper is late.
        for (port, f, at) in [(2, management(0xb0, from: station, to: ap), 10e6), (2, association(Elements.ht40), 11e6), (1, response(status: 0), 12e6), (2, protected(), 20e6)] {
            _ = air.submit(sent(f, frequency: 5180), from: port, now: at)
        }
        _ = air.advance(to: 30e6)
        #expect(lines(&air) == ["5.0 down -46.6", "15.0 up -56.6", "20.0 completed"])
        pass(management(0xc0, from: station, to: ap), from: 2, &air, at: 31e6)
        #expect(lines(&air).isEmpty)

        // The access point's VM stops, then someone the scenario.
        air = connected()
        try air.run(steps, at: 5e6)
        air.disconnect(1, at: 7e6)
        air.stopScenario(at: 8e6)
        air.stopScenario(at: 9e6)
        _ = air.advance(to: 90e6)
        #expect(lines(&air) == ["0.0 up -46.6", "2.0 down -46.6", "3.0 stopped"])
    }

    @Test func measuresHandovers() throws {
        let other = MACBytes([2, 0, 0, 0, 0, 9])!
        func to(_ new: MACBytes, _ frame: [UInt8]) -> [UInt8] {
            // The same frame by way of another access point: every address that was the first one's.
            var f = frame
            for at in [4, 10, 16] where Array(f[at..<(at + 6)]) == ap.bytes { f.replaceSubrange(at..<(at + 6), with: new.bytes) }
            return f
        }
        var air = connected()
        #expect(joins(3, nics[2], &air))
        pass(to(other, protectedBeacon(ax)), from: 3, &air, at: 3e6)
        pass(protected(), from: 2, &air, at: 3.5e6)
        try air.run(scenario([(0, 60), (200, 60)], 0, 1), at: 5e6)
        // From before the start, so nothing for upwards data.
        pass(protected(from: ap), from: 1, &air, at: 6e6)
        pass(to(other, management(0xb0, from: station, to: ap)), from: 2, &air, at: 7e6)
        // The new one still has an old connection and sends too early; the station would drop these.
        pass(to(other, protected(from: ap)), from: 3, &air, at: 7.1e6)
        pass(to(other, response(status: 0)), from: 3, &air, at: 7.2e6)
        pass(to(other, data(from: ap, to: station)), from: 3, &air, at: 7.3e6)
        pass(to(other, protected()), from: 2, &air, at: 7.5e6)
        pass(to(other, protected(from: ap)), from: 3, &air, at: 8e6)
        pass(to(other, protected()), from: 2, &air, at: 8.5e6)
        // And back, by way of data in the other order.
        pass(management(0xb0, from: station, to: ap), from: 2, &air, at: 9e6)
        pass(response(status: 0), from: 1, &air, at: 9.1e6)
        pass(protected(from: ap), from: 1, &air, at: 9.2e6)
        pass(protected(), from: 2, &air, at: 9.9e6)
        let moves = air.takeRecord().compactMap(\.handover)
        #expect(moves.map(\.isUp) == [false, false, true])
        #expect(zip(moves.compactMap(\.gap), [2, 1.2, 1.4]).allSatisfy { abs($0 - $1) < 0.01 }, "\(moves)")
        #expect(moves.map(\.from.address) == [ap, other, other].map(\.description) && moves.map(\.to.address) == [other, ap, ap].map(\.description))
        // Only upwards by way of the other one: downwards there is nothing to tell the way back from.
        pass(to(other, management(0xb0, from: station, to: ap)), from: 2, &air, at: 10e6)
        pass(to(other, response(status: 0)), from: 3, &air, at: 10.1e6)
        pass(to(other, protected()), from: 2, &air, at: 10.2e6)
        pass(management(0xb0, from: station, to: ap), from: 2, &air, at: 11e6)
        pass(response(status: 0), from: 1, &air, at: 11.1e6)
        pass(protected(), from: 2, &air, at: 11.2e6)
        pass(protected(from: ap), from: 1, &air, at: 11.3e6)
        #expect(air.takeRecord().compactMap(\.handover).map(\.isUp) == [true, true])
        #expect(moves.map(\.to.nic) == [nics[2], nics[0], nics[0]] && moves.allSatisfy { $0.station == nics[1] })
    }

    /// The helper has started again: the connection shows from its data, but not what the station can do.
    @Test func recognizesAConnectionFromBefore() {
        var air = Air(seed: 1)
        #expect(joins(1, nics[0], &air) && joins(2, nics[1], &air))
        pass(protectedBeacon(ax), from: 1, &air, at: 1e6)
        // It may be in the middle of exchanging the keys.
        pass(data(from: station, to: ap), from: 2, &air, at: 1.5e6)
        #expect(air.stations(at: 2e6).isEmpty)
        pass(protected(), from: 2, &air, at: 2e6)
        #expect(air.stations(at: 3e6).map(\.state) == [.connected] && air.stations(at: 3e6).first?.profile == nil)
    }

    /// Without a password there is no encryption to wait for, also when the station was quicker than the first beacon.
    @Test func connectsToAnOpenNetwork() {
        var air = Air(seed: 1)
        #expect(joins(1, nics[0], &air) && joins(2, nics[1], &air))
        pass(management(0xb0, from: station, to: ap), from: 2, &air, at: 1e6)
        pass(management(0xd0, from: ap, to: station), from: 1, &air, at: 1.2e6)
        pass(response(status: 0), from: 1, &air, at: 1.4e6)
        pass(beacon(ax), from: 1, &air, at: 1.6e6)
        #expect(air.stations(at: 2e6).map(\.state) == [.joining])
        pass(data(from: station, to: ap), from: 2, &air, at: 2e6)
        #expect(air.stations(at: 2e7).map(\.state) == [.connected])
    }

    @Test func namesTheOlderStandards() {
        let b: [UInt8] = [1, 4, 0x82, 0x84, 0x8b, 0x96], g = b + [50, 4, 0x0c, 0x12, 0x18, 0x60], a: [UInt8] = [1, 3, 0x8c, 0x12, 0x98]
        func name(_ station: [UInt8], _ ap: [UInt8], _ band: WiFiBand) -> String { PHYProfile(station: WiFiElements(station), ap: WiFiElements(ap), band: band).standard }
        #expect(name(b, g, .ghz2) == "802.11b" && name(g, b, .ghz2) == "802.11b" && name(g, g, .ghz2) == "802.11g" && name(a, a + ax, .ghz5) == "802.11a")
        // 123 and 127 stand for a feature, not for a rate.
        #expect(name(b + [50, 2, 0xff, 0xfb], g, .ghz2) == "802.11b")
    }

    /// Frames that manage the connection go at the lowest rate, which says nothing about the link.
    @Test func showsTheRateOfData() {
        var air = connected()
        let link = Air.Link(.init(from: nics[1], to: nics[0]), frequency: 5180)
        #expect(air.statistics[link]?.rate == "802.11n 40 MHz MCS7 x2")
        pass(management(0xd0, from: station, to: ap), from: 2, &air, at: 5e6)
        #expect(air.statistics[link]?.rate == "802.11n 40 MHz MCS7 x2")
        // Another frequency has numbers of its own.
        pass(management(0xd0, from: ap, to: station), from: 1, &air, at: 6e6, frequency: 2412)
        #expect(air.statistics[.init(link.direction.reversed, frequency: 2412)]?.frames == 1)
    }
}
