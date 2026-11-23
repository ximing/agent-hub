// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AgentHubContract",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "AgentHubContract", targets: ["AgentHubContract"]),
    ],
    targets: [
        .target(name: "AgentHubContract"),
        .testTarget(
            name: "AgentHubContractTests",
            dependencies: ["AgentHubContract"]
        ),
    ]
)
