import Foundation
import TokenRation

/// Append-only diagnostics log at `~/Library/Logs/TokenRation.log`.
///
/// Every network attempt, skip and outcome is recorded with a timestamp so incidents like
/// unexpected rate limiting can be diagnosed after the fact instead of guessed at. Writes are
/// serialised on a background queue; `LogFile` holds the file's rules, its rotation included.
package enum Log {
  static let fileURL: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/TokenRation.log")

  private static let queue = DispatchQueue(label: "com.milosrandelovic.tokenration.log")

  package static func write(_ message: String) {
    let file = LogFile(url: fileURL)
    queue.async { file.append("\(ISO8601DateFormatter().string(from: Date()))  \(message)\n") }
  }
}
