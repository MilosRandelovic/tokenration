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

  /// Codex uninstalled with its credentials left behind: once the search finds no codex, its tab goes, another
  /// provider is selected, and its pin leaves the menu bar but stays saved, so a launch that finds codex shows it
  /// again. With no other provider to show, the tab stays, so its error is not replaced by Claude's sign-in message. A
  /// codex only a slow login shell finds keeps its tab, since the check waits for the search to end.
  func testCodexIsHiddenOnceTheSearchFindsNone() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("tokenration-app-delegate-\(UUID().uuidString)")
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    let roots = fixtureRoots(under: root)
    let credentials = roots.home.appendingPathComponent(".codex/auth.json")
    try FileManager.default.createDirectory(at: credentials.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("{}".utf8).write(to: credentials)

    let alone = AppDelegate(dependencies: makeDependencies(roots: roots))
    await alone.hideCodexIfNotInstalled()
    XCTAssertEqual(alone.providers.available, [.codex])

    try FileManager.default.createDirectory(at: roots.home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
    let shellInstalled = root.appendingPathComponent("shell-installed/codex")
    let slowShell = root.appendingPathComponent("slow-login-shell")
    try FileManager.default.createDirectory(at: shellInstalled.deletingLastPathComponent(), withIntermediateDirectories: true)
    try ScriptFixture.writeExecutable("#!/bin/sh\n", to: shellInstalled)
    try ScriptFixture.writeExecutable("#!/bin/sh\nsleep 1\necho '__codex=\(shellInstalled.path)'\n", to: slowShell)
    let slow = AppDelegate(dependencies: makeDependencies(roots: roots, loginShell: slowShell))
    await slow.hideCodexIfNotInstalled()
    XCTAssertEqual(slow.providers.available, [.claude, .codex], "the check waits for the login shell's answer")

    let logged = Box<[String]>([])
    let dependencies = makeDependencies(roots: roots, log: { logged.value.append($0) })
    dependencies.defaults.set(["claude:weekly", "codex:window"], forKey: "shownMetricIDs")
    let app = AppDelegate(dependencies: dependencies)
    app.providers.selected = .codex
    app.providers.startAll()
    await app.hideCodexIfNotInstalled()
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
    await installed.hideCodexIfNotInstalled()
    XCTAssertEqual(installed.providers.available, [.claude, .codex])
    XCTAssertTrue(installed.prefs.shownMetricIDs.contains("codex:window"), "the saved pin is shown again")
  }
}
