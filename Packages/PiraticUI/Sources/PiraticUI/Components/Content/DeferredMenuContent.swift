import SwiftUI

/// Menu items built only when the menu opens.
///
/// SwiftUI calls the `@ViewBuilder` closure of `.contextMenu { }`, `Menu { }` and a
/// `contextMenu` preview **eagerly, on every body pass of the view that declares it**, menu
/// closed or not. A child view's own `body` is not run until the menu is shown. So any work
/// inside those closures (entry lists, `canOpenURL` probes for «Открыть в», localized
/// strings, `primaryEpisode`) is paid for by every visible card on every update — 3–20% of
/// the main thread while scrolling a title page on an iPhone 17 Pro Max (Instruments,
/// 2026-11-30). Measured with a `swiftc` probe on the iOS 27.3 simulator: 10 cards × 6
/// updates ran an inline menu builder 60 times and this wrapper's body 0 times.
///
/// Wrap the menu's contents, not the menu: `.contextMenu { DeferredMenuContent { … } }`.
public struct DeferredMenuContent<Content: View>: View {
  private let content: () -> Content

  public init(@ViewBuilder _ content: @escaping () -> Content) {
    self.content = content
  }

  public var body: some View {
    content()
  }
}
