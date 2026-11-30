import Foundation
import Synchronization

/// The in-app interface language as stored (`selectedLanguage` in `UserDefaults`), read
/// once and again only after the defaults change.
///
/// `MediaLanguage.current` and `AppLanguage.resolvedStoredCode()` are asked from body code
/// for every title, caption and `.localized` string: each read was an `NSUserDefaults`
/// lookup, ~120 ms of the main thread in a 30 s scroll through a title page on an iPhone 17
/// Pro Max (Instruments, 2026-11-30).
public final class StoredLanguageCode: Sendable {
  public static let shared = StoredLanguageCode()
  public static let key = "selectedLanguage"

  private struct State {
    var generation = 0
    /// `nil` until read; `.some(nil)` when nothing is stored.
    var value: String??
  }

  private let state = Mutex(State())

  private init() {
    // Every in-process write posts this, `@AppStorage` included. The generation keeps a read
    // that raced a write from caching what it read before the write.
    _ = NotificationCenter.default.addObserver(
      forName: UserDefaults.didChangeNotification, object: nil, queue: nil
    ) { [weak self] _ in
      self?.state.withLock { state in
        state.generation += 1
        state.value = nil
      }
    }
  }

  /// The stored code, or `nil` when the viewer never picked one.
  public var code: String? {
    let (cached, generation) = state.withLock { ($0.value, $0.generation) }
    if let cached { return cached }
    let read = UserDefaults.standard.string(forKey: Self.key)
    state.withLock { state in
      if state.generation == generation { state.value = .some(read) }
    }
    return read
  }
}
