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
        .package(url: "https://github.com/dduan/TOMLDecoder.git", exact: "0.4.5"),
    ],
    targets: [
        .target(
            name: "AgentHubCore",
            dependencies: ["AgentHubContract", "FileBackend", .product(name: "TOMLDecoder", package: "TOMLDecoder")]
        ),
        .testTarget(
            name: "AgentHubCoreTests",
            dependencies: ["AgentHubCore", "AgentHubContract", "FileBackend"]
        ),
    ]
)
