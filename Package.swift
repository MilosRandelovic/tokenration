// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "TokenRation", platforms: [.macOS(.v14)],
  products: [
    .executable(name: "TokenRation", targets: ["TokenRationLauncher"]),
    // Bundled MCP server so agents can read usage directly. Shipped inside the .app and
    // symlinked onto the PATH by the Homebrew cask.
    .executable(name: "tokenration-mcp", targets: ["TokenRationMCPLauncher"]),
  ],
  targets: [
    // Shared on-disk state format: written by the app, read by the MCP server.
    .target(name: "UsageState", path: "Sources/UsageState"),
    // The app and the MCP server, libraries so tests import them rather than an executable.
    .target(name: "TokenRation", dependencies: ["UsageState"], path: "Sources/TokenRation"),
    .target(name: "TokenRationMCP", dependencies: ["UsageState"], path: "Sources/TokenRationMCP"),
    // Launchers only: each starts its library, and the products keep the names the bundle and the cask use.
    .executableTarget(name: "TokenRationLauncher", dependencies: ["TokenRation"], path: "Sources/TokenRationLauncher"),
    .executableTarget(
      name: "TokenRationMCPLauncher", dependencies: ["TokenRationMCP", "UsageState"], path: "Sources/TokenRationMCPLauncher"),
    .testTarget(name: "TokenRationTests", dependencies: ["TokenRation", "TokenRationMCP", "UsageState"], path: "Tests/TokenRationTests"),
  ])
