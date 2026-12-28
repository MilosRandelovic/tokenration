import Foundation
import XCTest

@testable import TokenRation

// MARK: - App wiring

@MainActor final class AppDelegateTests: XCTestCase {
  /// Launch detection searches the dependencies' own resolver, the one every fetch holds, so what the login shell
  /// answers at launch reaches a fetch: built with a resolver of its own, detection would leave this one unsearched and
  /// a fetch would find no codex. The fixture Mac is signed in to Codex, has codex at no known location, and has a
  /// login shell that answers with a fixture codex.
  func testDetectionSearchesTheResolverFetchesHold() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("tokenration-app-delegate-\(UUID().uuidString)")
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    let roots = fixtureRoots(under: root)
    let credentials = roots.home.appendingPathComponent(".codex/auth.json")
    try FileManager.default.createDirectory(at: credentials.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("{}".utf8).write(to: credentials)
    let codex = root.appendingPathComponent("shell-installed/codex")
    let shell = root.appendingPathComponent("login-shell")
    for (file, script) in [(codex, "#!/bin/sh\n"), (shell, "#!/bin/sh\necho '__codex=\(codex.path)'\n")] {
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(script.utf8).write(to: file)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }
    let dependencies = makeDependencies(roots: roots, loginShell: shell)

    _ = AppDelegate(dependencies: dependencies)
    await dependencies.codexResolver.detectionFinished()
    XCTAssertEqual(dependencies.codexResolver.forFetch(), codex.path, "a fetch finds the codex the login shell answered at launch")
  }

  /// Claude Code uninstalled with its settings left behind is hidden as Codex is in
  /// `testCodexIsHiddenOnceTheSearchFindsNone`, its pin saved for a launch that finds it again. One that only the login
  /// shell finds keeps its tab, and its fetches start it. With neither CLI found it is Codex's tab that stays.
  func testClaudeIsHiddenOnceTheSearchFindsNone() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("tokenration-app-delegate-\(UUID().uuidString)")
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    let roots = fixtureRoots(under: root)
    let codex = roots.applications.appendingPathComponent("ChatGPT.app/Contents/Resources/codex")
    let shellInstalled = root.appendingPathComponent("shell-installed/claude")
    for directory in [".claude", ".codex"].map(roots.home.appendingPathComponent)
      + [codex, shellInstalled].map({ $0.deletingLastPathComponent() })
    { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
    try Data("{}".utf8).write(to: roots.home.appendingPathComponent(".codex/auth.json"))
    let neither = AppDelegate(dependencies: makeDependencies(roots: roots))
    await neither.hideProvidersNotInstalled()
    XCTAssertEqual(neither.providers.available, [.codex])

    for file in [codex, shellInstalled] { try ScriptFixture.writeExecutable("#!/bin/sh\n", to: file) }
    let shell = root.appendingPathComponent("login-shell")
    try ScriptFixture.writeExecutable("#!/bin/sh\nsleep 1\necho '__claude=\(shellInstalled.path)'\n", to: shell)
    let dependencies = makeDependencies(roots: roots, loginShell: shell)
    let found = AppDelegate(dependencies: dependencies)
    await found.hideProvidersNotInstalled()
    XCTAssertEqual(found.providers.available, [.claude, .codex], "the check waits for the login shell's answer")
    let binaries = await dependencies.claudeResolver.binaries()
    XCTAssertEqual(binaries, [shellInstalled])

    let gone = makeDependencies(roots: roots)
    gone.defaults.set(["claude:weekly", "codex:window"], forKey: "shownMetricIDs")
    let app = AppDelegate(dependencies: gone)
    await app.hideProvidersNotInstalled()
    XCTAssertEqual(app.providers.available, [.codex])
    XCTAssertEqual(app.prefs.shownMetricIDs, ["codex:window"])
    XCTAssertEqual(gone.defaults.stringArray(forKey: "shownMetricIDs"), ["claude:weekly", "codex:window"], "the pin stays saved")
  }

  /// Codex uninstalled with its credentials left behind: once the search finds no codex, its tab goes, another
  /// provider is selected, and its pin leaves the menu bar but stays saved, so a launch that finds codex shows it
  /// again. With no other provider to show, the tab stays, so its error is not replaced by Claude's `claudeUnavailable`. A
  /// codex only a slow login shell finds keeps its tab, since the check waits for the search to end.
  func testCodexIsHiddenOnceTheSearchFindsNone() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("tokenration-app-delegate-\(UUID().uuidString)")
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    let roots = fixtureRoots(under: root)
    let credentials = roots.home.appendingPathComponent(".codex/auth.json")
    try FileManager.default.createDirectory(at: credentials.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("{}".utf8).write(to: credentials)

    let alone = AppDelegate(dependencies: makeDependencies(roots: roots))
    await alone.hideProvidersNotInstalled()
    XCTAssertEqual(alone.providers.available, [.codex])

    let claude = roots.home.appendingPathComponent(".local/bin/claude")
    for directory in [roots.home.appendingPathComponent(".claude"), claude.deletingLastPathComponent()] {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    try ScriptFixture.writeExecutable("#!/bin/sh\n", to: claude)
    let shellInstalled = root.appendingPathComponent("shell-installed/codex")
    let slowShell = root.appendingPathComponent("slow-login-shell")
    try FileManager.default.createDirectory(at: shellInstalled.deletingLastPathComponent(), withIntermediateDirectories: true)
    try ScriptFixture.writeExecutable("#!/bin/sh\n", to: shellInstalled)
    try ScriptFixture.writeExecutable("#!/bin/sh\nsleep 1\necho '__codex=\(shellInstalled.path)'\n", to: slowShell)
    let slow = AppDelegate(dependencies: makeDependencies(roots: roots, loginShell: slowShell))
    await slow.hideProvidersNotInstalled()
    XCTAssertEqual(slow.providers.available, [.claude, .codex], "the check waits for the login shell's answer")

    let logged = Box<[String]>([])
    let dependencies = makeDependencies(roots: roots, log: { logged.append($0) })
    dependencies.defaults.set(["claude:weekly", "codex:window"], forKey: "shownMetricIDs")
    let app = AppDelegate(dependencies: dependencies)
    app.providers.selected = .codex
    app.providers.startAll()
    await app.hideProvidersNotInstalled()
    XCTAssertEqual(app.providers.available, [.claude])
    XCTAssertEqual(app.providers.selected, .claude)
    XCTAssertNil(app.providers.model(for: .codex))
    XCTAssertTrue(logged.value.contains("[codex] poll loop stopped"), "no longer polled; logged: \(logged.value)")
    XCTAssertEqual(app.prefs.shownMetricIDs, ["claude:weekly"])
    app.prefs.toggle("claude:session")
    XCTAssertEqual(
      dependencies.defaults.stringArray(forKey: "shownMetricIDs"), ["claude:weekly", "claude:session", "codex:window"],
      "the saved pin is kept, whatever is pinned meanwhile")
    app.providers.stopAll()

    let codex = roots.binDirectories[0].appendingPathComponent("codex")
    try FileManager.default.createDirectory(at: codex.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("#!/bin/sh\n".utf8).write(to: codex)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: codex.path)
    let installed = AppDelegate(dependencies: makeDependencies(roots: roots, defaults: dependencies.defaults))
    await installed.hideProvidersNotInstalled()
    XCTAssertEqual(installed.providers.available, [.claude, .codex])
    XCTAssertTrue(installed.prefs.shownMetricIDs.contains("codex:window"), "the saved pin is shown again")
  }
}
