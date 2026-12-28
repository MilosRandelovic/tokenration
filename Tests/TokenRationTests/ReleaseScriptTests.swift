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
    result: ScriptResult, written: String
  ) {
    let directory = try makeScriptDirectory("cask-update")
    let file = directory.appendingPathComponent("tokenration.rb")
    try Data(cask.utf8).write(to: file)
    let result = try ScriptFixture.run(
      ScriptFixture.script("update-cask.sh"), arguments: options + [file.path, version, sha256 ?? sha], outputIn: directory)
    return (result, try String(contentsOf: file, encoding: .utf8))
  }

  func testTheTapsCaskIsRewrittenToTheRelease() throws {
    let (result, written) = try update(tapCask)
    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertNotEqual(released, tapCask)
    XCTAssertEqual(written, released)
    XCTAssertEqual(result.standardError, "")
  }

  /// A version of any number of parts, each of any number of digits, is written whole.
  func testAVersionOfAnyNumberOfPartsIsWritten() throws {
    for version in ["1.2.10", "10", "1.2.3.4"] {
      let (result, written) = try update(tapCask, version: version)
      XCTAssertEqual(result.status, 0, result.standardError)
      XCTAssertEqual(written, released.replacingOccurrences(of: #"  version "1.2.2""#, with: #"  version "\#(version)""#), version)
    }
  }

  func testADryRunPrintsTheRewriteAndWritesNothing() throws {
    let (result, written) = try update(tapCask, options: ["--dry-run"])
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
      ("no version line", tapCask.replacingOccurrences(of: versionLine + "\n", with: "")),
      ("two version lines", tapCask.replacingOccurrences(of: versionLine, with: versionLine + "\n" + versionLine)),
      ("a second version line of another shape", tapCask.replacingOccurrences(of: versionLine, with: versionLine + "\n  version :latest")),
      ("a version line of another shape", tapCask.replacingOccurrences(of: versionLine, with: versionLine + " # pinned")),
      ("no sha256 line", tapCask.replacingOccurrences(of: shaLine + "\n", with: "")),
      ("two sha256 lines", tapCask.replacingOccurrences(of: shaLine, with: shaLine + "\n" + shaLine)),
      ("a sha256 line of another shape", tapCask.replacingOccurrences(of: shaLine, with: "  sha256 :no_check")),
    ]
    for (name, cask) in shapes {
      XCTAssertNotEqual(cask, tapCask, name)
      let (result, written) = try update(cask)
      XCTAssertEqual(result.status, 1, name)
      XCTAssertEqual(written, cask, name)
    }
  }

  /// A `version` or `sha256` line indented deeper than the cask's own, as one inside the `livecheck` block would be, is neither
  /// of the lines the script rewrites, so it is left as it is. The shape is constructed: the tap's cask has no such line.
  func testNestedVersionAndShaLinesAreLeftAsTheyAre() throws {
    let nested = "    url :url\n    version \"9.9.9\"\n    sha256 \"\(String(repeating: "f", count: 64))\"\n"
    let cask = tapCask.replacingOccurrences(of: "    url :url\n", with: nested)
    XCTAssertNotEqual(cask, tapCask)
    let (result, written) = try update(cask)
    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertEqual(written, released.replacingOccurrences(of: "    url :url\n", with: nested))
  }

  func testAVersionTheAppCouldNotReadIsRefused() throws {
    for version in ["v1.2.2", "1.2.x", "1..2", "1.2.", "", "1.2.2\nx"] {
      let (result, written) = try update(tapCask, version: version)
      XCTAssertEqual(result.status, 1, version)
      XCTAssertEqual(written, tapCask, version)
    }
  }

  func testAShaThatIsNotSixtyFourLowercaseHexDigitsIsRefused() throws {
    for sha256 in [sha.uppercased(), String(sha.dropLast()), sha + "0", String(sha.dropLast()) + "g", sha + "\nx"] {
      let (result, written) = try update(tapCask, sha256: sha256)
      XCTAssertEqual(result.status, 1, sha256)
      XCTAssertEqual(written, tapCask, sha256)
    }
  }

  func testAMissingCaskIsRefused() throws {
    let directory = try makeScriptDirectory("cask-update")
    let missing = directory.appendingPathComponent("tokenration.rb")
    let result = try ScriptFixture.run(
      ScriptFixture.script("update-cask.sh"), arguments: [missing.path, "1.2.2", sha], outputIn: directory)
    XCTAssertEqual(result.status, 1)
    XCTAssertTrue(result.standardError.contains(missing.path), result.standardError)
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
/// arguments. CI runs the suite with GITHUB_ACTIONS=true, so every case sets or removes GITHUB_ACTIONS and TAP_CASK itself, and
/// sets SHORT_VERSION. `SHORT_VERSION` comes from the environment, as release.yml passes it, so a common.sh that ignored it
/// fails here.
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
    var environment = ["-u", "GITHUB_ACTIONS", "-u", "TAP_CASK", "SHORT_VERSION=1.2.2"]
    if actions { environment.append("GITHUB_ACTIONS=true") }
    if tapCaskSet { environment.append("TAP_CASK=\(cask)") }
    let result = try ScriptFixture.run(
      URL(fileURLWithPath: "/usr/bin/env"),
      arguments: environment + [
        "/bin/bash", "-c", #"set -euo pipefail; cd "$1" || exit 9; shift; source scripts/common.sh; update_tap_cask "$SHORT_VERSION" "$1""#,
        "bash", checkout.path, sha,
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
    XCTAssertTrue(result.standardError.contains(cask), result.standardError)
    XCTAssertNil(calls)
  }

  func testInALocalRunAMissingCaskThatTapCaskNamesFails() throws {
    let (result, cask, calls) = try updateTapCask(present: false, actions: false, tapCaskSet: true)
    XCTAssertEqual(result.status, 1)
    XCTAssertEqual(result.standardOutput, "")
    XCTAssertTrue(result.standardError.contains(cask), result.standardError)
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
