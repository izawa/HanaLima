import LimaKit
import MCPKit
import Testing

/// MCPKit can't see LimaKit, so the catalog has the speeds written out.
@Test func theCatalogOffersTheClockSpeedsThereAre() {
    let offered = ToolCatalog.vm.inputSchema["properties"]?["clockDivisor"]?["enum"]?.arrayValue?.compactMap(\.intValue)
    #expect(offered == [1] + GuestClock.divisors)
}
