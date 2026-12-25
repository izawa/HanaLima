import Foundation

/// A request about one line, as virtio-gpio has them.
public struct GPIORequest: Codable, Equatable, Sendable {
    /// 2 and 3 get and set the direction, 4 and 5 the value, 6 sets the interrupt type.
    public let type: UInt16
    public let line: Int
    public let value: UInt32

    public init(type: UInt16, line: Int, value: UInt32) {
        self.type = type
        self.line = line
        self.value = value
    }

    /// One that virtio knows. Others are refused, and aren't part of a recording.
    var isValid: Bool {
        guard let value = UInt8(exactly: value) else { return false }
        return switch type {
        case 2, 4: true
        case 3: GPIODirection(rawValue: value) != nil
        case 5: value <= 1
        case 6: GPIOTrigger(rawValue: value) != nil
        default: false
        }
    }
    /// Reads the value of the line.
    var isRead: Bool { type == 4 }
    /// Lets go of the line, or sets the interrupt type. Linux ignores a refusal of these: it takes
    /// the line for free, or queues its element again and again.
    var mustSucceed: Bool { type == 6 || (type == 3 && value == 0) }
}

/// What to do with a request.
public enum GPIOVerdict: Equatable, Sendable {
    case simulate
    /// Read this, whatever the line has.
    case answer(UInt8)
    /// Unless Linux would ignore that.
    case refuse
}

/// The lines of a virtio-gpio device and their interrupts. `Element` is a virtio element: one that
/// waits for an interrupt is kept until it comes back in a reply (or `reset`).
public struct VirtioGPIO<Element> {
    public static var requestSize: Int { 8 }
    public static var eventSize: Int { 2 }

    private struct Line {
        var direction = GPIODirection.none
        /// What the line drives as an output. Linux sets it before the direction.
        var output = false
        var trigger = GPIOTrigger.off
        /// An edge that came while no element was there to report it.
        var latched = false
        var element: Element?
    }

    private var lines: [Line]
    /// What comes from outside, the same at both ends of a wire. It stays when the guest restarts.
    private var outside: [Bool]
    /// For each line, the one at the other end of its wire.
    private let peers: [Int?]
    /// What each line is on a USB board.
    private let pins: [BoardDefinition.Pin?]
    /// Each name with a zero byte after it.
    private let names: Data
    private let record: (BoardEvent.Kind) -> Void
    private var fault: (line: Int, kind: BoardFault.GPIOKind)?
    /// A change that hasn't settled yet, on the line with the fault.
    private var bounce: (shown: Bool, left: Int)?
    /// Another number for each stretch of `bounce`: `flip` is due once an interval after it changes.
    public private(set) var bounceStep = 0

    /// From a validated definition (`BoardDefinition.load`).
    public init(_ definition: BoardDefinition.GPIO, record: @escaping (BoardEvent.Kind) -> Void = { _ in }) {
        self.record = record
        lines = definition.lines.map { _ in Line() }
        outside = definition.lines.map { _ in false }
        peers = definition.peers
        pins = definition.lines.map { definition.pins?[$0] }
        names = definition.lines.reduce(into: Data()) { $0 += Data($1.utf8) + [0] }
    }

    /// The number of lines and the size of their names, for the driver to read.
    public var configuration: Data {
        var data = Data([UInt8(lines.count), 0, 0, 0])
        withUnsafeBytes(of: UInt32(names.count).littleEndian) { data.append(contentsOf: $0) }
        return data
    }

    public var heldCount: Int { lines.count { $0.element != nil } }

    /// As after a reset: no program in the guest has a line.
    public var isFree: Bool {
        lines.allSatisfy { $0.direction == .none && !$0.output && $0.trigger == .off && !$0.latched && $0.element == nil }
    }

    public var outsideValues: [Bool] { outside }

    /// The guest reset the device: every line is as it was at the start. A fault stays.
    public mutating func reset() {
        lines = lines.map { _ in Line() }
        bounce = nil
    }

    // MARK: - Requests (the first queue)

    /// Nil when it is of the wrong size or without the right room for its answer. Little-endian:
    /// the type in 2 bytes, the line in 2, a value in 4.
    private func parse(_ bytes: Data?, writableBytes: Int) -> GPIORequest? {
        guard let bytes = bytes.map(Array.init), bytes.count == Self.requestSize,
              writableBytes == (bytes[0] == 1 && bytes[1] == 0 ? 1 + names.count : 2) else { return nil }
        return GPIORequest(type: UInt16(bytes[0]) | UInt16(bytes[1]) << 8, line: Int(bytes[2]) | Int(bytes[3]) << 8,
                           value: bytes[4...].reversed().reduce(0) { $0 << 8 | UInt32($1) })
    }

    /// Only a valid one that is about a line.
    public func lineRequest(_ bytes: Data?, writableBytes: Int) -> GPIORequest? {
        parse(bytes, writableBytes: writableBytes).flatMap { $0.isValid && lines.indices.contains($0.line) ? $0 : nil }
    }

    /// What the request changes about the pin of a USB board that its line is, if anything. The
    /// guest gets its answer when that is done: `request` with `.refuse` if it couldn't be.
    public func pinChange(for request: GPIORequest) -> (pin: BoardDefinition.Pin, change: USBBoard.PinChange)? {
        guard let pin = pins[request.line], pin.canBeOutput else { return nil }
        let isOutput = lines[request.line].direction == .output
        return switch request.type {
        // Linux sets the value first. The pin gets it together with the direction.
        case 3 where request.value == GPIODirection.output.rawValue: (pin, .begin(high: lines[request.line].output))
        case 3 where isOutput: (pin, .release)
        case 5 where isOutput: (pin, .set(high: request.value == 1))
        default: nil
        }
    }

    /// The answer to a request comes last, after the interrupts it caused. `bytes` is nil for a
    /// request of the wrong size. One that can't be parsed changes nothing.
    public mutating func request(_ bytes: Data?, writableBytes: Int, element: Element, verdict: GPIOVerdict = .simulate) -> [VirtioReply<Element>] {
        guard let request = parse(bytes, writableBytes: writableBytes) else {
            return [VirtioReply(element: element, data: writableBytes > 0 ? Data([1]) : nil)]
        }
        let index = request.line, value = UInt8(exactly: request.value) ?? .max
        var answer: Data?
        var interrupts: [VirtioReply<Element>] = []
        if request.type == 1 {
            answer = names
        } else if lines.indices.contains(index), verdict != .refuse || request.mustSucceed {
            switch request.type {
            case 2: answer = Data([lines[index].direction.rawValue])
            // Like a real one, a line that a part drives must not become an output.
            case 3: if let direction = GPIODirection(rawValue: value), direction != .output || pins[index]?.canBeOutput != false {
                interrupts = set(direction, of: index)
                answer = Data([0])
            }
            case 4: answer = Data([self.value(of: index) ? 1 : 0])
            case 5 where value <= 1:
                interrupts = guestChange(index) { $0.output = value == 1 }
                answer = Data([0])
            case 6: if let trigger = GPIOTrigger(rawValue: value) {
                interrupts = setTrigger(trigger, of: index)
                answer = Data([0])
            }
            default: break
            }
            if case .answer(let recorded) = verdict { answer = Data([recorded]) }
        }
        return interrupts + [VirtioReply(element: element, data: answer.map { [0] + $0 } ?? Data([1, 0]))]
    }

    private mutating func set(_ direction: GPIODirection, of index: Int) -> [VirtioReply<Element>] {
        guard direction == .none else { return guestChange(index) { $0.direction = direction } }
        // The line is free: nothing about it is kept.
        return setTrigger(.off, of: index) + guestChange(index) { $0 = Line() }
    }

    /// Accepts any change. Linux ignores a refusal and queues its element anyway, and then again
    /// each time it comes back as invalid.
    private mutating func setTrigger(_ trigger: GPIOTrigger, of index: Int) -> [VirtioReply<Element>] {
        let previous = lines[index].trigger
        if trigger != previous {
            lines[index].latched = false
            lines[index].trigger = trigger
            record(.trigger(line: index, from: previous, to: trigger))
        }
        return deliver(index)
    }

    // MARK: - Interrupts (the second queue)

    /// The guest is ready for the next interrupt of a line.
    public mutating func waitForInterrupt(_ bytes: Data?, writableBytes: Int, element: Element) -> [VirtioReply<Element>] {
        guard writableBytes == 1, let bytes = bytes.map(Array.init), bytes.count == Self.eventSize,
              case let index = Int(bytes[0]) | Int(bytes[1]) << 8, lines.indices.contains(index), lines[index].element == nil else {
            return [VirtioReply(element: element, data: writableBytes > 0 ? Data([0]) : nil)]
        }
        lines[index].element = element
        return deliver(index)
    }

    /// Gives the waiting element back if there is something to report, or if the interrupt is off.
    private mutating func deliver(_ index: Int) -> [VirtioReply<Element>] {
        let line = lines[index]
        guard let element = line.element else { return [] }
        // A level counts only for as long as it lasts; it is not latched.
        let active = line.latched || line.trigger == (value(of: index) ? .high : .low)
        guard active || line.trigger == .off else { return [] }
        lines[index].element = nil
        lines[index].latched = false
        if active { record(.interrupt(line: index)) }
        return [VirtioReply(element: element, data: Data([active ? 1 : 0]))]
    }

    // MARK: - Values

    /// Without the fault: an input has the output at the other end of its wire, or else what comes
    /// from outside.
    private func source(of index: Int) -> Bool {
        switch lines[index].direction {
        case .none: false
        case .output: lines[index].output
        case .input: peers[index].flatMap { lines[$0].direction == .output ? lines[$0].output : nil } ?? outside[index]
        }
    }

    /// What the guest reads.
    private func value(of index: Int) -> Bool {
        let source = source(of: index)
        guard let fault, fault.line == index, lines[index].direction == .input else { return source }
        return switch fault.kind {
        case .stuck(let high): high
        case .invert: !source
        case .chatter: bounce?.shown ?? source
        }
    }

    private mutating func guestChange(_ index: Int, _ body: (inout Line) -> Void) -> [VirtioReply<Element>] {
        change([(index, .guest)] + (peers[index].map { [($0, .wire)] } ?? [])) { body(&$0.lines[index]) }
    }

    /// Makes a change and deals with what it does to the lines that can feel it, in this order.
    /// `cause` is why the line would read another value.
    private mutating func change(_ affected: [(line: Int, cause: BoardEvent.Cause)], _ body: (inout Self) -> Void) -> [VirtioReply<Element>] {
        let before = affected.map { (direction: lines[$0.line].direction, source: source(of: $0.line), value: value(of: $0.line)) }
        body(&self)
        return zip(affected, before).flatMap { change, before in
            let index = change.line, direction = lines[index].direction, source = source(of: index)
            if direction != before.direction { record(.direction(line: index, from: before.direction, to: direction)) }
            // A line that changes its own direction has no edge, but may now have the level it waits for.
            let staysInput = direction == .input && before.direction == .input
            if fault?.line == index {
                if source != before.source {
                    record(.source(line: index, high: source, cause: change.cause))
                    if staysInput, case .chatter(let times, _) = fault?.kind { setBounce((source, times * 2)) }
                }
                if direction != .input { setBounce(nil) }
            }
            let high = value(of: index)
            if high != before.value {
                record(.level(line: index, high: high, cause: high == source ? change.cause : .fault))
                if staysInput, lines[index].trigger.rawValue & (high ? GPIOTrigger.rising : .falling).rawValue != 0 { lines[index].latched = true }
            }
            return deliver(index)
        }
    }

    /// Changes what comes from outside, for both ends of a wire. An output decides the value itself;
    /// what a real one's pin is shows when the guest makes it an input again.
    public mutating func setOutside(_ high: Bool, of index: Int) throws -> [VirtioReply<Element>] {
        guard lines.indices.contains(index) else { throw BoardDefinition.Failure("there is no gpio line \(index)") }
        let ends = [index] + (peers[index].map { [$0] } ?? [])
        guard pins[index] != nil || ends.allSatisfy({ lines[$0].direction != .output }) else { throw BoardDefinition.Failure("an output drives gpio line \(index)") }
        return change(ends.map { ($0, .outside) }) { gpio in ends.forEach { gpio.outside[$0] = high } }
    }

    // MARK: - Faults

    /// Puts a fault in the place of the one before, or none. For the guest that is a change like any other.
    public mutating func setFault(_ new: (line: Int, kind: BoardFault.GPIOKind)?) -> [VirtioReply<Element>] {
        if let new { record(.source(line: new.line, high: source(of: new.line), cause: .fault)) }
        return change(Set([fault?.line, new?.line].compactMap(\.self)).sorted().map { ($0, .fault) }) {
            $0.fault = new
            $0.setBounce(nil)
        }
    }

    /// The interval to the next `flip`, in nanoseconds; nil when no change is settling.
    public var flipInterval: UInt64? {
        guard bounce != nil, case .chatter(_, let milliseconds) = fault?.kind else { return nil }
        return UInt64(milliseconds) * 1_000_000
    }

    /// The next stretch of a change that is settling.
    public mutating func flip() -> [VirtioReply<Element>] {
        guard let line = fault?.line, let now = bounce else { return [] }
        // After an even number of flips it has the value of its source.
        return change([(line, .fault)]) { $0.setBounce(now.left > 1 ? (!now.shown, now.left - 1) : nil) }
    }

    private mutating func setBounce(_ new: (shown: Bool, left: Int)?) {
        bounce = new
        bounceStep += 1
    }

    public func status(names: [String]) -> [BoardStatus.Line] {
        names.indices.map { index in
            BoardStatus.Line(name: names[index], direction: lines[index].direction, high: value(of: index), source: source(of: index), outside: outside[index],
                             peer: peers[index], pin: pins[index], trigger: lines[index].trigger)
        }
    }
}
