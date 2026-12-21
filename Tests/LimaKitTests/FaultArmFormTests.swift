import LimaKit
import Testing

struct FaultArmFormTests {
    @Test func defaultsAndDurations() {
        var form = FaultArmForm()
        #expect(form.spec(flushNegotiated: false) == DiskFaultSpec(kind: .ioError, seconds: 30))
        form.kind = .hold
        for seconds in [1, 300] {
            form.seconds = seconds
            #expect(form.spec(flushNegotiated: true) == DiskFaultSpec(kind: .hold, seconds: seconds))
        }
        for seconds in [0, 301] {
            form.seconds = seconds
            #expect(form.spec(flushNegotiated: true) == nil)
        }
        form.kind = .powerCut
        #expect(form.spec(flushNegotiated: true) == DiskFaultSpec(kind: .powerCut))
        #expect(form.spec(flushNegotiated: false) == nil)
    }

    @Test func conditionalTriggers() {
        var form = FaultArmForm()
        form.count = 7
        form.trigger = .afterWrites
        #expect(form.spec(flushNegotiated: false)?.trigger == .afterWrites(7))
        form.trigger = .afterFlushes
        #expect(form.spec(flushNegotiated: false) == nil)
        #expect(form.spec(flushNegotiated: true)?.trigger == .afterFlushes(7))
        form.kind = .powerCut
        #expect(form.spec(flushNegotiated: true) == DiskFaultSpec(kind: .powerCut, trigger: .afterFlushes(7)))
        form.count = 0
        #expect(form.spec(flushNegotiated: true) == nil)
        form.trigger = .afterWrites
        #expect(form.spec(flushNegotiated: true) == nil)
        form.trigger = .immediate
        #expect(form.spec(flushNegotiated: true)?.trigger == .immediate)
    }

    @Test func keptFormFitsTheGuest() {
        var form = FaultArmForm()
        form.kind = .powerCut
        form.trigger = .afterFlushes
        form.seconds = 7
        let fitted = form.fitted(flushNegotiated: false)
        #expect(fitted.kind == .ioError && fitted.trigger == .immediate && fitted.seconds == 7)
        #expect(form.fitted(flushNegotiated: true) == form)
    }

    @Test func delayText() {
        #expect(FaultArmForm.milliseconds("500") == 500)
        #expect(FaultArmForm.milliseconds("10,000") == 10_000)
        for text in ["", "1,5", "1,,000", "12abc", "１００", " 100", "10,00"] { #expect(FaultArmForm.milliseconds(text) == nil) }
    }

    @Test func lyingPowerCut() {
        var form = FaultArmForm()
        form.kind = .powerCut
        form.liesOnFlush = true
        // A lie can't fire at once: the kept form moves to the flush count.
        #expect(form.triggers(flushNegotiated: true) == [.afterWrites, .afterFlushes])
        #expect(form.spec(flushNegotiated: true) == nil)
        form = form.fitted(flushNegotiated: true)
        #expect(form.trigger == .afterFlushes)
        #expect(form.spec(flushNegotiated: true) == DiskFaultSpec(kind: .powerCut, trigger: .afterFlushes(1), lieOnFlush: .init()))
        form.keepsSome = true
        #expect(form.spec(flushNegotiated: true)?.lieOnFlush == .init(keepPercent: 50, seed: 0))
        form.keepPercent = 99
        form.seed = .max
        #expect(form.spec(flushNegotiated: true)?.lieOnFlush == .init(keepPercent: 99, seed: .max))
        form.keepPercent = 100
        #expect(form.spec(flushNegotiated: true) == nil)
        // Other kinds ignore the lie and may fire at once.
        form.kind = .hold
        form.trigger = .immediate
        #expect(form.spec(flushNegotiated: true) == DiskFaultSpec(kind: .hold, seconds: 30))
        #expect(form.fitted(flushNegotiated: true).trigger == .immediate)
    }

    @Test func seedText() {
        #expect(FaultArmForm.seed("0") == 0)
        #expect(FaultArmForm.seed("4294967295") == .max)
        for text in ["", "4294967296", "-1", "1,000", " 1", "４２"] { #expect(FaultArmForm.seed(text) == nil) }
    }

    @Test func negotiatedChoices() {
        #expect(FaultArmForm.kinds(flushNegotiated: true) == [.ioError, .hold, .delay, .powerCut])
        #expect(FaultArmForm.kinds(flushNegotiated: false) == [.ioError, .hold, .delay])
        #expect(FaultArmForm.triggers(flushNegotiated: true) == [.immediate, .afterWrites, .afterFlushes])
        #expect(FaultArmForm.triggers(flushNegotiated: false) == [.immediate, .afterWrites])
    }
}
