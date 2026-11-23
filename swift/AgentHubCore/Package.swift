// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AgentHubCore",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "AgentHubCore", targets: ["AgentHubCore"]),
    ],
    dependencies: [
        .package(path: "../AgentHubContract"),
        .package(path: "../FileBackend"),
    ],
    targets: [
        .target(
            name: "AgentHubCore",
            dependencies: ["AgentHubContract", "FileBackend"]
        ),
        .testTarget(
            name: "AgentHubCoreTests",
            dependencies: ["AgentHubCore", "AgentHubContract", "FileBackend"]
        ),
    ]
)
