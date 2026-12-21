// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Render",
    platforms: [.macOS(.v26)],
    products: [.library(name: "Render", targets: ["Render"])],
    dependencies: [.package(path: "../EngineKit")],
    targets: [
        .target(name: "Render", dependencies: ["EngineKit"]),
        .testTarget(name: "RenderTests", dependencies: ["Render", "EngineKit"]),
    ]
)
