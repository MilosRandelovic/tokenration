import Foundation
import Network
import Observation
import UsageState

/// Owns the current reading and the polling loop. `@Observable` so the SwiftUI panel
/// re-renders on change; also fires `onChange` so the AppKit status-bar buttons refresh.
///
/// Request discipline is the point of this class. Each usage endpoint is shared with the provider's own
/// CLI, and Claude's throttles hard, so **every** path to a request funnels through `refresh(trigger:)`,
/// which enforces, in order: an active rate-limit deadline, a minimum gap since the last
/// attempt, and network availability. The deadline, failure count and last-attempt time are
/// persisted, so relaunches and repeated system wakes can't bypass a backoff that's in force.
/// Every decision is logged (see `Log`).
@Observable @MainActor final class UsageModel {
  private(set) var snapshot: UsageSnapshot = .placeholder
  private(set) var lastError: String?
  /// True when the last attempt failed for a reason only a sign-in can fix. Distinct from
  /// being throttled or offline, where waiting is the whole remedy — so the menu bar can ask
  /// for attention in one case and stay quiet in the other.
  private(set) var needsSignIn = false
  /// The sign-in as last read, by `refreshSignInState()` or after a failure that records a hold on it, against which a
  /// hold's recorded fingerprint is compared.
  private var currentSignInFingerprint: String?
  /// When the sign-in ends, as last read by `refreshSignInState()`.
  private var signInEnds: Date?
  private(set) var isRefreshing = false
  /// Set while the usage endpoint is throttling us; the date is when we'll next retry.
  private(set) var rateLimitedUntil: Date?
  private(set) var isOffline = false

  @ObservationIgnored var onChange: (@MainActor () -> Void)?
  @ObservationIgnored private let provider: any UsageProviding
  @ObservationIgnored private let baseInterval: TimeInterval
  @ObservationIgnored private var loopTask: Task<Void, Never>?
  /// Watches for the sign-in the user was sent to make.
  @ObservationIgnored private var signInWatch: Task<Void, Never>?
  @ObservationIgnored private let network: any NetworkMonitoring
  @ObservationIgnored private let defaults: UserDefaults

  /// No two attempts within this window, whatever triggered them (launch, wake, reconnect,
  /// panel open, loop). This is the backstop that makes wake storms harmless. Internal so a test can name it.
  static let minimumGap: TimeInterval = 120
  /// Wait after a failure: 1m, 2m, 4m … capped at 30m.
  private static let firstBackoff: TimeInterval = 60
  private static let maxBackoff: TimeInterval = 30 * 60
  /// Minimum wait after a 429, even if the server suggests sooner: 15m, 30m … capped at 2h.
  private static let rateLimitFloor: TimeInterval = 15 * 60
  private static let maxRateLimitWait: TimeInterval = 2 * 60 * 60
  /// A missing sign-in needs user action, so check back rarely.
  private static let authRetryInterval: TimeInterval = 15 * 60
  /// While offline we don't attempt at all; reconnecting triggers a refresh.
  private static let offlineRetryInterval: TimeInterval = 5 * 60
  /// Default cadence between successful polls; published in the state file so readers can
  /// judge staleness.
  static let defaultInterval: TimeInterval = 5 * 60

  /// Persisted keys are per-provider: Claude and Codex have independent budgets, so one
  /// being throttled must never stall or reset the other.
  @ObservationIgnored private let deadlineKey: String
  /// Deadline covering **every** kind of failure, not just 429s. Without this, an auth or
  /// network backoff lived only as a sleep in the polling task, so a sleep/wake cycle or a
  /// relaunch discarded a 15–30 minute hold-off and fell back to the 120s minimum gap.
  @ObservationIgnored private let nextAttemptKey: String
  @ObservationIgnored private let failuresKey: String
  @ObservationIgnored private let lastAttemptKey: String
  @ObservationIgnored private let heldSignInKey: String

  /// Which source this model polls.
  let source: Provider
  private let logSink: @Sendable (_ message: String) -> Void

  /// `network` says whether this Mac is offline: a `SystemNetworkMonitor` in the app, a stand-in in tests, so a
  /// test's outcome never depends on the network of the Mac that runs it. `log` receives each line already
  /// prefixed with the provider: the app's log in production, a sink in tests so the suite never writes the user's.
  init(
    provider: any UsageProviding, baseInterval: TimeInterval = UsageModel.defaultInterval, defaults: UserDefaults, restoring: UsageState?,
    network: any NetworkMonitoring, log sink: @escaping @Sendable (_ message: String) -> Void
  ) {
    self.provider = provider
    self.baseInterval = baseInterval
    self.defaults = defaults
    self.network = network
    self.source = provider.provider
    self.logSink = sink
    let suffix = provider.provider.rawValue
    self.deadlineKey = "rateLimitedUntil.\(suffix)"
    self.nextAttemptKey = "nextAttemptAt.\(suffix)"
    self.failuresKey = "consecutiveFailures.\(suffix)"
    self.lastAttemptKey = "lastAttemptAt.\(suffix)"
    self.heldSignInKey = "rejectedCredential.\(suffix)"
    // Restore any backoff that was in force when we last ran.
    let legacyDeadline = defaults.object(forKey: deadlineKey) as? Date
    if let legacyDeadline, legacyDeadline > Date() { rateLimitedUntil = legacyDeadline }
    // Builds before `nextAttemptAt` existed persisted only `rateLimitedUntil`. Carry such a
    // deadline forward, otherwise upgrading mid-throttle would drop the hold-off to the
    // 120s minimum gap and fetch early against an endpoint that is still rate-limiting us.
    let storedNext = defaults.object(forKey: nextAttemptKey) as? Date
    if let legacyDeadline, legacyDeadline > (storedNext ?? .distantPast) { defaults.set(legacyDeadline, forKey: nextAttemptKey) }
    if let next = defaults.object(forKey: nextAttemptKey) as? Date, next > Date() {
      log("launch: backoff restored, \(Int(next.timeIntervalSinceNow))s remaining")
    }
    // Show the last known numbers straight away; the fetch that follows replaces them.
    if let stored = restoring?.providers.first(where: { $0.provider == source.rawValue }), let restored = UsageSnapshot(restoring: stored) {
      snapshot = restored
      log("restored last reading (\(Int(Date().timeIntervalSince(restored.updatedAt)))s old)")
    }
    startNetworkMonitor()
  }

  /// Ask the provider whether its sign-in is usable, and reflect that immediately.
  ///
  /// Called at start-up because a restored backoff carries the wait but not the reason: without
  /// this the menu bar would show stale numbers under a normal glyph until the next attempt
  /// failed, which can be a quarter of an hour away.
  func refreshSignInState() async {
    guard let state = await provider.signInState() else { return }
    // A sign-in that a fetch was refused with is no better for looking sound: one with no plan behind it, such as an API
    // key, has no usage to give. `needsSignIn` is not stored, so after a relaunch this holds only from the next attempt.
    let isMissing = state.problem != nil || (needsSignIn && state.fingerprint == heldSignInFingerprint)
    let changed = isMissing != needsSignIn || state.fingerprint != currentSignInFingerprint || state.ends != signInEnds
    // Only set the message, never clear one for a sign-in that merely looks fine: an unrelated failure — a throttle, a
    // bad response — is still the last thing that actually happened, and a successful fetch clears it anyway.
    if let problem = state.problem { lastError = problem.errorDescription }
    guard changed else { return }
    needsSignIn = isMissing
    currentSignInFingerprint = state.fingerprint
    signInEnds = state.ends
    // A new sign-in ends a sign-in hold, so the message of the failure behind it goes too.
    if !isMissing, signInReplacedSinceHold { lastError = nil }
    onChange?()
  }

  // MARK: - Signing in

  /// What the panel says about the sign-in, beside a button that starts one.
  enum SignInOffer: Equatable {
    /// There is no usable sign-in, which `lastError` already says.
    case missing
    /// The sign-in still works but ends by this date, whatever it is used for until then.
    case ending(Date)
  }

  /// How long before a sign-in's latest end the panel offers a new one. Claude Code gives a sign-in two dates three days
  /// apart to end between and reports the later one, so this is about two days before the earlier.
  static let signInWarning: TimeInterval = 5 * 86400

  /// What to offer at `now`, or nil when the sign-in is fine or the provider has no sign-in to start.
  func signInOffer(at now: Date) -> SignInOffer? {
    guard provider.startSignIn != nil else { return nil }
    if needsSignIn { return .missing }
    guard let signInEnds, signInEnds.timeIntervalSince(now) < Self.signInWarning else { return nil }
    return .ending(signInEnds)
  }

  /// Starts the provider's own sign-in and then watches for it to be made, for about ten minutes, so the numbers come back
  /// without the user returning to the panel. Once it is made the poll loop starts over, and its first attempt passes the
  /// guards in `refresh` like any other. Asked again, it starts the sign-in again.
  func signIn(checkingEvery interval: Duration = .seconds(10)) {
    guard let startSignIn = provider.startSignIn else { return }
    signInWatch?.cancel()
    signInWatch = Task { [weak self] in
      guard let self else { return }
      let before = currentSignInFingerprint
      do { try await startSignIn() } catch {
        // Cancelled while still asking the CLI, by a second click or by `stop()`: that says nothing of the CLI.
        guard !Task.isCancelled else { return }
        log("could not start a sign-in: \(error.localizedDescription)")
        lastError = error.localizedDescription
        onChange?()
        return
      }
      log("sign-in started")
      for _ in 0..<60 {
        try? await Task.sleep(for: interval)
        guard !Task.isCancelled else { return }
        await refreshSignInState()
        guard !Task.isCancelled else { return }
        // Starting the loop over cancels a fetch it has in flight, so that waits for the next check.
        guard !needsSignIn, currentSignInFingerprint != before, !isRefreshing else { continue }
        log("signed in")
        // `stop()` cancels this very task, which is harmless: `start()` makes tasks of its own, and this one returns next.
        stop()
        start()
        return
      }
      log("no sign-in was made")
    }
  }

  /// Log with the provider name, so a log every provider shares stays readable.
  private func log(_ message: String) { logSink("[\(source.rawValue)] \(message)") }

  // MARK: - Persisted state

  private var consecutiveFailures: Int {
    get { defaults.integer(forKey: failuresKey) }
    set { defaults.set(newValue, forKey: failuresKey) }
  }

  private var lastAttemptAt: Date? {
    get { defaults.object(forKey: lastAttemptKey) as? Date }
    set { defaults.set(newValue, forKey: lastAttemptKey) }
  }

  /// When the next attempt is allowed, for any reason. This is the guard; `rateLimitedUntil`
  /// only records that the cause was a 429, so the UI can say so.
  private var nextAttemptAt: Date? {
    get { defaults.object(forKey: nextAttemptKey) as? Date }
    set { if let newValue { defaults.set(newValue, forKey: nextAttemptKey) } else { defaults.removeObject(forKey: nextAttemptKey) } }
  }

  private func setRateLimited(until date: Date?) {
    rateLimitedUntil = date
    if let date { defaults.set(date, forKey: deadlineKey) } else { defaults.removeObject(forKey: deadlineKey) }
  }

  /// Record a backoff that survives stop/start and relaunch.
  private func holdOff(_ seconds: TimeInterval) { nextAttemptAt = Date().addingTimeInterval(seconds) }

  /// The fingerprint of the sign-in behind the failure that caused the hold, recorded only for a sign-in hold: one that a
  /// new sign-in ends, after an error whose `UsageError.mayNeedSignIn` is true. A 429 hold never carries one and is never
  /// cut short.
  private var heldSignInFingerprint: String? {
    get { defaults.string(forKey: heldSignInKey) }
    set { if let newValue { defaults.set(newValue, forKey: heldSignInKey) } else { defaults.removeObject(forKey: heldSignInKey) } }
  }

  /// Records the sign-in behind the failure just met when a new one may end the hold after it, and none otherwise. The
  /// cache follows the reading the hold was recorded from: against an older one `heldUntil` would call the hold over while
  /// `refresh` still refuses. A failure that records none leaves the cache alone, since filling an empty one would look like
  /// a change of sign-in to the watch in `signIn(checkingEvery:)`.
  private func recordHeldSignIn(newSignInMayEndHold: Bool) async {
    heldSignInFingerprint = newSignInMayEndHold ? await provider.signInState()?.fingerprint : nil
    currentSignInFingerprint = heldSignInFingerprint ?? currentSignInFingerprint
  }

  private func clearBackoff() {
    setRateLimited(until: nil)
    nextAttemptAt = nil
    heldSignInFingerprint = nil
  }

  // MARK: - Loop

  func start() {
    guard loopTask == nil else { return }
    log("poll loop started")
    // Independent of the poll loop, which may be held off for a long time before it runs.
    Task { await refreshSignInState() }
    loopTask = Task { [weak self] in
      while !Task.isCancelled {
        guard let self else { return }
        let wait = await self.refresh(trigger: "loop")
        self.log("next attempt in \(Int(wait))s")
        try? await Task.sleep(for: .seconds(wait))
      }
    }
  }

  func stop() {
    signInWatch?.cancel()
    guard loopTask != nil else { return }
    log("poll loop stopped")
    loopTask?.cancel()
    loopTask = nil
  }

  /// When the next attempt is allowed, or nil when one may be made now.
  ///
  /// `rateLimitedUntil` covers only the 429 case; a hold after an auth failure or a general
  /// error is just as binding, and a refresh asked for during either is refused. The UI needs
  /// the effective deadline so it can stop offering an action that cannot happen.
  var heldUntil: Date? {
    // The two deadlines `refresh` refuses on, not just the throttle: an auth or error backoff
    // binds the same way, and so does the minimum gap since the last attempt — including one
    // that succeeded. Miss either and the button takes a click it cannot act on. Its third
    // guard, being offline, has no deadline to report; the panel reads `isOffline` for it instead.
    //
    // The exception is a sign-in hold once there is a new sign-in. `refresh` cuts it short the
    // moment there is one, so reporting it here would refuse a click that would have worked, for
    // the rest of the wait. The 429 and minimum-gap deadlines are unaffected; neither is escapable.
    let backoffEnds = signInReplacedSinceHold ? nil : nextAttemptAt
    let gapEnds = lastAttemptAt.map { $0.addingTimeInterval(Self.minimumGap) }
    let deadline = [backoffEnds, rateLimitedUntil, gapEnds].compactMap { $0 }.max()
    guard let deadline, deadline > Date() else { return nil }
    return deadline
  }

  /// Whether the hold in force is a sign-in hold whose sign-in has since been replaced — the
  /// synchronous twin of `signInReplaced()`, reading the cached `currentSignInFingerprint`
  /// because the UI reads this during layout and cannot await.
  /// False until that cache is populated, so a launch never enables the button on a guess.
  private var signInReplacedSinceHold: Bool {
    guard let rejected = heldSignInFingerprint, let current = currentSignInFingerprint else { return false }
    return rejected != current
  }

  /// True when the last reading is old enough to be worth refreshing on demand.
  func isStale(olderThan age: TimeInterval = 60) -> Bool { Date().timeIntervalSince(snapshot.updatedAt) > age }

  /// Attempt one fetch. Returns how many seconds to wait before the next attempt.
  /// `trigger` is recorded in the log so bursts can be traced to their source.
  @discardableResult func refresh(trigger: String) async -> TimeInterval {
    guard !isRefreshing else {
      log("skip (\(trigger)): a fetch is already in flight")
      return baseInterval
    }

    // 1. An active backoff deadline wins over everything — poking a throttled endpoint
    //    extends the penalty, and re-hammering a failing one is pointless. This is
    //    persisted, so a relaunch or sleep/wake cycle can't shorten it.
    // The later of the two deadlines wins: `rateLimitedUntil` is also what older builds
    // persisted, so this is belt-and-braces alongside `init`'s migration of it to `nextAttemptAt`.
    let effectiveDeadline = [nextAttemptAt, rateLimitedUntil].compactMap { $0 }.max()
    if let until = effectiveDeadline {
      if until > Date() {
        // The sign-in changed since the failure: that ends a sign-in hold, so attempt now rather
        // than sitting out the rest of it. A 429 — the server asking for quiet — still holds.
        if await signInReplaced() {
          log("the sign-in changed since the failure — attempting now")
          clearBackoff()
          consecutiveFailures = 0
        } else {
          let remaining = until.timeIntervalSinceNow
          let reason = rateLimitedUntil != nil ? "rate-limited" : "backing off"
          log("skip (\(trigger)): \(reason), \(Int(remaining))s remaining")
          return remaining
        }
      } else {
        clearBackoff()
      }
    }

    // 2. Never two attempts inside the minimum gap, however they were triggered. This is
    //    what stops repeated wakes or relaunches from turning into a burst.
    if let last = lastAttemptAt {
      let elapsed = Date().timeIntervalSince(last)
      if elapsed >= 0, elapsed < Self.minimumGap {
        let remaining = Self.minimumGap - elapsed
        log("skip (\(trigger)): only \(Int(elapsed))s since last attempt")
        return remaining
      }
    }

    // 3. No network path: don't spend an attempt. Reconnecting triggers a refresh.
    if isOffline {
      log("skip (\(trigger)): offline")
      return Self.offlineRetryInterval
    }

    isRefreshing = true
    lastAttemptAt = Date()
    onChange?()
    defer {
      isRefreshing = false
      onChange?()
    }

    log("fetch (\(trigger))")
    do {
      snapshot = try await provider.fetch()
      lastError = nil
      needsSignIn = false
      clearBackoff()
      consecutiveFailures = 0
      let summary = snapshot.metrics.map { "\($0.id)=\($0.barText)" }.joined(separator: " ")
      log("ok: \(summary)")
      return jittered(baseInterval)
    } catch let UsageError.rateLimited(retryAfter) {
      consecutiveFailures += 1
      let floor = min(Self.rateLimitFloor * pow(2, Double(consecutiveFailures - 1)), Self.maxRateLimitWait)
      // Retry-After is a hard lower bound: jitter only the local floor, so a negative
      // jitter can never schedule us earlier than the server asked.
      let wait = max(retryAfter ?? 0, jittered(floor))
      setRateLimited(until: Date().addingTimeInterval(wait))
      holdOff(wait)
      heldSignInFingerprint = nil
      lastError = "Rate limited"
      needsSignIn = false
      log(
        "HTTP 429 (retry-after \(retryAfter.map { String(Int($0)) } ?? "none"), "
          + "failures \(consecutiveFailures)) — holding off \(Int(wait))s")
      return wait
    } catch let error as UsageError where error.isMissingSignIn {
      consecutiveFailures += 1
      setRateLimited(until: nil)
      lastError = error.errorDescription
      needsSignIn = true
      let wait = jittered(Self.authRetryInterval)
      holdOff(wait)
      await recordHeldSignIn(newSignInMayEndHold: true)
      log("no usable sign-in — retrying in \(Int(wait))s")
      return wait
    } catch {
      consecutiveFailures += 1
      setRateLimited(until: nil)
      lastError = error.localizedDescription
      needsSignIn = false
      let wait = jittered(min(Self.firstBackoff * pow(2, Double(consecutiveFailures - 1)), Self.maxBackoff))
      holdOff(wait)
      await recordHeldSignIn(newSignInMayEndHold: (error as? UsageError)?.mayNeedSignIn == true)
      log("error (failures \(consecutiveFailures)): \(error.localizedDescription) " + "— backing off \(Int(wait))s")
      return wait
    }
  }

  // MARK: - Network

  /// Track connectivity so offline stretches cost nothing, and so regaining a connection
  /// refreshes promptly (still subject to the guards in `refresh`).
  private func startNetworkMonitor() {
    network.start { [weak self] offline in
      guard let self, offline != self.isOffline else { return }
      self.isOffline = offline
      self.log("network \(offline ? "lost" : "available")")
      self.onChange?()
      if !offline { await self.refresh(trigger: "reconnect") }
    }
  }

  /// Whether the sign-in differs from the one behind the failure that caused the hold.
  /// False whenever the hold has no fingerprint, so only a sign-in hold is cut short.
  private func signInReplaced() async -> Bool {
    guard let rejected = heldSignInFingerprint, let current = await provider.signInState()?.fingerprint else { return false }
    return current != rejected
  }

  /// ±10%, so several machines (or a restart storm) don't line up on the same tick.
  private func jittered(_ interval: TimeInterval) -> TimeInterval { interval * Double.random(in: 0.9...1.1) }
}

/// Where a model learns whether this Mac is offline: `TokenRationLive`'s `SystemNetworkMonitor` in the app, a
/// stand-in in tests.
@MainActor package protocol NetworkMonitoring {
  /// Starts reporting whether the Mac is offline, on the main actor: once when reporting starts, then whenever
  /// the network path changes, which can report the same state again.
  func start(reporting update: @escaping @MainActor (_ offline: Bool) async -> Void)
}

/// Whether a network path leaves this Mac offline, the rule `TokenRationLive`'s monitor applies to each path it is
/// given, here so a test can check it without a monitor.
package enum NetworkStatus {
  /// Any path but a satisfied one.
  package static func isOffline(_ status: NWPath.Status) -> Bool { status != .satisfied }
}
