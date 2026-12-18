import Testing
@testable import MCPKit

@Test func catalogHasInspect() {
    #expect(ToolCatalog.tool(named: "inspect") != nil)
}

@Test func catalogHasCapture() {
    #expect(ToolCatalog.tool(named: "capture") == ToolCatalog.capture)
    #expect(!ToolCatalog.capture.readOnly)
    #expect(ToolCatalog.tool(named: "usb") == ToolCatalog.usb)
    #expect(!ToolCatalog.usb.readOnly)
    #expect(ToolCatalog.capture.inputSchema["properties"]?["wait"] == ToolCatalog.waitProperty)
}
