// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MCP",
    platforms: [.macOS(.v26)],
    products: [.executable(name: "strata-mcp", targets: ["strata-mcp"])],
    dependencies: [
        .package(path: "../Core"),
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk", exact: "1.0.0"),
    ],
    targets: [.executableTarget(name: "strata-mcp", dependencies: [.product(name: "StrataCore", package: "Core"), .product(name: "MCP", package: "swift-sdk")])]
)
