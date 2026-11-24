// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AgentHubCLI",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .executable(name: "agent-hub", targets: ["agent-hub"]),
    ],
    dependencies: [
        .package(path: "../AgentHubCore"),
        .package(path: "../AgentHubContract"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", exact: "1.8.2"),
    ],
    targets: [
        .target(
            name: "AgentHubCLICore",
            dependencies: [
                "AgentHubCore",
                .product(name: "AgentHubContract", package: "AgentHubContract"),
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .executableTarget(
            name: "agent-hub",
            dependencies: ["AgentHubCLICore"]
        ),
        .testTarget(
            name: "AgentHubCLITests",
            dependencies: [
                "AgentHubCLICore",
                .product(name: "AgentHubCore", package: "AgentHubCore"),
            ]
        ),
    ]
)
