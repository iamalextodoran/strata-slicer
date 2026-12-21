// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Strata",
    platforms: [.macOS(.v26)],
    dependencies: [.package(path: "../packages/Core"), .package(path: "../packages/Render"), .package(path: "../packages/EngineKit")],
    targets: [.executableTarget(name: "Strata", dependencies: [.product(name: "StrataCore", package: "Core"), "Render", "EngineKit"])]
)
