//
//  RailCardKeyboardFocus.swift
//  PiraticUI
//
//  Mac keyboard focus for the cards of a horizontal rail: one card at a time.
//

import SwiftUI

public extension View {
  /// Makes this rail card one keyboard stop on the Mac (Sasha, 2026-12-01: «по одному
  /// листать табами и стрелками»): Tab / Shift-Tab reach it, and while it holds the
  /// keyboard Left / Right hand focus to the card beside it and Return / Space do what a
  /// click does — through `KeyboardRailCard`, which the rail sets from its focus state.
  ///
  /// The cell itself is the focusable view, not the button inside: `.edit` makes it
  /// focusable whatever the system's keyboard-navigation setting (a button takes focus
  /// only with Full Keyboard Access on), and it gives the card a focus scope of its own,
  /// so the page's focus no longer reaches it as `isFocused`. The focused card shows its
  /// hover look (`MediaCardView.isEngaged`) in place of the system ring. Apply
  /// `.focused(_:equals:)` after this. A no-op off the Mac.
  @ViewBuilder
  func railCardKeyboardFocus() -> some View {
#if os(macOS)
    modifier(RailCardKeyboardFocus())
#else
    self
#endif
  }

  /// The button inside a keyboard-focusable rail card (`railCardKeyboardFocus`): kept out
  /// of the focus order so Full Keyboard Access does not add a second stop per card.
  @ViewBuilder
  func railCardInnerControl(_ isInner: Bool = true) -> some View {
#if os(macOS)
    if isInner { focusable(false) } else { self }
#else
    self
#endif
  }
}

#if os(macOS)
private struct RailCardKeyboardFocus: ViewModifier {
  func body(content: Content) -> some View {
    content
      // Inside its own focus scope the card's `isFocused` is its own; the page's
      // `pageHoldsKeyboardFocus` stays true while a card in it holds the keyboard
      // (measured: no card lit as Tab moved focus), so it must not mask it here.
      .environment(\.pageHoldsKeyboardFocus, false)
      .focusable(interactions: .edit)
      .focusEffectDisabled()
  }
}
#endif

/// The rail card holding the keyboard, if any (Mac): what Left / Right and Return / Space
/// do while it does. The Mac shell's page gets those keys, not the focused card: an
/// `onKeyPress` on the card never ran (measured 2026-12-01; the page's handler did, and
/// stepped the banner), so the page hands them on through this, and the banner steps
/// only when no card holds the keyboard.
@MainActor
public enum KeyboardRailCard {
  public struct Handlers {
    public let owner: UUID
    public let move: (Int) -> Void
    public let activate: () -> Void
  }

  public static var current: Handlers?

  public static func clear(owner: UUID) {
    if current?.owner == owner { current = nil }
  }
}

