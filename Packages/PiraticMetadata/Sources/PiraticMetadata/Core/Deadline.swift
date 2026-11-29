import Foundation
import Synchronization

/// `work`'s answer, or nil once `seconds` pass first. The work runs in its own task, so
/// a caller is never held by a source that ignores cancellation (a URL session that
/// keeps waiting, a continuation nobody resumes): it is cancelled and left to finish.
func withDeadline<T: Sendable>(seconds: Double,
                               _ work: @escaping @Sendable () async -> T?) async -> T? {
  let once = ResumeOnce<T?>()
  return await withCheckedContinuation { continuation in
    once.install(continuation)
    let worker = Task { once.resume(await work()) }
    Task {
      try? await Task.sleep(for: .seconds(seconds))
      if once.resume(nil) { worker.cancel() }
    }
  }
}

/// Resumes a continuation exactly once, whoever comes first.
private final class ResumeOnce<T: Sendable>: Sendable {
  private let state = Mutex<CheckedContinuation<T, Never>?>(nil)

  func install(_ continuation: CheckedContinuation<T, Never>) {
    state.withLock { $0 = continuation }
  }

  /// True when this call resumed it.
  @discardableResult
  func resume(_ value: T) -> Bool {
    let continuation = state.withLock { held -> CheckedContinuation<T, Never>? in
      defer { held = nil }
      return held
    }
    continuation?.resume(returning: value)
    return continuation != nil
  }
}
