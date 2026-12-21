// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Core",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "StrataCore", targets: ["StrataCore"]),
        .executable(name: "strata", targets: ["strata"]),
    ],
    dependencies: [.package(path: "../EngineKit")],
    targets: [
        .target(name: "StrataCore", dependencies: ["EngineKit"], resources: [.copy("Library")]),
        .executableTarget(name: "strata", dependencies: ["StrataCore", "EngineKit"]),
        .testTarget(name: "StrataCoreTests", dependencies: ["StrataCore", "EngineKit", .product(name: "FakeEngine", package: "EngineKit"), "strata"]),
    ]
)
