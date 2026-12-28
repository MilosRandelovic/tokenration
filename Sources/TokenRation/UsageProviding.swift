import Foundation

/// Supplies usage readings for one provider. Implementations run off the main actor, so they
/// must be `Sendable` and return a `Sendable` snapshot.
protocol UsageProviding: Sendable {
  /// Which source this reads — used to namespace persisted state and log lines.
  var provider: Provider { get }
  /// A reading with at least one metric; an answer with nothing to show throws `UsageError.badResponse`.
  func fetch() async throws -> UsageSnapshot

  /// The sign-in this provider would use right now, asked of whatever holds it rather than inferred from the last
  /// attempt. A relaunch restores the backoff but not the reason for it, and this is checkable rather than remembered,
  /// so it is also correct the moment a sign-in is made while the app is still held off. No usage request is made.
  /// `nil` when it cannot be told, or for a provider whose sign-in is not asked about.
  func signInState() async -> SignInState?

  /// Starts the provider's own sign-in for the user, and returns once it is on screen rather than once it is done. nil for
  /// a provider that has none to start.
  var startSignIn: (@Sendable () async throws -> Void)? { get }
}

/// What a provider's sign-in looks like at one moment.
struct SignInState: Sendable {
  /// A marker for the sign-in: enough to notice it was replaced, never enough to authenticate with. When a sign-in is
  /// refused, this is what a held-off model watches: a new value means the refusal may already be resolved.
  let fingerprint: String
  /// What is wrong with the sign-in, and nil when nothing is. Reporting the error rather than a flag gives the panel its
  /// words.
  let problem: UsageError?
  /// When the sign-in ends, whatever it is used for until then; nil when no date is known.
  var ends: Date? = nil
}

extension UsageProviding {
  /// For a provider whose sign-in TokenRation does not ask about: it does not ask Codex's CLI, and a missing sign-in there
  /// shows as a failed fetch.
  func signInState() async -> SignInState? { nil }
  var startSignIn: (@Sendable () async throws -> Void)? { nil }
}

/// Every provider's failures, phrased for the UI. A case worded for one provider is used by that
/// provider only.
enum UsageError: LocalizedError {
  /// Claude Code has no sign-in, one that has ended, or one with no plan behind it, such as an API key. The wording names
  /// Claude Code, so another provider reports its own failures through its own case rather than borrowing this one.
  case notSignedIn
  /// Claude Code could not be found or started, or ended without answering. Like `codexUnavailable`, nothing the user signs in to fixes it.
  case claudeUnavailable
  /// Claude Code does not know the request for usage, which it does not document: it is too old to, or a newer one has
  /// dropped it.
  case claudeUnsupported
  /// Claude Code answered, but had no current usage to give: it was offline, refused, or its sign-in ended ahead of the
  /// date it gives.
  case claudeNoReading
  /// macOS did not open the file that signs in to Claude Code, so no Terminal window came up.
  case signInNotOpened
  case rateLimited(retryAfter: TimeInterval?)
  case requestFailed(Int)
  case badResponse
  /// The `codex` executable could not be found or started. Not an authentication failure: nothing
  /// the user signs in to fixes it, so it takes the ordinary error backoff, not the sign-in one.
  case codexUnavailable
  /// Grok Build has no sign-in on this Mac, or one it can no longer renew. Worded for Grok Build, and on the sign-in
  /// backoff like `notSignedIn`, since only signing in to Grok Build fixes it.
  case grokNotSignedIn
  /// The `grok` executable could not be found or started when its sign-in needed renewing. Like `codexUnavailable`,
  /// nothing the user signs in to fixes it, so it takes the ordinary error backoff.
  case grokUnavailable

  /// Whether this says the provider has no usable sign-in, which only the user signing in fixes: such an error raises
  /// the sign-in warning and waits on the sign-in backoff.
  var isMissingSignIn: Bool {
    switch self {
    case .notSignedIn, .grokNotSignedIn: true
    default: false
    }
  }

  /// Whether a new sign-in may be what this failure needs, so that one made since ends the wait after it.
  var mayNeedSignIn: Bool {
    switch self {
    case .claudeNoReading: true
    default: isMissingSignIn
    }
  }

  var errorDescription: String? {
    switch self {
    case .notSignedIn: "Not signed in to Claude Code."
    case .claudeUnavailable: "Couldn't find or start Claude Code."
    case .claudeUnsupported: "This Claude Code can't report usage. Update Claude Code or TokenRation."
    case .claudeNoReading: "Claude Code couldn't get your usage."
    case .signInNotOpened: "Couldn't open Claude Code's sign-in in Terminal."
    case .rateLimited: "Rate-limited; retrying soon."
    case .requestFailed(let code): "Usage request failed (HTTP \(code))."
    case .badResponse: "Couldn't read the usage response."
    case .codexUnavailable: "Couldn't find or start the Codex CLI."
    case .grokNotSignedIn: "Not signed in to Grok Build."
    case .grokUnavailable: "Couldn't find or start Grok Build to renew its sign-in."
    }
  }
}
