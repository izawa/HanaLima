import Foundation
import Testing
@testable import LimaKit

struct ClipboardConfigTests {
    @Test func clipboardIsWrittenOnlyWhenItChanges() throws {
        let raw = try JSONValue.parseYAML("vmType: hanalima\nvmOpts:\n  hanalima:\n    clipboard: true\n")
        let original = InstanceConfig(raw: raw, effective: nil)
        #expect(original.clipboard == true)
        var off = original
        off.clipboard = nil
        #expect(off.setExpressions(comparedTo: original) == [".vmOpts.hanalima.clipboard = false"])
        #expect(original.setExpressions(comparedTo: off) == [".vmOpts.hanalima.clipboard = true"])
        var unset = InstanceConfig(raw: try JSONValue.parseYAML("vmType: hanalima\n"), effective: nil)
        #expect(unset.clipboard == nil)
        unset.clipboard = false
        #expect(unset.setExpressions(comparedTo: InstanceConfig(raw: try JSONValue.parseYAML("vmType: hanalima\n"), effective: nil)).isEmpty)
    }

    /// Lima takes an instance's `vmOpts.hanalima` in place of the one from `_config`, so the
    /// inherited map is copied before one key is written (else `usernet: false` would be lost).
    @Test func inheritedDriverOptionsAreKept() throws {
        let raw = try JSONValue.parseYAML("vmType: hanalima\n")
        let effective = try JSONValue.parseYAML("vmType: hanalima\nvmOpts:\n  hanalima:\n    usernet: false\n")
        let original = InstanceConfig(raw: raw, effective: effective)
        var on = original
        on.clipboard = true
        let exprs = on.setExpressions(comparedTo: original)
        #expect(exprs.count == 2)
        #expect(exprs.first?.hasPrefix(".vmOpts.hanalima = {") == true)
        #expect(exprs.first?.contains("\"usernet\":false") == true)
        #expect(exprs.last == ".vmOpts.hanalima.clipboard = true")
        // Nothing to copy once lima.yaml has its own map, and nothing when no driver key changes.
        let own = InstanceConfig(raw: effective, effective: effective)
        var ownOn = own
        ownOn.clipboard = true
        #expect(ownOn.setExpressions(comparedTo: own) == [".vmOpts.hanalima.clipboard = true"])
        var cpus = original
        cpus.cpus = 4
        #expect(cpus.setExpressions(comparedTo: original) == [".cpus = 4"])
    }

    /// An override.yaml's map replaces the instance's, so lima.yaml's key no longer reaches the driver.
    @Test func effectiveMapWinsOverLimaYAML() throws {
        let raw = try JSONValue.parseYAML("vmType: hanalima\nvmOpts:\n  hanalima:\n    clipboard: true\n")
        let effective = try JSONValue.parseYAML("vmType: hanalima\nvmOpts:\n  hanalima:\n    usernet: false\n")
        #expect(InstanceConfig(raw: raw, effective: effective).clipboard == nil)
    }

    @Test func exampleInstallsTheAgent() {
        let script = ProvisionExamples.example(.clipboard).entries.map(\.script).joined()
        #expect(script.contains("spice-vdagent"))
        #expect(script.contains("systemctl start spice-vdagentd"))
    }
}
