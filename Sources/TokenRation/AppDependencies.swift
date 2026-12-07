import Foundation
import UsageState

/// What the app reaches on this Mac, given to it whole: `TokenRationLive` builds the real ones and a test builds its
/// own, so nothing in this library names the user's home, preferences, log, published reading, Keychain,
/// notifications, network, network path or codex itself.
package struct AppDependencies {
  /// The account's home: where detection looks for each provider's sign-in, and Grok's provider for `.grok`.
  let home: URL
  /// Where every model persists its state.
  let defaults: UserDefaults
  /// The session every client asks the network through.
  let session: URLSession
  /// Records decisions.
  let log: @Sendable (_ message: String) -> Void
  /// The reading published at the last launch, restored so a cold start shows numbers.
  let published: UsageState?
  /// Writes the reading the MCP server serves.
  let publish: @Sendable (_ state: UsageState) throws -> Void
  /// Makes each model's network monitor.
  let makeNetworkMonitor: @MainActor @Sendable () -> any NetworkMonitoring
  /// Shows the update notification.
  let notifier: any UpdateNotifying
  /// The version the app runs, which releases are compared with.
  let version: String?
  /// Finds codex, shared by detection and every fetch.
  let codexResolver: CodexBinary.Resolver
  /// The tool the Keychain is read through.
  let keychainTool: URL

  package init(
    home: URL, defaults: UserDefaults, session: URLSession, log: @escaping @Sendable (_ message: String) -> Void, published: UsageState?,
    publish: @escaping @Sendable (_ state: UsageState) throws -> Void,
    makeNetworkMonitor: @escaping @MainActor @Sendable () -> any NetworkMonitoring, notifier: any UpdateNotifying, version: String?,
    codexResolver: CodexBinary.Resolver, keychainTool: URL
  ) {
    self.home = home
    self.defaults = defaults
    self.session = session
    self.log = log
    self.published = published
    self.publish = publish
    self.makeNetworkMonitor = makeNetworkMonitor
    self.notifier = notifier
    self.version = version
    self.codexResolver = codexResolver
    self.keychainTool = keychainTool
  }
}

extension URLSession {
  /// A session that keeps no HTTP cache, which is what every client asks the network through: the app publishes
  /// what it keeps of a reading itself, so the system cache would only hold a second copy of each request and
  /// response. `TokenRationLive` makes the app's one.
  package static func makeUncached() -> URLSession {
    let configuration = URLSessionConfiguration.default
    configuration.urlCache = nil
    return URLSession(configuration: configuration)
  }
}
