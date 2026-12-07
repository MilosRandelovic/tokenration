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
}
