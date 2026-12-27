import Foundation
import os

/// A search for a CLI that launch detection starts and fetches wait for. It may ask the login shell, which can take
/// seconds, so launch goes on without it.
final class LaunchSearch: Sendable {
  private enum State {
    case notStarted
    case running(waiting: [CheckedContinuation<Void, Never>])
    case finished
  }

  private let state = OSAllocatedUnfairLock<State>(initialState: .notStarted)

  /// Starts `search` and returns at once. It runs on a GCD thread rather than one from the cooperative pool, since it blocks
  /// while the shell answers. Only the first call starts it.
  func start(_ search: @escaping @Sendable () -> Void) {
    let starts = state.withLock { state in
      guard case .notStarted = state else { return false }
      state = .running(waiting: [])
      return true
    }
    guard starts else { return }
    DispatchQueue.global(qos: .userInitiated).async { [self] in
      search()
      let waiting = state.withLock { state in
        defer { state = .finished }
        guard case .running(let waiting) = state else { return [CheckedContinuation<Void, Never>]() }
        return waiting
      }
      for continuation in waiting { continuation.resume() }
    }
  }

  /// Returns once the search has finished, or at once if it has or was never started. A fetch waits here, so the first one
  /// after launch starts from what the search found, the login shell's answer included. The wait is bounded as the search
  /// is, within what `CodexBinary.loginShellDeadline` documents, and cancelling the fetch does not cut it short.
  func finished() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let waits = state.withLock { state in
        guard case .running(let waiting) = state else { return false }
        state = .running(waiting: waiting + [continuation])
        return true
      }
      if !waits { continuation.resume() }
    }
  }
}
