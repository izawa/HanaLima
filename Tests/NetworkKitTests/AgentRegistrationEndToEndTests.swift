import Foundation
import Testing
@testable import NetworkKit

/// A network whose launchd job is gone while its plist stays has to be registered again when the
/// app starts. No VM. Needs `scripts/build-app.sh` first. A few seconds.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HANALIMA_E2E"] == "1"))
struct AgentRegistrationEndToEndTests {
    @Test(.timeLimit(.minutes(2)))
    func noticesAJobThatLaunchdLost() throws {
        let agents = LaunchAgentManager()
        let network = VirtualNetwork(name: "e2e-register", mode: .guestOnly, gateway: "192.168.225.254", prefixLength: 24)
        try HelperInstaller.installIfNeeded(from: ObservationEndToEndTests.bundledHelper)
        let original = try NetworkStore.load().filter { $0.name != network.name }
        try NetworkStore.save(original + [network])
        defer {
            agents.uninstall(network.name)
            try? NetworkStore.save(original)
        }
        #expect(agents.needsRegistration(network.name))

        try agents.install(network)
        #expect(!agents.needsRegistration(network.name))

        let bootout = try Process.run(URL(fileURLWithPath: "/bin/launchctl"),
                                      arguments: ["bootout", "\(agents.domain)/\(network.launchLabel)"])
        bootout.waitUntilExit()
        #expect(agents.isInstalled(network.name))
        // launchctl may return before launchd has forgotten the job.
        for _ in 0..<100 {
            if agents.needsRegistration(network.name) { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        #expect(agents.needsRegistration(network.name))

        try agents.install(network)
        #expect(!agents.needsRegistration(network.name))
    }
}
