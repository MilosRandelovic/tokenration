import Foundation
import UsageState

/// What the app reaches on this Mac, given to it whole: `TokenRationLive` builds the real ones and a test builds its
/// own, so this library builds none of the user's home, preferences, log, published reading, notifications, network,
/// network path or codex itself, though it holds helpers that name real ones, such as
/// `CodexBinary.Roots.standard(home:)` and `URLSession.makeUncached()`, which `TokenRationLive` calls. Nor does it open
/// a file in another app itself: `openFile`, which it is given, does.
package struct AppDependencies {
  /// Where the providers look on this Mac: the home that holds each provider's sign-in and Grok's `.grok`, and where
  /// codex, `claude` and `grok` are installed. Codex's and Claude's resolvers are built from the same value, so they cannot
  /// disagree with it.
  let roots: CodexBinary.Roots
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
  /// Finds codex, shared by detection and every fetch: built once, here, from `roots`, the login shell given and `log`.
  let codexResolver: CodexBinary.Resolver
  /// Finds `claude`, shared and built the same way.
  let claudeResolver: ClaudeCode.Resolver
  /// Opens a file as Finder would: Claude Code's sign-in, in Terminal.
  let openFile: @MainActor @Sendable (_ file: URL) -> Bool

  package init(
    roots: CodexBinary.Roots, loginShell: URL, defaults: UserDefaults, session: URLSession,
    log: @escaping @Sendable (_ message: String) -> Void, published: UsageState?,
    publish: @escaping @Sendable (_ state: UsageState) throws -> Void,
    makeNetworkMonitor: @escaping @MainActor @Sendable () -> any NetworkMonitoring, notifier: any UpdateNotifying, version: String?,
    openFile: @escaping @MainActor @Sendable (_ file: URL) -> Bool
  ) {
    self.roots = roots
    self.defaults = defaults
    self.session = session
    self.log = log
    self.published = published
    self.publish = publish
    self.makeNetworkMonitor = makeNetworkMonitor
    self.notifier = notifier
    self.version = version
    codexResolver = CodexBinary.Resolver(roots: roots, loginShell: loginShell, log: log)
    claudeResolver = ClaudeCode.Resolver(roots: roots, loginShell: loginShell, log: log)
    self.openFile = openFile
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
