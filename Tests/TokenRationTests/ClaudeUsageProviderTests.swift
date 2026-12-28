import Foundation
import XCTest

@testable import TokenRation

// MARK: - Claude usage through Claude Code

final class ClaudeUsageProviderTests: XCTestCase {
  private var root = URL(fileURLWithPath: "/")
  private var home: URL { root.appendingPathComponent("home") }
  private var homebrew: URL { root.appendingPathComponent("homebrew") }
  private var installed: URL { home.appendingPathComponent(".local/bin/claude") }

  override func setUpWithError() throws { root = try makeScriptDirectory("claude") }

  /// A provider on the fixture home. `loginShell` is what launch detection would ask; by default it fails if it is run.
  private func provider(
    loginShell: URL = URL(fileURLWithPath: "/usr/bin/false"), log: @escaping @Sendable (String) -> Void = discardLog,
    open: @escaping @MainActor @Sendable (URL) -> Bool = { _ in true }
  ) -> ClaudeUsageProvider {
    let roots = CodexBinary.Roots(applications: root.appendingPathComponent("Applications"), home: home, binDirectories: [homebrew])
    return ClaudeUsageProvider(
      resolver: ClaudeCode.Resolver(roots: roots, loginShell: loginShell, log: log), scriptDirectory: root, open: open)
  }

  /// What `claude auth status --json` prints, over several lines as it does. Signed out, its end date is null; signed in, a
  /// version that does not give the date leaves the key out.
  private func status(loggedIn: Bool = true, ends: String? = "2100-01-03T03:38:08.070Z") -> String {
    let date = ends.map { "\"\($0)\"" } ?? (loggedIn ? nil : "null")
    let end = date.map { ",\n  \"loginExpiresAt\": \($0)" } ?? ""
    return "{\n  \"loggedIn\": \(loggedIn),\n  \"email\": \"someone@example.com\"\(end)\n}"
  }

  /// A Claude Code at `path` that answers the usage request with `reply`, after an event of its own as the real one may
  /// send, and `auth status` with `status`. Beside itself it leaves what it was asked, the environment and directory it
  /// ran in, and how it ended: `secondsToEnd` after its input closed, or by SIGTERM.
  private func claudeCode(at path: URL? = nil, reply: String, status: String? = nil, secondsToEnd: Int = 0) throws {
    let path = path ?? installed
    let directory = path.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let script = """
      #!/bin/sh
      beside=$(dirname "$0")
      echo "$*" >> "$beside/arguments"
      if [ "$*" = "--setting-sources  auth status --json" ]; then
        echo '\(status ?? self.status())'
        exit \(status?.contains("false") == true ? 1 : 0)
      fi
      if [ "$*" = "auth login" ]; then
        echo "$* ${CLAUDE_CONFIG_DIR-default}" > "$beside/signed-in"
        exit
      fi
      trap 'echo terminated > "$beside/ending"; exit' TERM
      env > "$beside/environment"
      pwd > "$beside/directory"
      read -r query
      echo "$query" > "$beside/query"
      echo '{"type":"system","subtype":"status"}'
      echo '{"type":"control_response","response":\(reply)}'
      cat > /dev/null
      sleep \(secondsToEnd)
      echo "input closed" > "$beside/ending"
      """
    try ScriptFixture.writeExecutable(script, to: path)
  }

  /// A reply to the usage request that carries `rateLimits`, as Claude Code words one.
  private func success(_ rateLimits: String, available: Bool = true) -> String {
    #"{"subtype":"success","request_id":"2","response":{"rate_limits_available":\#(available),"rate_limits":\#(rateLimits)}}"#
  }

  private let session = #"{"limits":[{"kind":"session","percent":42,"severity":"normal"}]}"#

  private func written(_ name: String, beside path: URL? = nil) throws -> String {
    try String(contentsOf: (path ?? installed).deletingLastPathComponent().appendingPathComponent(name), encoding: .utf8)
  }

  // MARK: The reading

  /// A reading is built from the answer's `limits`, the weekly one with its reset, and its spend. A model's limit
  /// goes by the model's name: under any other id the user's pin of it would be dropped.
  func testReadingComesFromTheLimits() async throws {
    try claudeCode(
      reply: success(
        #"{"limits":[{"kind":"weekly_all","percent":42,"severity":"normal","resets_at":"2100-01-03T04:00:00+00:00"},{"kind":"weekly_scoped","percent":96,"severity":"critical","scope":{"model":{"display_name":"Fable"}}}],"spend":{"used":{"amount_minor":1250,"currency":"USD","exponent":2}}}"#
      ))
    let reading = try await provider().fetch()
    XCTAssertEqual(reading.metrics.map(\.id), ["claude:weekly", "claude:model:Fable", "claude:spend"])
    XCTAssertEqual(reading.metrics.first?.barText, "42%")
    XCTAssertEqual(reading.metrics.first?.resetsAt, ISO8601DateFormatter().date(from: "2100-01-03T04:00:00Z"))
    let scoped = reading.metrics.first { $0.id == "claude:model:Fable" }
    XCTAssertEqual(scoped?.title, "Fable (weekly)")
    XCTAssertEqual(scoped?.severity, .critical)
  }

  /// An answer whose only limit is of an unknown kind but which carries extra usage is still a reading, of the
  /// spend alone: the empty-reading guard refuses only an answer with nothing to show.
  func testSpendAloneIsAReading() async throws {
    try claudeCode(
      reply: success(#"{"limits":[{"kind":"renamed","percent":42}],"spend":{"used":{"amount_minor":1250,"currency":"USD","exponent":2}}}"#))
    let reading = try await provider().fetch()
    XCTAssertEqual(reading.metrics.map(\.id), ["claude:spend"])
  }

  /// Fields the answer leaves out take their defaults rather than drop the row: a scoped limit with no model name
  /// is "Model", a limit with no percentage is at 0 %, and spend with no amount is zero, read in dollars and cents.
  func testMissingFieldsTakeTheirDefaults() async throws {
    try claudeCode(reply: success(#"{"limits":[{"kind":"weekly_scoped"}],"spend":{"used":{},"limit":{"amount_minor":5000},"percent":25}}"#))
    let reading = try await provider().fetch()
    XCTAssertEqual(reading.metrics.map(\.id), ["claude:model:Model", "claude:spend"])
    let scoped = try XCTUnwrap(reading.metrics.first)
    XCTAssertEqual(scoped.title, "Model (weekly)")
    XCTAssertEqual(scoped.barText, "0%")
    let spend = try XCTUnwrap(reading.metrics.last)
    XCTAssertEqual(
      spend.valueText,
      "\(Money.string(0, currency: "USD", fractionDigits: 2)) / \(Money.string(50, currency: "USD", fractionDigits: 2)) · 25%")
    XCTAssertEqual(spend.fraction, 0.25)
  }

  /// Answers that are no reading, and what each is reported as. The one with spend and no `limits` is what Claude Code
  /// repeats from its cache when it cannot reach Anthropic: shown, it would pass old numbers off as current.
  func testAnswersThatAreNoReading() async throws {
    let unsupported = #"{"subtype":"error","request_id":"2","error":"Unsupported control request subtype: get_usage"}"#
    let cached = #"{"seven_day":{"utilization":64},"spend":{"used":{"amount_minor":1250,"currency":"USD","exponent":2}}}"#
    let cases: [(name: String, reply: String, status: String?, expected: UsageError)] = [
      ("repeated from its cache", success(cached), nil, .claudeNoReading), ("nothing fetched", success("null"), nil, .claudeNoReading),
      ("nothing fetched since the sign-in ended", success("null"), status(ends: "2020-01-03T03:38:08.070Z"), .notSignedIn),
      ("signed out", success("null", available: false), status(loggedIn: false, ends: nil), .notSignedIn),
      ("no plan, as with an API key", success("null", available: false), nil, .notSignedIn),
      ("a request it does not know", unsupported, nil, .claudeUnsupported),
      ("another refusal", #"{"subtype":"error","request_id":"2","error":"Internal error"}"#, nil, .badResponse),
      ("only limits of unknown kinds", success(#"{"limits":[{"kind":"renamed","percent":42}]}"#), nil, .badResponse),
      ("no `rate_limits_available`", #"{"subtype":"success","request_id":"2","response":{"rate_limits":null}}"#, nil, .badResponse),
      ("no `rate_limits`", #"{"subtype":"success","request_id":"2","response":{"rate_limits_available":true}}"#, nil, .badResponse),
    ]
    for testCase in cases {
      try claudeCode(reply: testCase.reply, status: testCase.status)
      do {
        _ = try await provider().fetch()
        XCTFail("\(testCase.name): must not return a reading")
      } catch { XCTAssertEqual("\(error)", "\(testCase.expected)", testCase.name) }
    }

    // A failure another copy would only repeat ends the fetch: the next is not sent the request for usage.
    let next = homebrew.appendingPathComponent("claude")
    try claudeCode(reply: success("null"))
    try claudeCode(at: next, reply: success(session))
    do {
      _ = try await provider().fetch()
      XCTFail("must not go on to the next claude")
    } catch { XCTAssertEqual("\(error)", "\(UsageError.claudeNoReading)") }
    let asked = (try? written("arguments", beside: next)) ?? ""
    XCTAssertFalse(asked.contains("stream-json"), asked)

    // So does one that takes too long: it may already have put the request to Anthropic.
    let hanging = try HangingFixture(directory: root)
    defer {
      hanging.killSurvivors()
      hanging.cleanUp()
    }
    try ScriptFixture.writeExecutable("#!/bin/sh\nexec '\(hanging.url.path)'\n", to: installed)
    var impatient = provider()
    impatient.timeout = 1
    do {
      _ = try await impatient.fetch()
      XCTFail("must not go on to the next claude")
    } catch { XCTAssertEqual("\(error)", "\(UsageError.badResponse)") }
    let askedAfterTimeout = (try? written("arguments", beside: next)) ?? ""
    XCTAssertFalse(askedAfterTimeout.contains("stream-json"), askedAfterTimeout)
  }

  // MARK: How Claude Code is run

  /// The request is Claude Code's own and undocumented, so it is pinned whole. It must run none of the user's hooks and MCP
  /// servers, see no project, and answer for the plan the user is signed in to rather than an account or API key a
  /// variable names.
  func testClaudeCodeIsAskedApartFromTheUsersSetUp() async throws {
    let variables = ["ANTHROPIC_API_KEY", "CLAUDE_CODE_OAUTH_TOKEN", "CLAUDE_CONFIG_DIR"]
    for name in variables { setenv(name, "fixture", 1) }
    defer { for name in variables { unsetenv(name) } }
    try claudeCode(reply: success(session))
    _ = try await provider().fetch()

    XCTAssertEqual(
      try written("arguments"),
      "--setting-sources  -p --input-format stream-json --output-format stream-json --verbose --strict-mcp-config --no-session-persistence\n"
    )
    XCTAssertEqual(
      try written("query"), #"{"type":"control_request","request_id":"2","request":{"subtype":"get_usage","skip_behaviors":true}}"# + "\n")
    let environment = try written("environment").split(separator: "\n")
    XCTAssertEqual(environment.filter { $0.hasPrefix("ANTHROPIC") || $0.hasPrefix("CLAUDE") }, [])
    XCTAssertTrue(environment.contains("DISABLE_AUTOUPDATER=1"), "a poll must not update Claude Code")
    let searchPath = "PATH=\(installed.deletingLastPathComponent().path):\(homebrew.path):"
    XCTAssertTrue(environment.contains { $0.hasPrefix(searchPath) }, "npm's launcher finds node there: \(environment)")
    XCTAssertEqual(URL(fileURLWithPath: try written("directory").trimmingCharacters(in: .newlines)).lastPathComponent, "empty")
  }

  /// Once it has answered, Claude Code ends when its input closes rather than by a signal: it may still be saving a login
  /// it has just renewed, and losing that would sign the user out. The fixture takes a second, since the real one was seen to
  /// take about 0.7 s, so a grace too short for that fails too.
  func testClaudeCodeIsLeftToEndByItself() async throws {
    try claudeCode(reply: success(session), secondsToEnd: 1)
    _ = try await provider().fetch()
    for _ in 0..<800 where (try? written("ending")) == nil { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertEqual(try written("ending"), "input closed\n")
  }

  /// The Claude app's own copy is enough, the newest of the versions it keeps: compared as numbers, since as text 2.1.99
  /// sorts above 2.1.358.
  func testTheClaudeAppsNewestCopyIsUsed() async throws {
    let versions = home.appendingPathComponent("Library/Application Support/Claude/claude-code")
    let copy = { (version: String) in versions.appendingPathComponent("\(version)/2e91923ba1d1/claude.app/Contents/MacOS/claude") }
    try claudeCode(at: copy("2.1.99"), reply: success("null"))
    try claudeCode(at: copy("2.1.358"), reply: success(session))
    let reading = try await provider().fetch()
    XCTAssertEqual(reading.metrics.map(\.id), ["claude:session"])
  }

  /// An installed Claude Code that does not know the request, cannot start, or ends without answering, as npm's launcher
  /// does once `node` is gone, leaves the next to be asked, so it does not hide a copy that works. The same holds for the
  /// sign-in: a copy too old to give its end date leaves the next to be asked, and the copy that answered is
  /// the one to sign in with.
  func testAClaudeCodeThatCannotAnswerLeavesTheNext() async throws {
    let extensionCopy = home.appendingPathComponent(
      ".vscode/extensions/anthropic.claude-code-2.1.358-darwin-arm64/resources/native-binary/claude")
    try claudeCode(at: extensionCopy, reply: success(session))
    let other = homebrew.appendingPathComponent("claude")
    try claudeCode(
      at: other, reply: #"{"subtype":"error","request_id":"2","error":"Unsupported control request subtype: get_usage"}"#,
      status: status(ends: nil))
    try FileManager.default.createDirectory(at: installed.deletingLastPathComponent(), withIntermediateDirectories: true)
    for broken in ["#!/no/such/interpreter\n", "#!/bin/sh\nexit 127\n"] {
      try ScriptFixture.writeExecutable(broken, to: installed)
      let opened = Box<URL?>(nil)
      let provider = provider(open: {
        opened.value = $0;
        return true
      })
      let reading = try await provider.fetch()
      XCTAssertEqual(reading.metrics.map(\.id), ["claude:session"], broken)
      let state = await provider.signInState()
      XCTAssertNotNil(state?.ends, broken)
      try await provider.startSignIn?()
      let script = try String(contentsOf: try XCTUnwrap(opened.value), encoding: .utf8)
      XCTAssertTrue(script.contains(extensionCopy.path), script)
    }
  }

  /// A Claude Code only the login shell knows of is asked for once, at launch, and only when no known location has one: the
  /// shell runs the user's login profile.
  func testTheLoginShellIsAskedOnlyForAClaudeCodeFoundNowhereElse() async throws {
    let elsewhere = root.appendingPathComponent("elsewhere/claude")
    let marker = root.appendingPathComponent("asked")
    let shell = root.appendingPathComponent("login-shell")
    try ScriptFixture.writeExecutable("#!/bin/sh\necho asked >> '\(marker.path)'\necho '__claude=\(elsewhere.path)'\n", to: shell)
    try claudeCode(at: elsewhere, reply: success(session))
    XCTAssertFalse(provider(loginShell: shell).resolver.detectSetUp(), "Claude Code was never used here")
    try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)

    let shellFound = provider(loginShell: shell)
    XCTAssertTrue(shellFound.resolver.detectSetUp())
    for _ in 0..<2 {
      let reading = try await shellFound.fetch()
      XCTAssertEqual(reading.metrics.map(\.id), ["claude:session"])
    }
    XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), "asked\n")

    try claudeCode(reply: success(session))
    let known = provider(loginShell: shell)
    XCTAssertTrue(known.resolver.detectSetUp())
    let binaries = await known.resolver.binaries()
    XCTAssertEqual(binaries, [installed])
    XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), "asked\n", "a known location has one")
  }

  /// With no Claude Code to ask, the log says where it was looked for.
  func testMissingClaudeCodeIsReported() async {
    let logged = Box<[String]>([])
    let missing = provider(log: { logged.append($0) })
    do {
      _ = try await missing.fetch()
      XCTFail("no Claude Code, no reading")
    } catch UsageError.claudeUnavailable {} catch { XCTFail("expected claudeUnavailable, got \(error)") }
    XCTAssertTrue(logged.value.contains { $0.contains("Application Support/Claude") }, "\(logged.value)")
    let state = await missing.signInState()
    XCTAssertNil(state, "a missing Claude Code says nothing of the sign-in")
  }

  // MARK: The sign-in

  /// A sign-in in force is no problem and gives the date it ends by. One whose date has passed is a problem though Claude
  /// Code still calls it logged in, and so is none at all. The fingerprint tells each from the next, which is what ends a
  /// sign-in hold.
  func testSignInStateFollowsClaudeCode() async throws {
    let cases: [(name: String, status: String, missing: Bool, ends: Bool)] = [
      ("in force", status(), false, true), ("in force, from a version that gives no date", status(ends: nil), false, false),
      ("ended", status(ends: "2020-01-03T03:38:08.070Z"), true, true), ("signed out", status(loggedIn: false, ends: nil), true, false),
    ]
    var fingerprints = Set<String>()
    for testCase in cases {
      try claudeCode(reply: success(session), status: testCase.status)
      let answered = await provider().signInState()
      let state = try XCTUnwrap(answered, testCase.name)
      XCTAssertEqual(state.problem?.isMissingSignIn == true, testCase.missing, testCase.name)
      XCTAssertEqual(state.ends != nil, testCase.ends, testCase.name)
      fingerprints.insert(state.fingerprint)
    }
    XCTAssertEqual(fingerprints.count, cases.count)
  }

  /// Signing in opens a file that runs the found Claude Code's own sign-in, whatever its path holds, and for the default
  /// account, the one TokenRation asks about, whatever the user's profile sets.
  func testSigningInRunsClaudeCodesOwnSignIn() async throws {
    root = root.appendingPathComponent("it's a home")
    try claudeCode(reply: success(session))
    let opened = Box<URL?>(nil)
    try await provider(open: {
      opened.value = $0;
      return true
    }).startSignIn?()
    let script = try XCTUnwrap(opened.value)
    XCTAssertEqual(script.pathExtension, "command", "what makes Terminal the app that opens it")
    setenv("CLAUDE_CONFIG_DIR", "/elsewhere", 1)
    defer { unsetenv("CLAUDE_CONFIG_DIR") }
    let run = try ScriptFixture.run(script, arguments: [], outputIn: root)
    XCTAssertEqual(run.status, 0, run.standardError)
    XCTAssertEqual(try written("signed-in"), "auth login default\n")

    do {
      try await provider(open: { _ in false }).startSignIn?()
      XCTFail("nothing opened, so nothing was started")
    } catch UsageError.signInNotOpened {}
  }
}
