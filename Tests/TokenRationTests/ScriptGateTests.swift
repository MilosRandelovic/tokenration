import Foundation
import XCTest
import os

/// `scripts/check-coverage.sh`, the gate `make coverage` ends with, on llvm-cov summary reports of the tests' own.
final class CoverageGateTests: XCTestCase {
  private func runGate(_ totals: String) throws -> ScriptResult {
    let directory = try makeScriptDirectory("coverage-gate")
    let report = directory.appendingPathComponent("coverage.json")
    try Data("{\"data\": [{\"files\": [], \"totals\": \(totals)}], \"type\": \"llvm.coverage.json.export\", \"version\": \"2.0.1\"}".utf8)
      .write(to: report)
    return try ScriptFixture.bash(
      [ScriptFixture.script("check-coverage.sh").path, "Test", report.path, "90", "80", "75"], outputIn: directory)
  }

  /// Totals shaped like an `llvm-cov export -summary-only` report, with a distinct covered value for each gated metric.
  private func totals(_ percentages: [String: String], omitting omitted: String? = nil) -> String {
    let covered = ["lines": 11, "functions": 22, "regions": 33]
    let gated = ["lines", "functions", "regions"].filter { $0 != omitted }.map { metric in
      let notCovered = metric == "regions" ? ", \"notcovered\": \(100 - (covered[metric] ?? 0))" : ""
      return
        "\"\(metric)\": {\"count\": 100, \"covered\": \(covered[metric] ?? 0)\(notCovered), \"percent\": \(percentages[metric] ?? "0")}"
    }
    let ungated = [
      "\"branches\": {\"count\": 0, \"covered\": 0, \"notcovered\": 0, \"percent\": 0}",
      "\"instantiations\": {\"count\": 100, \"covered\": 44, \"percent\": 44}",
    ]
    return "{" + (gated + ungated).joined(separator: ", ") + "}"
  }

  func testTwoBelowFloorMetricsReportBothFailures() throws {
    let result = try runGate(totals(["lines": "89.5", "functions": "85.0", "regions": "70.25"]))
    XCTAssertEqual(result.status, 1)
    XCTAssertEqual(
      result.standardError, "error: Test lines coverage 89.50% is below 90%\nerror: Test regions coverage 70.25% is below 75%\n")
  }

  func testReportWithoutRegionsFails() throws {
    let result = try runGate(totals(["lines": "95.0", "functions": "85.0"], omitting: "regions"))
    XCTAssertEqual(result.status, 1)
    XCTAssertTrue(result.standardError.contains("Could not extract value"), result.standardError)
    XCTAssertTrue(result.standardError.contains("data.0.totals.regions.percent"), result.standardError)
    XCTAssertFalse(result.standardOutput.contains("Test:"), result.standardOutput)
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
      "Test: lines 90.00% (11/100, minimum 90%); functions 80.00% (22/100, minimum 80%); regions 75.00% (33/100, minimum 75%)\n")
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
  func testARunThatOutlivesItsBoundFailsWithTheScriptsNameAndIsKilledWithWhatItStarted() throws {
    let directory = try makeScriptDirectory("script-fixture")
    let ready = directory.appendingPathComponent("fixture-ready")
    let fixture = try HangingFixture(directory: directory, prelude: "touch '\(ready.path)'\n")
    addTeardownBlock { fixture.killSurvivors() }
    let script = directory.appendingPathComponent("outlives-its-bound.sh")
    // The fixture never ends by itself, and the script waits on it, started in the background of the script's own process group.
    try ScriptFixture.writeExecutable("#!/bin/bash\n'\(fixture.url.path)' &\nwait\n", to: script)
    let outcome = OSAllocatedUnfairLock<String?>(initialState: nil)
    let returned = XCTestExpectation(description: "ScriptFixture.bash returned")
    DispatchQueue.global().async {
      let description: String
      do {
        _ = try ScriptFixture.bash([script.path], outputIn: directory, timeout: 1.5)
        description = "the run returned without throwing"
      } catch { description = String(describing: error) }
      outcome.withLock { $0 = description }
      returned.fulfill()
    }
    // Without the kill the run would wait on the fixture until teardown, so this wait is bounded and fails on its own.
    guard XCTWaiter().wait(for: [returned], timeout: 10) == .completed else {
      XCTFail("ScriptFixture.bash was still waiting 10 seconds into a run bounded at 1.5 seconds: the kill did not end the run")
      return
    }
    XCTAssertEqual(outcome.withLock { $0 }, "outlives-its-bound.sh did not exit within 1.5 seconds")
    XCTAssertTrue(FileManager.default.fileExists(atPath: ready.path), "The fixture was not running when the bound expired")
    XCTAssertEqual(fixture.waitForExit(), 0, "The fixture the script started outlived the kill")
  }
}
