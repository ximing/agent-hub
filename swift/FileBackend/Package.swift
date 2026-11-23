// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FileBackend",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "FileBackend", targets: ["FileBackend"]),
        .executable(name: "filebackend-crash", targets: ["filebackend-crash"]),
    ],
    targets: [
        .target(name: "FileBackendC"),
        .target(name: "FileBackend", dependencies: ["FileBackendC"]),
        .executableTarget(
            name: "filebackend-crash",
            dependencies: ["FileBackend"]
        ),
        .testTarget(
            name: "FileBackendTests",
            dependencies: ["FileBackend"]
        ),
    ]
)
