import Foundation
import Testing
@testable import NetworkKit

/// The guest-only switch's decisions (docs/17, docs/18): learning, destinations, faults.
@Suite struct SwitchTableTests {
    /// Random values handed out in order, so each loss decision is known.
    private final class Draws: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Double]
        private(set) var used = 0
        init(_ values: [Double]) { self.values = values }
        func next() -> Double { lock.withLock { used += 1; return values.removeFirst() } }
    }

    private let a: UInt64 = 0x5255_5500_0001
    private let b: UInt64 = 0x5255_5500_0002
    private let broadcast: UInt64 = 0xffff_ffff_ffff
    private let now = ContinuousClock.now

    @Test func knownUnicastGoesToItsOwnerOnly() {
        var table = SwitchTable()
        table.learn(a, on: 1)
        table.learn(b, on: 2)
        let route = table.deliveries(to: b, from: 1, ports: [1, 2, 3], now: now)
        #expect(route.deliveries == [.init(port: 2, verdict: .pass(delay: .zero))] && !route.flooded)
        #expect(table.deliveries(to: a, from: 1, ports: [1, 2, 3], now: now).deliveries.isEmpty, "not back to the sender")
        #expect(table.deliveries(to: b, from: 1, ports: [1, 3], now: now).deliveries.isEmpty, "the owner disconnected")
    }

    @Test func aPortsOwnMACStaysItsOwn() {
        var table = SwitchTable()
        table.learn(a, on: 1)
        table.learn(b, on: 2)
        table.learn(a, on: 2)  // sent by another VM: switched there, but not that one's
        #expect(table.isForeign(a, on: 2) && !table.isForeign(a, on: 1) && !table.isForeign(b, on: 2))
        // A client behind one VM moves to another, as a Wi-Fi station does, even one heard first.
        let station: UInt64 = 0x0200_0000_0009
        table.learn(station, on: 3)
        table.learn(station, on: 2)
        #expect(!table.isForeign(station, on: 2))
        table.forget(1)
        #expect(!table.isForeign(a, on: 2))
    }

    /// docs/18 §8: a frame to every other port is decided for each destination on its own.
    @Test func floodedFramesGetAVerdictPerDestination() throws {
        let draws = Draws([0.1, 0.9, 0.2, 0.9])
        var table = SwitchTable(faults: FaultTable(random: { draws.next() }))
        _ = try table.faults.start(.init(target: NetworkFault.Spec.everyone, lossPercent: 50, seconds: 60), now: now)
        let route = table.deliveries(to: broadcast, from: 4, ports: [3, 1, 4, 2], now: now)
        #expect(route.flooded)
        #expect(route.deliveries == [.init(port: 1, verdict: .lost), .init(port: 2, verdict: .pass(delay: .zero)), .init(port: 3, verdict: .lost)],
                "in port order, one draw each")
        #expect(draws.used == 3)
        // An unknown unicast address floods the same way.
        let unknown = table.deliveries(to: 0x5255_5500_00ff, from: 4, ports: [1], now: now)
        #expect(unknown.flooded && unknown.deliveries.map(\.port) == [1])
    }

    private func mac(_ i: Int) -> UInt64 { 0x5255_5500_1000 + UInt64(i) }
    private func text(_ i: Int) -> String { String(format: "52:55:55:00:%02x:%02x", (0x1000 + i) >> 8, (0x1000 + i) & 0xff) }

    /// A full port drops the source heard from least recently, never its first MAC.
    @Test func aFullPortDropsItsStalestSourceButKeepsItsFirst() {
        var table = SwitchTable()
        for i in 0..<SwitchTable.learnLimit { table.learn(mac(i), on: 1) }
        table.learn(mac(1), on: 1)  // heard again: now the newest
        table.learn(mac(SwitchTable.learnLimit), on: 1)
        let macs = table.macs(of: 1)
        #expect(macs.count == SwitchTable.learnLimit)
        #expect(macs.contains(text(0)) && macs.contains(text(1)) && macs.contains(text(SwitchTable.learnLimit)))
        #expect(!macs.contains(text(2)), "the least recently heard goes")
        #expect(table.deliveries(to: mac(2), from: 2, ports: [1, 2, 3], now: now).flooded, "unknown again: flooded")
        #expect(table.deliveries(to: mac(1), from: 2, ports: [1, 2, 3], now: now).deliveries.map(\.port) == [1])
        // A guest spraying sources can't push out its own NIC's MAC.
        for i in 100..<300 { table.learn(mac(i), on: 1) }
        #expect(table.macs(of: 1).contains(text(0)) && table.macs(of: 1).count == SwitchTable.learnLimit)
        table.learn(0x0100_0000_0001, on: 2)  // a multicast source is never learned
        #expect(table.macs(of: 2).isEmpty)
        #expect(table.forget(1).count == SwitchTable.learnLimit && table.macs(of: 1).isEmpty)
    }

    /// A MAC that moves leaves its old port's room free, also when the new port is full.
    @Test func aMovedMACFreesItsOldPlace() {
        var table = SwitchTable()
        for i in 0..<SwitchTable.learnLimit { table.learn(mac(i), on: 1) }
        for i in 100..<(100 + SwitchTable.learnLimit) { table.learn(mac(i), on: 2) }
        table.learn(mac(5), on: 2)  // onto a full port: it drops its stalest (101; 100 is its first)
        #expect(table.deliveries(to: mac(5), from: 3, ports: [1, 2, 3], now: now).deliveries.map(\.port) == [2])
        #expect(!table.macs(of: 2).contains(text(101)) && table.macs(of: 2).contains(text(100)))
        #expect(table.macs(of: 1).count == SwitchTable.learnLimit - 1)
        table.learn(mac(50), on: 1)  // port 1 has room again: nothing of its own goes
        #expect(table.macs(of: 1).count == SwitchTable.learnLimit && table.macs(of: 1).contains(text(6)))
        // Moving many times doesn't use up a port that keeps nothing.
        for _ in 0..<100 { table.learn(mac(7), on: 3); table.learn(mac(7), on: 1) }
        #expect(table.macs(of: 3).isEmpty)
        table.learn(mac(8), on: 3)
        #expect(table.macs(of: 3) == [text(8)])
        // Forgetting the old port keeps what moved away from it.
        table.forget(1)
        #expect(table.macs(of: 2).contains(text(5)))
    }

    /// The first MAC that moves away isn't replaced: the next one can still be dropped.
    @Test func aFirstMACThatLeavesIsNotReplaced() {
        var table = SwitchTable()
        table.learn(mac(0), on: 1)
        table.learn(mac(0), on: 2)
        for i in 1...SwitchTable.learnLimit { table.learn(mac(i), on: 1) }
        table.learn(mac(99), on: 1)
        #expect(!table.macs(of: 1).contains(text(1)) && table.macs(of: 1).count == SwitchTable.learnLimit)
    }

    @Test func aFaultByMACFollowsThePortThatLearnedIt() throws {
        var table = SwitchTable()
        _ = try table.faults.start(.init(target: "52:55:55:00:00:02", block: true, seconds: 60), now: now)
        #expect(!table.isBlocked(2, now: now), "nothing learned yet")
        table.learn(b, on: 2)
        #expect(table.isBlocked(2, now: now) && !table.isBlocked(1, now: now))
        #expect(table.blocked(among: [1, 2, 3], now: now) == [2])
        #expect(table.verdict(for: 2, now: now) == .blocked)
        // The VM reconnects: a new port learns the MAC and the fault follows.
        table.forget(2)
        table.learn(b, on: 5)
        #expect(table.blocked(among: [1, 5], now: now) == [5])
        #expect(!table.isBlocked(5, now: now + .seconds(61)), "expired")
    }

    /// A guest can't shed a fault on its own MAC by sending from many others.
    @Test func aFaultOnTheFirstMACOutlastsASpray() throws {
        var table = SwitchTable()
        _ = try table.faults.start(.init(target: "52:55:55:00:00:02", block: true, seconds: 60), now: now)
        table.learn(b, on: 2)
        for i in 0..<200 { table.learn(mac(i), on: 2) }
        #expect(table.isBlocked(2, now: now))
    }

    /// A VM that bridges may send a client's frame before its own: its MAC isn't the port's
    /// first, and still the fault on it outlasts the clients that come after.
    @Test func aFaultOnALaterMACOutlastsASpray() throws {
        var table = SwitchTable()
        _ = try table.faults.start(.init(target: "52:55:55:00:00:02", block: true, seconds: 60), now: now)
        table.learn(mac(0), on: 2)  // a client behind the VM
        table.learn(b, on: 2)
        for i in 1..<200 { table.learn(mac(i), on: 2) }
        #expect(table.isBlocked(2, now: now))
        #expect(table.macs(of: 2).count == SwitchTable.learnLimit)
    }

    /// Faults can hold a port over the limit; once they end, the next source brings it back.
    @Test func aPortOverTheLimitShrinksWhenItsFaultsEnd() throws {
        var table = SwitchTable()
        table.learn(mac(0), on: 2)
        for i in 1..<SwitchTable.learnLimit {
            _ = try table.faults.start(.init(target: text(i), block: true, seconds: 60), now: now)
            table.learn(mac(i), on: 2)
        }
        // Every source but the first is named by a fault: nothing to drop, so the port grows.
        table.learn(mac(100), on: 2)
        table.learn(mac(101), on: 2)
        #expect(table.macs(of: 2).count == SwitchTable.learnLimit + 1)
        #expect(!table.macs(of: 2).contains(text(100)), "an unnamed source still goes first")
        _ = try table.faults.stop(id: nil)
        table.learn(mac(200), on: 2)
        #expect(table.macs(of: 2).count == SwitchTable.learnLimit)
    }

    @Test func theMirrorGetsCopiesOnly() throws {
        var table = SwitchTable()
        table.learn(a, on: 1)
        table.learn(b, on: 3)
        table.mirror = 3
        // Not a destination, even for its own MAC or a broadcast.
        #expect(table.deliveries(to: b, from: 1, ports: [1, 2, 3], now: now).deliveries.isEmpty)
        #expect(table.deliveries(to: broadcast, from: 1, ports: [1, 2, 3], now: now).deliveries.map(\.port) == [2])
        // One copy of everything but its own frames, untouched by delay and loss.
        _ = try table.faults.start(.init(target: NetworkFault.Spec.everyone, delayMs: 100, seconds: 60), now: now)
        #expect(table.mirrorDelivery(from: 1, now: now) == .init(port: 3, verdict: .pass(delay: .zero)))
        #expect(table.mirrorDelivery(from: nil, now: now)?.port == 3, "netd's replies too")
        #expect(table.mirrorDelivery(from: 3, now: now) == nil)
        // A block on the mirror port stops the copies.
        _ = try table.faults.stop(id: nil)
        _ = try table.faults.start(.init(target: "52:55:55:00:00:02", block: true, seconds: 60), now: now)
        #expect(table.mirrorDelivery(from: 1, now: now)?.verdict == .blocked)
        table.mirror = nil
        #expect(table.mirrorDelivery(from: 1, now: now) == nil)
    }

    @Test func macsReadAsText() {
        #expect(SwitchTable.value("52:55:55:0a:00:01") == 0x5255_550a_0001)
        #expect(SwitchTable.value("bad") == nil)
        #expect(SwitchTable.text(0x5255_550a_0001) == "52:55:55:0a:00:01")
        let frame: [UInt8] = [0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x52, 0x55, 0x55, 0, 0, 1]
        frame.withUnsafeBytes { #expect(SwitchTable.mac($0, at: 6) == a) }
    }
}
