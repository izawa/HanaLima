// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HanaLima",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "LimaKit", targets: ["LimaKit"]),
        .library(name: "NetworkKit", targets: ["NetworkKit"]),
        .executable(name: "HanaLima", targets: ["HanaLima"]),
        .executable(name: "hanalima-netd", targets: ["hanalima-netd"]),
        .executable(name: "hanalima-mcp", targets: ["hanalima-mcp"]),
        .executable(name: "hanalima-wireless", targets: ["hanalima-wireless"]),
    ],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", .upToNextMinor(from: "1.20.0")),
        .package(url: "https://github.com/jpsim/Yams.git", from: "6.2.2"),
    ],
    targets: [
        .target(name: "LimaKit", dependencies: ["Yams"]),
        .target(name: "NetworkKit"),
        // MCP (docs/14): the protocol, the tool catalog and the app's Unix socket. Foundation only.
        .target(name: "MCPKit"),
        .executableTarget(name: "hanalima-mcp", dependencies: ["MCPKit"]),
        // The MCP tools' logic that needs no UI (docs/14 stage 2): the topology declaration and its planner.
        .target(name: "AgentKit", dependencies: ["MCPKit", "LimaKit", "NetworkKit", "WirelessKit"]),
        .executableTarget(name: "hanalima-netd", dependencies: ["NetworkKit"]),
        // The command for simulated Wi-Fi networks (docs/35).
        .executableTarget(name: "hanalima-wireless", dependencies: ["WirelessKit", "LimaKit", "NetworkKit"]),
        // What the command and the app do with those networks and the VMs in them.
        .target(name: "WirelessKit", dependencies: ["LimaKit", "NetworkKit", "Yams"]),
        .executableTarget(
            name: "HanaLima",
            dependencies: [
                "LimaKit",
                "NetworkKit",
                "MCPKit",
                "AgentKit",
                "WirelessKit",
                .product(name: "SwiftTerm", package: "SwiftTerm"),
            ]
        ),
        .testTarget(name: "MCPKitTests", dependencies: ["MCPKit"]),
        .testTarget(name: "AgentKitTests", dependencies: ["AgentKit", "MCPKit", "LimaKit", "NetworkKit", "WirelessKit"]),
        .testTarget(name: "WirelessCommandTests", dependencies: ["hanalima-wireless", "WirelessKit", "LimaKit", "NetworkKit"]),
        .testTarget(name: "NetworkKitTests", dependencies: ["WirelessKit", "NetworkKit", "LimaKit", "AgentKit"]),
        .testTarget(
            name: "LimaKitTests",
            // SwiftTerm: the console's filter is tested against its parser.
            dependencies: ["LimaKit", "NetworkKit", .product(name: "SwiftTerm", package: "SwiftTerm")],
            resources: [.copy("Fixtures")]
        ),
    ]
)
