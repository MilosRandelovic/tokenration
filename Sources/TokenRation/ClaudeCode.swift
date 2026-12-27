import Foundation
import os

/// Claude Code on this Mac: where its CLI is, what it is asked and how the user signs in to it.
///
/// TokenRation asks this CLI for everything it shows of Claude and touches neither the login nor the sign-in behind it.
/// The login is what Claude Code sends: it lasts eight hours, and Claude Code renews one that has run out. The sign-in
/// is what it renews the login with: it ends after about a month whatever is done, and only the user can make another.
/// Both are left to Claude Code because of Anthropic's terms: see AGENTS.md, "Auth is read-only, and Claude's is not read
/// at all". A Mac where only the Claude app is used needs no terminal to keep its login, because each fetch has Claude Code
/// renew one that has run out.
enum ClaudeCode {
  // MARK: - The CLI

  /// Finds `claude`. Detection and every fetch hold the same instance, the one `AppDependencies` builds, as they do for
  /// codex and for the same reason: only launch detection asks the login shell, and what it answered reaches a fetch only
  /// through here.
  final class Resolver: Sendable {
    let roots: CodexBinary.Roots
    /// The shell launch detection asks when no `claude` is at a known location.
    private let loginShell: URL
    /// Where a missing or failing Claude Code is recorded: the app's log in the app, a capture in tests.
    let log: @Sendable (_ message: String) -> Void
    /// What the login shell answered at launch.
    private let shellAnswer = OSAllocatedUnfairLock<URL?>(initialState: nil)
    private let launchSearch = LaunchSearch()

    init(roots: CodexBinary.Roots, loginShell: URL, log: @escaping @Sendable (_ message: String) -> Void) {
      self.roots = roots
      self.loginShell = loginShell
      self.log = log
    }

    /// Whether Claude Code has been used on this Mac: its `.claude` directory exists, which uninstalling it may leave
    /// behind. A `claude` is then looked for in the background, and `AppDelegate` hides the Claude tab if `isInstalled()`
    /// says there is none.
    func detectSetUp() -> Bool {
      guard FileManager.default.fileExists(atPath: roots.home.appendingPathComponent(".claude").path) else { return false }
      launchSearch.start { [self] in
        if let first = installed().first { return log("[claude] detection: using \(first.path)") }
        let answer = CodexBinary.loginShellLookup(
          for: "claude", shell: loginShell, deadline: CodexBinary.loginShellDeadline,
          outputDirectory: FileManager.default.temporaryDirectory, log: log)
        log("[claude] detection: \(answer.map { "using \($0)" } ?? "no claude through the login shell or in \(searchedFolders)")")
        shellAnswer.withLock { $0 = answer.map(URL.init(fileURLWithPath:)) }
      }
      return true
    }

    /// Whether there is a `claude` for a fetch to start, once launch detection's search has finished.
    func isInstalled() async -> Bool { await !binaries().isEmpty }

    /// Every `claude` there is to run, in the order they are tried, once launch detection's search has finished: those at a
    /// known location, or else the one the login shell answered with at launch, if it is still there.
    func binaries() async -> [URL] {
      await launchSearch.finished()
      let installed = installed()
      guard installed.isEmpty, let answer = shellAnswer.withLock({ $0 }), CodexBinary.isLaunchable(answer.path) else { return installed }
      return [answer]
    }

    /// The folders searched, for the log: a folder that is missing has no candidate to name.
    var searchedFolders: String { ClaudeCode.searchedFolders(in: roots) }

    private func installed() -> [URL] { ClaudeCode.candidates(in: roots).filter { CodexBinary.isLaunchable($0.path) } }
  }

  /// Where `claude` may be: what the user installed, by Anthropic's installer, by Homebrew or npm on Homebrew's node or by
  /// npm on nvm's node, then the copy the Claude app keeps for its Code tab and the VS Code extension's. An older Claude
  /// Code's own local install comes last, since only older versions installed themselves there, and one that hung until the
  /// timeout would end the fetch before a newer copy is asked. It is reached through an alias in an interactive profile,
  /// which the login shell does not read. All of them use one sign-in. Each app's copy sits under a folder named for its
  /// version, which an update replaces, so they are listed afresh each time.
  private static func candidates(in roots: CodexBinary.Roots) -> [URL] {
    let home = roots.home
    let nvm = newestFirst(in: home.appendingPathComponent(nvmVersions)).map { $0.appendingPathComponent("bin/claude") }
    let claudeApp = newestFirst(in: home.appendingPathComponent(claudeAppVersions)).flatMap { version in
      newestFirst(in: version).map { $0.appendingPathComponent("claude.app/Contents/MacOS/claude") }
    }
    let visualStudioCode = newestFirst(in: home.appendingPathComponent(visualStudioCodeExtensions)).filter {
      $0.lastPathComponent.hasPrefix("anthropic.claude-code-")
    }.map { $0.appendingPathComponent("resources/native-binary/claude") }
    let folders = [home.appendingPathComponent(localBin)] + roots.binDirectories
    let olderLocal = home.appendingPathComponent(olderLocalInstall).appendingPathComponent("claude")
    return folders.map { $0.appendingPathComponent("claude") } + nvm + claudeApp + visualStudioCode + [olderLocal]
  }

  private static func searchedFolders(in roots: CodexBinary.Roots) -> String {
    let rest = [nvmVersions, claudeAppVersions, visualStudioCodeExtensions, olderLocalInstall].map { roots.home.appendingPathComponent($0) }
    return ([roots.home.appendingPathComponent(localBin)] + roots.binDirectories + rest).map(\.path).joined(separator: ", ")
  }

  private static let localBin = ".local/bin"
  private static let olderLocalInstall = ".claude/local"
  private static let nvmVersions = ".nvm/versions/node"
  private static let claudeAppVersions = "Library/Application Support/Claude/claude-code"
  private static let visualStudioCodeExtensions = ".vscode/extensions"

  /// What `directory` holds, by name, the newest version first: compared as numbers, since as text 2.1.99 would sort above
  /// 2.1.358.
  private static func newestFirst(in directory: URL) -> [URL] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    return names.sorted { $0.compare($1, options: .numeric) == .orderedDescending }.map { directory.appendingPathComponent($0) }
  }

  // MARK: - Asking it

  /// Asks for the usage behind Claude Code's `/usage` screen, over the stream of JSON it speaks to a program that runs it.
  /// It calls no model and costs no quota. None of the user's MCP servers are started for it. `skip_behaviors` leaves out a
  /// report on the user's own sessions that takes several seconds to put together.
  static let usageRequest = request(
    arguments: [
      "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--strict-mcp-config",
      "--no-session-persistence",
    ], question: .query(#"{"type":"control_request","request_id":"2","request":{"subtype":"get_usage","skip_behaviors":true}}"#))

  /// Asks what Claude Code is signed in to. It works offline and was not seen to renew the login, so it does not depend on
  /// the usage endpoint: see AGENTS.md, "Be a good citizen with the usage endpoints".
  static let signInRequest = request(arguments: ["auth", "status", "--json"], question: .arguments)

  /// Claude Code as TokenRation starts it: with none of the user's settings, and so none of their hooks or plugins, which a
  /// poll must not run, no session left behind and no update of itself behind the user's back.
  ///
  /// It runs in macOS's own empty directory, so it finds no project to read. The variables that would point it at
  /// another account, an API key or another server are withheld, and the settings, which can hold the same ones, are left
  /// out, so it answers for the plan the user is signed in to.
  ///
  /// It gets time to end by itself, because ending it while it renews the login could lose the sign-in. Ten seconds is well
  /// above the 0.7 seconds or so it was seen to take once its input closes.
  private static func request(arguments: [String], question: RPCRequest.Question) -> RPCRequest {
    RPCRequest(
      label: "claude", arguments: ["--setting-sources", ""] + arguments, environment: ["DISABLE_AUTOUPDATER": "1"],
      withheldVariables: ["ANTHROPIC", "CLAUDE"], directory: URL(fileURLWithPath: "/var/empty"), question: question, exitGrace: 10,
      unavailable: .claudeUnavailable, unanswered: .claudeUnavailable,
      rejection: { $0.summary.lowercased().contains("unsupported") ? .claudeUnsupported : .badResponse })
  }

  /// What `claude auth status` says of the sign-in. The rest of its answer, which names the account, is not read.
  struct SignIn: Decodable, Sendable {
    let loggedIn: Bool
    /// The latest moment the sign-in can end. Using Claude Code does not move it; only signing in again does. Versions
    /// before 2.1.318 do not give it.
    let loginExpiresAt: String?

    /// The state of the sign-in at `now`. One whose end has passed is still called logged in, but its login can no longer be renewed.
    /// The last eight-hour login may still work for some hours after that, and signing in is the right advice then too.
    func state(at now: Date) -> SignInState {
      let ends = loginExpiresAt.flatMap(ClaudeCode.parseDate)
      let isMissing = !loggedIn || ends.map { $0 <= now } == true
      return SignInState(
        fingerprint: loggedIn ? "signed in until \(loginExpiresAt ?? "an unknown date")" : "none", problem: isMissing ? .notSignedIn : nil,
        ends: ends)
    }
  }

  // MARK: - Signing in

  /// Writes, in `directory`, the file that signs the user in: Terminal runs a `.command` file it is asked to open, and
  /// this one runs Claude Code's own sign-in, which opens Anthropic's page in the browser. The user signs in to the
  /// unmodified Claude Code there, and TokenRation sees none of it.
  static func writeSignInScript(running binary: URL, in directory: URL) throws -> URL {
    let quoted = "'" + binary.path.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    let script = directory.appendingPathComponent("Sign in to Claude.command")
    // The sign-in TokenRation reads is the default one, which a profile that sets this variable would pass by.
    try Data("#!/bin/sh\nunset CLAUDE_CONFIG_DIR\nexec \(quoted) auth login\n".utf8).write(to: script, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    return script
  }

  /// Claude's timestamps come with fractional seconds (`2027-01-03T03:38:08.070Z`) and without (`2026-12-29T04:00:00+00:00`).
  static func parseDate(_ string: String) -> Date? {
    let withFraction = ISO8601DateFormatter()
    withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = withFraction.date(from: string) { return date }
    let plain = ISO8601DateFormatter()
    plain.formatOptions = [.withInternetDateTime]
    return plain.date(from: string)
  }
}
