//
//  MediaBookmarkControl.swift
//  PiraticUI
//
//  The one Bookmarks circle: the detail page's hero and the Home banner draw this, so
//  both are the same shape, size and glyph weight (Sasha, 2026-12-09: round on the
//  title page, an oval with a thinner glyph on the banner).
//

import SwiftUI

/// Bookmarks, as Safari's: a press adds or removes at once (`action`), the folders are
/// the long press.
///
/// macOS: a `Button` with the folders on a right-click. A Mac `Menu` ignores
/// `.buttonBorderShape(.circle)` and draws AppKit's pop-up bezel instead, wider than
/// tall, lighter, with a thinner glyph than the bordered circles beside it
/// (Sasha, 2026-12-08 and 2026-12-09).
/// Elsewhere: a `Menu` with `primaryAction`. On tvOS the long-press menu stays open while
/// toggling folders; do **not** `.id` it on membership, or focus jumps back to Play.
public struct MediaBookmarkControl<MenuContent: View>: View {
  public var appearance: MediaActionAppearance
  public var action: () -> Void
  private let menu: MenuContent

  public init(_ appearance: MediaActionAppearance,
              action: @escaping () -> Void,
              @ViewBuilder menu: () -> MenuContent) {
    self.appearance = appearance
    self.action = action
    self.menu = menu()
  }

  public var body: some View {
#if os(macOS)
    Button(action: action) {
      MediaActionLabel(appearance)
    }
    .mediaActionStyle(appearance)
    .contextMenu { menu }
    .accessibilityLabel(Text(appearance.accessibilityLabel))
#else
    Menu {
      menu
    } label: {
      MediaActionLabel(appearance)
    } primaryAction: {
      action()
    }
#if os(tvOS)
    .menuActionDismissBehavior(.disabled)
#endif
    .mediaActionStyle(appearance)
    .accessibilityLabel(Text(appearance.accessibilityLabel))
#endif
  }
}
