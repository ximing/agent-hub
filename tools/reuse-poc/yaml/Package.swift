// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SkillYAMLPOC",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "yaml-shadow", targets: ["YAMLShadow"])],
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", exact: "6.2.2"),
        .package(path: "../../../swift/AgentHubCore"),
    ],
    targets: [
        .executableTarget(name: "YAMLShadow", dependencies: [
            .product(name: "Yams", package: "Yams"), "AgentHubCore",
        ]),
        .testTarget(name: "SkillYAMLPOCTests", dependencies: [
            .product(name: "Yams", package: "Yams"), "AgentHubCore",
        ], resources: [.copy("fixtures.json")]),
    ]
)
