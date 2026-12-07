import Foundation
import XCTest
import os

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
    let fixture = try HangingFixture(directory: directory)
    addTeardownBlock { fixture.killSurvivors() }
    let script = directory.appendingPathComponent("outlives-its-bound.sh")
    // The fixture never ends by itself, and the script waits on it, started in the background of the script's own process group.
    try ScriptFixture.writeExecutable("#!/bin/bash\n'\(fixture.url.path)' &\nwait\n", to: script)
    let outcome = OSAllocatedUnfairLock<String?>(initialState: nil)
    let returned = XCTestExpectation(description: "ScriptFixture.bash returned")
    DispatchQueue.global().async {
      let description: String
      do {
        _ = try ScriptFixture.bash([script.path], outputIn: directory, timeout: 0.5)
        description = "the run returned without throwing"
      } catch { description = String(describing: error) }
      outcome.withLock { $0 = description }
      returned.fulfill()
    }
    // Without the kill the run would wait on the fixture until teardown, so this wait is bounded and fails on its own.
    guard XCTWaiter().wait(for: [returned], timeout: 10) == .completed else {
      XCTFail("ScriptFixture.bash was still waiting 10 seconds after its 0.5 second bound: the kill did not end the run")
      return
    }
    XCTAssertEqual(outcome.withLock { $0 }, "outlives-its-bound.sh did not exit within 0.5 seconds")
    XCTAssertEqual(fixture.waitForExit(), 0, "The fixture the script started outlived the kill")
  }
}
