import Foundation
import UsageState
import XCTest

@testable import TokenRationMCP

/// The MCP server, driven a request line at a time on a reading of the test's own: it never reads the published
/// one, by the rule that tests never reach this Mac's real state.
final class MCPServerTests: XCTestCase {
  private let now = Date()

  private func server(_ state: UsageState?) -> MCPServer { MCPServer(version: "9.8.7", readState: { state }) }

  private var reading: UsageState {
    let metric = MetricUsage(
      id: "claude:session", title: "Session (5-hour)", usedPercent: 46, value: "46%", detail: "46% used", severity: "normal",
      resetsAt: now.addingTimeInterval(3600))
    let spend = MetricUsage(
      id: "claude:spend", title: "Extra usage", usedPercent: nil, value: "$6", detail: "$6.00 / $50.00", severity: "normal", resetsAt: nil)
    let claude = ProviderUsage(
      provider: "claude", displayName: "Claude", status: "ok", error: nil, updatedAt: now.addingTimeInterval(-30), rateLimitedUntil: nil,
      metrics: [metric, spend])
    let codex = ProviderUsage(
      provider: "codex", displayName: "Codex", status: "rate_limited", error: "Rate limited", updatedAt: nil,
      rateLimitedUntil: now.addingTimeInterval(900), metrics: [])
    return UsageState(writtenAt: now.addingTimeInterval(-10), pollIntervalSeconds: 300, providers: [claude, codex])
  }

  /// The reply to `request`, decoded.
  private func reply(_ request: String, from server: MCPServer) throws -> [String: Any] {
    let line = try XCTUnwrap(server.reply(to: request), "a reply to \(request)")
    return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
  }

  private func result(_ request: String, from server: MCPServer) throws -> [String: Any] {
    let message = try reply(request, from: server)
    XCTAssertEqual(message["jsonrpc"] as? String, "2.0")
    return try XCTUnwrap(message["result"] as? [String: Any], "a result, not \(message)")
  }

  /// The text of a tool result, and the JSON payload printed after its summary line.
  private func toolOutput(_ result: [String: Any]) throws -> (summary: String, payload: [String: Any]) {
    let content = try XCTUnwrap(result["content"] as? [[String: Any]])
    let text = try XCTUnwrap(content.first?["text"] as? String)
    let parts = text.components(separatedBy: "\n\n")
    let payload = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(parts.dropFirst().joined(separator: "\n\n").utf8)) as? [String: Any])
    return (parts[0], payload)
  }

  func testInitializeEchoesTheClientsProtocolVersionAndNamesTheServer() throws {
    let result = try result(
      #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"t","version":"0"}}}"#,
      from: server(nil))
    XCTAssertEqual(result["protocolVersion"] as? String, "2024-11-05")
    let info = try XCTUnwrap(result["serverInfo"] as? [String: Any])
    XCTAssertEqual(info["name"] as? String, "tokenration")
    XCTAssertEqual(info["version"] as? String, "9.8.7")
    XCTAssertNotNil((result["capabilities"] as? [String: Any])?["tools"])
  }

  func testInitializeWithoutAProtocolVersionOffersTheServersOwn() throws {
    let result = try result(#"{"jsonrpc":"2.0","id":1,"method":"initialize"}"#, from: server(nil))
    XCTAssertEqual(result["protocolVersion"] as? String, "2025-06-18")
  }

  func testToolsListOffersOnlyGetUsage() throws {
    let result = try result(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#, from: server(nil))
    let tools = try XCTUnwrap(result["tools"] as? [[String: Any]])
    XCTAssertEqual(tools.compactMap { $0["name"] as? String }, ["get_usage"])
    let description = try XCTUnwrap(tools[0]["description"] as? String)
    for provider in ["Claude", "Codex", "Grok"] {
      XCTAssertTrue(description.contains(provider), "the description names every provider: \(provider) is missing")
    }
    XCTAssertEqual((tools[0]["inputSchema"] as? [String: Any])?["type"] as? String, "object")
  }

  /// The payload carries each provider's own freshness, its countdowns as of the same moment as the summary line,
  /// and what the file says about itself.
  func testGetUsageReportsTheReadingWithItsFreshness() throws {
    let output = try toolOutput(
      result(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"get_usage","arguments":{}}}"#, from: server(reading)))
    XCTAssertTrue(output.summary.contains("Claude"), output.summary)
    XCTAssertEqual(output.payload["available"] as? Bool, true)
    XCTAssertEqual(output.payload["pollIntervalSeconds"] as? Int, 300)
    XCTAssertNotNil(output.payload["writtenAt"] as? String)
    XCTAssertEqual(try XCTUnwrap(output.payload["stateFileAgeSeconds"] as? Int), 10, accuracy: 2)

    let providers = try XCTUnwrap(output.payload["providers"] as? [[String: Any]])
    XCTAssertEqual(providers.map { $0["provider"] as? String }, ["claude", "codex"])
    let claude = providers[0]
    XCTAssertEqual(claude["status"] as? String, "ok")
    XCTAssertEqual(claude["stale"] as? Bool, false)
    XCTAssertEqual(try XCTUnwrap(claude["ageSeconds"] as? Int), 30, accuracy: 2)
    XCTAssertNotNil(claude["updatedAt"] as? String)
    XCTAssertNil(claude["error"])
    let metrics = try XCTUnwrap(claude["metrics"] as? [[String: Any]])
    XCTAssertEqual(metrics[0]["usedPercent"] as? Double, 46)
    XCTAssertEqual(try XCTUnwrap(metrics[0]["resetsInSeconds"] as? Int), 3600, accuracy: 2)
    XCTAssertNotNil(metrics[0]["resetsAt"] as? String)
    XCTAssertNil(metrics[1]["usedPercent"], "a metric with no proportion reports none")
    XCTAssertNil(metrics[1]["resetsAt"])

    let codex = providers[1]
    XCTAssertEqual(codex["error"] as? String, "Rate limited")
    XCTAssertNotNil(codex["rateLimitedUntil"] as? String)
    XCTAssertEqual(codex["stale"] as? Bool, true, "a provider that has never read counts as stale")
    XCTAssertNil(codex["ageSeconds"])
  }

  func testGetUsageWithoutAReadingSaysTheAppHasNotPublished() throws {
    let output = try toolOutput(result(#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"get_usage"}}"#, from: server(nil)))
    XCTAssertTrue(output.summary.contains("No usage data available"), output.summary)
    XCTAssertEqual(output.payload["available"] as? Bool, false)
  }

  func testUnknownToolAndMethodAreRefusedWithTheirCodes() throws {
    let tool = try reply(#"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"set_usage"}}"#, from: server(nil))
    XCTAssertEqual((tool["error"] as? [String: Any])?["code"] as? Int, -32602)
    XCTAssertEqual((tool["error"] as? [String: Any])?["message"] as? String, "Unknown tool: set_usage")
    let method = try reply(#"{"jsonrpc":"2.0","id":6,"method":"resources/list"}"#, from: server(nil))
    XCTAssertEqual((method["error"] as? [String: Any])?["code"] as? Int, -32601)
    let unnamed = try reply(#"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{}}"#, from: server(nil))
    XCTAssertEqual((unnamed["error"] as? [String: Any])?["message"] as? String, "Unknown tool: ", "a call that names no tool is refused")
  }

  func testPingIsAnsweredWithAnEmptyResult() throws {
    XCTAssertEqual(try result(#"{"jsonrpc":"2.0","id":7,"method":"ping"}"#, from: server(nil)).count, 0)
  }

  /// Notifications, blank lines and lines that are not a request get no reply.
  func testNothingIsWrittenForALineThatIsDueNoReply() {
    let server = server(reading)
    XCTAssertNil(server.reply(to: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#))
    XCTAssertNil(server.reply(to: #"{"jsonrpc":"2.0","method":"initialize"}"#), "a request without an id is a notification")
    XCTAssertNil(server.reply(to: "   "))
    XCTAssertNil(server.reply(to: "not json"))
    XCTAssertNil(server.reply(to: #"{"jsonrpc":"2.0","id":1}"#), "a line without a method is not a request")
  }

  /// A reply carries back the id it was sent, whatever its shape.
  func testTheRequestIdIsEchoedWhateverItsShape() throws {
    for id in [#"7"#, #""seven""#, #"true"#, #"[1,"two"]"#, #"{"k":2.5}"#] {
      let message = try reply(#"{"jsonrpc":"2.0","id":\#(id),"method":"ping"}"#, from: server(nil))
      let sent = try JSONSerialization.jsonObject(with: Data(id.utf8), options: [.fragmentsAllowed])
      XCTAssertEqual(
        try JSONSerialization.data(withJSONObject: ["id": try XCTUnwrap(message["id"])], options: [.sortedKeys]),
        try JSONSerialization.data(withJSONObject: ["id": sent], options: [.sortedKeys]), "id \(id)")
    }
  }

  /// Params of any shape decode, so a client that sends more than the server reads is still answered.
  func testParamsOfAnyShapeAreAccepted() throws {
    let result = try result(
      #"{"jsonrpc":"2.0","id":8,"method":"initialize","params":{"protocolVersion":"2025-03-26","flags":[true,false,null,1.5],"nested":{"a":[{"b":"c"}]}}}"#,
      from: server(nil))
    XCTAssertEqual(result["protocolVersion"] as? String, "2025-03-26")
  }

  /// `serve` answers each line it reads, in order, and writes nothing for a notification.
  func testServeWritesOneLinePerRequestUntilInputEnds() throws {
    var input = [
      #"{"jsonrpc":"2.0","id":1,"method":"initialize"}"#, #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
      #"{"jsonrpc":"2.0","id":2,"method":"ping"}"#,
    ]
    var written: [String] = []
    server(nil).serve(readLine: { input.isEmpty ? nil : input.removeFirst() }, write: { written.append($0) })
    XCTAssertEqual(written.count, 2)
    XCTAssertEqual(
      try written.map { try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])["id"] as? Int }, [1, 2])
  }

  // MARK: - Version

  /// Launched through the cask's symlink onto `PATH`, the server still finds the bundle it ships inside.
  func testBundledVersionFollowsTheSymlinkIntoTheApp() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("tokenration-mcp-bundle-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let contents = root.appendingPathComponent("TokenRation.app/Contents")
    try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
    let info: [String: Any] = ["CFBundleIdentifier": "test.tokenration.\(UUID().uuidString)", "CFBundleShortVersionString": "4.5.6"]
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(
      to: contents.appendingPathComponent("Info.plist"))
    let executable = contents.appendingPathComponent("MacOS/tokenration-mcp")
    try Data().write(to: executable)
    let link = root.appendingPathComponent("bin/tokenration-mcp")
    try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: executable)

    XCTAssertEqual(MCPServer.bundledVersion(executable: link, fallback: "1.0.0"), "4.5.6")
  }

  func testBundledVersionFallsBackOutsideAnApp() {
    let loose = FileManager.default.temporaryDirectory.appendingPathComponent(
      "tokenration-no-bundle-\(UUID().uuidString)/bin/tokenration-mcp")
    XCTAssertEqual(MCPServer.bundledVersion(executable: loose, fallback: "1.0.0"), "1.0.0")
    XCTAssertEqual(MCPServer.bundledVersion(executable: nil, fallback: nil), "0.0.0")
  }
}
