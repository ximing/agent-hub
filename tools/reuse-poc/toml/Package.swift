// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TOMLValidationPOC",
    platforms: [.macOS(.v14)],
    dependencies: [.package(url: "https://github.com/dduan/TOMLDecoder.git", exact: "0.4.5")],
    targets: [
        .testTarget(
            name: "TOMLValidationPOCTests",
            dependencies: [.product(name: "TOMLDecoder", package: "TOMLDecoder")],
            resources: [.copy("fixtures.json")]
        ),
    ]
)
