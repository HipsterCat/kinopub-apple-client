//
//  RailCardKeyboardFocus.swift
//  PiraticUI
//
//  Mac keyboard focus for cards: one card at a time, rail by rail.
//

import SwiftUI

/// How a keyboard-focused card shows that it holds the keyboard.
public enum KeyboardFocusLook {
  /// Its hover look (`MediaCardView.isEngaged`, `CardFocusReader`): focus = hover (Sasha,
  /// 2026-12-01). A card that has one.
  case hover
  /// A focus ring around `shape`: a control with no hover look of its own (the
  /// hero's Play pill).
  case ring
}

public extension View {
  /// Makes this card one keyboard stop on the Mac (Sasha, 2026-12-01: «по одному
  /// листать табами и стрелками»). Tab / Shift-Tab reach it; while it holds the keyboard
  /// Return / Space run `action` (what a click does) and, inside a `keyboardFocusRail()`,
  /// Left / Right hand focus to the card beside it (at either end they stop there). Outside
  /// a rail Left / Right go on to the page, which turns the Home banner.
  ///
  /// The card itself is the focusable view, not the button inside (mark that one
  /// `railCardInnerControl()`): `.edit` makes it focusable whatever the system's
  /// keyboard-navigation setting (a button takes focus only with Full Keyboard Access
  /// on), and it gives the card a focus scope of its own, so the page's focus no longer
  /// reaches it as `isFocused`.
  ///
  /// A click focuses an `.edit` view too, and a page pushed by a click hands its first card
  /// the focus. That focus is kept (Left / Right go on from there) but not shown: the card
  /// wears its look only for focus that came with a key press, so a card clicked open is
  /// not still lit when Back brings the page back, and a page opened with the pointer has
  /// nothing lit. The first Tab then lights that card instead of moving past it.
  ///
  /// The row and the page scroll just enough to show a card the keyboard reaches, as
  /// AppKit scrolls its key views into sight. `id` is unique within the rail. A no-op off
  /// the Mac.
  @ViewBuilder
  func keyboardFocusCard(_ id: some Hashable,
                         look: KeyboardFocusLook = .hover,
                         shape: some Shape = RoundedRectangle(cornerRadius: 0),
                         action: (() -> Void)?) -> some View {
#if os(macOS)
    modifier(KeyboardFocusCard(id: AnyHashable(id), look: look, ringShape: AnyShape(shape),
                               action: action))
#else
    self
#endif
  }

  /// A horizontal rail of `keyboardFocusCard`s (put it on the rail's scroll view): Left /
  /// Right step card by card, in the order the cards are laid out. A no-op off the Mac.
  @ViewBuilder
  func keyboardFocusRail() -> some View {
#if os(macOS)
    modifier(KeyboardFocusRail())
#else
    self
#endif
  }

  /// Tells `action` whether one of the `keyboardFocusCard`s inside holds the keyboard
  /// (key-press focus, the one that is shown): a header lights up while its rail is being
  /// walked, as it does under the pointer. Changes only when focus moves. Never fires off
  /// the Mac.
  func onKeyboardCardFocusWithin(_ action: @escaping @MainActor @Sendable (Bool) -> Void) -> some View {
#if os(macOS)
    // Preference changes arrive on the main thread; the handler is not typed as such.
    onPreferenceChange(KeyboardCardFocusWithinKey.self) { holds in
      MainActor.assumeIsolated { action(holds) }
    }
#else
    self
#endif
  }

  /// The button inside a keyboard-focusable card (`keyboardFocusCard`): kept out of the
  /// focus order so Full Keyboard Access does not add a second stop per card.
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
/// What a `keyboardFocusRail` hands its cards.
struct KeyboardRailContext {
  let focus: FocusState<AnyHashable?>.Binding
  let move: (AnyHashable, Int) -> Void
}

extension EnvironmentValues {
  @Entry var keyboardRail: KeyboardRailContext? = nil
}

/// The rail's cards, in layout order — only those built, which in a lazy row are the
/// ones on screen and just past it: the neighbour a key press reaches.
private struct KeyboardRailOrderKey: PreferenceKey {
  static var defaultValue: [AnyHashable] { [] }
  static func reduce(value: inout [AnyHashable], nextValue: () -> [AnyHashable]) {
    value += nextValue()
  }
}

/// A card under it holds the keyboard (`onKeyboardCardFocusWithin`).
struct KeyboardCardFocusWithinKey: PreferenceKey {
  static var defaultValue: Bool { false }
  static func reduce(value: inout Bool, nextValue: () -> Bool) {
    value = value || nextValue()
  }
}

private struct KeyboardFocusRail: ViewModifier {
  @FocusState private var focused: AnyHashable?
  @State private var order: [AnyHashable] = []

  func body(content: Content) -> some View {
    content
      .environment(\.keyboardRail, KeyboardRailContext(focus: $focused) { id, step in
        guard let index = order.firstIndex(of: id),
              order.indices.contains(index + step) else { return }
        focused = order[index + step]
      })
      .onPreferenceChange(KeyboardRailOrderKey.self) { order = $0 }
      // A rail inside a rail's card (none yet) keeps its cards to itself.
      .transformPreference(KeyboardRailOrderKey.self) { $0 = [] }
  }
}

private struct KeyboardFocusCard: ViewModifier {
  let id: AnyHashable
  let look: KeyboardFocusLook
  let ringShape: AnyShape
  let action: (() -> Void)?

  @Environment(\.keyboardRail) private var rail
  @State private var isFocused = false
  /// The focus came with a key press (Tab, an arrow): the only focus that is shown.
  @State private var isKeyboardFocus = false
  /// Bumped to scroll the card into sight.
  @State private var reveal = 0

  func body(content: Content) -> some View {
    let card = content
      // The card's look reads this, set here: `isFocused` inside the card is not
      // reliably the card's (the page's focus reaches every view in it as `isFocused`,
      // and the episode cards' labels never saw the card's own).
      .environment(\.keyboardCardFocused, isFocused && isKeyboardFocus)
      .environment(\.pageHoldsKeyboardFocus, true)
      .background { KeyboardFocusProbe(onChange: focusChanged) }
      // Only on the card that holds the keyboard: an `NSView` behind every card was
      // placed again by AppKit on every frame of the page's scroll — dozens of
      // representables re-laid per frame on Home (Instruments, 2026-12-06).
      .background {
        if isKeyboardFocus { KeyboardRevealAnchor(trigger: reveal) }
      }
      .focusable(interactions: .edit)
      // The card's own keys, before anything around it: the episode rail's scroll view
      // took the arrows, and the page never heard them (measured 2026-12-02).
      .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
        guard let rail else { return .ignored }
        rail.move(id, press.key == .leftArrow ? -1 : 1)
        return .handled
      }
      // A card holding the keyboard unseen (clicked, or handed focus by a page the
      // pointer opened): the first Tab shows it rather than leaving it — the keyboard
      // starts from where the pointer was, not one card past it.
      .onKeyPress(.tab) {
        guard isFocused, !isKeyboardFocus else { return .ignored }
        isKeyboardFocus = true
        reveal += 1
        return .handled
      }
      .onKeyPress(keys: [.return, .space]) { _ in
        guard let action else { return .ignored }
        action()
        return .handled
      }
      .modifier(KeyboardFocusRing(look: look, shape: ringShape,
                                  shows: isFocused && isKeyboardFocus))
      .preference(key: KeyboardRailOrderKey.self, value: [id])
      .preference(key: KeyboardCardFocusWithinKey.self, value: isFocused && isKeyboardFocus)
    if let rail {
      card.focused(rail.focus, equals: id)
    } else {
      card
    }
  }

  private func focusChanged(_ focused: Bool) {
    isFocused = focused
    isKeyboardFocus = focused && NSApp.currentEvent?.type == .keyDown
    if isKeyboardFocus { reveal += 1 }
  }
}

/// The ring look: a ring in the system's focus-ring colour, around the control's own shape,
/// only for keyboard focus. Drawn here because the system's own does not come: a view
/// made focusable with `.edit` got no ring with its focus effect left on and a
/// `.focusEffect` content shape (measured 2026-12-02, the Home banner's Play).
private struct KeyboardFocusRing: ViewModifier {
  let look: KeyboardFocusLook
  let shape: AnyShape
  let shows: Bool

  func body(content: Content) -> some View {
    switch look {
    case .hover:
      content.focusEffectDisabled()
    case .ring:
      content
        .focusEffectDisabled()
        .overlay {
          shape
            .stroke(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 3)
            .padding(-4)
            .opacity(shows ? 1 : 0)
            .animation(.easeOut(duration: 0.15), value: shows)
            .allowsHitTesting(false)
        }
    }
  }
}

/// Adapter: scrolls a card the keyboard reached into sight, through every scroll view
/// around it — the rail's and the page's — as AppKit does for a key view.
///
/// Limitation (macOS 26.5 SDK): SwiftUI has no "scroll this view visible" across nested
/// scroll views. A `ScrollViewReader` reaches only the scroll views inside it: the rail's
/// moved, the page stayed, and Tab walked off the bottom of the window (measured
/// 2026-12-02). And a background `NSView` is not inside the `NSScrollView`s SwiftUI makes
/// (it sits beside them, as `EnclosedScrollView` finds), so its own `scrollToVisible`
/// does nothing. So the card's frame is matched against each scroll view's document.
private struct KeyboardRevealAnchor: NSViewRepresentable {
  let trigger: Int

  func makeNSView(context: Context) -> NSView { NSView() }

  func updateNSView(_ view: NSView, context: Context) {
    guard trigger != context.coordinator.trigger else { return }
    context.coordinator.trigger = trigger
    // After this update's layout, so the frame is the one on screen.
    // A just-made anchor may not be in the window yet.
    Task { @MainActor in
      if view.window == nil { await Task.yield() }
      Self.reveal(view)
    }
  }

  /// Made when the card takes the keyboard, with a reveal already asked for: the first
  /// update reveals.
  func makeCoordinator() -> Coordinator { Coordinator(trigger: 0) }

  final class Coordinator {
    var trigger: Int
    init(trigger: Int) { self.trigger = trigger }
  }

  /// Room around the card, so its neighbour and the row's header peek in.
  static let margin: CGFloat = 24

  @MainActor
  static func reveal(_ view: NSView) {
    guard let root = view.window?.contentView else { return }
    let card = view.convert(view.bounds, to: nil)
    let center = NSPoint(x: card.midX, y: card.midY)
    // Innermost first: the rail scrolls the card in, then the page scrolls the rail in.
    let scrollViews = scrollViews(in: root)
      .filter { scrollView in
        // A page under the pushed one is still in the window, hidden.
        guard !scrollView.isHiddenOrHasHiddenAncestor,
              let document = scrollView.documentView else { return false }
        return document.convert(document.bounds, to: nil).contains(center)
      }
      .sorted { area($0) < area($1) }
    for scrollView in scrollViews {
      guard let document = scrollView.documentView else { continue }
      let rect = document.convert(view.convert(view.bounds, to: nil), from: nil)
        .insetBy(dx: -margin, dy: -margin)
      let clip = scrollView.contentView
      if clip.scrollToVisible(rect) { scrollView.reflectScrolledClipView(clip) }
    }
  }

  private static func area(_ scrollView: NSScrollView) -> CGFloat {
    let size = scrollView.documentView?.bounds.size ?? .zero
    return size.width * size.height
  }

  private static func scrollViews(in view: NSView) -> [NSScrollView] {
    var found: [NSScrollView] = []
    if let scrollView = view as? NSScrollView { found.append(scrollView) }
    for subview in view.subviews { found += scrollViews(in: subview) }
    return found
  }
}

/// Inside the card's focus scope: `isFocused` there is the card's own (its nearest
/// focusable ancestor).
private struct KeyboardFocusProbe: View {
  let onChange: (Bool) -> Void
  @Environment(\.isFocused) private var isFocused

  var body: some View {
    Color.clear
      .onChange(of: isFocused, initial: true) { _, focused in onChange(focused) }
  }
}
#endif
