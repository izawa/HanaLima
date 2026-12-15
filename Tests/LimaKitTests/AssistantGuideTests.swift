import Foundation
import Testing
@testable import LimaKit

@Suite struct AssistantGuideTests {
    @Test func releasedBuildsReadTheirOwnTag() {
        #expect(AssistantGuide.entryURL(version: "0.24.0", released: true).absoluteString
            == "https://raw.githubusercontent.com/izawa/HanaLima/v0.24.0/ASSISTANTS.md")
        #expect(AssistantGuide.ref(version: "v1.2.3", released: true) == "v1.2.3")
    }

    @Test func everythingElseReadsMain() {
        let main = "https://raw.githubusercontent.com/izawa/HanaLima/main/ASSISTANTS.md"
        // A development build carries the last release's number.
        #expect(AssistantGuide.entryURL(version: "0.24.0", released: false).absoluteString == main)
        // The tag v0.23.0 has no ASSISTANTS.md.
        #expect(AssistantGuide.entryURL(version: "0.23.0", released: true).absoluteString == main)
        for bad in ["?", "", "0.24", "0.24.0-beta", "../x"] {
            #expect(AssistantGuide.entryURL(version: bad, released: true).absoluteString == main, "\(bad)")
        }
    }
}
