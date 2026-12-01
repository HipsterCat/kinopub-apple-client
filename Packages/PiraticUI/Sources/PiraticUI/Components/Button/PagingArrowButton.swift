//
//  PagingArrowButton.swift
//  PiraticUI
//
//  The hover paging arrows of the home banner and of every horizontal rail (Mac, iPad
//  with a pointer), as the Apple TV app draws them over its shelves (Sasha, 2026-12-01).
//  The system has none: no macOS page control or hover chevrons in SwiftUI or AppKit
//  (27.2 SDKs, checked 2026-10-30), so this is the one drawn copy.
//

import SwiftUI

#if os(macOS) || os(iOS)
/// One previous / next arrow: `chevron.compact` on a dark capsule that is there as soon
/// as the arrow shows, so it reads over any picture. Over the arrow's own box the glyph
/// turns primary and the capsule lifts a little; pressed, it dims. The whole box takes
/// the click and the hover.
public struct PagingArrowButton: View {
  public enum Direction { case backward, forward }

  let direction: Direction
  let label: String
  let isShown: Bool
  let action: () -> Void

  @State private var isHovered = false

  public init(_ direction: Direction, label: String, isShown: Bool, action: @escaping () -> Void) {
    self.direction = direction
    self.label = label
    self.isShown = isShown
    self.action = action
  }

  public var body: some View {
    let visible = isShown
    return Button(action: action) {
      Image(systemName: direction == .backward ? "chevron.compact.left" : "chevron.compact.right")
        .font(.system(size: PagingArrowMetrics.glyph, weight: .medium))
    }
    .buttonStyle(PagingArrowStyle(isHovered: isHovered))
    .frame(width: PagingArrowMetrics.width, height: PagingArrowMetrics.height)
    .contentShape(Rectangle())
    .onHover { isHovered = $0 }
    .opacity(visible ? 1 : 0)
    .allowsHitTesting(visible)
    .accessibilityHidden(!visible)
    .animation(.easeInOut(duration: 0.2), value: visible)
    .accessibilityLabel(Text(label))
    .help(label)
    // A dark plate over pictures in either appearance, as the Apple TV app has it.
    .environment(\.colorScheme, .dark)
  }
}

enum PagingArrowMetrics {
  /// A size up from the banner's first 32 × 52 pt arrows (Sasha, 2026-12-01).
  static let width: CGFloat = 36
  static let height: CGFloat = 60
  static let glyph: CGFloat = 28
  /// From the scroll view's visible edge (the page's, where a sidebar covers it).
  static let edgeInset: CGFloat = 8
}

private struct PagingArrowStyle: ButtonStyle {
  let isHovered: Bool
  @Environment(\.colorSchemeContrast) private var contrast

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .foregroundStyle(isHovered && !configuration.isPressed ? .primary : .secondary)
      .frame(width: PagingArrowMetrics.width, height: PagingArrowMetrics.height)
      .background {
        Capsule()
          .fill(.thinMaterial)
          .overlay(Capsule().fill(Color(white: 0.08).opacity(isHovered ? 0.35 : 0.5)))
          .overlay {
            if contrast == .increased {
              Capsule().strokeBorder(.white.opacity(0.6), lineWidth: 1)
            }
          }
      }
      .scaleEffect(configuration.isPressed ? 0.94 : 1)
      .contentShape(Rectangle())
      .animation(.easeOut(duration: 0.15), value: isHovered)
      .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
  }
}
#endif

// MARK: - Rails

public extension View {
  /// Previous / next arrows over a horizontal `ScrollView` while the pointer is over it
  /// (Mac, iPad with a pointer). Apply to the `ScrollView` itself. An arrow is there only
  /// while the rail can still move that way: none at the start, none at the end, none when
  /// everything fits. A click turns one page: the visible cards, less the page margins.
  ///
  /// Pass `position` when the scroll view already has a `scrollPosition` of its own; the
  /// arrows then scroll through it instead of adding a second one.
  @ViewBuilder
  func horizontalPagingArrows(position: Binding<ScrollPosition>? = nil) -> some View {
#if os(macOS)
    modifier(HorizontalPagingArrows(external: position))
#elseif os(iOS)
    // Only an iPad takes a pointer; an iPhone rail keeps no scroll position for nothing.
    if UIDevice.current.userInterfaceIdiom == .pad {
      modifier(HorizontalPagingArrows(external: position))
    } else {
      self
    }
#else
    self
#endif
  }
}

#if os(macOS) || os(iOS)
private struct HorizontalPagingArrows: ViewModifier {
  let external: Binding<ScrollPosition>?

  @Environment(\.pageMargins) private var pageMargins
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var own = ScrollPosition()
  @State private var edges = RailEdges(back: false, forward: false)
  @State private var isHovered = false
  /// Last geometry, kept out of view state: written on every scrolled frame, read only
  /// when an arrow is clicked, so scrolling never re-evaluates this view.
  @State private var geometry = RailGeometryBox()

  private var position: Binding<ScrollPosition> { external ?? $own }

  func body(content: Content) -> some View {
    tracked(content)
      .onScrollGeometryChange(for: RailEdges.self) { geo in
        geometry.value = geo
        return RailEdges(geo)
      } action: { _, new in
#if DEBUG
        if let g = geometry.value { print("[PagingArrows] edges \(new) offset \(g.contentOffset.x)") }
#endif
        edges = new
      }
      .overlay { arrows }
      .onHover { isHovered = $0 }
  }

  @ViewBuilder
  private func tracked(_ content: Content) -> some View {
    if external == nil {
      content.scrollPosition($own)
    } else {
      content
    }
  }

  private var arrows: some View {
    HStack(spacing: 0) {
      PagingArrowButton(.backward, label: MediaActionCopy.localized("Hero.Previous"),
                        isShown: isHovered && edges.back) { turn(-1) }
      Spacer(minLength: 0)
      PagingArrowButton(.forward, label: MediaActionCopy.localized("Hero.Next"),
                        isShown: isHovered && edges.forward) { turn(1) }
    }
    .padding(.leading, PagingArrowMetrics.edgeInset + (pageMargins?.coveredLeading ?? 0))
    .padding(.trailing, PagingArrowMetrics.edgeInset + (pageMargins?.coveredTrailing ?? 0))
  }

  private func turn(_ direction: CGFloat) {
    guard let geo = geometry.value else { return }
    // What hides the rail's sides: its content margins where it has them (the Home
    // rails carry the Mac sidebar there, 260 pt measured), else the page margins its
    // content is padded by.
    let leading = geo.contentInsets.leading > 0 ? geo.contentInsets.leading : (pageMargins?.leading ?? 0)
    let trailing = geo.contentInsets.trailing > 0 ? geo.contentInsets.trailing : (pageMargins?.trailing ?? 0)
    let visible = max(1, geo.containerSize.width - leading - trailing)
    // The cards between the margins make one page; one gutter more lands the next card
    // where the first one was. The rail's own `.viewAligned` behaviour settles the rest.
    let gutter = ShelfMetrics.posters(width: visible, typeSize: typeSize).gutter
    let page = visible + gutter
    let minX = -geo.contentInsets.leading
    let maxX = max(minX, geo.contentSize.width + geo.contentInsets.trailing - geo.containerSize.width)
    let target = min(max(geo.contentOffset.x + direction * page, minX), maxX)
#if DEBUG
    print("[PagingArrows] offset \(geo.contentOffset.x) container \(geo.containerSize.width) content \(geo.contentSize.width) insets \(geo.contentInsets.leading)/\(geo.contentInsets.trailing) margins \(String(describing: pageMargins)) page \(page) target \(target)")
#endif
    withAnimation(.smooth(duration: 0.45)) {
      position.wrappedValue.scrollTo(x: target)
    }
  }
}

private struct RailEdges: Equatable {
  var back: Bool
  var forward: Bool

  init(back: Bool, forward: Bool) {
    self.back = back
    self.forward = forward
  }

  init(_ geo: ScrollGeometry) {
    // A point of slack: a rail at rest on its first card sits at -inset ± rounding.
    back = geo.contentOffset.x > -geo.contentInsets.leading + 1
    forward = geo.contentOffset.x + geo.containerSize.width
      < geo.contentSize.width + geo.contentInsets.trailing - 1
  }
}

private final class RailGeometryBox {
  var value: ScrollGeometry?
}
#endif
