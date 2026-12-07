import Foundation
import TokenRationMCP
import UsageState

/// Process entry point. The server lives in the `TokenRationMCP` library; this launcher serves it the published
/// reading over stdin and stdout.
@main enum EntryPoint {
  static func main() {
    let fallback = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    let server = MCPServer(
      version: MCPServer.bundledVersion(executable: Bundle.main.executableURL, fallback: fallback), readState: { UsageStateStore.read() })
    server.serve(readLine: { readLine(strippingNewline: true) }, write: { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) })
  }
}
