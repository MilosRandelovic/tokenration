import Foundation

/// A usage source TokenRation can read. Deliberately a closed set — the app is not a
/// general multi-provider framework.
enum Provider: String, CaseIterable, Sendable {
  case claude
  case codex
  case grok

  var displayName: String {
    switch self {
    case .claude: "Claude"
    case .codex: "Codex"
    case .grok: "Grok"
    }
  }

  /// The launch's one detection: the providers set up on this Mac, in a stable order. Grok needs its sign-in and a
  /// `grok` to run, except that a sign-in alone counts when nothing else is set up, so the panel says what is wrong
  /// with Grok rather than falling back to Claude. Codex counts whenever its credentials exist; the app hides it
  /// later if the search finds no codex (see `CodexUsageProvider.detectSetUp()`). Filesystem checks: when Codex's
  /// credentials exist, Codex's check also starts a search for codex in the background, which may ask the login
  /// shell, within the bound that `CodexBinary.loginShellDeadline` documents, because codex on a `PATH` only a
  /// shell profile sets is findable no other way. Asking runs the user's login profile, so this runs once,
  /// where the app is wired together. Never itself prompts for Keychain access. `home` is where the Claude
  /// check looks for Claude Code's `.claude` directory and the Grok check for Grok Build, which Homebrew may have
  /// linked in `binDirectories`, and `codex` runs Codex's check, `detectSetUp()`. The app passes its roots' home and bin directories, and a provider on `AppDependencies.codexResolver`,
  /// the resolver every fetch uses; a test passes a fixture home and its own.
  static func detectAll(home: URL, binDirectories: [URL], codex: CodexUsageProvider, log: (_ message: String) -> Void) -> [Provider] {
    let grokIsSignedIn = GrokUsageProvider.isSignedIn(home: home)
    let grok = GrokUsageProvider.installedBinary(home: home, binDirectories: binDirectories)
    if grokIsSignedIn, grok == nil {
      let looked = GrokUsageProvider.binaries(home: home, binDirectories: binDirectories).map(\.path).joined(separator: ", ")
      log("[grok] detection: signed in, but no grok at \(looked)")
    }
    let detected = allCases.filter { provider in
      switch provider {
      case .claude:
        // Claude Code's config directory; the token itself lives in the Keychain, which we
        // deliberately don't touch until an actual fetch.
        FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude").path)
      case .codex: codex.detectSetUp()
      case .grok: grokIsSignedIn && grok != nil
      }
    }
    return detected.isEmpty && grokIsSignedIn ? [.grok] : detected
  }

  /// Namespaced metric id, e.g. `claude:session`, `codex:model:bengalfox`.
  func metricID(_ suffix: String) -> String { "\(rawValue):\(suffix)" }

  /// The metric pinned by default for this provider: Claude's session, and Codex's and Grok's long window, which every
  /// plan has.
  var defaultMetricID: String {
    switch self {
    case .claude: metricID("session")
    case .codex, .grok: metricID("window")
    }
  }

  /// The provider a namespaced metric id belongs to, or nil if it isn't one of ours.
  static func owning(metricID: String) -> Provider? {
    guard let prefix = metricID.split(separator: ":").first else { return nil }
    return Provider(rawValue: String(prefix))
  }
}

/// What a metric measures, independent of provider, which is what its glyph shows.
enum MetricKind: Sendable {
  /// A window shorter than a day: Claude's 5-hour, and Codex's by its duration, whichever slot it arrives in.
  case session
  /// A longer window (weekly).
  case window
  /// A per-model limit.
  case model
  /// Spend or credits.
  case money

  /// The glyph for this kind, the same for every provider, so a glyph always means one kind of limit. The menu bar
  /// names the provider beside it instead, when the pins span more than one.
  var symbolName: String {
    switch self {
    case .session: "clock"
    case .window: "calendar"
    case .model: "cpu"
    case .money: "dollarsign.circle"
    }
  }
}
