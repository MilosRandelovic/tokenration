import AppKit
import Foundation
import Network
import TokenRation
import TokenRationMCP
import UsageState
import UserNotifications

/// Everything TokenRation reaches on this Mac, built in one place, and the two ways in: `runApp()` and `runMCP()`.
///
/// Only the launchers import this target, and the test target does not declare it, so with
/// `--explicit-target-dependency-import-check error` a test that named any of it would not build: the rule "Tests
/// never reach this Mac's real state" is the compiler's to keep. Nothing here is under test, so it holds only the
/// real things and how they are joined, never a decision.
package enum LiveDependencies {
  static let home = FileManager.default.homeDirectoryForCurrentUser

  /// The reading the app publishes and the MCP server serves.
  static let stateFile = home.appendingPathComponent("Library/Application Support/TokenRation/usage.json")

  static var version: String? { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String }

  /// The app's one resolver, shared by detection and every fetch: this Mac's locations, the user's own login shell
  /// and the app's log.
  static let codexResolver = CodexBinary.Resolver(
    roots: .standard(home: home), loginShell: CodexBinary.userLoginShell(environment: ProcessInfo.processInfo.environment),
    log: { Log.write($0) })

  /// The app's one session, which keeps no HTTP cache.
  static let session = URLSession.makeUncached()

  @MainActor package static func runApp() {
    Application.run(
      dependencies: AppDependencies(
        home: home, defaults: .standard, session: session, log: { Log.write($0) }, published: UsageStateStore.read(from: stateFile),
        publish: { try UsageStateStore.write($0, to: stateFile) }, makeNetworkMonitor: { SystemNetworkMonitor() },
        notifier: SystemUpdateNotifier(), version: version, codexResolver: codexResolver,
        keychainTool: URL(fileURLWithPath: "/usr/bin/security")))
  }

  package static func runMCP() {
    let server = MCPServer(
      version: MCPServer.bundledVersion(executable: Bundle.main.executableURL, fallback: version),
      readState: { UsageStateStore.read(from: stateFile) })
    server.serve(readLine: { readLine(strippingNewline: true) }, write: { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) })
  }
}

/// This Mac's network path, from an `NWPathMonitor` of its own.
@MainActor final class SystemNetworkMonitor: NetworkMonitoring {
  private let monitor = NWPathMonitor()

  func start(reporting update: @escaping @MainActor (_ offline: Bool) async -> Void) {
    // The monitor reports on its own queue; the model's state lives on the main actor.
    monitor.pathUpdateHandler = { path in
      let offline = NetworkStatus.isOffline(path.status)
      Task { @MainActor in await update(offline) }
    }
    monitor.start(queue: DispatchQueue.global(qos: .utility))
  }
}

/// The user-notification center, as the app uses it.
struct SystemUpdateNotifier: UpdateNotifying {
  func requestAuthorization(options: UNAuthorizationOptions) async {
    _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: options)
  }

  func authorizationStatus() async -> UNAuthorizationStatus {
    await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
  }

  func post(_ request: UNNotificationRequest) async throws { try await UNUserNotificationCenter.current().add(request) }
}
