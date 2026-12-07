// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "TokenRation", platforms: [.macOS(.v14)],
  products: [
    .executable(name: "TokenRation", targets: ["TokenRation"]),
    // Bundled MCP server so agents can read usage directly. Shipped inside the .app and
    // symlinked onto the PATH by the Homebrew cask.
    .executable(name: "tokenration-mcp", targets: ["TokenRationMCP"]),
  ],
  targets: [
    // Shared on-disk state format: written by the app, read by the MCP server.
    .target(name: "UsageState", path: "Sources/UsageState"),
    // The app itself, a library so tests import it rather than an executable.
    .target(name: "TokenRationApp", dependencies: ["UsageState"], path: "Sources/TokenRationApp"),
    // A launcher only: it starts `TokenRationApp`, and keeps the product, binary and bundle named TokenRation.
    .executableTarget(name: "TokenRation", dependencies: ["TokenRationApp"], path: "Sources/TokenRation"),
    .executableTarget(name: "TokenRationMCP", dependencies: ["UsageState"], path: "Sources/TokenRationMCP"),
    .testTarget(name: "TokenRationTests", dependencies: ["TokenRationApp", "UsageState"], path: "Tests/TokenRationTests"),
  ])
