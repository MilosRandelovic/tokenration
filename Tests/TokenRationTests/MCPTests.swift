import Foundation
import Network
import UsageState
import UserNotifications
import XCTest
import os

@testable import TokenRation

// MARK: - The usage.json store

final class UsageStateStoreTests: XCTestCase {
  private func provider(updatedAt: Date?) -> ProviderUsage {
    ProviderUsage(
      provider: "claude", displayName: "Claude", status: "ok", error: nil, updatedAt: updatedAt, rateLimitedUntil: nil, metrics: [])
  }

  /// The store writes the file it is given, making its directory, and reads it back; a file that is missing or
  /// is not a reading reads as none.
  func testStoreWritesAndReadsTheFileItIsGiven() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("tokenration-state-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("nested/usage.json")
    XCTAssertNil(UsageStateStore.read(from: file), "no file yet")

    let now = Date()
    try UsageStateStore.write(UsageState(writtenAt: now, pollIntervalSeconds: 300, providers: [provider(updatedAt: now)]), to: file)
    let read = try XCTUnwrap(UsageStateStore.read(from: file))
    XCTAssertEqual(read.schemaVersion, UsageState.currentSchemaVersion)
    XCTAssertEqual(read.providers.map(\.provider), ["claude"])
    XCTAssertEqual(try XCTUnwrap(read.providers.first?.updatedAt).timeIntervalSince1970, now.timeIntervalSince1970, accuracy: 1)

    try Data("not a reading".utf8).write(to: file)
    XCTAssertNil(UsageStateStore.read(from: file))
  }
}

// MARK: - The MCP summary line carries the state, not just the numbers

final class UsageSummaryTests: XCTestCase {
  private func state(status: String, error: String?, ageSeconds: TimeInterval, now: Date) -> UsageState {
    let metric = MetricUsage(
      id: "claude:session", title: "Session (5-hour)", usedPercent: 46, value: "46%", detail: "46% used", severity: "normal",
      resetsAt: now.addingTimeInterval(3600))
    let provider = ProviderUsage(
      provider: "claude", displayName: "Claude", status: status, error: error, updatedAt: now.addingTimeInterval(-ageSeconds),
      rateLimitedUntil: nil, metrics: [metric])
    return UsageState(writtenAt: now, pollIntervalSeconds: 300, providers: [provider])
  }

  func testHealthyProviderCarriesNoWarning() {
    let now = Date()
    let line = UsageSummary.text(for: state(status: "ok", error: nil, ageSeconds: 30, now: now), now: now)

    XCTAssertEqual(line, "Claude: Session (5-hour) 46% (resets in 1h 0m) · read 30s ago")
  }

  /// The defect this guards: the status used to be rendered only when a provider had no metrics,
  /// so an expired session holding its last reading was reported as bare percentages.
  func testErrorLeadsTheLineAheadOfTheNumbers() {
    let now = Date()
    let message = "Session expired — open Claude Code to refresh"
    let line = UsageSummary.text(for: state(status: "error", error: message, ageSeconds: 14400, now: now), now: now)

    XCTAssertTrue(line.contains(message), "the summary must name the problem, not just the numbers: \(line)")
    guard let warning = line.range(of: "⚠"), let numbers = line.range(of: "46%") else {
      return XCTFail("expected both a warning and the metrics in: \(line)")
    }
    XCTAssertLessThan(warning.lowerBound, numbers.lowerBound, "the warning must come before the numbers it qualifies: \(line)")
  }

  func testStaleReadingIsFlaggedAndItsAgeIsLegible() {
    let now = Date()
    let line = UsageSummary.text(for: state(status: "ok", error: nil, ageSeconds: 3600, now: now), now: now)

    XCTAssertTrue(line.contains("[⚠ stale]"), "an hour-old reading under a 5-minute poll is stale: \(line)")
    XCTAssertTrue(line.contains("read 1h 0m ago"), "a stale age reported in seconds is unreadable: \(line)")
  }

  /// The status is a wire token. It has to reach the line as words, not as `rate_limited`.
  func testWireStatusIsNamedInWordsWithoutAnErrorMessage() {
    let now = Date()
    let line = UsageSummary.text(for: state(status: "rate_limited", error: nil, ageSeconds: 30, now: now), now: now)

    XCTAssertTrue(line.contains("[⚠ rate limited]"), "a status with no message still has to appear: \(line)")
    XCTAssertFalse(line.contains("rate_limited"), "the wire token must not be printed as-is: \(line)")
  }

  /// `error` names no fault on its own, so the message it arrived with is what gets printed.
  func testErrorStatusIsNotPrintedAlongsideItsOwnMessage() {
    let now = Date()
    let line = UsageSummary.text(for: state(status: "error", error: "Not signed in", ageSeconds: 30, now: now), now: now)

    XCTAssertTrue(line.contains("[⚠ Not signed in]"), "the message alone should fill the warning: \(line)")
  }

  /// An error that arrived without a message, or with an empty one, still says the provider is unavailable.
  func testErrorWithoutAMessageSaysUnavailable() {
    let now = Date()
    for error in [nil, ""] {
      let line = UsageSummary.text(for: state(status: "error", error: error, ageSeconds: 30, now: now), now: now)
      XCTAssertTrue(line.contains("[⚠ unavailable]"), "the warning must not be empty: \(line)")
    }
  }

  func testProviderWithNoReadingSaysSo() {
    let now = Date()
    let provider = ProviderUsage(
      provider: "codex", displayName: "Codex", status: "loading", error: nil, updatedAt: nil, rateLimitedUntil: nil, metrics: [])
    let line = UsageSummary.text(for: UsageState(writtenAt: now, pollIntervalSeconds: 300, providers: [provider]), now: now)

    XCTAssertEqual(line, "Codex: [⚠ no reading yet]", "a provider that has never read is starting up, not stale")
  }
}
