// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AgentHubCore",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "AgentHubCore", targets: ["AgentHubCore"]),
        .executable(name: "AgentHubStateProbe", targets: ["AgentHubStateProbe"]),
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
        .executableTarget(
            name: "AgentHubStateProbe",
            dependencies: ["AgentHubCore", "AgentHubContract"]
        ),
        .testTarget(
            name: "AgentHubCoreTests",
            dependencies: ["AgentHubCore", "AgentHubContract", "FileBackend", "AgentHubStateProbe"]
        ),
    ]
)
