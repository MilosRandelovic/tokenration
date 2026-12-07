import AppKit
import UsageState

/// Wires the providers, preferences, and status-bar controller together, and starts polling.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
  private let log: @Sendable (_ message: String) -> Void
  private let providers: ProvidersModel
  private let prefs: Preferences
  private let updates: UpdateChecker
  private var statusBar: StatusBarController?

  init(dependencies: AppDependencies) {
    log = dependencies.log
    // Providers first: Preferences constrains pinned metrics to the providers the panel shows, so a Codex-only
    // Mac never shows an unpinnable Claude placeholder. This is the launch's one detection, whose search for
    // codex, which may ask the login shell, runs in the background. Its Codex provider holds the dependencies'
    // resolver, as the ones polling uses do, so what the shell answers reaches a fetch.
    providers = ProvidersModel(
      providers: Provider.detectAll(home: dependencies.roots.home, codex: CodexUsageProvider(binaryResolver: dependencies.codexResolver)),
      published: dependencies.published, makeProvider: { ProvidersModel.makeProvider($0, dependencies: dependencies) },
      makeNetworkMonitor: dependencies.makeNetworkMonitor, defaults: dependencies.defaults, log: dependencies.log,
      publish: dependencies.publish)
    prefs = Preferences(available: providers.available, defaults: dependencies.defaults, log: dependencies.log)
    updates = UpdateChecker(
      defaults: dependencies.defaults, session: dependencies.session, notifier: dependencies.notifier, currentVersion: dependencies.version,
      log: dependencies.log)
    super.init()
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    providers.onMetricsSettled = { [weak self] knownIDs, settled in self?.prefs.reconcile(knownIDs: knownIDs, settled: settled) }
    statusBar = StatusBarController(providers: providers, prefs: prefs, updates: updates)
    providers.startAll()
    updates.start()

    // Stop polling while the machine is asleep and resume on wake. The resumed loops' first
    // attempts still pass through the guards in `refresh`, so frequent wakes (power naps on
    // a closed lid) can't turn into a burst of requests.
    let workspaceCenter = NSWorkspace.shared.notificationCenter
    workspaceCenter.addObserver(self, selector: #selector(systemWillSleep), name: NSWorkspace.willSleepNotification, object: nil)
    workspaceCenter.addObserver(self, selector: #selector(systemDidWake), name: NSWorkspace.didWakeNotification, object: nil)
  }

  func applicationWillTerminate(_ notification: Notification) {
    log("app terminating")
    providers.stopAll()
    updates.stop()
  }

  @objc private func systemWillSleep() {
    log("system sleeping")
    providers.stopAll()
    updates.stop()
  }

  @objc private func systemDidWake() {
    log("system woke")
    providers.startAll()
    updates.start()
  }
}
