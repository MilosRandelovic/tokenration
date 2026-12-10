import Foundation
import XCTest

/// `scripts/update-cask.sh`, on copies of the tap's own cask in a directory of the test's own.
final class CaskUpdateTests: XCTestCase {
  private let sha = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

  /// The tap's cask as the script should leave it for 1.2.2 and `sha`.
  private var released: String {
    caskOffering("1.2.2").replacingOccurrences(
      of: #"  sha256 "97c187878df70855de6aff61ce1748bd605e92967c53d2a6f68933e150684464""#, with: #"  sha256 "\#(sha)""#)
  }

  /// Writes `cask` to a file of the test's own, runs the script on it, `version` and `sha256` (`sha` when nil) after any `options`,
  /// and returns the result and what the file holds afterwards.
  private func update(_ cask: String, options: [String] = [], version: String = "1.2.2", sha256: String? = nil) throws -> (
    result: ScriptResult, cask: URL, written: String
  ) {
    let directory = try makeScriptDirectory("cask-update")
    let file = directory.appendingPathComponent("tokenration.rb")
    try Data(cask.utf8).write(to: file)
    let result = try ScriptFixture.run(
      ScriptFixture.script("update-cask.sh"), arguments: options + [file.path, version, sha256 ?? sha], outputIn: directory)
    return (result, file, try String(contentsOf: file, encoding: .utf8))
  }

  func testTheTapsCaskIsRewrittenToTheRelease() throws {
    let (result, _, written) = try update(tapCask)
    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertNotEqual(released, tapCask)
    XCTAssertEqual(written, released)
    XCTAssertEqual(result.standardError, "")
  }

  /// A version of any number of parts, each of any number of digits, is written whole.
  func testAVersionOfAnyNumberOfPartsIsWritten() throws {
    for version in ["1.2.10", "10", "1.2.3.4"] {
      let (result, _, written) = try update(tapCask, version: version)
      XCTAssertEqual(result.status, 0, result.standardError)
      XCTAssertEqual(written, released.replacingOccurrences(of: #"  version "1.2.2""#, with: #"  version "\#(version)""#), version)
    }
  }

  func testADryRunPrintsTheRewriteAndWritesNothing() throws {
    let (result, _, written) = try update(tapCask, options: ["--dry-run"])
    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertEqual(result.standardOutput, released)
    XCTAssertEqual(written, tapCask)
  }

  /// Each cask shape update-cask.sh refuses is refused, and the cask is left as it was. `require_one_line` takes two counts of
  /// each key once: lines that start with the key, and lines of the key-and-one-quoted-value shape. No version line and two
  /// version lines move both counts, a second version line of another shape only the first, and a version line of another shape
  /// only the second. The sha256 cases move the checksum line's counts the same way: no line and two lines both, a line of
  /// another shape only the second.
  func testACaskOfAnyOtherShapeIsRefusedAndLeftAlone() throws {
    let versionLine = #"  version "1.2.1""#
    let shaLine = #"  sha256 "97c187878df70855de6aff61ce1748bd605e92967c53d2a6f68933e150684464""#
    let shapes = [
      (
        "no version line", tapCask.replacingOccurrences(of: versionLine + "\n", with: ""), "version",
        "0 starting '  version ', 0 of that shape"
      ),
      (
        "two version lines", tapCask.replacingOccurrences(of: versionLine, with: versionLine + "\n" + versionLine), "version",
        "2 starting '  version ', 2 of that shape"
      ),
      (
        "a second version line of another shape", tapCask.replacingOccurrences(of: versionLine, with: versionLine + "\n  version :latest"),
        "version", "2 starting '  version ', 1 of that shape"
      ),
      (
        "a version line of another shape", tapCask.replacingOccurrences(of: versionLine, with: versionLine + " # pinned"), "version",
        "1 starting '  version ', 0 of that shape"
      ),
      ("no sha256 line", tapCask.replacingOccurrences(of: shaLine + "\n", with: ""), "sha256", "0 starting '  sha256 ', 0 of that shape"),
      (
        "two sha256 lines", tapCask.replacingOccurrences(of: shaLine, with: shaLine + "\n" + shaLine), "sha256",
        "2 starting '  sha256 ', 2 of that shape"
      ),
      (
        "a sha256 line of another shape", tapCask.replacingOccurrences(of: shaLine, with: "  sha256 :no_check"), "sha256",
        "1 starting '  sha256 ', 0 of that shape"
      ),
    ]
    for (name, cask, key, counts) in shapes {
      XCTAssertNotEqual(cask, tapCask, name)
      let (result, file, written) = try update(cask)
      XCTAssertEqual(result.status, 1, name)
      XCTAssertEqual(result.standardError, "error: \(file.path) needs exactly one line '  \(key) \"...\"', and has \(counts)\n", name)
      XCTAssertEqual(written, cask, name)
    }
  }

  /// A `version` or `sha256` line indented deeper than the cask's own, as one inside the `livecheck` block would be, is neither
  /// of the lines the script rewrites, so it is left as it is. The shape is constructed: the tap's cask has no such line.
  func testNestedVersionAndShaLinesAreLeftAsTheyAre() throws {
    let nested = "    url :url\n    version \"9.9.9\"\n    sha256 \"\(String(repeating: "f", count: 64))\"\n"
    let cask = tapCask.replacingOccurrences(of: "    url :url\n", with: nested)
    XCTAssertNotEqual(cask, tapCask)
    let (result, _, written) = try update(cask)
    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertEqual(written, released.replacingOccurrences(of: "    url :url\n", with: nested))
  }

  func testAVersionTheAppCouldNotReadIsRefused() throws {
    for version in ["v1.2.2", "1.2.x", "1..2", "1.2.", "", "1.2.2\nx"] {
      let (result, _, written) = try update(tapCask, version: version)
      XCTAssertEqual(result.status, 1, version)
      XCTAssertEqual(result.standardError, "error: version '\(version)' is not numeric parts separated by dots\n", version)
      XCTAssertEqual(written, tapCask, version)
    }
  }

  func testAShaThatIsNotSixtyFourLowercaseHexDigitsIsRefused() throws {
    for sha256 in [sha.uppercased(), String(sha.dropLast()), sha + "0", String(sha.dropLast()) + "g", sha + "\nx"] {
      let (result, _, written) = try update(tapCask, sha256: sha256)
      XCTAssertEqual(result.status, 1, sha256)
      XCTAssertEqual(result.standardError, "error: sha256 '\(sha256)' is not 64 lowercase hex digits\n", sha256)
      XCTAssertEqual(written, tapCask, sha256)
    }
  }

  func testAMissingCaskIsRefused() throws {
    let directory = try makeScriptDirectory("cask-update")
    let missing = directory.appendingPathComponent("tokenration.rb")
    let result = try ScriptFixture.run(
      ScriptFixture.script("update-cask.sh"), arguments: [missing.path, "1.2.2", sha], outputIn: directory)
    XCTAssertEqual(result.status, 1)
    XCTAssertEqual(result.standardError, "error: no cask at \(missing.path)\n")
  }

  func testWrongArgumentsReportUsage() throws {
    let directory = try makeScriptDirectory("cask-update")
    for arguments in [[], ["cask.rb", "1.2.2"], ["--dry-run", "cask.rb", "1.2.2"], ["cask.rb", "1.2.2", sha, "extra"]] {
      let result = try ScriptFixture.run(ScriptFixture.script("update-cask.sh"), arguments: arguments, outputIn: directory)
      XCTAssertEqual(result.status, 2, "\(arguments)")
      XCTAssertTrue(result.standardError.contains("usage:"), "\(arguments): \(result.standardError)")
    }
  }
}

/// `update_tap_cask` in `scripts/common.sh`, run from a copy of common.sh beside a stub `update-cask.sh` that records its
/// arguments. CI runs the suite with GITHUB_ACTIONS=true, so every case sets or removes GITHUB_ACTIONS and TAP_CASK itself.
final class TapCaskUpdateTests: XCTestCase {
  private let sha = String(repeating: "a", count: 64)

  /// Runs `update_tap_cask` for 1.2.2 and `sha` from a checkout in a directory of the test's own, on a cask that exists when
  /// `present`, in GitHub Actions when `actions`, and with a stub that fails when `stubFails`. The cask is one TAP_CASK names
  /// when `tapCaskSet`, and the sibling tap checkout's otherwise, with TAP_CASK unset. Returns the result, the cask's path as
  /// `update_tap_cask` names it, and the stub's recorded arguments, one call a line, or nil when it was not called.
  private func updateTapCask(present: Bool, actions: Bool, tapCaskSet: Bool, stubFails: Bool = false) throws -> (
    result: ScriptResult, cask: String, calls: String?
  ) {
    let directory = try makeScriptDirectory("tap-cask")
    let checkout = directory.appendingPathComponent("tokenration")
    let scripts = checkout.appendingPathComponent("scripts")
    try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: ScriptFixture.script("common.sh"), to: scripts.appendingPathComponent("common.sh"))
    let calls = directory.appendingPathComponent("calls")
    try ScriptFixture.writeExecutable(
      "#!/bin/sh\nprintf '%s\\n' \"$*\" >> '\(calls.path)'\n" + (stubFails ? "exit 3\n" : ""),
      to: scripts.appendingPathComponent("update-cask.sh"))
    let file = directory.appendingPathComponent(tapCaskSet ? "elsewhere/tokenration.rb" : "homebrew-tokenration/Casks/tokenration.rb")
    let cask = tapCaskSet ? file.path : "../homebrew-tokenration/Casks/tokenration.rb"
    if present {
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(tapCask.utf8).write(to: file)
    }
    var environment = ["-u", "GITHUB_ACTIONS", "-u", "TAP_CASK"]
    if actions { environment.append("GITHUB_ACTIONS=true") }
    if tapCaskSet { environment.append("TAP_CASK=\(cask)") }
    let result = try ScriptFixture.run(
      URL(fileURLWithPath: "/usr/bin/env"),
      arguments: environment + [
        "/bin/bash", "-c", #"set -euo pipefail; cd "$1" || exit 9; shift; source scripts/common.sh; update_tap_cask "$@""#, "bash",
        checkout.path, "1.2.2", sha,
      ], outputIn: directory, named: "update_tap_cask")
    return (result, cask, try? String(contentsOf: calls, encoding: .utf8))
  }

  func testInGitHubActionsAPresentCaskIsRewritten() throws {
    let (result, cask, calls) = try updateTapCask(present: true, actions: true, tapCaskSet: false)
    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertEqual(result.standardOutput, "")
    XCTAssertEqual(result.standardError, "")
    XCTAssertEqual(calls, "\(cask) 1.2.2 \(sha)\n")
  }

  func testInALocalRunAPresentCaskIsOnlyPrinted() throws {
    let (result, cask, calls) = try updateTapCask(present: true, actions: false, tapCaskSet: false)
    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertEqual(result.standardOutput, "")
    XCTAssertEqual(result.standardError, "")
    XCTAssertEqual(calls, "--dry-run \(cask) 1.2.2 \(sha)\n")
  }

  /// In GitHub Actions a missing cask fails even with TAP_CASK unset, so the release stops before its tag.
  func testInGitHubActionsAMissingCaskFails() throws {
    let (result, cask, calls) = try updateTapCask(present: false, actions: true, tapCaskSet: false)
    XCTAssertEqual(result.status, 1)
    XCTAssertEqual(result.standardOutput, "")
    XCTAssertEqual(result.standardError, "ERROR: No cask at \(cask).\n")
    XCTAssertNil(calls)
  }

  func testInALocalRunAMissingCaskThatTapCaskNamesFails() throws {
    let (result, cask, calls) = try updateTapCask(present: false, actions: false, tapCaskSet: true)
    XCTAssertEqual(result.status, 1)
    XCTAssertEqual(result.standardOutput, "")
    XCTAssertEqual(result.standardError, "ERROR: No cask at \(cask).\n")
    XCTAssertNil(calls)
  }

  func testInALocalRunWithNoCaskAndNoTapCaskThereIsNothingToPrint() throws {
    let (result, _, calls) = try updateTapCask(present: false, actions: false, tapCaskSet: false)
    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertEqual(result.standardError, "")
    XCTAssertNil(calls)
  }

  func testACaskThatUpdateCaskRefusesFails() throws {
    for actions in [true, false] {
      let (result, cask, calls) = try updateTapCask(present: true, actions: actions, tapCaskSet: false, stubFails: true)
      XCTAssertEqual(result.status, 3, "actions: \(actions)")
      XCTAssertEqual(calls, (actions ? "" : "--dry-run ") + "\(cask) 1.2.2 \(sha)\n", "actions: \(actions)")
    }
  }
}

/// `scripts/release-notes.sh`, on changelogs of the tests' own.
final class ReleaseNotesTests: XCTestCase {
  private let changelog = """
    # Changelog

    ## [1.3.0] - 2026-12-11

    - A version whose heading carries more than the version.

    ## [1.2.2]

    - First.

    - Second.


    ## [1.2.1]

    - Older.

    """

  private func notes(_ arguments: [String], changelog contents: String? = nil) throws -> (result: ScriptResult, changelog: URL) {
    let directory = try makeScriptDirectory("release-notes")
    let file = directory.appendingPathComponent("CHANGELOG.md")
    try Data((contents ?? changelog).utf8).write(to: file)
    let result = try ScriptFixture.run(ScriptFixture.script("release-notes.sh"), arguments: arguments + [file.path], outputIn: directory)
    return (result, file)
  }

  func testASectionIsPrintedUpToTheNextHeadingWithoutTheBlankLinesAroundIt() throws {
    let (result, _) = try notes(["1.2.2"])
    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertEqual(result.standardOutput, "- First.\n\n- Second.\n")
    XCTAssertEqual(result.standardError, "")
  }

  func testTheLastSectionRunsToTheEndOfTheChangelog() throws {
    let (result, _) = try notes(["1.2.1"])
    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertEqual(result.standardOutput, "- Older.\n")
  }

  /// A `###` subheading inside a section is part of its notes: only a `## ` heading ends the section.
  func testASubheadingInsideASectionIsPartOfItsNotes() throws {
    let (result, _) = try notes(
      ["1.2.2"], changelog: "# Changelog\n\n## [1.2.2]\n\n- First.\n\n### Fixed\n\n- Second.\n\n## [1.2.1]\n\n- Older.\n")
    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertEqual(result.standardOutput, "- First.\n\n### Fixed\n\n- Second.\n")
  }

  /// 1.2.3's heading is absent, and 1.3.0's carries a date after the version: a heading is the version's only when it is the
  /// whole line, as the changelog writes it.
  func testAVersionWithNoSectionIsRefused() throws {
    for version in ["1.2.3", "1.3.0"] {
      let (result, file) = try notes([version])
      XCTAssertEqual(result.status, 1, version)
      XCTAssertEqual(result.standardOutput, "", version)
      XCTAssertEqual(result.standardError, "error: \(file.path) has no notes under '## [\(version)]'\n", version)
    }
  }

  /// A line of spaces or tabs alone is blank as well, so a space-only line before the notes and a tab-only line after them are
  /// trimmed as empty ones are.
  func testWhitespaceOnlyLinesAroundTheNotesAreTrimmed() throws {
    let (result, _) = try notes(["1.2.2"], changelog: "# Changelog\n\n## [1.2.2]\n \n- First.\n\t\n## [1.2.1]\n\n- Older.\n")
    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertEqual(result.standardOutput, "- First.\n")
  }

  /// A section of nothing but spaces and tabs has no notes either.
  func testASectionOfWhitespaceOnlyLinesIsRefused() throws {
    let (result, file) = try notes(["1.2.2"], changelog: "# Changelog\n\n## [1.2.2]\n \n\t\n## [1.2.1]\n\n- Older.\n")
    XCTAssertEqual(result.status, 1)
    XCTAssertEqual(result.standardOutput, "")
    XCTAssertEqual(result.standardError, "error: \(file.path) has no notes under '## [1.2.2]'\n")
  }

  /// Given VERSION alone, the script reads the CHANGELOG.md beside its `scripts/` directory, as release.yml runs it: here a copy of
  /// the script beside a changelog of the test's own, never the repository's.
  func testWithoutAChangelogArgumentTheOneBesideScriptsIsRead() throws {
    let directory = try makeScriptDirectory("release-notes")
    let scripts = directory.appendingPathComponent("scripts")
    try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
    let script = scripts.appendingPathComponent("release-notes.sh")
    try FileManager.default.copyItem(at: ScriptFixture.script("release-notes.sh"), to: script)
    try Data(changelog.utf8).write(to: directory.appendingPathComponent("CHANGELOG.md"))
    let result = try ScriptFixture.run(script, arguments: ["1.2.2"], outputIn: directory)
    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertEqual(result.standardOutput, "- First.\n\n- Second.\n")
  }

  func testAMissingChangelogIsRefused() throws {
    let directory = try makeScriptDirectory("release-notes")
    let missing = directory.appendingPathComponent("CHANGELOG.md")
    let result = try ScriptFixture.run(ScriptFixture.script("release-notes.sh"), arguments: ["1.2.2", missing.path], outputIn: directory)
    XCTAssertEqual(result.status, 1)
    XCTAssertEqual(result.standardError, "error: no changelog at \(missing.path)\n")
  }

  func testWrongArgumentsReportUsage() throws {
    let directory = try makeScriptDirectory("release-notes")
    for arguments in [[], ["1.2.2", "CHANGELOG.md", "extra"]] {
      let result = try ScriptFixture.run(ScriptFixture.script("release-notes.sh"), arguments: arguments, outputIn: directory)
      XCTAssertEqual(result.status, 2, "\(arguments)")
      XCTAssertTrue(result.standardError.contains("usage:"), "\(arguments): \(result.standardError)")
    }
  }
}
