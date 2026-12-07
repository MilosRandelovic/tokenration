import Foundation
import XCTest

@testable import TokenRation

// MARK: - The log file

final class LogFileTests: XCTestCase {
  private func makeDirectory() -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("tokenration-log-\(UUID().uuidString)")
    addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
    return directory
  }

  private func contents(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

  /// The first line creates the file and its directory, and later lines are appended after it.
  func testLinesAreAppendedToAFileItCreates() {
    let url = makeDirectory().appendingPathComponent("Logs/TokenRation.log")
    let file = LogFile(url: url)
    file.append("first\n")
    file.append("second\n")
    XCTAssertEqual(contents(url), "first\nsecond\n")
  }

  /// Past `maxBytes` the next line starts a new file, the old one kept as `.1` in place of any older generation, so
  /// the log stays within two files of that size. A file at the limit is not yet past it.
  func testFilePastItsLimitIsRotatedKeepingOneGeneration() {
    let url = makeDirectory().appendingPathComponent("TokenRation.log")
    let previous = url.appendingPathExtension("1")
    let file = LogFile(url: url, maxBytes: 8)
    file.append("12345678")
    file.append("\n")
    XCTAssertEqual(contents(url), "12345678\n", "a file at its limit is appended to")
    XCTAssertNil(contents(previous))

    file.append("next\n")
    XCTAssertEqual(contents(url), "next\n")
    XCTAssertEqual(contents(previous), "12345678\n")

    file.append("more than eight\n")
    file.append("last\n")
    XCTAssertEqual(contents(url), "last\n")
    XCTAssertEqual(contents(previous), "next\nmore than eight\n", "only one previous generation is kept")
  }

  /// The app's log rotates past half a megabyte.
  func testStandardLimitIsHalfAMegabyte() { XCTAssertEqual(LogFile.standardMaxBytes, 512 * 1024) }
}
