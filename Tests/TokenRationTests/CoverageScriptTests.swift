import Foundation
import XCTest

/// How a script run ended and what it printed.
struct ScriptResult {
  let status: Int32
  let standardOutput: String
  let standardError: String
}

/// Runs the repository's scripts, or copies of them, with their output written to files in a directory of the test's own.
enum ScriptFixture {
  static let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent()

  static func script(_ name: String) -> URL { repository.appendingPathComponent("scripts").appendingPathComponent(name) }

  /// Runs `executable` with `arguments` and waits for it to exit, with `stubs`, when given, first on `PATH`.
  static func run(
    _ executable: URL, arguments: [String], outputIn directory: URL, stubs: URL? = nil, extraEnvironment: [String: String] = [:]
  ) throws -> ScriptResult {
    var environment = ProcessInfo.processInfo.environment.merging(extraEnvironment) { _, new in new }
    if let stubs { environment["PATH"] = stubs.path + ":" + (environment["PATH"] ?? "/usr/bin:/bin") }
    let run = UUID().uuidString
    let standardOutput = directory.appendingPathComponent("stdout-\(run)")
    let standardError = directory.appendingPathComponent("stderr-\(run)")
    for file in [standardOutput, standardError] { FileManager.default.createFile(atPath: file.path, contents: nil) }
    let outputHandle = try FileHandle(forWritingTo: standardOutput)
    let errorHandle = try FileHandle(forWritingTo: standardError)
    defer {
      try? outputHandle.close()
      try? errorHandle.close()
    }
    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    process.environment = environment
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = outputHandle
    process.standardError = errorHandle
    try process.run()
    process.waitUntilExit()
    return ScriptResult(
      status: process.terminationStatus, standardOutput: try String(contentsOf: standardOutput, encoding: .utf8),
      standardError: try String(contentsOf: standardError, encoding: .utf8))
  }

  static func bash(_ arguments: [String], outputIn directory: URL, stubs: URL? = nil, extraEnvironment: [String: String] = [:]) throws
    -> ScriptResult
  {
    try run(URL(fileURLWithPath: "/bin/bash"), arguments: arguments, outputIn: directory, stubs: stubs, extraEnvironment: extraEnvironment)
  }

  static func writeExecutable(_ contents: String, to url: URL) throws {
    try Data(contents.utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
  }
}

extension XCTestCase {
  /// A directory of this test's own, removed when the test ends: parallel runs share the temporary directory.
  func makeScriptDirectory(_ prefix: String) throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("tokenration-\(prefix)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
    return directory
  }
}

/// `scripts/check-coverage.sh`, the gate `make coverage` ends with, on llvm-cov summary reports of the tests' own.
final class CoverageGateTests: XCTestCase {
  private func runGate(_ totals: String) throws -> ScriptResult {
    let directory = try makeScriptDirectory("coverage-gate")
    let report = directory.appendingPathComponent("coverage.json")
    try Data("{\"data\": [{\"totals\": \(totals)}]}".utf8).write(to: report)
    return try ScriptFixture.bash(
      [ScriptFixture.script("check-coverage.sh").path, "Test", report.path, "90", "80", "75"], outputIn: directory)
  }

  private func totals(_ percentages: [String: String]) -> String {
    let metrics = ["lines", "functions", "regions"].map { metric in
      "\"\(metric)\": {\"percent\": \(percentages[metric] ?? "0"), \"covered\": 7, \"count\": 100}"
    }
    return "{" + metrics.joined(separator: ", ") + "}"
  }

  func testEachBelowFloorMetricFailsIndependently() throws {
    for (metric, belowFloor) in [("lines", "89.99"), ("functions", "79.99"), ("regions", "74.99")] {
      var percentages = ["lines": "95.0", "functions": "85.0", "regions": "80.0"]
      percentages[metric] = belowFloor
      let result = try runGate(totals(percentages))
      XCTAssertEqual(result.status, 1, metric)
      XCTAssertEqual(
        result.standardError,
        "error: Test \(metric) coverage \(belowFloor)% is below \(["lines": 90, "functions": 80, "regions": 75][metric] ?? 0)%\n")
      XCTAssertTrue(result.standardOutput.hasPrefix("Test: lines "), result.standardOutput)
    }
  }

  func testExactFloorPassesAndReportsEveryMeasurement() throws {
    let result = try runGate(totals(["lines": "90", "functions": "80", "regions": "75"]))
    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertEqual(
      result.standardOutput,
      "Test: lines 90.00% (7/100, minimum 90%); functions 80.00% (7/100, minimum 80%); regions 75.00% (7/100, minimum 75%)\n")
    XCTAssertEqual(result.standardError, "")
  }

  func testWrongArgumentsReportUsage() throws {
    let result = try ScriptFixture.bash(
      [ScriptFixture.script("check-coverage.sh").path], outputIn: try makeScriptDirectory("coverage-gate"))
    XCTAssertEqual(result.status, 2)
    XCTAssertTrue(result.standardError.contains("usage:"), result.standardError)
  }

  func testUnreadableReportFails() throws {
    let directory = try makeScriptDirectory("coverage-gate")
    let result = try ScriptFixture.bash(
      [ScriptFixture.script("check-coverage.sh").path, "Test", directory.appendingPathComponent("missing.json").path, "90", "80", "75"],
      outputIn: directory)
    XCTAssertNotEqual(result.status, 0)
    XCTAssertFalse(result.standardOutput.contains("Test:"), result.standardOutput)
  }
}

/// `scripts/coverage.sh`, copied into a directory of the test's own and run with a stub `swift` first on `PATH`, so neither
/// the real `swift` nor `xcrun` runs and the repository's own build is never touched.
final class ValidationWiringTests: XCTestCase {
  private struct Fixture {
    let coverage: URL
    let stubs: URL
    let swift: URL
    let arguments: URL
    let directory: URL
  }

  private func makeFixture(swiftStub: String) throws -> Fixture {
    let directory = try makeScriptDirectory("coverage-wiring")
    let scripts = directory.appendingPathComponent("scripts")
    let stubs = directory.appendingPathComponent("bin")
    for path in [scripts, stubs] { try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true) }
    let coverage = scripts.appendingPathComponent("coverage.sh")
    try FileManager.default.copyItem(at: ScriptFixture.script("coverage.sh"), to: coverage)
    let swift = stubs.appendingPathComponent("swift")
    try ScriptFixture.writeExecutable(swiftStub, to: swift)
    return Fixture(
      coverage: coverage, stubs: stubs, swift: swift, arguments: directory.appendingPathComponent("swift-arguments"), directory: directory)
  }

  func testCoverageRunsSwiftTestsWithExactArgumentsBeforeReadingCoverage() throws {
    let fixture = try makeFixture(
      swiftStub: """
        #!/bin/sh
        printf '%s\\0' "$#" "$@" >> "$SWIFT_ARGUMENTS"
        if [ "$#" -eq 2 ] && [ "$1" = test ] && [ "$2" = --show-codecov-path ]; then
          echo coverage-preparation-ran >&2
          echo fixture.json
        elif [ "$#" -eq 5 ] && [ "$1" = test ] && [ "$2" = --parallel ] && [ "$3" = --enable-code-coverage ] && [ "$4" = --explicit-target-dependency-import-check ] && [ "$5" = error ]; then
          echo swift-ran
        else
          echo unexpected-swift-argv >&2
          exit 64
        fi

        """)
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
    let fixture = try makeFixture(swiftStub: "#!/bin/sh\nprintf '%s\\n' \"$*\" >> \"$SWIFT_ARGUMENTS\"\nexit 7\n")
    let result = try ScriptFixture.bash(
      [fixture.coverage.path], outputIn: fixture.directory, stubs: fixture.stubs,
      extraEnvironment: ["SWIFT_ARGUMENTS": fixture.arguments.path])
    XCTAssertEqual(result.status, 7)
    XCTAssertEqual(
      try String(contentsOf: fixture.arguments, encoding: .utf8),
      "test --parallel --enable-code-coverage --explicit-target-dependency-import-check error\n")
  }
}
