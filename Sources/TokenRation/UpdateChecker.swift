import Foundation
import Observation
import UserNotifications

/// What `UpdateChecker` needs of the user-notification center. The app passes `TokenRationLive`'s `SystemUpdateNotifier`; a
/// test passes its own, since the real center needs a bundled app, which the test runner is not, and
/// would put a notification in front of the user.
package protocol UpdateNotifying: Sendable {
  /// Asks the user to allow `options`. `UpdateChecker` names them, so what the user is asked to allow is decided
  /// where a test can see it.
  func requestAuthorization(options: UNAuthorizationOptions) async
  func authorizationStatus() async -> UNAuthorizationStatus
  /// Shows `request`. `UpdateChecker` builds it whole, so what the user reads is decided where a test can see it.
  func post(_ request: UNNotificationRequest) async throws
}

/// Checks the Homebrew cask for a newer version, remembers the answer, and notifies once per
/// version.
///
/// It reads the version the tap's cask offers on its `main` branch rather than the latest GitHub
/// release, because the cask is the only way TokenRation is installed: a release exists minutes or
/// hours before the pull request that updates the cask is merged, and a version announced in that
/// gap would be announced once, while `brew upgrade` could not yet install it.
///
/// Runs on its own cadence rather than only at launch and wake: a menu-bar app can stay up for
/// days without either happening, and a check that lands minutes before a cask update would then be
/// the last one for the rest of the session. The persisted deadline is what keeps the traffic
/// low — restart storms and repeated wakes all collapse onto the same gap.
@Observable @MainActor final class UpdateChecker {
  /// The version the cask offers (e.g. "0.1.2"), if a check has ever succeeded.
  private(set) var offeredVersion: String?

  @ObservationIgnored private static let repository = "MilosRandelovic/tokenration"
  @ObservationIgnored private static let tap = "MilosRandelovic/homebrew-tokenration"
  @ObservationIgnored private static let caskPath = "Casks/tokenration.rb"
  /// Minimum spacing between requests. GitHub allows 60 an hour unauthenticated; this uses two.
  @ObservationIgnored private static let checkInterval: TimeInterval = 30 * 60
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let session: URLSession
  @ObservationIgnored private let notifier: any UpdateNotifying
  @ObservationIgnored private let log: @Sendable (_ message: String) -> Void
  @ObservationIgnored private var loop: Task<Void, Never>?
  @ObservationIgnored private var loggedDenial = false
  /// When the cask was last fetched, read or not, or GitHub answered other than 200; no response at all records nothing.
  /// Internal so a test can hold a started checker's loop back, or make it due again.
  @ObservationIgnored static let lastCheckKey = "lastCaskCheck"
  @ObservationIgnored private static let offeredVersionKey = "offeredCaskVersion"
  @ObservationIgnored private static let notifiedVersionKey = "notifiedCaskVersion"
  /// What builds up to 1.2.1 recorded of the latest GitHub release: when it was last read, its version without the tag's `v`,
  /// and the version announced from it, which the cask may not have offered yet. The check stores its answer under keys no
  /// older build wrote, so the first check of a newer build runs at once and a version announced from its release before it was
  /// installable is announced once more when the cask offers it; init removes these three so nothing stale lingers.
  @ObservationIgnored private static let legacyKeys = ["lastUpdateCheck", "latestKnownVersion", "notifiedVersion"]
  /// What a request for notification permission asks to show: an alert, with its sound. Named once, so the request
  /// made at launch and the one made before an announcement cannot ask for different things.
  @ObservationIgnored private static let notificationOptions: UNAuthorizationOptions = [.alert, .sound]
  /// The commands that install the version the cask offers, in the order they are run. The announcement and the panel's update
  /// banner both name them from here.
  nonisolated static let installCommands = ["brew update", "brew upgrade tokenration"]

  /// The running app's version, or nil when run without a bundle (e.g. `swift run`).
  let currentVersion: String?

  /// Stand-ins in tests for each of these:
  /// - Parameters:
  ///   - defaults: Where the last check and the versions seen and announced persist: `.standard` in the app.
  ///   - session: Asks GitHub: the session `LiveDependencies` makes in the app.
  ///   - notifier: Tells the user: `SystemUpdateNotifier` in the app.
  ///   - currentVersion: What the cask's version is compared with: the bundle's version in the app.
  ///   - log: Where decisions are recorded: the app's log.
  init(
    defaults: UserDefaults, session: URLSession, notifier: any UpdateNotifying, currentVersion: String?,
    log: @escaping @Sendable (_ message: String) -> Void
  ) {
    self.defaults = defaults
    self.session = session
    self.notifier = notifier
    self.currentVersion = currentVersion
    self.log = log
    for key in Self.legacyKeys { defaults.removeObject(forKey: key) }
    offeredVersion = defaults.string(forKey: Self.offeredVersionKey)
  }

  /// The version the cask offers and its GitHub release, which the cask downloads, when that version is newer than the
  /// running one; nil otherwise, before a check has succeeded, and in an unbundled build.
  var availableUpdate: AvailableUpdate? {
    guard let current = currentVersion, let offered = offeredVersion, Self.isNewer(offered, than: current),
      let releaseURL = URL(string: "https://github.com/\(Self.repository)/releases/tag/v\(offered)")
    else { return nil }
    return AvailableUpdate(version: offered, releaseURL: releaseURL)
  }

  /// Begin checking, and keep checking for as long as the app is awake.
  func start() {
    guard loop == nil else { return }
    // Ask for notification permission now: the prompt has to be answered before a notification
    // can be posted, and asking at launch puts it in front of someone who is already here,
    // rather than whenever a cask update happens to land. An unbundled build does not ask: with no
    // version to compare it never announces anything, and the real notification center crashes a
    // process without a bundle.
    if currentVersion != nil { Task { [notifier] in await notifier.requestAuthorization(options: Self.notificationOptions) } }
    loop = Task { [weak self] in
      while !Task.isCancelled {
        await self?.check()
        try? await Task.sleep(for: .seconds(Self.checkInterval))
      }
    }
  }

  func stop() {
    loop?.cancel()
    loop = nil
  }

  /// Whether the spacing since the cask was last fetched, or GitHub last answered other than 200, has elapsed.
  var isDue: Bool {
    guard let last = defaults.object(forKey: Self.lastCheckKey) as? Date else { return true }
    return Date().timeIntervalSince(last) >= Self.checkInterval
  }

  /// Read the cask's version on the tap's `main` branch, unless the cask was fetched, or GitHub answered other than 200, recently.
  func check() async {
    guard let current = currentVersion else { return }  // unbundled build; nothing to compare
    guard isDue else { return }

    // The raw media type makes the contents API answer with the file itself rather than JSON wrapping it in base64.
    var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.tap)/contents/\(Self.caskPath)?ref=main")!)
    request.timeoutInterval = 10
    request.setValue("application/vnd.github.raw+json", forHTTPHeaderField: "Accept")
    request.setValue("TokenRation", forHTTPHeaderField: "User-Agent")

    guard let (data, response) = try? await session.data(for: request), let http = response as? HTTPURLResponse else {
      log("[update] check failed: no response")
      return  // offline; try again next window
    }
    guard http.statusCode == 200 else {
      // A refusal, a rate limit or a cask that moved gives the same answer until something changes on GitHub, and an
      // unauthenticated caller has 60 requests an hour, so this waits the gap as an unreadable cask does.
      defaults.set(Date(), forKey: Self.lastCheckKey)
      log("[update] check failed: HTTP \(http.statusCode)")
      return
    }
    guard let cask = String(data: data, encoding: .utf8), let version = Self.caskVersion(in: cask) else {
      // A fetched cask changes only when the tap's cask is edited, so asking again before the gap, on every panel open, would
      // spend requests on the same answer.
      defaults.set(Date(), forKey: Self.lastCheckKey)
      log("[update] check failed: unreadable cask")
      return
    }

    // Record the check, so the next one waits for the gap; a fetch that gets no response records nothing and retries at the
    // next opportunity.
    defaults.set(Date(), forKey: Self.lastCheckKey)
    offeredVersion = version
    defaults.set(version, forKey: Self.offeredVersionKey)

    guard Self.isNewer(version, than: current) else {
      log("[update] \(current) is current (cask \(version))")
      return
    }
    log("[update] \(version) available (running \(current))")
    await notify(about: version)
  }

  /// Tell the user once per version. Announcing the same release on every launch would train
  /// them to ignore it, so the version announced is persisted rather than held in memory.
  private func notify(about version: String) async {
    guard defaults.string(forKey: Self.notifiedVersionKey) != version else { return }

    var status = await notifier.authorizationStatus()
    if status == .notDetermined {
      // The request made at launch may still be sitting in front of the user. Waiting for their
      // answer here keeps the very first announcement from being dropped on a fresh install.
      await notifier.requestAuthorization(options: Self.notificationOptions)
      status = await notifier.authorizationStatus()
    }
    guard status == .authorized || status == .provisional else {
      // Only once per run: an update stays pending across many checks, and repeating this
      // every half hour would bury the log.
      if !loggedDenial {
        log("[update] notifications not permitted; the panel still shows the update")
        loggedDenial = true
      }
      return
    }

    do {
      try await notifier.post(Self.announcement(of: version))
      defaults.set(version, forKey: Self.notifiedVersionKey)
    } catch { log("[update] could not post notification: \(error.localizedDescription)") }
  }

  /// The notification announcing `version`: shown at once, under an identifier that names the version.
  /// Nonisolated, so the request it returns is not the main actor's and can be sent to the notifier.
  nonisolated private static func announcement(of version: String) -> UNNotificationRequest {
    let content = UNMutableNotificationContent()
    content.title = "TokenRation \(version) is available"
    // `brew upgrade` refreshes taps only once a day by default, so it can miss a cask updated since.
    content.body = "Run " + installCommands.joined(separator: ", then ") + "."
    return UNNotificationRequest(identifier: "update-\(version)", content: content, trigger: nil)
  }

  /// The version `cask` offers: its one line that starts `  version `, which must be exactly `  version "X.Y.Z"` with
  /// numeric parts. `scripts/update-cask.sh` writes that line on every release and refuses a cask that has no such line
  /// or more than one, so any other shape is a cask this check cannot trust, and it reads none.
  static func caskVersion(in cask: String) -> String? {
    let lines = cask.split(separator: "\n", omittingEmptySubsequences: false).filter { $0.hasPrefix("  version ") }
    guard lines.count == 1, let match = lines[0].dropFirst(2).wholeMatch(of: /version "([0-9]+(?:\.[0-9]+)*)"/) else { return nil }
    return String(match.1)
  }

  /// Numeric component-wise compare, so 0.10 correctly beats 0.9.
  static func isNewer(_ candidate: String, than current: String) -> Bool {
    let left = candidate.split(separator: ".").map { Int($0) ?? 0 }
    let right = current.split(separator: ".").map { Int($0) ?? 0 }
    for index in 0..<max(left.count, right.count) {
      let lhs = index < left.count ? left[index] : 0
      let rhs = index < right.count ? right[index] : 0
      if lhs != rhs { return lhs > rhs }
    }
    return false
  }
}

/// A version the cask offers that is newer than the running one, and the GitHub release the cask downloads it from.
struct AvailableUpdate: Sendable {
  let version: String
  let releaseURL: URL
}
