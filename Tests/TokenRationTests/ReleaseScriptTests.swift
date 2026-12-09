import Foundation
import XCTest

/// The lines of a file of the repository: how the release's own files are read where no test can run a release.
private func repositoryLines(_ path: String) throws -> [String] {
  try String(contentsOf: ScriptFixture.repository.appendingPathComponent(path), encoding: .utf8).components(separatedBy: "\n")
}

/// `scripts/update-cask.sh`, on copies of the tap's own cask in a directory of the test's own, and where release.sh runs it.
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
    let (result, file, written) = try update(tapCask)
    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertNotEqual(released, tapCask)
    XCTAssertEqual(written, released)
    XCTAssertEqual(result.standardOutput, "==> Updated cask: \(file.path) (version 1.2.2)\n")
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

  func testRewritingACaskAlreadyAtTheReleaseChangesNothing() throws {
    let (result, _, written) = try update(released)
    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertEqual(written, released)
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
      XCTAssertEqual(result.standardError, "usage: update-cask.sh [--dry-run] CASK VERSION SHA256\n", "\(arguments)")
    }
  }

  func testHelpPrintsTheHeader() throws {
    let result = try ScriptFixture.run(
      ScriptFixture.script("update-cask.sh"), arguments: ["--help"], outputIn: try makeScriptDirectory("cask-update"))
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(
      result.standardOutput,
      #"""
      Rewrites the version and sha256 lines of TokenRation's Homebrew cask for a release.

      POSIX sh, run by release.sh: in CI to rewrite the cask, and with --dry-run in a local run. The cask holds exactly one line that
      starts `  version ` and one that starts `  sha256 `, each the key and one quoted value, and this script rewrites exactly those.
      The app's update check reads that version line from the tap's main branch, so a cask of any other shape stops the release here,
      rather than leaving a cask that still names the previous version while the release goes green.

      Usage: update-cask.sh [--dry-run] CASK VERSION SHA256
        CASK       the cask file to rewrite, Casks/tokenration.rb in a checkout of homebrew-tokenration
        VERSION    the release's version, numeric parts separated by dots, as the app reads it
        SHA256     the release zip's SHA-256, 64 lowercase hex digits
        --dry-run  print the cask as it would be written, and write nothing
        --help     print this header
      """# + "\n")
    XCTAssertFalse(result.standardOutput.contains("set -eu"), result.standardOutput)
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
    let (result, cask, calls) = try updateTapCask(present: false, actions: false, tapCaskSet: false)
    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertEqual(result.standardOutput, "==> No cask at \(cask) to print; release.yml writes the cask in the tap's pull request.\n")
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

  /// release.sh stops at the first failing command, and updates the cask through one call of `update_tap_cask`, whose cases
  /// `TapCaskUpdateTests` runs: so a cask update-cask.sh refuses, or one missing in GitHub Actions, stops the release before its
  /// tag. Nothing else in release.sh runs update-cask.sh or decides by GitHub Actions.
  func testReleaseShUpdatesTheCaskOnlyThroughUpdateTapCask() throws {
    let script = try repositoryLines("scripts/release.sh")
    XCTAssertEqual(script.filter { $0.hasPrefix("set ") }, ["set -euo pipefail"])
    XCTAssertEqual(script.filter { $0.contains("update_tap_cask") && !$0.hasPrefix("#") }, [#"update_tap_cask "$SHORT_VERSION" "$SHA""#])
    XCTAssertEqual(script.filter { $0.contains("update-cask.sh") || $0.contains("sed -i") }, [])
    XCTAssertEqual(script.filter { $0.contains("GITHUB_ACTIONS") }, [])
  }
}

/// `scripts/release-notes.sh`, on changelogs of the tests' own, and where release.yml runs it.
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

  func testAnEmptySectionIsRefused() throws {
    let (result, file) = try notes(["1.2.2"], changelog: "# Changelog\n\n## [1.2.2]\n\n\n## [1.2.1]\n\n- Older.\n")
    XCTAssertEqual(result.status, 1)
    XCTAssertEqual(result.standardError, "error: \(file.path) has no notes under '## [1.2.2]'\n")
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
      XCTAssertEqual(result.standardError, "usage: release-notes.sh VERSION [CHANGELOG]\n", "\(arguments)")
    }
  }

  func testHelpPrintsTheHeader() throws {
    let result = try ScriptFixture.run(
      ScriptFixture.script("release-notes.sh"), arguments: ["--help"], outputIn: try makeScriptDirectory("release-notes"))
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(
      result.standardOutput,
      #"""
      Prints CHANGELOG.md's section for a version: the notes of that version's GitHub release.

      POSIX sh, run by release.yml before anything is built or tagged. CHANGELOG.md is the one source of release notes, so a
      version with no section there, or an empty one, stops the release before it starts.

      Usage: release-notes.sh VERSION [CHANGELOG]
        VERSION    the version whose section is printed: the lines under the line `## [VERSION]`, up to the next `## ` heading,
                   without the blank lines around them
        CHANGELOG  the changelog to read; CHANGELOG.md at the repository root when omitted
        --help     print this header
      """# + "\n")
  }

  /// The steps of release.yml's job, each from its `- name:` line to the next, without comment and blank lines, so a step is
  /// held by what it runs and a call commented out is a call removed.
  private func releaseSteps() throws -> [[String]] {
    var steps: [[String]] = []
    for line in try repositoryLines(".github/workflows/release.yml") {
      let content = line.trimmingCharacters(in: .whitespaces)
      if content.isEmpty || content.hasPrefix("#") { continue }
      if line.hasPrefix("    - name: ") { steps.append([line]) } else if !steps.isEmpty { steps[steps.count - 1].append(line) }
    }
    return steps
  }

  /// The notes are read from the changelog before anything is built or tagged, and are what the GitHub release carries.
  func testReleaseYmlReadsTheNotesFromTheChangelogBeforeBuildingAndReleasesThem() throws {
    let steps = try releaseSteps()
    let names = steps.map { $0[0].dropFirst("    - name: ".count) }
    let notes = try XCTUnwrap(steps.firstIndex { $0[0] == "    - name: Read release notes from the changelog" })
    XCTAssertEqual(
      steps[notes],
      [
        "    - name: Read release notes from the changelog", "      id: release_notes", "      env:",
        "        VERSION: ${{ steps.version.outputs.version }}", "      run: |", #"        NOTES_FILE="$RUNNER_TEMP/release-notes.md""#,
        #"        scripts/release-notes.sh "$VERSION" > "$NOTES_FILE""#, #"        echo "notes_file=$NOTES_FILE" >> "$GITHUB_OUTPUT""#,
      ])
    let build = try XCTUnwrap(names.firstIndex(of: "Build release archive and update cask"))
    let tag = try XCTUnwrap(names.firstIndex(of: "Create and push tag"))
    let release = try XCTUnwrap(names.firstIndex(of: "Create GitHub Release"))
    XCTAssertLessThan(notes, build)
    XCTAssertLessThan(notes, tag)
    XCTAssertLessThan(build, tag, "the cask is rewritten before the tag, so a cask update-cask.sh refuses stops the release before its tag")
    XCTAssertEqual(
      steps[release],
      [
        "    - name: Create GitHub Release",
        #"      run: gh release create "$RELEASE_TAG" TokenRation.zip --title "$RELEASE_TAG" --notes-file "$RELEASE_NOTES_FILE""#,
        "      env:", "        GH_TOKEN: ${{ secrets.GITHUB_TOKEN }}", "        RELEASE_TAG: ${{ steps.version.outputs.tag }}",
        "        RELEASE_NOTES_FILE: ${{ steps.release_notes.outputs.notes_file }}",
      ])
  }
}
