import SwiftUI

public extension View {
  /// Gives a destructive menu item the system red on its icon too, not only its title.
  ///
  /// The app root sets `.tint(.primary)` (monochrome accent), and SwiftUI hands that tint
  /// to every menu item's image, over the red `Button(role: .destructive)` would give it:
  /// the title came out red, the trash glyph white. `.tint(nil)` drops the inherited tint
  /// for that one item, so the system's own destructive colour shows again, no hardcoded
  /// red. Measured on the iOS 27.3 simulator: plain → white glyph, `.tint(nil)` → red;
  /// `.foregroundStyle` on the label does not help.
  @ViewBuilder
  func systemDestructiveTint(_ role: ButtonRole? = .destructive) -> some View {
    if role == .destructive {
      tint(nil)
    } else {
      self
    }
  }
}
