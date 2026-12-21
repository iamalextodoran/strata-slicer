// swift-tools-version:6.0
import PackageDescription
let package = Package(
    name: "PreviewSpike", platforms: [.macOS("26.0")],
    targets: [.executableTarget(name: "PreviewSpike", swiftSettings: [.swiftLanguageMode(.v5), .unsafeFlags(["-Ounchecked"])])])
