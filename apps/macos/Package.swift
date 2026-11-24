// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AgentHubMac",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .executable(name: "AgentHub", targets: ["AgentHubApp"]),
        .library(name: "AgentHubAppUI", targets: ["AgentHubAppUI"]),
    ],
    dependencies: [
        .package(path: "../../swift/AgentHubCore"),
    ],
    targets: [
        .target(
            name: "AgentHubUI",
            dependencies: [
                .product(name: "AgentHubCore", package: "AgentHubCore"),
            ]
        ),
        .target(
            name: "AgentHubAppUI",
            dependencies: [
                "AgentHubUI",
                .product(name: "AgentHubCore", package: "AgentHubCore"),
            ],
            resources: [.process("Resources")]
        ),
        .executableTarget(
            name: "AgentHubApp",
            dependencies: ["AgentHubAppUI"]
        ),
        .testTarget(
            name: "AgentHubUITests",
            dependencies: ["AgentHubUI", "AgentHubAppUI", .product(name: "AgentHubCore", package: "AgentHubCore")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
