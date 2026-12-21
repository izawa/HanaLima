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

    @Test func negotiatedChoices() {
        #expect(FaultArmForm.kinds(flushNegotiated: true) == [.ioError, .hold, .delay, .powerCut])
        #expect(FaultArmForm.kinds(flushNegotiated: false) == [.ioError, .hold, .delay])
        #expect(FaultArmForm.triggers(flushNegotiated: true) == [.immediate, .afterWrites, .afterFlushes])
        #expect(FaultArmForm.triggers(flushNegotiated: false) == [.immediate, .afterWrites])
    }
}
