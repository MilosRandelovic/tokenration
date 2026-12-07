import Foundation
import UsageState

/// TokenRation's MCP server: exposes the app's cached usage to agents over stdio.
///
/// It is a **reader only**. MCP servers are spawned per client session, so a server that
/// fetched usage itself would multiply request load across every concurrent agent — the exact
/// pattern that gets an account throttled. Everything here comes from `usage.json`, which the
/// TokenRation app writes after each of its own (rate-limit-disciplined) polls. Freshness is
/// reported rather than chased, so callers can decide whether the reading is good enough.
///
/// `LiveDependencies.runMCP()` builds one on the published reading and serves stdin and stdout; a test
/// builds one on a reading of its own and calls `reply(to:)`.
package struct MCPServer: Sendable {
  /// Reported to clients on `initialize`.
  let version: String
  /// The reading to report: `UsageStateStore.read(from:)` on `LiveDependencies.stateFile` in `LiveDependencies.runMCP()`.
  let readState: @Sendable () -> UsageState?

  package init(version: String, readState: @escaping @Sendable () -> UsageState?) {
    self.version = version
    self.readState = readState
  }

  /// Answers each request line `readLine` gives until it gives none, writing one reply line per request
  /// that is due one.
  package func serve(readLine: () -> String?, write: (_ line: String) -> Void) {
    while let line = readLine() { if let reply = reply(to: line) { write(reply) } }
  }

  /// The version of the app bundle `executable` ships inside, else `fallback`, else "0.0.0". Read from the
  /// bundle so it tracks the app's version instead of being a literal that has to be remembered each release.
  ///
  /// `Bundle.main` is resolved from the path used to launch the process, and the cask puts the server on
  /// `PATH` as a symlink into the app — so launched that way it would look for an `Info.plist` next to the
  /// symlink and find none. Resolving the link first lands inside `TokenRation.app/Contents/MacOS`, whose
  /// bundle is three levels up.
  package static func bundledVersion(executable: URL?, fallback: String?) -> String {
    if let executable = executable?.resolvingSymlinksInPath() {
      let bundleURL = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      if let bundle = Bundle(url: bundleURL), let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
        return version
      }
    }
    return fallback ?? "0.0.0"
  }

  /// The reply line to one request line, or nil when none is due: a blank or unreadable line, or a notification.
  func reply(to line: String) -> String? {
    guard !line.trimmingCharacters(in: .whitespaces).isEmpty, let data = line.data(using: .utf8),
      let request = try? JSONDecoder().decode(Request.self, from: data), let id = request.id
    else { return nil }

    switch request.method {
    case "initialize":
      // Echo the client's protocol version when it sends one — most compatible behaviour.
      let protocolVersion = request.params?["protocolVersion"]?.stringValue ?? "2025-06-18"
      return Self.response(
        id: id,
        result: [
          "protocolVersion": protocolVersion, "capabilities": ["tools": [:] as [String: Any]],
          "serverInfo": ["name": "tokenration", "version": version],
        ])
    case "tools/list": return Self.response(id: id, result: ["tools": Self.tools])
    case "tools/call":
      let name = request.params?["name"]?.stringValue ?? ""
      guard name == "get_usage" else { return Self.error(id: id, code: -32602, message: "Unknown tool: \(name)") }
      return Self.response(id: id, result: getUsage(now: Date()))
    case "ping": return Self.response(id: id, result: [:])
    default: return Self.error(id: id, code: -32601, message: "Unknown method: \(request.method)")
    }
  }

  /// The `get_usage` result as of `now`: one moment for both, so the line a caller quotes and the payload
  /// beside it give the same ages and countdowns.
  func getUsage(now: Date) -> [String: Any] {
    guard let state = readState() else {
      return Self.toolResult(
        summary: "No usage data available. TokenRation has not written a reading yet — "
          + "is the app installed and running? (It publishes to ~/Library/Application Support/TokenRation/usage.json)",
        payload: ["available": false])
    }
    return Self.toolResult(summary: UsageSummary.text(for: state, now: now), payload: Self.snapshotPayload(state, now: now))
  }

  static var tools: [[String: Any]] {
    [
      [
        "name": "get_usage",
        "description": """
        Current Claude, Codex and Grok usage limits (session/weekly windows, per-model limits, \
        spend) as most recently read by the TokenRation menu-bar app. Includes how old the \
        reading is. Use this to see how much quota is left before doing expensive work.
        """, "inputSchema": ["type": "object", "properties": [:] as [String: Any]],
      ]
    ]
  }

  // MARK: - JSON-RPC replies

  static func response(id: JSON, result: [String: Any]) -> String? { line(id: id, ["result": result]) }

  static func error(id: JSON, code: Int, message: String) -> String? { line(id: id, ["error": ["code": code, "message": message]]) }

  /// One JSON-RPC message, as the line written for it.
  private static func line(id: JSON, _ body: [String: Any]) -> String? {
    guard let encoded = try? JSONEncoder().encode(id),
      let idValue = try? JSONSerialization.jsonObject(with: encoded, options: [.fragmentsAllowed])
    else { return nil }
    var message = body
    message["jsonrpc"] = "2.0"
    message["id"] = idValue
    guard let data = try? JSONSerialization.data(withJSONObject: message) else { return nil }
    return String(data: data, encoding: .utf8)
  }

  /// Wrap a payload as an MCP tool result: human-readable text plus the raw JSON.
  static func toolResult(summary: String, payload: [String: Any]) -> [String: Any] {
    let json =
      (try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])).flatMap {
        String(data: $0, encoding: .utf8)
      } ?? "{}"
    return ["content": [["type": "text", "text": "\(summary)\n\n\(json)"]]]
  }

  // MARK: - The published reading

  static func isoString(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }

  /// Flatten the state into plain dictionaries, adding derived freshness/countdown fields as of `now`.
  static func snapshotPayload(_ state: UsageState, now: Date) -> [String: Any] {
    let fileAge = Int(now.timeIntervalSince(state.writtenAt))
    var providers: [[String: Any]] = []
    for provider in state.providers {
      var metrics: [[String: Any]] = []
      for metric in provider.metrics {
        var entry: [String: Any] = [
          "id": metric.id, "title": metric.title, "value": metric.value, "detail": metric.detail, "severity": metric.severity,
        ]
        if let percent = metric.usedPercent { entry["usedPercent"] = percent }
        if let resets = metric.resetsAt {
          entry["resetsAt"] = isoString(resets)
          entry["resetsInSeconds"] = max(Int(resets.timeIntervalSince(now)), 0)
        }
        metrics.append(entry)
      }
      var entry: [String: Any] = [
        "provider": provider.provider, "displayName": provider.displayName, "status": provider.status, "metrics": metrics,
      ]
      if let error = provider.error { entry["error"] = error }
      // Freshness is per provider: the file is rewritten on any observable change, so its
      // age would overstate how current these numbers are.
      if let updated = provider.updatedAt, let age = provider.readingAge(now: now) {
        entry["updatedAt"] = isoString(updated)
        entry["ageSeconds"] = Int(age)
      }
      entry["stale"] = provider.isStale(pollIntervalSeconds: state.pollIntervalSeconds, now: now)
      if let until = provider.rateLimitedUntil { entry["rateLimitedUntil"] = isoString(until) }
      providers.append(entry)
    }
    // Provider entries carry the age that matters; these describe the file itself.
    return [
      "available": true, "writtenAt": isoString(state.writtenAt), "stateFileAgeSeconds": fileAge,
      "pollIntervalSeconds": state.pollIntervalSeconds, "providers": providers,
    ]
  }
}

/// Minimal dynamic JSON so we can echo arbitrary client values without modelling them.
enum JSON: Codable {
  case null, bool(Bool), number(Double), string(String)
  case array([JSON]), object([String: JSON])

  init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if container.decodeNil() {
      self = .null
    } else if let value = try? container.decode(Bool.self) {
      self = .bool(value)
    } else if let value = try? container.decode(Double.self) {
      self = .number(value)
    } else if let value = try? container.decode(String.self) {
      self = .string(value)
    } else if let value = try? container.decode([JSON].self) {
      self = .array(value)
    } else if let value = try? container.decode([String: JSON].self) {
      self = .object(value)
    } else {
      self = .null
    }
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .null: try container.encodeNil()
    case .bool(let value): try container.encode(value)
    case .number(let value): try container.encode(value)
    case .string(let value): try container.encode(value)
    case .array(let value): try container.encode(value)
    case .object(let value): try container.encode(value)
    }
  }

  var stringValue: String? {
    if case .string(let value) = self { return value };
    return nil
  }
  subscript(key: String) -> JSON? {
    if case .object(let dictionary) = self { return dictionary[key] }
    return nil
  }
}

struct Request: Decodable {
  let id: JSON?
  let method: String
  let params: JSON?
}
