//
//  PagingArrowButton.swift
//  PiraticUI
//
//  The hover paging arrows of every horizontal rail (Mac, iPad with a pointer), as the
//  Apple TV app draws them over its shelves: plated, because cards sit under them. The
//  home banner keeps its own small bare arrows over the picture (Sasha, 2026-12-01).
//  The system has none: no macOS page control or hover chevrons in SwiftUI or AppKit
//  (27.2 SDKs, checked 2026-10-30), so this is the one drawn copy.
//

import SwiftUI

#if os(macOS) || os(iOS) || os(visionOS)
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
        .font(.system(size: PagingArrowMetrics.glyph, weight: .regular))
    }
    .buttonStyle(PagingArrowStyle(isHovered: isHovered))
    .frame(width: PagingArrowMetrics.width, height: PagingArrowMetrics.height)
    .contentShape(Rectangle())
    .onHover { isHovered = $0 }
    .opacity(visible ? 1 : 0)
    .allowsHitTesting(visible)
    .accessibilityHidden(!visible)
    .animation(.easeInOut(duration: 0.2), value: visible)
    // No tooltip: the arrow says what it does, and screen readers get the label.
    .accessibilityLabel(Text(label))
    // A dark plate over pictures in either appearance, as the Apple TV app has it.
    .environment(\.colorScheme, .dark)
  }
}

enum PagingArrowMetrics {
  /// Near the Apple TV app's own (measured off its Mac shelves, 2026-12-01): a light
  /// chevron on a capsule a little taller than a finger.
  static let width: CGFloat = 32
  static let height: CGFloat = 56
  static let glyph: CGFloat = 22
  /// From the scroll view's visible edge (the page's, where a sidebar covers it).
  static let edgeInset: CGFloat = 8
}

private struct PagingArrowStyle: ButtonStyle {
  let isHovered: Bool
  @Environment(\.colorSchemeContrast) private var contrast

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .foregroundStyle(configuration.isPressed ? .secondary : .primary)
      .frame(width: PagingArrowMetrics.width, height: PagingArrowMetrics.height)
      .background {
        Capsule()
          // Greyish, not black: a light wash over the blur reads on a dark page and on
          // a bright poster alike, as the Apple TV app's does (Sasha, 2026-12-01).
          .fill(.ultraThinMaterial)
          .overlay(Capsule().fill(Color(white: 0.55).opacity(isHovered ? 0.42 : 0.3)))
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
  ///
  /// The arrows sit on the middle of the cards' picture when a card marks it with
  /// `railArtwork()` (`MediaCardView`, the cast portraits do), so a caption under the
  /// picture never pulls them down; on the middle of the whole rail otherwise.
  @ViewBuilder
  func horizontalPagingArrows(position: Binding<ScrollPosition>? = nil) -> some View {
#if os(macOS)
    modifier(HorizontalPagingArrows(external: position))
#elseif os(iOS) || os(visionOS)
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

  /// Marks a rail card's picture, so the rail's paging arrows (`horizontalPagingArrows`)
  /// sit on the picture's middle, not on the middle of the picture and its caption
  /// (Sasha, 2026-12-05: the cast rail's arrow hung low over the photo's edge). Outside a
  /// rail with arrows it adds nothing.
  func railArtwork() -> some View {
#if os(macOS) || os(iOS) || os(visionOS)
    modifier(RailArtworkReporter())
#else
    self
#endif
  }
}

#if os(macOS) || os(iOS) || os(visionOS)
private struct HorizontalPagingArrows: ViewModifier {
  let external: Binding<ScrollPosition>?

  @Environment(\.pageMargins) private var pageMargins
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var own = ScrollPosition()
  @State private var edges = RailEdges(back: false, forward: false)
  @State private var isHovered = false
  @State private var railID = UUID()
  /// Left / Right from the page's keyboard focus (Mac): this rail turns when the pointer
  /// is over it, as its arrows say it would; the banner takes them otherwise.
  @Environment(\.heroStepRequest) private var stepRequest
  /// Last geometry, kept out of view state: written on every scrolled frame, read only
  /// when an arrow is clicked, so scrolling never re-evaluates this view.
  @State private var geometry = RailGeometryBox()
  /// Where the cards' picture sits in the rail, as the first card that marks it reports.
  @State private var artwork = RailArtworkSink()

  private var position: Binding<ScrollPosition> { external ?? $own }

  func body(content: Content) -> some View {
    tracked(content)
      .coordinateSpace(.named(RailArtworkSink.space))
      .environment(\.railArtworkSink, artwork)
      .onScrollGeometryChange(for: RailEdges.self) { geo in
        geometry.value = geo
        return RailEdges(geo)
      } action: { _, new in
        edges = new
      }
      .overlay { arrows }
      .onHover { inside in
        isHovered = inside
        if inside {
          PointerRail.current = railID
        } else if PointerRail.current == railID {
          PointerRail.current = nil
        }
      }
      .onDisappear {
        if PointerRail.current == railID { PointerRail.current = nil }
      }
      .onChange(of: stepRequest) { _, request in
        guard let request, isHovered else { return }
        if request.delta < 0 ? edges.back : edges.forward { turn(CGFloat(request.delta)) }
      }
  }

  @ViewBuilder
  private func tracked(_ content: Content) -> some View {
    if external == nil {
      content.scrollPosition($own)
    } else {
      content
    }
  }

  @ViewBuilder
  private var arrows: some View {
    if let artwork = artwork.frame {
      VStack(spacing: 0) {
        arrowRow.frame(height: artwork.height)
        Spacer(minLength: 0)
      }
      .padding(.top, artwork.top)
    } else {
      arrowRow
    }
  }

  private var arrowRow: some View {
    HStack(spacing: 0) {
      PagingArrowButton(.backward, label: MediaActionCopy.localized("Rail.PreviousPage"),
                        isShown: isHovered && edges.back) { turn(-1) }
      Spacer(minLength: 0)
      PagingArrowButton(.forward, label: MediaActionCopy.localized("Rail.NextPage"),
                        isShown: isHovered && edges.forward) { turn(1) }
    }
    .padding(.leading, PagingArrowMetrics.edgeInset + (pageMargins?.coveredLeading ?? 0))
    .padding(.trailing, PagingArrowMetrics.edgeInset + (pageMargins?.coveredTrailing ?? 0))
  }

  private func turn(_ direction: CGFloat) {
    guard let geo = geometry.value else { return }
    // One page: the cards between the page margins, plus one gutter so the first card
    // not yet whole lands where the first one was. The rail's own `.viewAligned`
    // behaviour (it applies to `scrollTo` too) settles the rest to a card edge.
    let metrics = ShelfMetrics.posters(width: pageMargins?.contentWidth ?? geo.containerSize.width,
                                       typeSize: typeSize)
    // A rail with content margins already has them out of its container (Home on Mac:
    // 1052 pt container in a 1352 pt window, 260 / 40 pt margins); one padded inside
    // spans the page, margins included.
    let hasMargins = geo.contentInsets.leading > 0 || geo.contentInsets.trailing > 0
    let margins = hasMargins ? 0 : (pageMargins.map { $0.leading + $0.trailing } ?? 2 * metrics.inset)
    let page = max(1, geo.containerSize.width - margins + metrics.gutter)
    // `ScrollGeometry.contentOffset` counts from the content margins' outer edge (a
    // rail at rest on its first card reads -leading inset); `ScrollPosition.scrollTo(x:)`
    // counts from the content's own origin. Measured on Home, Mac, 2026-12-01.
    let inset = geo.contentInsets.leading
    // No clamp at the end: a lazy rail's content size is an estimate until its last
    // cards are laid out (a Home row clamped two cards short), and the scroll view stops at
    // its real end by itself.
    let offset = max(geo.contentOffset.x + direction * page, -inset)
    let target = offset + inset
    withAnimation(.smooth(duration: Self.turnDuration)) {
      position.wrappedValue.scrollTo(x: target)
    }
    guard external == nil else { return }
    // Forget the point once the turn is over. A kept point is applied again whenever the
    // rail's content changes, and read as a raw content offset then: Continue Watching
    // reordered after a play came back 260 pt off its margin, half a card under the Mac
    // sidebar (2026-12-01). The completion of an animated `scrollTo` fires early, so this
    // waits for the turn itself; a user scroll in between already cleared the point.
    let turned = own
    Task { @MainActor in
      try? await Task.sleep(for: .seconds(Self.turnDuration + 0.15))
      if own == turned { own = ScrollPosition() }
    }
  }

  private static let turnDuration: Double = 0.45
}

/// The rail under the pointer, if any: it takes Left / Right from the keyboard, and the
/// Home banner steps only when no rail does (Sasha, 2026-12-01: arrows paged the banner
/// while the pointer sat on «Продолжить» with its arrows showing).
@MainActor
public enum PointerRail {
  public static var current: UUID?
}

struct RailArtwork: Equatable {
  var top: CGFloat
  var height: CGFloat
}

/// One per rail: its cards write where their picture sits (top and height in the scroll
/// view, which a horizontal scroll never changes), its arrows read it. A reference in the
/// environment, so a card reports without re-evaluating the rail, and the arrows redraw
/// only on a new value: once, when the first card lays out.
@MainActor @Observable
final class RailArtworkSink {
  static let space = "piratic.rail"
  var frame: RailArtwork?
}

extension EnvironmentValues {
  @Entry var railArtworkSink: RailArtworkSink? = nil
}

private struct RailArtworkReporter: ViewModifier {
  @Environment(\.railArtworkSink) private var sink

  func body(content: Content) -> some View {
    if let sink {
      content.onGeometryChange(for: RailArtwork.self) { proxy in
        let frame = proxy.frame(in: .named(RailArtworkSink.space))
        return RailArtwork(top: frame.minY, height: frame.height)
      } action: { new in
        if sink.frame != new { sink.frame = new }
      }
    } else {
      content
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
    // The visible rect runs over the content margins too (the container does not), and
    // the content ends where its trailing margin does. A point of slack for rounding.
    back = geo.visibleRect.minX > -geo.contentInsets.leading + 1
    forward = geo.visibleRect.maxX < geo.contentSize.width + geo.contentInsets.trailing - 1
  }
}

private final class RailGeometryBox {
  var value: ScrollGeometry?
}
#endif
