import Foundation

/// The diagnostics log's file rules: appending a line, creating the file and its directory when they are missing, and
/// rotating it once it passes `maxBytes`, keeping one previous generation as `.1`. `Log` in `TokenRationLive` calls
/// it on the app's log file, serialised on a queue of its own.
package struct LogFile {
  /// Past this size the next line starts a new file: a menu-bar app runs for weeks, and the log records every attempt.
  package static let standardMaxBytes = 512 * 1024

  let url: URL
  var maxBytes = LogFile.standardMaxBytes

  package init(url: URL, maxBytes: Int = LogFile.standardMaxBytes) {
    self.url = url
    self.maxBytes = maxBytes
  }

  /// Appends `line` as it is, rotating first when the file has passed `maxBytes`. Failures are dropped: a log that
  /// cannot be written must never stop the app.
  package func append(_ line: String) {
    let data = Data(line.utf8)
    let manager = FileManager.default
    if let size = try? manager.attributesOfItem(atPath: url.path)[.size] as? Int, size > maxBytes {
      let previous = url.appendingPathExtension("1")
      try? manager.removeItem(at: previous)
      try? manager.moveItem(at: url, to: previous)
    }
    if manager.fileExists(atPath: url.path), let handle = try? FileHandle(forWritingTo: url) {
      defer { try? handle.close() }
      _ = try? handle.seekToEnd()
      try? handle.write(contentsOf: data)
    } else {
      try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try? data.write(to: url)
    }
  }
}
