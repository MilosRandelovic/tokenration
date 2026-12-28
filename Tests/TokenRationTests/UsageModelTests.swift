import Foundation
import Network
import UsageState
import UserNotifications
import XCTest
import os

@testable import TokenRation

// MARK: - Network

@MainActor final class NetworkTests: XCTestCase {
  /// Losing the network publishes at once, as the state file is rewritten on a connectivity change. Offline, a
  /// refresh spends no attempt and waits the offline retry; the reconnect that follows refreshes at once rather than waiting out
  /// the offline retry.
  func testOfflineSkipsAndReconnectingRefreshes() async {
    let network = StubNetwork()
    let fetches = Box(0)
    let model = UsageModel(
      provider: StubProvider(provider: .codex) {
        fetches.value += 1
        return snapshot("codex:window")
      }, defaults: makeDefaults(), restoring: nil, network: network, log: discardLog)
    let changes = Box(0)
    model.onChange = { changes.value += 1 }

    await network.report(offline: true)
    XCTAssertTrue(model.isOffline)
    XCTAssertEqual(changes.value, 1, "losing the network publishes at once")
    let wait = await model.refresh(trigger: "test")
    XCTAssertEqual(fetches.value, 0, "an offline refresh makes no attempt")
    XCTAssertEqual(wait, 5 * 60, "it waits the offline retry")

    await network.report(offline: false)
    XCTAssertFalse(model.isOffline)
    XCTAssertEqual(fetches.value, 1, "reconnecting refreshes")
  }

  /// A report that changes nothing does nothing. The first report on a Mac that is online is one, and acting on
  /// it would log a reconnect that never happened and ask for a refresh at every launch.
  func testAReportThatChangesNothingIsIgnored() async {
    let network = StubNetwork()
    let fetches = Box(0)
    let logged = Box<[String]>([])
    let model = UsageModel(
      provider: StubProvider(provider: .codex) {
        fetches.value += 1
        return snapshot("codex:window")
      }, defaults: makeDefaults(), restoring: nil, network: network, log: { logged.value.append($0) })

    await network.report(offline: false)
    XCTAssertFalse(model.isOffline)
    XCTAssertEqual(fetches.value, 0)
    XCTAssertEqual(logged.value, [])
  }

  /// Only a satisfied path is online: an unsatisfied one, or one that needs a connection made first, is offline.
  func testOnlyASatisfiedPathIsOnline() {
    let cases: [(status: NWPath.Status, offline: Bool)] = [(.satisfied, false), (.unsatisfied, true), (.requiresConnection, true)]
    for testCase in cases { XCTAssertEqual(NetworkStatus.isOffline(testCase.status), testCase.offline, "\(testCase.status)") }
  }
}

// MARK: - Holds

@MainActor final class HeldUntilTests: XCTestCase {
  /// A sign-in hold is not reported as a 429 throttle.
  func testSignInHoldIsNotAThrottle() async {
    let model = UsageModel(
      provider: StubProvider(provider: .codex) { throw UsageError.notSignedIn }, defaults: makeDefaults(), restoring: nil,
      network: StubNetwork(), log: discardLog)
    XCTAssertNil(model.heldUntil, "nothing has failed yet")

    await model.refresh(trigger: "test")
    XCTAssertGreaterThan(
      model.heldUntil ?? .distantPast, Date(timeIntervalSinceNow: UsageModel.minimumGap), "a missing sign-in holds the next fetch")
    XCTAssertNil(model.rateLimitedUntil, "a sign-in hold is not a throttle")
  }

  /// A deadline in the past is not a hold: the button must come back when the wait is over.
  func testExpiredDeadlineIsNotAHold() {
    let defaults = makeDefaults()
    defaults.set(Date(timeIntervalSinceNow: -60), forKey: "nextAttemptAt.codex")
    let model = UsageModel(
      provider: StubProvider(provider: .codex) { snapshot("codex:window") }, defaults: defaults, restoring: nil, network: StubNetwork(),
      log: discardLog)
    XCTAssertNil(model.heldUntil)
  }

  /// The minimum gap refuses a manual refresh just as a backoff does — including right after a
  /// successful poll — so the button must be disabled then too.
  func testMinimumGapCountsAsAHold() async {
    let model = UsageModel(
      provider: StubProvider(provider: .codex) { snapshot("codex:window") }, defaults: makeDefaults(), restoring: nil,
      network: StubNetwork(), log: discardLog)
    await model.refresh(trigger: "test")
    XCTAssertNil(model.rateLimitedUntil, "nothing failed")
    XCTAssertNotNil(model.heldUntil, "a refresh inside the gap is refused, so it is a hold")
  }

  /// The wiring, not just the formatter: the tooltip has to ask for the wait form, or a correct
  /// `ResetText.wait` never reaches the button and the hold still reads "in 0m".
  func testTooltipReportsASubMinuteHoldInSeconds() {
    let now = Date()
    XCTAssertEqual(
      UsagePanelView.refreshHelp(refreshing: false, offline: false, heldUntil: now.addingTimeInterval(45), now: now), "Next attempt in 45s")
  }

  /// Offline, `refresh` refuses a click, so the button is unavailable and says why. Being offline wins over a
  /// hold: the wait is for the network, and a reconnect refreshes by itself.
  func testTooltipSaysOffline() {
    let now = Date()
    XCTAssertEqual(UsagePanelView.refreshHelp(refreshing: false, offline: true, heldUntil: nil, now: now), "Offline")
    XCTAssertEqual(UsagePanelView.refreshHelp(refreshing: false, offline: true, heldUntil: now.addingTimeInterval(45), now: now), "Offline")
  }

  /// A sign-in hold ends early for exactly one thing: another sign-in. Once there is one
  /// `refresh` clears the backoff and attempts, so the button has to be offered again — the
  /// regression here left it dead for the rest of a quarter-hour interval after a sign-in.
  func testSpentSignInHoldStopsBeingAHold() async {
    for failure in [UsageError.notSignedIn, .claudeNoReading] {
      let signIn = Box<SignInState?>(SignInState(fingerprint: "read-earlier", problem: nil))
      let defaults = makeDefaults()
      let model = UsageModel(
        provider: StubProvider(provider: .codex, outcome: { throw failure }, signIn: signIn), defaults: defaults, restoring: nil,
        network: StubNetwork(), log: discardLog)

      await model.refreshSignInState()
      signIn.value = SignInState(fingerprint: "rejected-token", problem: nil)
      await model.refresh(trigger: "test")
      // By the time a sign-in hold matters the minimum gap is long past; only the hold is in force.
      defaults.set(Date(timeIntervalSinceNow: -300), forKey: "lastAttemptAt.codex")
      XCTAssertNotNil(model.heldUntil, "\(failure): a sign-in replaced before the failure does not end the hold after it")
      await model.refreshSignInState()
      XCTAssertNotNil(model.heldUntil, "\(failure): the sign-in behind the failure is still the one in use")

      signIn.value = SignInState(fingerprint: "signed-in-again", problem: nil)
      await model.refreshSignInState()

      XCTAssertNil(model.heldUntil, "\(failure): a refresh now would clear the backoff and attempt, so it must be offered")
      XCTAssertNil(model.lastError, "\(failure): the failure was the replaced sign-in's, so its message goes")
    }
  }

  /// A 429 is the server asking for quiet, and signing in again does not change that.
  func testRateLimitHoldSurvivesANewSignIn() async {
    let signIn = Box<SignInState?>(SignInState(fingerprint: "first", problem: nil))
    let defaults = makeDefaults()
    let model = UsageModel(
      provider: StubProvider(provider: .codex, outcome: { throw UsageError.rateLimited(retryAfter: 600) }, signIn: signIn),
      defaults: defaults, restoring: nil, network: StubNetwork(), log: discardLog)

    await model.refresh(trigger: "test")
    defaults.set(Date(timeIntervalSinceNow: -300), forKey: "lastAttemptAt.codex")
    signIn.value = SignInState(fingerprint: "second", problem: nil)
    await model.refreshSignInState()

    XCTAssertNotNil(model.heldUntil, "a throttle is not escaped by signing in again")
  }

  /// A backoff from a failure no sign-in could fix records no fingerprint,
  /// so signing in again must not shorten it — whatever failed had nothing to do with
  /// the sign-in, and unlike a 429 there is no separate deadline to fall back on.
  func testErrorBackoffSurvivesANewSignIn() async {
    struct Unreachable: Error {}
    let signIn = Box<SignInState?>(SignInState(fingerprint: "first", problem: nil))
    let defaults = makeDefaults()
    let model = UsageModel(
      provider: StubProvider(provider: .codex, outcome: { throw Unreachable() }, signIn: signIn), defaults: defaults, restoring: nil,
      network: StubNetwork(), log: discardLog)

    await model.refresh(trigger: "test")
    XCTAssertNil(model.rateLimitedUntil, "a plain failure is not a throttle, so only the backoff holds")
    defaults.set(Date(timeIntervalSinceNow: -300), forKey: "lastAttemptAt.codex")
    signIn.value = SignInState(fingerprint: "second", problem: nil)
    await model.refreshSignInState()

    XCTAssertNotNil(model.heldUntil, "an error backoff is not escaped by signing in again")
    XCTAssertNotNil(model.lastError, "a sound sign-in does not clear a failure that was not the sign-in's")
  }

  /// The comparison needs both fingerprints. Until the sign-in has been read the hold
  /// stands, or a launch would offer a click that `refresh` still refuses.
  func testSignInHoldStandsUntilTheSignInHasBeenRead() async {
    let defaults = makeDefaults()
    let model = UsageModel(
      provider: StubProvider(
        provider: .codex, outcome: { throw UsageError.notSignedIn }, signIn: Box(SignInState(fingerprint: "token", problem: nil))),
      defaults: defaults, restoring: nil, network: StubNetwork(), log: discardLog)

    await model.refresh(trigger: "test")
    defaults.set(Date(timeIntervalSinceNow: -300), forKey: "lastAttemptAt.codex")

    let relaunched = UsageModel(
      provider: StubProvider(provider: .codex) { snapshot("codex:window") }, defaults: defaults, restoring: nil, network: StubNetwork(),
      log: discardLog)
    XCTAssertNotNil(relaunched.heldUntil, "the sign-in has not been read yet")
  }
}

// MARK: - Attention state

@MainActor final class NeedsSignInTests: XCTestCase {
  /// Grok's missing sign-in is handled as Claude's is, on the sign-in backoff and with the warning, but in its own
  /// words: the panel names Grok Build, not Claude Code.
  func testMissingGrokSignInAsksForAttentionInItsOwnWords() async {
    let model = UsageModel(
      provider: StubProvider(provider: .grok) { throw UsageError.grokNotSignedIn }, defaults: makeDefaults(), restoring: nil,
      network: StubNetwork(), log: discardLog)
    let wait = await model.refresh(trigger: "test")
    XCTAssertTrue(model.needsSignIn)
    XCTAssertTrue(model.lastError?.contains("Grok") == true, model.lastError ?? "no error")
    XCTAssertFalse(model.lastError?.contains("Claude") == true, model.lastError ?? "no error")
    XCTAssertGreaterThan(wait, 10 * 60, "on the sign-in backoff")
  }

  /// The model routes `codexUnavailable` to the ordinary backoff, growing with each failure, without asking
  /// for a sign-in: no sign-in fixes a `codex` that is missing or will not start, and the auth interval would
  /// hold it for a quarter of an hour. The sites that throw it are pinned by
  /// `CodexBinaryTests.testBinaryThatCannotStartIsReportedAsCodexUnavailable` and
  /// `testFetchNeverAsksTheLoginShell`.
  func testMissingCodexBinaryIsNotASignInProblem() async throws {
    let defaults = makeDefaults()
    let provider = StubProvider(provider: .codex) { throw UsageError.codexUnavailable }
    let model = UsageModel(provider: provider, defaults: defaults, restoring: nil, network: StubNetwork(), log: discardLog)
    await model.refresh(trigger: "test")

    XCTAssertFalse(model.needsSignIn, "no sign-in fixes a missing binary, so the menu bar must not ask for one")
    let message = model.lastError ?? ""
    XCTAssertTrue(message.contains("Codex"), "the Codex tab must name Codex: \(message)")
    XCTAssertFalse(message.contains("Claude"), "the Codex tab must not name Claude: \(message)")

    // Only the backoff holds once the minimum gap is spent: a minute ±10%, with a second of slack as it counts down.
    defaults.set(Date(timeIntervalSinceNow: -300), forKey: "lastAttemptAt.codex")
    let hold = try XCTUnwrap(model.heldUntil, "the backoff must be persisted like any other failure's").timeIntervalSinceNow
    XCTAssertEqual(hold, 60, accuracy: 7, "a first failure backs off about a minute, not the auth interval")

    // Once it lapses, the next failure waits twice as long, ±10%: the backoff grows rather than repeating.
    defaults.set(Date(timeIntervalSinceNow: -1), forKey: "nextAttemptAt.codex")
    defaults.set(Date(timeIntervalSinceNow: -300), forKey: "lastAttemptAt.codex")
    let second = await model.refresh(trigger: "retry")
    XCTAssertEqual(second, 120, accuracy: 12, "a second failure backs off about two minutes, not a constant interval")

    // A relaunch reads the count back rather than starting over at a minute, and the wait stops growing at half an hour, ±10%.
    defaults.set(20, forKey: "consecutiveFailures.codex")
    defaults.set(Date(timeIntervalSinceNow: -1), forKey: "nextAttemptAt.codex")
    defaults.set(Date(timeIntervalSinceNow: -300), forKey: "lastAttemptAt.codex")
    let relaunched = UsageModel(provider: provider, defaults: defaults, restoring: nil, network: StubNetwork(), log: discardLog)
    let capped = await relaunched.refresh(trigger: "relaunch")
    XCTAssertEqual(capped, 30 * 60, accuracy: 3 * 60, "after many failures a relaunched app backs off half an hour")
  }

  /// A relaunch restores the backoff but not the reason for it, so the state is asked of the
  /// sign-in rather than waited for — otherwise stale numbers sit under a normal glyph until
  /// the next attempt, up to a quarter of an hour later.
  func testSignInStateIsAskedForNotWaitedFor() async {
    let model = UsageModel(
      provider: StubProvider(
        provider: .codex, outcome: { snapshot("codex:window") }, signIn: Box(SignInState(fingerprint: "none", problem: .notSignedIn))),
      defaults: makeDefaults(), restoring: nil, network: StubNetwork(), log: discardLog)
    XCTAssertFalse(model.needsSignIn, "nothing has been asked yet")

    await model.refreshSignInState()
    XCTAssertTrue(model.needsSignIn, "the sign-in answers without an attempt being made")
    XCTAssertEqual(model.lastError, UsageError.notSignedIn.errorDescription, "the panel needs the reason, not just the menu bar's glyph")
  }

  /// And a usable sign-in clears it, so signing in while held off drops the warning.
  func testAUsableSignInClearsTheWarning() async {
    let signIn = Box<SignInState?>(SignInState(fingerprint: "refused", problem: nil))
    let model = UsageModel(
      provider: StubProvider(provider: .codex, outcome: { throw UsageError.notSignedIn }, signIn: signIn), defaults: makeDefaults(),
      restoring: nil, network: StubNetwork(), log: discardLog)
    await model.refresh(trigger: "test")
    XCTAssertTrue(model.needsSignIn)

    await model.refreshSignInState()
    XCTAssertTrue(model.needsSignIn, "the sign-in the fetch was refused with looks sound, as one with no plan does")
    signIn.value = nil
    await model.refreshSignInState()
    XCTAssertTrue(model.needsSignIn, "a sign-in that cannot be read says nothing")

    signIn.value = SignInState(fingerprint: "another", problem: nil)
    await model.refreshSignInState()
    XCTAssertFalse(model.needsSignIn)
  }

  /// Being throttled is not something the user can act on, so it must not raise the warning.
  func testRateLimitDoesNotAskForAttention() async {
    let model = UsageModel(
      provider: StubProvider(provider: .codex) { throw UsageError.rateLimited(retryAfter: 60) }, defaults: makeDefaults(), restoring: nil,
      network: StubNetwork(), log: discardLog)
    await model.refresh(trigger: "test")
    XCTAssertFalse(model.needsSignIn, "a throttle is waited out, not signed into")
  }
}

// MARK: - Signing in

@MainActor final class SignInTests: XCTestCase {
  /// The panel offers a sign-in when there is none, and ahead of the date one ends by, but not weeks ahead, and never for a
  /// provider that has none to start.
  func testSignInIsOfferedWhenItIsNeededOrNearlyOver() async {
    let now = Date()
    let soon = now.addingTimeInterval(4 * 86400)
    let later = now.addingTimeInterval(20 * 86400)
    let cases: [(name: String, problem: UsageError?, ends: Date?, offers: Bool, expected: UsageModel.SignInOffer?)] = [
      ("missing", .notSignedIn, nil, true, .missing), ("ended", .notSignedIn, now.addingTimeInterval(-60), true, .missing),
      ("nearly over", nil, soon, true, .ending(soon)), ("weeks left", nil, later, true, nil), ("no date known", nil, nil, true, nil),
      ("nothing to start", .notSignedIn, soon, false, nil),
    ]
    for testCase in cases {
      let provider = StubProvider(
        provider: .claude, outcome: { snapshot("claude:session") },
        signIn: Box(SignInState(fingerprint: "stub", problem: testCase.problem, ends: testCase.ends)),
        startSignIn: testCase.offers ? { @Sendable in } : nil)
      let model = UsageModel(provider: provider, defaults: makeDefaults(), restoring: nil, network: StubNetwork(), log: discardLog)
      await model.refreshSignInState()
      XCTAssertEqual(model.signInOffer(at: now), testCase.expected, testCase.name)
    }
  }

  /// The numbers come back by themselves once the user has signed in, however long that takes and whatever the wait was
  /// for: no sign-in, or one that ended ahead of its date, which Claude Code reports as having no usage to give. A change
  /// from one unusable sign-in to another is not one that was made.
  func testNumbersReturnOnceTheUserHasSignedIn() async throws {
    let failures: [(failure: UsageError, isMissing: Bool)] = [(.notSignedIn, true), (.claudeNoReading, false)]
    for (failure, isMissing) in failures {
      let defaults = makeDefaults()
      let signIn = Box<SignInState?>(SignInState(fingerprint: "ended", problem: isMissing ? .notSignedIn : nil))
      let logged = Box<[String]>([])
      let provider = StubProvider(
        provider: .claude, outcome: { if signIn.value?.fingerprint == "new" { snapshot("claude:session") } else { throw failure } },
        signIn: signIn, startSignIn: {})
      let model = UsageModel(provider: provider, defaults: defaults, restoring: nil, network: StubNetwork(), log: { logged.append($0) })
      await model.refresh(trigger: "test")
      XCTAssertEqual(model.needsSignIn, isMissing, "\(failure)")
      await model.refreshSignInState()
      // By the time a sign-in is made the minimum gap is long past; only the hold is in force.
      defaults.set(Date(timeIntervalSinceNow: -300), forKey: "lastAttemptAt.claude")

      model.signIn(checkingEvery: .milliseconds(5))
      try await Task.sleep(for: .milliseconds(50))
      if isMissing { signIn.value = SignInState(fingerprint: "none", problem: .notSignedIn) }
      try await Task.sleep(for: .milliseconds(50))
      XCTAssertFalse(logged.value.contains { $0.contains("signed in") }, "\(failure): not signed in yet")

      signIn.value = SignInState(fingerprint: "new", problem: nil)
      for _ in 0..<500 where !model.snapshot.hasData { try await Task.sleep(for: .milliseconds(5)) }
      model.stop()
      XCTAssertTrue(model.snapshot.hasData, "\(failure)")
      XCTAssertNil(model.lastError, "\(failure)")
      XCTAssertTrue(logged.value.contains("[claude] signed in"), "\(failure): \(logged.value)")
    }
  }

  /// A sign-in noticed during a fetch lets it finish: starting the loop over would cancel it and leave its error on show.
  func testASignInNoticedDuringAFetchLetsItFinish() async throws {
    struct SlowProvider: UsageProviding {
      let provider = Provider.claude
      let signIn = Box<SignInState?>(SignInState(fingerprint: "none", problem: .notSignedIn))
      var startSignIn: (@Sendable () async throws -> Void)? { {} }
      func signInState() async -> SignInState? { signIn.value }
      func fetch() async throws -> UsageSnapshot {
        while signIn.value?.fingerprint != "new" { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(100))
        return snapshot("claude:session")
      }
    }
    let provider = SlowProvider()
    let model = UsageModel(provider: provider, defaults: makeDefaults(), restoring: nil, network: StubNetwork(), log: discardLog)
    model.start()
    model.signIn(checkingEvery: .milliseconds(5))
    try await Task.sleep(for: .milliseconds(50))
    provider.signIn.value = SignInState(fingerprint: "new", problem: nil)
    for _ in 0..<500 where !model.snapshot.hasData { try await Task.sleep(for: .milliseconds(5)) }
    model.stop()
    XCTAssertTrue(model.snapshot.hasData, model.lastError ?? "no error")
  }

  /// Stopping the model, as before sleep, ends the watch too, or a sign-in made later would start polling again.
  func testStoppingEndsTheWatchForASignIn() async throws {
    let signIn = Box<SignInState?>(SignInState(fingerprint: "none", problem: .notSignedIn))
    let fetches = Box(0)
    let provider = StubProvider(
      provider: .claude,
      outcome: {
        fetches.value += 1
        return snapshot("claude:session")
      }, signIn: signIn, startSignIn: {})
    let model = UsageModel(provider: provider, defaults: makeDefaults(), restoring: nil, network: StubNetwork(), log: discardLog)
    model.signIn(checkingEvery: .milliseconds(5))
    try await Task.sleep(for: .milliseconds(30))
    model.stop()
    signIn.value = SignInState(fingerprint: "new", problem: nil)
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(fetches.value, 0)
  }

  /// A sign-in that cannot be started says why, instead of a button that does nothing.
  func testASignInThatCannotStartIsReported() async throws {
    let provider = StubProvider(
      provider: .claude, outcome: { snapshot("claude:session") }, startSignIn: { throw UsageError.claudeUnavailable })
    let model = UsageModel(provider: provider, defaults: makeDefaults(), restoring: nil, network: StubNetwork(), log: discardLog)
    model.signIn(checkingEvery: .milliseconds(10))
    for _ in 0..<500 where model.lastError == nil { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertEqual(model.lastError, UsageError.claudeUnavailable.errorDescription)
  }

  /// A start that is cancelled fails as if no Claude Code had answered, which says nothing of the CLI and is not reported.
  func testASignInCancelledWhileStartingIsNotReported() async throws {
    let entered = Flag()
    let returned = Flag()
    let provider = StubProvider(
      provider: .claude, outcome: { snapshot("claude:session") },
      startSignIn: {
        entered.set()
        try? await Task.sleep(for: .seconds(30))
        returned.set()
        throw UsageError.claudeUnavailable
      })
    let model = UsageModel(provider: provider, defaults: makeDefaults(), restoring: nil, network: StubNetwork(), log: discardLog)
    model.signIn()
    for _ in 0..<500 where !entered.isSet { try await Task.sleep(for: .milliseconds(10)) }
    model.stop()
    for _ in 0..<500 where !returned.isSet { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertTrue(returned.isSet, "stopping the model must cancel the start")
    // The model hears of it only after the start has returned, and nothing shows when it has.
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertNil(model.lastError)
  }
}

// MARK: - Backoff persistence · Retry-After as a strict lower bound

@MainActor final class BackoffTests: XCTestCase {
  /// An auth failure must survive stop/start. A backoff held only in the polling task's sleep
  /// is lost when the loop restarts, falling back to the 120s minimum gap.
  func testAuthBackoffSurvivesStopStart() async {
    let defaults = makeDefaults()
    let provider = StubProvider(provider: .codex) { throw UsageError.notSignedIn }
    let model = UsageModel(provider: provider, defaults: defaults, restoring: nil, network: StubNetwork(), log: discardLog)

    let first = await model.refresh(trigger: "test")
    XCTAssertGreaterThan(first, 10 * 60, "a missing sign-in should hold off ~15 minutes")

    // Simulate stop/start: the very next attempt must be refused, not retried.
    model.stop()
    model.start()
    let second = await model.refresh(trigger: "after-restart")
    XCTAssertGreaterThan(second, 10 * 60, "restarting the loop must not discard the auth backoff")
  }

  /// Upgrading mid-throttle: an older build persisted only `rateLimitedUntil.<provider>`.
  /// That deadline must still be honoured, not bypassed after the 120s minimum gap.
  func testLegacyRateLimitDeadlineIsHonouredAfterUpgrade() async {
    let defaults = makeDefaults()
    let future = Date().addingTimeInterval(45 * 60)
    defaults.set(future, forKey: "rateLimitedUntil.codex")  // only the legacy key

    let fetched = Flag()
    let provider = StubProvider(provider: .codex) {
      fetched.set()
      return snapshot("codex:window")
    }
    let model = UsageModel(provider: provider, defaults: defaults, restoring: nil, network: StubNetwork(), log: discardLog)
    let wait = await model.refresh(trigger: "after-upgrade")

    XCTAssertFalse(fetched.isSet, "must not fetch while a legacy 429 deadline is still in force")
    XCTAssertGreaterThan(wait, 30 * 60, "should wait out the stored deadline")
    XCTAssertNotNil(defaults.object(forKey: "nextAttemptAt.codex"), "the legacy deadline should be migrated forward")
  }

  /// Replacing a refused sign-in must end the hold it caused. Without this the panel tells
  /// you to refresh the CLI and then ignores the result for the rest of the interval.
  func testANewSignInEndsTheSignInHold() async {
    let defaults = makeDefaults()
    let signIn = Box<SignInState?>(SignInState(fingerprint: "token-a", problem: nil))
    let reject = Box(true)
    let provider = StubProvider(
      provider: .codex, outcome: { if reject.value { throw UsageError.notSignedIn } else { return snapshot("codex:window") } },
      signIn: signIn)
    let model = UsageModel(provider: provider, defaults: defaults, restoring: nil, network: StubNetwork(), log: discardLog)

    let held = await model.refresh(trigger: "test")
    XCTAssertGreaterThan(held, 120, "a rejection should hold off")

    // Same sign-in: the hold must stand.
    let stillHeld = await model.refresh(trigger: "unchanged")
    XCTAssertGreaterThan(stillHeld, 0)
    XCTAssertNotNil(defaults.object(forKey: "nextAttemptAt.codex"), "an unchanged token must not clear the hold")

    // The CLI writes a new token: the next attempt must go through and succeed.
    signIn.value = SignInState(fingerprint: "token-b", problem: nil)
    reject.value = false
    let afterRefresh = await model.refresh(trigger: "after-cli-refresh")
    XCTAssertGreaterThan(afterRefresh, 60, "a success returns the normal poll interval")
    XCTAssertNil(defaults.object(forKey: "nextAttemptAt.codex"), "a new sign-in should have cleared the hold")
  }

  /// A 429 is the server asking for quiet, not a sign-in problem, so a new sign-in must
  /// not be treated as licence to retry early.
  func testANewSignInDoesNotCutShortARateLimitHold() async {
    let defaults = makeDefaults()
    let signIn = Box<SignInState?>(SignInState(fingerprint: "token-a", problem: nil))
    let provider = StubProvider(provider: .codex, outcome: { throw UsageError.rateLimited(retryAfter: 3600) }, signIn: signIn)
    let model = UsageModel(provider: provider, defaults: defaults, restoring: nil, network: StubNetwork(), log: discardLog)

    let held = await model.refresh(trigger: "test")
    XCTAssertGreaterThan(held, 30 * 60, "a 429 with retry-after should hold for the hour")

    signIn.value = SignInState(fingerprint: "token-b", problem: nil)
    let afterRefresh = await model.refresh(trigger: "after-cli-refresh")
    XCTAssertGreaterThan(afterRefresh, 30 * 60, "a new sign-in must not shorten a rate-limit hold")
  }

  /// Retry-After is a hard floor: jitter must never schedule earlier than the server asked.
  func testRetryAfterIsAStrictLowerBound() async {
    let retryAfter: TimeInterval = 3600  // above the local floor, so jitter is the only risk
    for _ in 0..<200 {
      let defaults = makeDefaults()
      let provider = StubProvider(provider: .codex) { throw UsageError.rateLimited(retryAfter: retryAfter) }
      let model = UsageModel(provider: provider, defaults: defaults, restoring: nil, network: StubNetwork(), log: discardLog)
      let wait = await model.refresh(trigger: "test")
      XCTAssertGreaterThanOrEqual(wait, retryAfter, "never retry before the server's Retry-After")
    }
  }

  /// A 429 that names no wait holds off for the local floor.
  func testRateLimitWithoutRetryAfterHoldsForTheFloor() async {
    let provider = StubProvider(provider: .codex) { throw UsageError.rateLimited(retryAfter: nil) }
    let model = UsageModel(provider: provider, defaults: makeDefaults(), restoring: nil, network: StubNetwork(), log: discardLog)
    let wait = await model.refresh(trigger: "test")
    XCTAssertGreaterThan(wait, 10 * 60, "no Retry-After still holds for the local floor")
  }

  func testRateLimitUsesLocalFloorWhenServerAsksForLess() async {
    let defaults = makeDefaults()
    let provider = StubProvider(provider: .codex) { throw UsageError.rateLimited(retryAfter: 1) }
    let model = UsageModel(provider: provider, defaults: defaults, restoring: nil, network: StubNetwork(), log: discardLog)
    let wait = await model.refresh(trigger: "test")
    XCTAssertGreaterThan(wait, 10 * 60, "a tiny Retry-After must not defeat the local floor")
    XCTAssertNotNil(model.rateLimitedUntil)
  }
}
