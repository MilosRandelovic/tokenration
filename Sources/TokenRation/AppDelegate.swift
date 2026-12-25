import AppKit
import UsageState

/// Wires the providers, preferences, and status-bar controller together, and starts polling.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
  private let log: @Sendable (_ message: String) -> Void
  /// Internal so a test can read it.
  let providers: ProvidersModel
  /// Internal so a test can read it.
  let prefs: Preferences
  /// The provider detection ran on, whose search decides whether the Codex tab stays.
  private let codex: CodexUsageProvider
  private let updates: UpdateChecker
  private var statusBar: StatusBarController?

  init(dependencies: AppDependencies) {
    log = dependencies.log
    // Providers first: Preferences constrains pinned metrics to the providers the panel shows, so a Codex-only
    // Mac never shows an unpinnable Claude placeholder. This is the launch's one detection, whose search for
    // codex, which may ask the login shell, runs in the background. Its Codex provider holds the dependencies'
    // resolver, as the ones polling uses do, so what the shell answers reaches a fetch.
    codex = CodexUsageProvider(binaryResolver: dependencies.codexResolver)
    providers = ProvidersModel(
      providers: Provider.detectAll(
        home: dependencies.roots.home, binDirectories: dependencies.roots.binDirectories, codex: codex, log: dependencies.log),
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
    Task { await hideCodexIfNotInstalled() }

    // Stop polling while the machine is asleep and resume on wake. The resumed loops' first
    // attempts still pass through the guards in `refresh`, so frequent wakes (power naps on
    // a closed lid) can't turn into a burst of requests.
    let workspaceCenter = NSWorkspace.shared.notificationCenter
    workspaceCenter.addObserver(self, selector: #selector(systemWillSleep), name: NSWorkspace.willSleepNotification, object: nil)
    workspaceCenter.addObserver(self, selector: #selector(systemDidWake), name: NSWorkspace.didWakeNotification, object: nil)
  }

  /// Hides the Codex tab, and its pins, when Codex is signed in but launch detection's search found no codex, as after
  /// an uninstall that left the credentials behind. The search may wait seconds for the login shell, so the tab is
  /// shown until it ends rather than launch waiting for it.
  func hideCodexIfNotInstalled() async {
    guard providers.available.contains(.codex), await !codex.isInstalled() else { return }
    if providers.hide(.codex) { prefs.constrain(to: providers.available) }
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
