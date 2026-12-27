import Foundation

/// Reads Claude usage by asking Claude Code, the CLI the user installed or the copy the Claude app keeps, which gets it with
/// the login it holds and renews (see `ClaudeCode`).
struct ClaudeUsageProvider: UsageProviding {
  let provider = Provider.claude
  /// Finds `claude`: the one `AppDependencies` builds in the app, on a fixture of a test's own in tests.
  let resolver: ClaudeCode.Resolver
  /// Where the sign-in script is written: the temporary directory in the app, a directory of its own in a test.
  let scriptDirectory: URL
  /// Opens the sign-in script as Finder would, which is in Terminal, and says whether it did.
  let open: @MainActor @Sendable (_ file: URL) -> Bool
  /// Hard ceiling for one exchange with Claude Code: spawn, a renewal of the login when it is due, and the answer.
  var timeout: TimeInterval = 30

  /// One `claude` that cannot be started, ends without answering or does not know the request leaves the next to be asked:
  /// an old or broken install would otherwise hide the Claude app's working copy. Any other failure would only repeat, and
  /// a second `claude` asked after one that took too long would put the same request to Anthropic again, so those end the
  /// fetch.
  func fetch() async throws -> UsageSnapshot {
    let binaries = await resolver.binaries()
    if binaries.isEmpty { resolver.log("[claude] no claude in \(resolver.searchedFolders)") }
    var refusal = UsageError.claudeUnavailable
    for binary in binaries {
      do { return try await usage(through: binary) } catch UsageError.claudeUnavailable {
        resolver.log("[claude] \(binary.path) did not answer")
      } catch UsageError.claudeUnsupported {
        resolver.log("[claude] \(binary.path) does not know the request for usage")
        refusal = .claudeUnsupported
      }
    }
    throw refusal
  }

  /// Claude Code calls an answer a success even when it could not reach Anthropic: it then repeats what it last knew, or
  /// gives no `rate_limits` at all. What it repeats is whole while it is under about a minute old, which is current enough
  /// to be a reading, and comes without `limits` once it is older. Taken as a reading, that would show old spend as current
  /// and drop every limit, so only an answer with `limits` is one.
  private func usage(through binary: URL) async throws -> UsageSnapshot {
    let answer: UsageAnswer = try await ask(binary, ClaudeCode.usageRequest)
    guard let usage = answer.rateLimits, usage.limits != nil else {
      guard let hasPlan = answer.rateLimitsAvailable else { throw UsageError.badResponse }
      if !hasPlan { throw UsageError.notSignedIn }
      // A sign-in that has ended still counts as one here, so the difference has to be asked for.
      throw await signInState()?.problem ?? UsageError.claudeNoReading
    }
    // Every field is optional and a limit of an unknown kind is skipped, so an answer whose kinds of limit were
    // renamed and that carries no spend either still decodes, to a reading with nothing in it. Taken as a reading, it
    // would drop the last numbers and show the tab as loading, with nothing in the log to say why.
    let snapshot = usage.snapshot(now: Date())
    guard !snapshot.metrics.isEmpty else { throw UsageError.badResponse }
    return snapshot
  }

  func signInState() async -> SignInState? { await readSignIn()?.signIn.state(at: Date()) }

  /// Signs in with a `claude` that answers, so a broken install cannot be the one Terminal is given.
  var startSignIn: (@Sendable () async throws -> Void)? {
    {
      guard let binary = await readSignIn()?.binary else { throw UsageError.claudeUnavailable }
      let script = try ClaudeCode.writeSignInScript(running: binary, in: scriptDirectory)
      guard await open(script) else { throw UsageError.signInNotOpened }
    }
  }

  /// The sign-in, and the `claude` that told of it. All of them use the same one, but an older `claude` does not say when it
  /// ends, so its answer stands only when no other does.
  private func readSignIn() async -> (binary: URL, signIn: ClaudeCode.SignIn)? {
    var undated: (binary: URL, signIn: ClaudeCode.SignIn)?
    for binary in await resolver.binaries() {
      guard let signIn: ClaudeCode.SignIn = try? await ask(binary, ClaudeCode.signInRequest) else { continue }
      if !signIn.loggedIn || signIn.loginExpiresAt != nil { return (binary, signIn) }
      undated = undated ?? (binary, signIn)
    }
    return undated
  }

  /// npm installs `claude` as a launcher that needs `node`, so it runs with the `PATH` codex does.
  private func ask<Answer: Decodable & Sendable>(_ binary: URL, _ request: RPCRequest) async throws -> Answer {
    let searchPath = CodexUsageProvider.searchPath(
      for: binary.path, binDirectories: resolver.roots.binDirectories, inherited: ProcessInfo.processInfo.environment["PATH"])
    let exchange = RPCExchange<Answer>(binary: binary.path, request: request, searchPath: searchPath, log: resolver.log, beforeLaunch: nil)
    return try await exchange.run(timeout: timeout)
  }
}

// MARK: - Wire format

/// Claude Code's answer to `ClaudeCode.usageRequest`.
private struct UsageAnswer: Decodable, Sendable {
  /// Whether there is a plan to have usage of: false when signed out, or signed in with an API key.
  let rateLimitsAvailable: Bool?
  /// What Anthropic answered Claude Code; nil when nothing could be fetched.
  let rateLimits: UsageResponse?

  enum CodingKeys: String, CodingKey {
    case rateLimitsAvailable = "rate_limits_available"
    case rateLimits = "rate_limits"
  }

  /// `rate_limits` is always sent, as null when there is nothing, so an answer without the key has changed shape. Decoded as
  /// an optional rather than if present, null is nil and a missing key fails, or it would pass for nothing fetched.
  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    rateLimitsAvailable = try container.decodeIfPresent(Bool.self, forKey: .rateLimitsAvailable)
    rateLimits = try container.decode(UsageResponse?.self, forKey: .rateLimits)
  }
}

/// The subset of Anthropic's usage response we render. It holds more
/// (per-model duplicates, daily breakdowns); we read the normalised `limits[]` array plus
/// `spend`, which together cover session, weekly, per-model (incl. Fable) and dollars.
private struct UsageResponse: Decodable, Sendable {
  /// Nil in what Claude Code repeats from a cache more than about a minute old when it cannot fetch.
  let limits: [Limit]?
  let spend: Spend?

  struct Limit: Decodable, Sendable {
    let kind: String?
    let percent: Double?
    let severity: String?
    let resetsAt: String?
    let scope: Scope?

    enum CodingKeys: String, CodingKey {
      case kind
      case percent
      case severity
      case resetsAt = "resets_at"
      case scope
    }
    struct Scope: Decodable, Sendable {
      let model: Model?
      struct Model: Decodable, Sendable {
        let displayName: String?

        enum CodingKeys: String, CodingKey { case displayName = "display_name" }
      }
    }
  }

  struct Spend: Decodable, Sendable {
    let used: Money?
    let limit: Money?
    let percent: Double?
    let severity: String?
    struct Money: Decodable, Sendable {
      let amountMinor: Int?
      let currency: String?
      let exponent: Int?

      enum CodingKeys: String, CodingKey {
        case amountMinor = "amount_minor"
        case currency
        case exponent
      }
    }
  }

  func snapshot(now: Date) -> UsageSnapshot {
    var metrics = (limits ?? []).compactMap(Self.metric(from:))
    if let spend, let metric = Self.metric(from: spend) { metrics.append(metric) }
    return UsageSnapshot(metrics: metrics, updatedAt: now)
  }

  private static func metric(from limit: Limit) -> DisplayMetric? {
    let percent = Int((limit.percent ?? 0).rounded())
    let severity = Severity(apiValue: limit.severity)
    let resetsAt = limit.resetsAt.flatMap(ClaudeCode.parseDate)
    let fraction = Double(percent) / 100
    switch limit.kind {
    case "session":
      return DisplayMetric(
        id: Provider.claude.metricID("session"), provider: .claude, title: "Session (5-hour)", symbolName: MetricKind.session.symbolName,
        barText: "\(percent)%", valueText: "\(percent)% used", fraction: fraction, severity: severity, resetsAt: resetsAt)
    case "weekly_all":
      return DisplayMetric(
        id: Provider.claude.metricID("weekly"), provider: .claude, title: "Weekly (all models)", symbolName: MetricKind.window.symbolName,
        barText: "\(percent)%", valueText: "\(percent)% used", fraction: fraction, severity: severity, resetsAt: resetsAt)
    case "weekly_scoped":
      let name = limit.scope?.model?.displayName ?? "Model"
      return DisplayMetric(
        id: Provider.claude.metricID("model:\(name)"), provider: .claude, title: "\(name) (weekly)",
        symbolName: MetricKind.model.symbolName, barText: "\(percent)%", valueText: "\(percent)% used", fraction: fraction,
        severity: severity, resetsAt: resetsAt)
    default: return nil
    }
  }

  private static func metric(from spend: Spend) -> DisplayMetric? {
    guard let used = spend.used else { return nil }
    let currency = used.currency ?? "USD"
    let percent = Int((spend.percent ?? 0).rounded())
    let usedText = Money.string(amount(used), currency: currency, fractionDigits: used.exponent ?? 2)
    let barText = Money.string(amount(used), currency: currency, fractionDigits: 0)
    var valueText = usedText
    if let limitMoney = spend.limit {
      let limitText = Money.string(amount(limitMoney), currency: limitMoney.currency ?? currency, fractionDigits: limitMoney.exponent ?? 2)
      valueText = "\(usedText) / \(limitText) · \(percent)%"
    }
    return DisplayMetric(
      id: Provider.claude.metricID("spend"), provider: .claude, title: "Extra usage", symbolName: MetricKind.money.symbolName,
      barText: barText, valueText: valueText, fraction: spend.percent.map { $0 / 100 }, severity: Severity(apiValue: spend.severity),
      resetsAt: nil)
  }

  private static func amount(_ money: Spend.Money) -> Double { Double(money.amountMinor ?? 0) / pow(10, Double(money.exponent ?? 2)) }
}

/// Formats a currency amount for both the compact menu-bar text and the detailed menu line.
enum Money {
  static func string(_ amount: Double, currency: String, fractionDigits: Int) -> String {
    let formatter = NumberFormatter()
    formatter.numberStyle = .currency
    formatter.currencyCode = currency
    formatter.maximumFractionDigits = fractionDigits
    formatter.minimumFractionDigits = fractionDigits
    return formatter.string(from: NSNumber(value: amount)) ?? "\(currency) \(amount)"
  }
}
