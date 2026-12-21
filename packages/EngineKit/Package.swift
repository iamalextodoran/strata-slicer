// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "EngineKit",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "EngineKit", targets: ["EngineKit"]),
        .library(name: "FakeEngine", targets: ["FakeEngine"]),
    ],
    targets: [
        .target(name: "CShared"),
        .target(name: "EngineKit", dependencies: ["CShared"]),
        .target(name: "FakeEngine", dependencies: ["EngineKit"]),
        .executableTarget(name: "fake-engine", dependencies: ["EngineKit", "FakeEngine"]),
        .testTarget(name: "EngineKitTests", dependencies: ["EngineKit", "FakeEngine", "fake-engine"]),
    ]
)
