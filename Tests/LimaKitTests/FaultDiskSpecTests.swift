import Foundation
import Testing
import LimaKit

struct FaultDiskSpecTests {
    @Test func validatesDurationAndTrigger() throws {
        for kind in [DiskFaultSpec.Kind.hold, .ioError] {
            #expect(try DiskFaultSpec(kind: kind).validated().seconds == 30)
            for seconds in [1, 300] {
                #expect(try DiskFaultSpec(kind: kind, seconds: seconds).validated().seconds == seconds)
            }
            for seconds in [0, 301] {
                #expect(throws: DriverControl.Failure.self) { try DiskFaultSpec(kind: kind, seconds: seconds).validated() }
            }
        }
        #expect(try DiskFaultSpec(kind: .powerCut).validated().seconds == nil)
        #expect(throws: DriverControl.Failure.self) { try DiskFaultSpec(kind: .powerCut, seconds: 30).validated() }
        for trigger in [DiskFaultSpec.Trigger.afterWrites(0), .afterFlushes(-1)] {
            #expect(throws: DriverControl.Failure.self) { try DiskFaultSpec(kind: .hold, trigger: trigger).validated() }
        }
    }

    @Test func flatTriggerKeys() throws {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        for json in [#"{"kind":"hold"}"#, #"{"afterWrites":5,"kind":"ioError","seconds":3}"#,
                     #"{"afterFlushes":1,"kind":"powerCut"}"#] {
            let data = Data(json.utf8)
            let spec = try decoder.decode(DiskFaultSpec.self, from: data)
            #expect(try encoder.encode(spec) == data)
        }
        let two = Data(#"{"kind":"hold","afterWrites":1,"afterFlushes":2}"#.utf8)
        #expect(throws: DecodingError.self) { try decoder.decode(DiskFaultSpec.self, from: two) }
        // A misspelt or null trigger must not become an immediate power cut.
        for json in [#"{"kind":"powerCut","afterWrite":2}"#, #"{"kind":"powerCut","afterWrites":null}"#,
                     #"{"kind":"hold","seconds":null}"#] {
            #expect(throws: DecodingError.self) { try decoder.decode(DiskFaultSpec.self, from: Data(json.utf8)) }
        }
    }
}
