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

  /// A run that outlived its bound, named by its script so the failure says which one did not end.
  struct Timeout: Error, CustomStringConvertible {
    let script: String
    let seconds: TimeInterval
    var description: String { "\(script) did not exit within \(seconds) seconds" }
  }

  /// Runs `executable` with `arguments` and waits for it to exit, with `stubs`, when given, first on `PATH`. A run still going
  /// after `timeout` is killed and throws `Timeout`, named `name` or else by the executable.
  static func run(
    _ executable: URL, arguments: [String], outputIn directory: URL, stubs: URL? = nil, extraEnvironment: [String: String] = [:],
    named name: String? = nil, timeout: TimeInterval = 30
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
    let exited = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in exited.signal() }
    try process.run()
    if exited.wait(timeout: .now() + timeout) == .timedOut {
      kill(process.processIdentifier, SIGKILL)
      process.waitUntilExit()
      throw Timeout(script: name ?? executable.lastPathComponent, seconds: timeout)
    }
    process.waitUntilExit()
    return ScriptResult(
      status: process.terminationStatus, standardOutput: try String(contentsOf: standardOutput, encoding: .utf8),
      standardError: try String(contentsOf: standardError, encoding: .utf8))
  }

  /// Runs `arguments` with bash, as `run` does, naming a run that outlives `timeout` by the script it ran.
  static func bash(
    _ arguments: [String], outputIn directory: URL, stubs: URL? = nil, extraEnvironment: [String: String] = [:], timeout: TimeInterval = 30
  ) throws -> ScriptResult {
    try run(
      URL(fileURLWithPath: "/bin/bash"), arguments: arguments, outputIn: directory, stubs: stubs, extraEnvironment: extraEnvironment,
      named: arguments.first.map { URL(fileURLWithPath: $0).lastPathComponent }, timeout: timeout)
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

/// `ScriptFixture`'s bound, which every script test's wait rests on.
final class ScriptFixtureTests: XCTestCase {
  func testARunThatOutlivesItsBoundFailsWithTheScriptsName() throws {
    let directory = try makeScriptDirectory("script-fixture")
    let script = directory.appendingPathComponent("outlives-its-bound.sh")
    try ScriptFixture.writeExecutable("#!/bin/bash\nexec /bin/sleep 30\n", to: script)
    XCTAssertThrowsError(try ScriptFixture.bash([script.path], outputIn: directory, timeout: 0.5)) { error in
      XCTAssertEqual(String(describing: error), "outlives-its-bound.sh did not exit within 0.5 seconds")
    }
  }
}
