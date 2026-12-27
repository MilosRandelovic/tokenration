import AppKit
import UsageState

/// Wires the providers, preferences, and status-bar controller together, and starts polling.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
  private let log: @Sendable (_ message: String) -> Void
  /// Internal so a test can read it.
  let providers: ProvidersModel
  /// Internal so a test can read it.
  let prefs: Preferences
  /// What detection ran on, whose searches decide whether the Claude and Codex tabs stay.
  private let claude: ClaudeCode.Resolver
  private let codex: CodexUsageProvider
  private let updates: UpdateChecker
  private var statusBar: StatusBarController?

  init(dependencies: AppDependencies) {
    log = dependencies.log
    // Providers first: Preferences constrains pinned metrics to the providers the panel shows, so a Codex-only
    // Mac never shows an unpinnable Claude placeholder. This is the launch's one detection, whose searches for
    // claude and codex, which may ask the login shell, run in the background. They are made by the dependencies'
    // resolvers, which the providers polling uses hold too, so what the shell answers reaches a fetch.
    claude = dependencies.claudeResolver
    codex = CodexUsageProvider(binaryResolver: dependencies.codexResolver)
    providers = ProvidersModel(
      providers: Provider.detectAll(
        home: dependencies.roots.home, binDirectories: dependencies.roots.binDirectories, claude: claude, codex: codex,
        log: dependencies.log), published: dependencies.published,
      makeProvider: { ProvidersModel.makeProvider($0, dependencies: dependencies) }, makeNetworkMonitor: dependencies.makeNetworkMonitor,
      defaults: dependencies.defaults, log: dependencies.log, publish: dependencies.publish)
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
    Task { await hideProvidersNotInstalled() }

    // Stop polling while the machine is asleep and resume on wake. The resumed loops' first
    // attempts still pass through the guards in `refresh`, so frequent wakes (power naps on
    // a closed lid) can't turn into a burst of requests.
    let workspaceCenter = NSWorkspace.shared.notificationCenter
    workspaceCenter.addObserver(self, selector: #selector(systemWillSleep), name: NSWorkspace.willSleepNotification, object: nil)
    workspaceCenter.addObserver(self, selector: #selector(systemDidWake), name: NSWorkspace.didWakeNotification, object: nil)
  }

  /// Hides the Claude tab, the Codex tab and their pins when launch detection's search found no CLI for them, as after an
  /// uninstall that left the settings or the credentials behind. A search may wait seconds for the login shell, so a tab
  /// is shown until its search ends rather than launch waiting for it. The last tab stays, which with both set up and
  /// neither CLI found is Codex's, since a sign-in says more of what the user has than a settings folder does.
  func hideProvidersNotInstalled() async {
    if providers.available.contains(.claude), await !claude.isInstalled(), providers.hide(.claude) {
      prefs.constrain(to: providers.available)
    }
    if providers.available.contains(.codex), await !codex.isInstalled(), providers.hide(.codex) { prefs.constrain(to: providers.available) }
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
