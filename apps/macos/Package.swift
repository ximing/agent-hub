// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AgentHubMac",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .executable(name: "AgentHub", targets: ["AgentHubApp"]),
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
        .executableTarget(
            name: "AgentHubApp",
            dependencies: [
                "AgentHubUI",
                .product(name: "AgentHubCore", package: "AgentHubCore"),
            ]
        ),
        .testTarget(
            name: "AgentHubUITests",
            dependencies: ["AgentHubUI", .product(name: "AgentHubCore", package: "AgentHubCore")]
        ),
    ]
)
