import Foundation
import XCTest

/// `scripts/coverage.sh`, copied into a directory of the test's own and run with a stub `swift` first on `PATH`, so neither
/// the real `swift` nor `xcrun` runs and the repository's own build is never touched. The runs past the input check add a stub
/// `xcrun` and a recording `check-coverage.sh` beside the copy. The Makefile's recipes are read from the repository.
final class ValidationWiringTests: XCTestCase {
  private struct Fixture {
    let coverage: URL
    let stubs: URL
    let swift: URL
    let arguments: URL
    let directory: URL
  }

  private static let buildDirectory = ".build/debug"
  private static let targetTestBinary = buildDirectory + "/TokenRationTests.xctest/Contents/MacOS/TokenRationTests"
  private static let packageTestBinary = buildDirectory + "/TokenRationPackageTests.xctest/Contents/MacOS/TokenRationPackageTests"
  private static let mcpBinary = buildDirectory + "/tokenration-mcp"
  private static let profile = buildDirectory + "/codecov/default.profdata"
  private static let librariesRegex =
    #"(^|/)(Tests|\.build)/|/Sources/(TokenRationLive|TokenRationLauncher|TokenRationMCPLauncher)/"#
    + #"|/Sources/TokenRation/(Application|StatusBarController|UsagePanelView)\.swift"#
  private static let mcpRegex =
    #"(^|/)(Tests|\.build)/|/Sources/(UsageState|TokenRation|TokenRationLive|TokenRationLauncher|TokenRationMCPLauncher)/"#

  /// A stub `swift` that records its argv, answers the coverage path query with a path under `.build/debug` and a marker on
  /// stderr, and ends the test run with `SWIFT_TEST_STATUS`, 0 when unset.
  private static let swiftStub = #"""
    #!/bin/sh
    printf '%s\0' "$#" "$@" >> "$SWIFT_ARGUMENTS"
    if [ "$#" -eq 2 ] && [ "$1" = test ] && [ "$2" = --show-codecov-path ]; then
      echo coverage-preparation-ran >&2
      echo .build/debug/codecov/fixture.json
    elif [ "$#" -eq 5 ] && [ "$1" = test ] && [ "$2" = --parallel ] && [ "$3" = --enable-code-coverage ] && [ "$4" = --explicit-target-dependency-import-check ] && [ "$5" = error ]; then
      echo swift-ran
      exit "${SWIFT_TEST_STATUS:-0}"
    else
      echo unexpected-swift-argv >&2
      exit 64
    fi

    """#

  private func makeFixture() throws -> Fixture {
    let directory = try makeScriptDirectory("coverage-wiring")
    let scripts = directory.appendingPathComponent("scripts")
    let stubs = directory.appendingPathComponent("bin")
    for path in [scripts, stubs] { try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true) }
    let coverage = scripts.appendingPathComponent("coverage.sh")
    try FileManager.default.copyItem(at: ScriptFixture.script("coverage.sh"), to: coverage)
    let swift = stubs.appendingPathComponent("swift")
    try ScriptFixture.writeExecutable(Self.swiftStub, to: swift)
    return Fixture(
      coverage: coverage, stubs: stubs, swift: swift, arguments: directory.appendingPathComponent("swift-arguments"), directory: directory)
  }

  func testCoverageRunsSwiftTestsWithExactArgumentsBeforeReadingCoverage() throws {
    let fixture = try makeFixture()
    let environment = ["SWIFT_ARGUMENTS": fixture.arguments.path]

    // The stub answers the coverage path query and records it, so the assertions below rest on a stub that works.
    let preparation = try ScriptFixture.run(
      fixture.swift, arguments: ["test", "--show-codecov-path"], outputIn: fixture.directory, extraEnvironment: environment)
    XCTAssertEqual(preparation.status, 0)
    XCTAssertTrue(preparation.standardError.contains("coverage-preparation-ran"), preparation.standardError)
    XCTAssertEqual(try Data(contentsOf: fixture.arguments), Data("2\0test\0--show-codecov-path\0".utf8))

    let result = try ScriptFixture.bash(
      [fixture.coverage.path], outputIn: fixture.directory, stubs: fixture.stubs, extraEnvironment: environment)
    XCTAssertEqual(result.status, 1, "the stub's coverage path holds no profile, so the script stops before llvm-cov")
    XCTAssertEqual(
      try Data(contentsOf: fixture.arguments),
      Data("2\0test\0--show-codecov-path\0".utf8)
        + Data("5\0test\0--parallel\0--enable-code-coverage\0--explicit-target-dependency-import-check\0error\0".utf8)
        + Data("2\0test\0--show-codecov-path\0".utf8), "The test run must use exact argv and come before the coverage path is read")
    XCTAssertTrue(result.standardOutput.contains("swift-ran"), result.standardOutput)
    XCTAssertTrue(result.standardError.contains("coverage-preparation-ran"), result.standardError)
    XCTAssertTrue(result.standardError.contains("error: coverage input is missing: "), result.standardError)
    XCTAssertFalse(result.standardError.contains("unexpected-swift-argv"), result.standardError)
  }

  func testCoverageStopsWhenTheTestRunFails() throws {
    let fixture = try makeFixture()
    let result = try ScriptFixture.bash(
      [fixture.coverage.path], outputIn: fixture.directory, stubs: fixture.stubs,
      extraEnvironment: ["SWIFT_ARGUMENTS": fixture.arguments.path, "SWIFT_TEST_STATUS": "7"])
    XCTAssertEqual(result.status, 7)
    XCTAssertEqual(
      try Data(contentsOf: fixture.arguments),
      Data("5\0test\0--parallel\0--enable-code-coverage\0--explicit-target-dependency-import-check\0error\0".utf8))
  }

  /// Runs coverage.sh past its input check with the given test bundles, each at its modification date, a stub `xcrun` that
  /// records its argv and writes a report naming the binary it exported, and a recording check-coverage.sh beside the copied
  /// script that exits 1 for `failingLabel`. Returns the script's result, the recorded export and gate lines and the
  /// temporary directory the script was given.
  private func runGates(bundles: [String: Date], failingLabel: String = "") throws -> (
    result: ScriptResult, exports: [String], checks: [String], temporary: URL
  ) {
    let fixture = try makeFixture()
    let root = fixture.directory
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent(Self.buildDirectory + "/codecov"), withIntermediateDirectories: true)
    try Data().write(to: root.appendingPathComponent(Self.profile))
    try Data().write(to: root.appendingPathComponent(Self.mcpBinary))
    for (bundle, modified) in bundles {
      let binary = root.appendingPathComponent(bundle)
      try FileManager.default.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data().write(to: binary)
      try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: binary.path)
    }
    // Each export call appends seven lines: the argument count, then its arguments.
    try ScriptFixture.writeExecutable(
      #"""
      #!/bin/sh
      printf '%s\n' "$#" "$@" >> "$XCRUN_LOG"
      printf '{"binary": "%s"}\n' "$3"

      """#, to: fixture.stubs.appendingPathComponent("xcrun"))
    // Each gate call appends seven lines: the argument count, then the label, the report path and the lines, functions and regions
    // floors, then the report's contents. Two calls and the final newline leave fifteen entries, the second call's starting at 7.
    try ScriptFixture.writeExecutable(
      #"""
      #!/bin/sh
      printf '%s\n' "$#" "$@" "$(cat "$2")" >> "$CHECK_LOG"
      if [ "$1" = "$FAILING_LABEL" ]; then exit 1; fi

      """#, to: fixture.coverage.deletingLastPathComponent().appendingPathComponent("check-coverage.sh"))
    let temporary = root.appendingPathComponent("tmp")
    try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    let xcrunLog = root.appendingPathComponent("xcrun.log")
    let checkLog = root.appendingPathComponent("check.log")
    let result = try ScriptFixture.bash(
      [fixture.coverage.path], outputIn: root, stubs: fixture.stubs,
      extraEnvironment: [
        "SWIFT_ARGUMENTS": fixture.arguments.path, "XCRUN_LOG": xcrunLog.path, "CHECK_LOG": checkLog.path, "TMPDIR": temporary.path,
        "FAILING_LABEL": failingLabel,
      ])
    let exports = try String(contentsOf: xcrunLog, encoding: .utf8).split(separator: "\n").map(String.init)
    let checks = try String(contentsOf: checkLog, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    return (result, exports, checks, temporary)
  }

  /// The argv of both `llvm-cov export` calls, the libraries' with `testBinary` and then the MCP server's.
  private func expectedExports(testBinary: String) -> [String] {
    [
      "6", "llvm-cov", "export", testBinary, "-instr-profile=" + Self.profile, "-summary-only",
      "-ignore-filename-regex=" + Self.librariesRegex, "6", "llvm-cov", "export", Self.mcpBinary, "-instr-profile=" + Self.profile,
      "-summary-only", "-ignore-filename-regex=" + Self.mcpRegex,
    ]
  }

  /// Runs coverage.sh through both gates with the given test bundles, asserts the exact argv of both gate calls and returns what
  /// both `llvm-cov export` calls received. The script's own temporary directory must be gone once it exits.
  private func runCoverageThroughGates(bundles: [String: Date]) throws -> [String] {
    let (result, exports, checks, temporary) = try runGates(bundles: bundles)
    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: temporary.path), [], "coverage.sh left its temporary directory")
    guard exports.count == 14, checks.count == 15 else {
      XCTFail("Unexpected export or gate calls: \(exports) \(checks)")
      return exports
    }
    let librariesBinary = exports[3]
    let librariesReport = checks[2]
    let mcpReport = checks[9]
    for (report, name) in [(librariesReport, "logic.json"), (mcpReport, "mcp.json")] {
      XCTAssertTrue(report.hasPrefix(temporary.path + "/tokenration-coverage."), report)
      XCTAssertTrue(report.hasSuffix("/" + name), report)
    }
    XCTAssertEqual(
      checks,
      [
        "5", "Libraries", librariesReport, "90", "90", "90", #"{"binary": "\#(librariesBinary)"}"#, "5", "MCP server", mcpReport, "90",
        "90", "90", #"{"binary": "\#(Self.mcpBinary)"}"#, "",
      ])
    return exports
  }

  func testCoverageGatesUseThePackageNamedBundleWhenItIsTheOnlyOne() throws {
    XCTAssertEqual(
      try runCoverageThroughGates(bundles: [Self.packageTestBinary: Date(timeIntervalSince1970: 1_000_000)]),
      expectedExports(testBinary: Self.packageTestBinary))
  }

  func testCoverageGatesUseTheTargetNamedBundleWhenItIsTheOnlyOne() throws {
    XCTAssertEqual(
      try runCoverageThroughGates(bundles: [Self.targetTestBinary: Date(timeIntervalSince1970: 1_000_000)]),
      expectedExports(testBinary: Self.targetTestBinary))
  }

  func testCoverageGatesUseThePackageNamedBundleWhenBothExistAndItIsNewer() throws {
    XCTAssertEqual(
      try runCoverageThroughGates(bundles: [
        Self.targetTestBinary: Date(timeIntervalSince1970: 1_000_000), Self.packageTestBinary: Date(timeIntervalSince1970: 2_000_000),
      ]), expectedExports(testBinary: Self.packageTestBinary), "A stale target-named bundle must not win")
  }

  func testCoverageGatesUseTheTargetNamedBundleWhenBothExistAndItIsNewer() throws {
    XCTAssertEqual(
      try runCoverageThroughGates(bundles: [
        Self.targetTestBinary: Date(timeIntervalSince1970: 2_000_000), Self.packageTestBinary: Date(timeIntervalSince1970: 1_000_000),
      ]), expectedExports(testBinary: Self.targetTestBinary), "A stale package-named bundle must not win")
  }

  func testCoverageFailsAndStopsWhenTheFirstGateFails() throws {
    let (result, _, checks, temporary) = try runGates(
      bundles: [Self.targetTestBinary: Date(timeIntervalSince1970: 1_000_000)], failingLabel: "Libraries")
    XCTAssertNotEqual(result.status, 0)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: temporary.path), [], "coverage.sh left its temporary directory")
    XCTAssertEqual(checks.count, 8, "\(checks)")
    XCTAssertEqual(checks.dropFirst().first, "Libraries")
    XCTAssertFalse(checks.contains("MCP server"), "\(checks)")
  }

  func testCoverageFailsWhenTheSecondGateFailsAfterBothRan() throws {
    let (result, _, checks, temporary) = try runGates(
      bundles: [Self.targetTestBinary: Date(timeIntervalSince1970: 1_000_000)], failingLabel: "MCP server")
    XCTAssertNotEqual(result.status, 0)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: temporary.path), [], "coverage.sh left its temporary directory")
    XCTAssertEqual(checks.count, 15, "\(checks)")
    XCTAssertEqual(checks.dropFirst().first, "Libraries")
    XCTAssertEqual(checks.dropFirst(8).first, "MCP server")
  }

  func testMakeTestLintFormatAndCoverageRecipesAndFormatPathsAreExact() throws {
    let makefile = try String(contentsOf: ScriptFixture.repository.appendingPathComponent("Makefile"), encoding: .utf8)
    let lines = makefile.components(separatedBy: "\n")
    func recipe(_ target: String) throws -> [String] {
      let start = try XCTUnwrap(lines.firstIndex(of: target + ":"), "The Makefile has no \(target) target")
      return Array(lines[(start + 1)...].prefix { $0.hasPrefix("\t") })
    }
    XCTAssertEqual(try recipe("test"), ["\tswift test --parallel --explicit-target-dependency-import-check error"])
    XCTAssertEqual(try recipe("lint"), ["\tswift format lint --strict --recursive $(FORMAT_PATHS)"])
    XCTAssertEqual(try recipe("format"), ["\tswift format --in-place --recursive $(FORMAT_PATHS)"])
    XCTAssertEqual(try recipe("coverage"), ["\t./scripts/coverage.sh"])
    XCTAssertEqual(lines.filter { $0.hasPrefix("FORMAT_PATHS") }, ["FORMAT_PATHS = Package.swift Sources Tests"])
  }
}
