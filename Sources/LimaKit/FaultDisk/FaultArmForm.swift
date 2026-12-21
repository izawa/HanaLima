/// Draft for one fault. Only fields used by the selected kind and trigger go on the wire.
public struct FaultArmForm: Equatable, Sendable {
    public enum Trigger: Hashable, Sendable {
        case immediate, afterWrites, afterFlushes
    }

    public var kind: DiskFaultSpec.Kind = .ioError
    public var trigger: Trigger = .immediate
    public var count = 1
    public var seconds = 30
    public var delayMilliseconds = DiskFaultSpec.defaultDelayMilliseconds

    /// Digits only, or digits with a comma every three ("10,000"); anything else is nil.
    public static func milliseconds(_ text: String) -> Int? {
        guard text.wholeMatch(of: /[0-9]+|[0-9]{1,3}(,[0-9]{3})+/) != nil else { return nil }
        return Int(text.replacing(",", with: ""))
    }

    public init() {}

    public static func kinds(flushNegotiated: Bool) -> [DiskFaultSpec.Kind] {
        flushNegotiated ? [.ioError, .hold, .delay, .powerCut] : [.ioError, .hold, .delay]
    }

    public static func triggers(flushNegotiated: Bool) -> [Trigger] {
        flushNegotiated ? [.immediate, .afterWrites, .afterFlushes] : [.immediate, .afterWrites]
    }

    /// A kept form with a choice the guest no longer offers goes back to the default for that choice.
    public func fitted(flushNegotiated: Bool) -> FaultArmForm {
        var form = self
        if !Self.kinds(flushNegotiated: flushNegotiated).contains(kind) { form.kind = FaultArmForm().kind }
        if !Self.triggers(flushNegotiated: flushNegotiated).contains(trigger) { form.trigger = FaultArmForm().trigger }
        return form
    }

    /// Recheck the choices in case the guest reset the device while the form was open.
    public func spec(flushNegotiated: Bool) -> DiskFaultSpec? {
        guard Self.kinds(flushNegotiated: flushNegotiated).contains(kind),
              Self.triggers(flushNegotiated: flushNegotiated).contains(trigger) else { return nil }
        let condition: DiskFaultSpec.Trigger = switch trigger {
        case .immediate: .immediate
        case .afterWrites: .afterWrites(count)
        case .afterFlushes: .afterFlushes(count)
        }
        return try? DiskFaultSpec(kind: kind, trigger: condition, seconds: kind == .powerCut ? nil : seconds,
                                  delayMilliseconds: kind == .delay ? delayMilliseconds : nil).validated()
    }
}
