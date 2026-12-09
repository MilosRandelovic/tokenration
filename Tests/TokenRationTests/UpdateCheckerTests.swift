import Foundation
import Network
import UsageState
import UserNotifications
import XCTest
import os

@testable import TokenRation

/// Stands in for the notification center: answers `status`, which a request for authorization turns into
/// `statusOnceAsked` when one is given; counts those requests and records the options each asked for; and
/// records each request posted, as the center would have received it, each post failing with `postFailure`
/// while one is set.
private final class StubNotifier: UpdateNotifying {
  struct Message: Equatable, Sendable {
    let title: String
    let body: String
  }

  /// What the center would have received of a request: what it shows, under which identifier, and whether at once.
  struct Delivery: Sendable {
    let identifier: String
    let message: Message
    let isImmediate: Bool
  }

  let status: Box<UNAuthorizationStatus>
  let statusOnceAsked: UNAuthorizationStatus?
  let requests = Box(0)
  let requestedOptions = Box<[UNAuthorizationOptions]>([])
  let delivered = Box<[Delivery]>([])
  let postFailure = Box<(any Error)?>(nil)

  /// The identifier of each request posted.
  var posted: [String] { delivered.value.map(\.identifier) }
  /// What each request posted puts in front of the user.
  var messages: [Message] { delivered.value.map(\.message) }

  init(status: UNAuthorizationStatus, statusOnceAsked: UNAuthorizationStatus? = nil) {
    self.status = Box(status)
    self.statusOnceAsked = statusOnceAsked
  }

  func requestAuthorization(options: UNAuthorizationOptions) async {
    // Recorded before the count, so a test that waits for the count finds the options already there.
    requestedOptions.value.append(options)
    requests.value += 1
    if let statusOnceAsked { status.value = statusOnceAsked }
  }

  func authorizationStatus() async -> UNAuthorizationStatus { status.value }

  func post(_ request: UNNotificationRequest) async throws {
    if let failure = postFailure.value { throw failure }
    delivered.value.append(
      Delivery(
        identifier: request.identifier, message: Message(title: request.content.title, body: request.content.body),
        isImmediate: request.trigger == nil))
  }
}

/// GitHub's answer holding the tap's cask, offering `version`.
private func caskAnswer(_ version: String) -> StubURLProtocol.Handler { StubURLProtocol.respond(200, body: caskOffering(version)) }

// MARK: - Update checking

@MainActor final class UpdateCheckerTests: XCTestCase {
  /// Defaults recording a check that has just succeeded, so a started checker's loop makes no request.
  private func checkedJustNow() -> UserDefaults {
    let defaults = makeDefaults()
    defaults.set(Date(), forKey: UpdateChecker.lastCheckKey)
    return defaults
  }

  /// A checker running `currentVersion`, whose requests `answer` serves and whose announcements `notifier`
  /// takes, logging to `logged`.
  private func makeChecker(
    defaults: UserDefaults = makeDefaults(), answering answer: @escaping StubURLProtocol.Handler = StubURLProtocol.respond(500),
    notifier: StubNotifier = StubNotifier(status: .authorized), currentVersion: String? = "1.0.5", logged: Box<[String]> = Box([])
  ) -> UpdateChecker {
    UpdateChecker(
      defaults: defaults, session: StubURLProtocol.session(answering: answer), notifier: notifier, currentVersion: currentVersion,
      log: { logged.value.append($0) })
  }

  /// Three-part versions must order numerically, not lexically: the whole point of the check is
  /// noticing 0.1.2 while running 0.1.1, and "0.1.10" must beat "0.1.9" rather than lose to it.
  func testVersionOrdering() {
    XCTAssertTrue(UpdateChecker.isNewer("0.1.2", than: "0.1.1"))
    XCTAssertTrue(UpdateChecker.isNewer("0.1.10", than: "0.1.9"))
    XCTAssertTrue(UpdateChecker.isNewer("0.2.0", than: "0.1.99"))
    XCTAssertTrue(UpdateChecker.isNewer("1.0.0", than: "0.9.9"))
    XCTAssertFalse(UpdateChecker.isNewer("0.1.1", than: "0.1.1"))
    XCTAssertFalse(UpdateChecker.isNewer("0.1.1", than: "0.1.2"))
    // A shorter version is the same as one zero-padded, so neither direction is "newer".
    XCTAssertFalse(UpdateChecker.isNewer("0.1", than: "0.1.0"))
    XCTAssertFalse(UpdateChecker.isNewer("0.1.0", than: "0.1"))
    // A part that is not a number counts as zero, on either side.
    XCTAssertFalse(UpdateChecker.isNewer("1.0.beta", than: "1.0.0"))
    XCTAssertTrue(UpdateChecker.isNewer("1.0.1", than: "1.0.beta"))
  }

  /// The release link opens the release of the version the cask offers, the one the cask downloads, rather than the latest
  /// release, which can be newer than the cask; before any check there is no version to link to.
  func testReleaseLinkIsTheCasksVersion() async {
    let checker = makeChecker(answering: caskAnswer("1.0.6"))
    XCTAssertNil(checker.availableUpdate)
    await checker.check()
    XCTAssertEqual(checker.availableUpdate?.version, "1.0.6")
    XCTAssertEqual(checker.availableUpdate?.releaseURL.absoluteString, "https://github.com/MilosRandelovic/tokenration/releases/tag/v1.0.6")
  }

  /// An update is available only when the cask offers a version newer than a running one: none for the same or an older
  /// version, and none in an unbundled build, which has no version to compare.
  func testAnUpdateIsAvailableOnlyForANewerVersionThanTheRunningOne() {
    let defaults = makeDefaults()
    defaults.set("1.0.6", forKey: "offeredCaskVersion")
    for running in [nil, "1.0.6", "1.0.7"] {
      XCTAssertNil(makeChecker(defaults: defaults, currentVersion: running).availableUpdate, running ?? "unbundled")
    }
    let update = makeChecker(defaults: defaults, currentVersion: "1.0.5").availableUpdate
    XCTAssertEqual(update?.version, "1.0.6")
    XCTAssertEqual(update?.releaseURL.absoluteString, "https://github.com/MilosRandelovic/tokenration/releases/tag/v1.0.6")
  }

  /// The tap's own cask offers the version on its one `version` line, and a version of any number of parts, each of any number
  /// of digits, is read whole.
  func testTheTapsCaskOffersItsVersion() {
    XCTAssertEqual(UpdateChecker.caskVersion(in: tapCask), "1.2.1")
    for version in ["1.2.10", "10", "1.2.3.4"] { XCTAssertEqual(UpdateChecker.caskVersion(in: caskOffering(version)), version) }
  }

  /// A `version` line indented deeper than the cask's own stanzas, as one inside a block would be, is not the cask's version.
  func testANestedVersionLineIsNotTheCasksVersion() {
    let nested = tapCask.replacingOccurrences(of: "    url :url\n", with: "    url :url\n    version \"9.9.9\"\n")
    XCTAssertNotEqual(nested, tapCask)
    XCTAssertEqual(UpdateChecker.caskVersion(in: nested), "1.2.1")
  }

  /// A cask with no `version` line offers nothing: what `update-cask.sh` would have refused.
  func testACaskWithoutAVersionLineOffersNone() {
    let withoutVersion = tapCask.replacingOccurrences(of: #"  version "1.2.1""# + "\n", with: "")
    XCTAssertNotEqual(withoutVersion, tapCask)
    XCTAssertNil(UpdateChecker.caskVersion(in: withoutVersion))
  }

  /// A cask with two `version` lines offers nothing, even when the two agree, since it is not a cask `update-cask.sh` wrote.
  func testACaskWithTwoVersionLinesOffersNone() {
    let twice = tapCask.replacingOccurrences(of: #"  version "1.2.1""#, with: #"  version "1.2.1""# + "\n" + #"  version "1.2.1""#)
    XCTAssertNil(UpdateChecker.caskVersion(in: twice))
  }

  /// A second `version` line of another shape after the real one offers nothing: here only the count of lines that start
  /// `  version ` decides, since the real line alone has the version's shape, as `CaskUpdateTests`' "a second version line of
  /// another shape" does for `update-cask.sh`.
  func testASecondVersionLineOfAnotherShapeOffersNone() {
    let cask = tapCask.replacingOccurrences(of: #"  version "1.2.1""#, with: #"  version "1.2.1""# + "\n  version :latest")
    XCTAssertNotEqual(cask, tapCask)
    XCTAssertNil(UpdateChecker.caskVersion(in: cask))
  }

  /// A `version` line of any other shape offers nothing, rather than a version read from part of it.
  func testAVersionLineOfAnyOtherShapeOffersNone() {
    for line in [
      #"  version "1.2.2" # pinned"#, #"  version "v1.2.2""#, #"  version "1.2.x""#, #"  version "1..2""#, #"  version "1.2.""#,
      #"  version """#, #"  version "١.٢.٣""#, "  version :latest", #"  version '1.2.2'"#,
    ] {
      let cask = tapCask.replacingOccurrences(of: #"  version "1.2.1""#, with: line)
      XCTAssertNotEqual(cask, tapCask, line)
      XCTAssertNil(UpdateChecker.caskVersion(in: cask), line)
    }
  }

  /// A recorded check must suppress the next request for the whole gap; without this the panel
  /// trigger would fire a request on every click.
  func testRecentCheckIsSkipped() async {
    let defaults = makeDefaults()
    defaults.set(Date(), forKey: UpdateChecker.lastCheckKey)
    defaults.set("0.9.9", forKey: "offeredCaskVersion")
    let asked = Box(0)
    let checker = makeChecker(
      defaults: defaults,
      answering: { request in
        asked.value += 1
        return caskAnswer("2.0.0")(request)
      })

    await checker.check()
    XCTAssertEqual(asked.value, 0, "a recent check must not ask GitHub again")
    XCTAssertEqual(checker.offeredVersion, "0.9.9", "a skipped check must not disturb the cached answer")
  }

  /// With no record of a previous check, the first one has to run.
  func testFirstCheckIsDue() { XCTAssertTrue(makeChecker().isDue) }

  /// A check that just happened must suppress the next one, or the panel trigger would fire a
  /// request on every click.
  func testRecentCheckIsNotDue() {
    let defaults = makeDefaults()
    defaults.set(Date(), forKey: UpdateChecker.lastCheckKey)
    XCTAssertFalse(makeChecker(defaults: defaults).isDue)
  }

  /// The cached answer has to be readable before any network call completes, or the panel shows
  /// nothing on launch even when an update is already known.
  func testCachedVersionIsRestoredAtInit() {
    let defaults = makeDefaults()
    defaults.set("1.2.3", forKey: "offeredCaskVersion")
    XCTAssertEqual(makeChecker(defaults: defaults).offeredVersion, "1.2.3")
  }

  /// A check asks GitHub's API for the cask on the tap's `main` branch, as the raw file, naming itself.
  func testCheckAsksGitHubForTheTapsCask() async throws {
    let asked = Box<URLRequest?>(nil)
    let checker = makeChecker(answering: { request in
      asked.value = request
      return caskAnswer("1.0.5")(request)
    })
    await checker.check()
    let request = try XCTUnwrap(asked.value, "a due check asks")
    XCTAssertEqual(
      request.url?.absoluteString,
      "https://api.github.com/repos/MilosRandelovic/homebrew-tokenration/contents/Casks/tokenration.rb?ref=main")
    XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/vnd.github.raw+json")
    XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "TokenRation")
  }

  /// A check that gets no answer, offline or timed out, says so and stays due, so the next opportunity
  /// asks again.
  func testUnansweredCheckIsLoggedAndStaysDue() async {
    let logged = Box<[String]>([])
    let checker = makeChecker(answering: { _ in .failure(URLError(.notConnectedToInternet)) }, logged: logged)
    await checker.check()
    XCTAssertEqual(logged.value, ["[update] check failed: no response"])
    XCTAssertTrue(checker.isDue)
  }

  /// A refusal, a rate limit or a cask that moved, says so with its status and stays due.
  func testRefusedCheckIsLoggedAndStaysDue() async {
    let logged = Box<[String]>([])
    let checker = makeChecker(answering: StubURLProtocol.respond(403), logged: logged)
    await checker.check()
    XCTAssertEqual(logged.value, ["[update] check failed: HTTP 403"])
    XCTAssertTrue(checker.isDue)
  }

  /// A 200 whose body is text but offers no version, as GitHub's JSON wrapping would be, says it could not read the cask
  /// rather than naming the status as the failure, and spaces the next check, with no version recorded and nothing announced.
  func testUnreadableCaskIsLoggedAndSpacesTheNextCheck() async {
    let logged = Box<[String]>([])
    let notifier = StubNotifier(status: .authorized)
    let checker = makeChecker(answering: StubURLProtocol.respond(200, body: "{}"), notifier: notifier, logged: logged)
    await checker.check()
    XCTAssertEqual(logged.value, ["[update] check failed: unreadable cask"])
    XCTAssertFalse(checker.isDue)
    XCTAssertNil(checker.offeredVersion)
    XCTAssertEqual(notifier.posted, [])
  }

  /// A cask that was fetched but could not be read spaces the next check as a read one does, since it changes only when the
  /// tap's cask is edited: a second check within the gap, as the next panel open makes, asks GitHub nothing.
  func testAnUnreadableCaskIsNotAskedForAgainWithinTheGap() async {
    let asked = Box(0)
    let checker = makeChecker(answering: { request in
      asked.value += 1
      return StubURLProtocol.respond(200, body: "{}")(request)
    })
    await checker.check()
    XCTAssertFalse(checker.isDue)
    await checker.check()
    XCTAssertEqual(asked.value, 1, "a check within the gap must not ask GitHub again")
  }

  /// A check reads the cask through `caskVersion(in:)`: a cask with two `version` lines, which a reader taking the first would
  /// read as offering 1.2.1, offers nothing, so the check logs it as unreadable, spaces the next check and announces nothing.
  func testACaskThatCaskVersionRefusesIsLoggedAndSpacesTheNextCheck() async {
    let logged = Box<[String]>([])
    let notifier = StubNotifier(status: .authorized)
    let versionLine = #"  version "1.2.1""#
    let twice = tapCask.replacingOccurrences(of: versionLine, with: versionLine + "\n" + versionLine)
    let checker = makeChecker(answering: StubURLProtocol.respond(200, body: twice), notifier: notifier, logged: logged)
    await checker.check()
    XCTAssertEqual(logged.value, ["[update] check failed: unreadable cask"])
    XCTAssertFalse(checker.isDue)
    XCTAssertNil(checker.offeredVersion)
    XCTAssertEqual(notifier.posted, [])
  }

  /// A 200 whose body is not UTF-8 text is a cask the check cannot read either, even where its bytes hold a version line.
  func testACaskThatIsNotTextIsLoggedAndSpacesTheNextCheck() async {
    let logged = Box<[String]>([])
    let bytes = Data(caskOffering("1.0.6").utf8) + Data([0xFF, 0xFE])
    let checker = makeChecker(
      answering: { request in
        .success((HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!, bytes))
      }, logged: logged)
    await checker.check()
    XCTAssertEqual(logged.value, ["[update] check failed: unreadable cask"])
    XCTAssertFalse(checker.isDue)
    XCTAssertNil(checker.offeredVersion)
  }

  /// The running version being the one the cask offers is recorded and spaces the next check, and the user is told
  /// nothing.
  func testCurrentVersionIsRecordedQuietly() async {
    let logged = Box<[String]>([])
    let notifier = StubNotifier(status: .authorized)
    let checker = makeChecker(answering: caskAnswer("1.0.5"), notifier: notifier, logged: logged)
    await checker.check()
    XCTAssertEqual(logged.value, ["[update] 1.0.5 is current (cask 1.0.5)"])
    XCTAssertEqual(checker.offeredVersion, "1.0.5")
    XCTAssertFalse(checker.isDue, "a successful check spaces the next one")
    XCTAssertNil(checker.availableUpdate)
    XCTAssertEqual(notifier.posted, [])
  }

  /// A newer version in the cask is announced once per version, naming it and the commands that install it, `brew update`
  /// first because `brew upgrade` refreshes taps only once a day by default: announcing it on every check would train the user to
  /// ignore it, so the announcement is remembered across checks.
  func testNewerVersionIsAnnouncedOncePerVersion() async {
    let defaults = makeDefaults()
    let logged = Box<[String]>([])
    let notifier = StubNotifier(status: .authorized)
    let checker = makeChecker(defaults: defaults, answering: caskAnswer("1.0.6"), notifier: notifier, logged: logged)
    await checker.check()
    defaults.removeObject(forKey: UpdateChecker.lastCheckKey)
    await checker.check()
    XCTAssertEqual(notifier.posted, ["update-1.0.6"])
    XCTAssertEqual(UpdateChecker.installCommands, ["brew update", "brew upgrade tokenration"])
    XCTAssertEqual(
      notifier.messages,
      [StubNotifier.Message(title: "TokenRation 1.0.6 is available", body: "Run brew update, then brew upgrade tokenration.")])
    XCTAssertEqual(notifier.delivered.value.map(\.isImmediate), [true], "shown at once")
    XCTAssertEqual(checker.availableUpdate?.version, "1.0.6")
    XCTAssertEqual(logged.value, ["[update] 1.0.6 available (running 1.0.5)", "[update] 1.0.6 available (running 1.0.5)"])
  }

  /// With notifications not permitted the panel still shows the update, and the log says so once per
  /// run rather than on every check.
  func testRefusedNotificationsAreLoggedOncePerRun() async {
    let defaults = makeDefaults()
    let logged = Box<[String]>([])
    let notifier = StubNotifier(status: .denied)
    let checker = makeChecker(defaults: defaults, answering: caskAnswer("1.0.6"), notifier: notifier, logged: logged)
    await checker.check()
    defaults.removeObject(forKey: UpdateChecker.lastCheckKey)
    await checker.check()
    XCTAssertEqual(notifier.posted, [])
    XCTAssertEqual(logged.value.filter { $0.contains("notifications not permitted") }.count, 1, "logged: \(logged.value)")
  }

  /// Provisional permission, which delivers quietly, is permission: the version is announced.
  func testProvisionalPermissionAnnounces() async {
    let notifier = StubNotifier(status: .provisional)
    await makeChecker(answering: caskAnswer("1.0.6"), notifier: notifier).check()
    XCTAssertEqual(notifier.posted, ["update-1.0.6"])
  }

  /// Permission not yet decided is asked for at the announcement and read again, so the first
  /// announcement on a fresh install is not dropped while the launch prompt is still unanswered.
  func testUndecidedPermissionIsAskedForBeforeAnnouncing() async {
    let notifier = StubNotifier(status: .notDetermined, statusOnceAsked: .authorized)
    await makeChecker(answering: caskAnswer("1.0.6"), notifier: notifier).check()
    XCTAssertEqual(notifier.requests.value, 1)
    XCTAssertEqual(notifier.requestedOptions.value, [[.alert, .sound]], "the alert an announcement is shown in, with its sound")
    XCTAssertEqual(notifier.posted, ["update-1.0.6"], "permission granted when asked is used at once")
  }

  /// A post that fails is logged and not remembered, so the next check announces the version again.
  func testFailedAnnouncementIsLoggedAndRetried() async {
    struct PostFailed: LocalizedError { var errorDescription: String? { "center unavailable" } }
    let defaults = makeDefaults()
    let logged = Box<[String]>([])
    let notifier = StubNotifier(status: .authorized)
    notifier.postFailure.value = PostFailed()
    let checker = makeChecker(defaults: defaults, answering: caskAnswer("1.0.6"), notifier: notifier, logged: logged)
    await checker.check()
    XCTAssertEqual(notifier.posted, [])
    XCTAssertTrue(logged.value.contains("[update] could not post notification: center unavailable"), "logged: \(logged.value)")
    notifier.postFailure.value = nil
    defaults.removeObject(forKey: UpdateChecker.lastCheckKey)
    await checker.check()
    XCTAssertEqual(notifier.posted, ["update-1.0.6"], "a failed announcement is made again at the next check")
  }

  /// Launch asks for notification permission, so the prompt is answered before a cask update lands.
  func testStartAsksForNotificationPermission() async throws {
    let notifier = StubNotifier(status: .notDetermined)
    let checker = makeChecker(defaults: checkedJustNow(), notifier: notifier)
    checker.start()
    defer { checker.stop() }
    for _ in 0..<500 where notifier.requests.value == 0 { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertEqual(notifier.requests.value, 1)
    XCTAssertEqual(notifier.requestedOptions.value, [[.alert, .sound]], "the alert an announcement is shown in, with its sound")
  }

  /// A second start before a stop asks for permission once: while the checker is running, `start` does nothing.
  func testSecondStartAsksForPermissionOnce() async throws {
    let notifier = StubNotifier(status: .notDetermined)
    let checker = makeChecker(defaults: checkedJustNow(), notifier: notifier)
    checker.start()
    checker.start()
    defer { checker.stop() }
    for _ in 0..<500 where notifier.requests.value == 0 { try await Task.sleep(for: .milliseconds(10)) }
    // A second request would be made alongside the first; this is its bounded chance to land.
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(notifier.requests.value, 1)
  }

  /// Asking for notification permission is what made `swift run` crash at launch, so an unbundled build never
  /// asks: with no version to compare it never announces anything, and the real notification center crashes a
  /// process without a bundle.
  func testUnbundledStartNeverAsksForPermission() async throws {
    let notifier = StubNotifier(status: .notDetermined)
    let checker = makeChecker(notifier: notifier, currentVersion: nil)
    checker.start()
    defer { checker.stop() }
    // A request would be made at once; this is its bounded chance to land.
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(notifier.requests.value, 0)
  }

  /// A relaunch on the same defaults restores the version the cask offered before any check and does not announce
  /// a version already announced.
  func testRelaunchKeepsTheOfferedVersionAndTheAnnouncement() async {
    let defaults = makeDefaults()
    let notifier = StubNotifier(status: .authorized)
    await makeChecker(defaults: defaults, answering: caskAnswer("1.0.6"), notifier: notifier).check()
    defaults.removeObject(forKey: UpdateChecker.lastCheckKey)
    let relaunched = makeChecker(defaults: defaults, answering: caskAnswer("1.0.6"), notifier: notifier)
    XCTAssertEqual(relaunched.offeredVersion, "1.0.6")
    XCTAssertEqual(relaunched.availableUpdate?.version, "1.0.6")
    await relaunched.check()
    XCTAssertEqual(notifier.posted, ["update-1.0.6"], "a version announced before the relaunch is not announced again")
  }

  /// What a build up to 1.2.1 recorded once it had announced a release, a check moments ago, the release's version and the
  /// version announced, is removed at init. The check reads only keys of its own, so the first check of a new build runs at
  /// once, and a version announced from its release, perhaps before the cask offered it, is announced once more now that it does.
  func testLegacyKeysOfEarlierBuildsAreRemoved() async {
    let defaults = makeDefaults()
    defaults.set(Date(), forKey: "lastUpdateCheck")
    defaults.set("1.0.6", forKey: "latestKnownVersion")
    defaults.set("1.0.6", forKey: "notifiedVersion")
    let notifier = StubNotifier(status: .authorized)
    let checker = makeChecker(defaults: defaults, answering: caskAnswer("1.0.6"), notifier: notifier)
    XCTAssertNil(checker.offeredVersion)
    XCTAssertTrue(checker.isDue)
    for key in ["lastUpdateCheck", "latestKnownVersion", "notifiedVersion"] { XCTAssertNil(defaults.object(forKey: key), key) }
    await checker.check()
    XCTAssertEqual(checker.availableUpdate?.version, "1.0.6")
    XCTAssertEqual(notifier.posted, ["update-1.0.6"], "the version the cask offers is announced from the cask")
  }

  /// What a build up to 1.2.1 recorded when it had announced nothing (the release was current, notifications were not
  /// permitted, or the post failed), a check moments ago and the release's version, is removed the same way.
  func testLegacyKeysWithoutAnAnnouncementAreRemoved() async {
    let defaults = makeDefaults()
    defaults.set(Date(), forKey: "lastUpdateCheck")
    defaults.set("1.0.6", forKey: "latestKnownVersion")
    let notifier = StubNotifier(status: .authorized)
    let checker = makeChecker(defaults: defaults, answering: caskAnswer("1.0.6"), notifier: notifier)
    XCTAssertNil(checker.offeredVersion)
    XCTAssertTrue(checker.isDue)
    for key in ["lastUpdateCheck", "latestKnownVersion"] { XCTAssertNil(defaults.object(forKey: key), key) }
    await checker.check()
    XCTAssertEqual(notifier.posted, ["update-1.0.6"], "the version the cask offers is announced from the cask")
  }

  /// An unbundled build has no version to compare, so it never asks.
  func testUnbundledBuildNeverAsks() async {
    let asked = Box(0)
    let checker = makeChecker(
      answering: { request in
        asked.value += 1
        return caskAnswer("1.0.6")(request)
      }, currentVersion: nil)
    await checker.check()
    XCTAssertEqual(asked.value, 0)
  }
}
