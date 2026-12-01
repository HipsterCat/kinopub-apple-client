//
//  ShelfMetrics.swift
//  PiraticUI
//

import SwiftUI

/// The horizontal margin the grid on this screen actually landed on, published so a
/// header above it lines up with the first column instead of with a number it happens
/// to hold itself. `ContentItemsListView` writes it; anything drawn as that view's
/// header should read it rather than repeat an inset.
public struct ShelfGridInsetKey: EnvironmentKey {
  public static let defaultValue: CGFloat = 40
}

public extension EnvironmentValues {
  var shelfGridInset: CGFloat {
    get { self[ShelfGridInsetKey.self] }
    set { self[ShelfGridInsetKey.self] = newValue }
  }
}

/// What a container has to measure to build its `ShelfMetrics`: how wide it is, and
/// how much of the platform's safe area it is responsible for itself. One value so a
/// single `onGeometryChange` carries both and they can never disagree by a frame.
public struct ShelfGeometry: Equatable, Sendable {
  public var width: CGFloat
  public var safeArea: CGFloat

  public init(width: CGFloat, safeArea: CGFloat) {
    self.width = width
    self.safeArea = safeArea
  }
}

/// Page inset, gutter and column count for one shelf or grid. Derived from
/// container width + Dynamic Type — no `#if os` branches.
public struct ShelfMetrics: Equatable, Sendable {
  public let inset: CGFloat
  public let gutter: CGFloat
  public let columns: Int
  /// When set, every card is exactly this wide and the leftover becomes slack instead
  /// of being divided among the columns. tvOS uses it so a poster is the *same size*
  /// in a full-width Home rail and in a grid beside a sidebar — see `tvCardWidth`.
  public let fixedCardWidth: CGFloat?

  public init(inset: CGFloat, gutter: CGFloat, columns: Int, fixedCardWidth: CGFloat? = nil) {
    self.inset = inset
    self.gutter = gutter
    self.columns = columns
    self.fixedCardWidth = fixedCardWidth
  }

  /// Poster shelves / gallery grids.
  ///
  /// `safeArea` is the container's own leading/trailing safe-area inset, when the
  /// caller measured one. Screens differ: a grid sits inside SwiftUI's safe area
  /// already (0 here), while the detail page ignores it horizontally and must supply
  /// the overscan margin itself. Taking the larger of the two is right in both cases —
  /// never doubled, never inside overscan.
  public static func posters(width: CGFloat,
                             typeSize: DynamicTypeSize,
                             safeArea: CGFloat = 0) -> Self {
#if os(tvOS)
    let base = tvPosters(width: width, safeArea: safeArea)
#else
    let base: Self = switch width {
    // Every phone in portrait, up to the 440pt Pro Max, stays on this step. The
    // break used to sit at 420, which put the largest phones one step up: four
    // columns behind a 40pt margin came to a 72pt poster, half the size the same
    // phone showed 40pt earlier.
    case ..<520:  page(inset: 20, columns: 3)
    case ..<700:  page(inset: 40, columns: 4)
    case ..<1000: page(inset: 40, columns: 5)
    case ..<1200: page(inset: 40, columns: 6)
    case ..<1400: page(inset: 40, columns: 7)
    case ..<1600: page(inset: 40, columns: 8)
    // The ladder does not stop at the last named step — it keeps adding a column every
    // `columnStep`, which is what holds a poster near 170pt on a wide display. Falling
    // back to a *smaller* count here is what made the cards inflate the moment a Mac
    // window passed 1600pt: eight columns at 1599pt, six much larger ones at 1601pt.
    default:      page(inset: 40, columns: 8 + Int((width - 1600) / columnStep))
    }
#endif
    guard typeSize.isAccessibilitySize else { return base }
    return .init(inset: base.inset,
                 gutter: base.gutter,
                 columns: max(2, base.columns - 2),
                 fixedCardWidth: base.fixedCardWidth)
  }

#if os(tvOS)
  /// CURRENT.md HIG poster rail (Watch Now / Series / Movies): **6-col @ 260**.
  /// Any other unfocused poster width is a grid-contract break.
  public static let tvCardWidth: CGFloat = 260
  public static let tvPosterColumns: Int = 6

  /// Continue Watching / landscape stills. M3 owns the 4@410 recipe; M1 does not
  /// resize that row. 352 remains until that milestone — not a poster-rail width.
  public static let tvLandscapeCardWidth: CGFloat = 352

  /// CURRENT.md: 80 pt leading/trailing for primary content. Peek / focus scale
  /// bleed outside this, they do not shrink it.
  public static let tvContentMargin: CGFloat = 80

  /// Where the catalog collection sits so titles + first poster share the 80 pt
  /// screen column, and the 7th card peeks into the trailing 80 pt.
  /// `leadingConstant` is never negative — that was the flush-to-edge regression.
  public struct TVPageChrome: Equatable, Sendable {
    public var leadingConstant: CGFloat
    public var trailingOverflow: CGFloat
  }

  public static func tvPageChrome(viewFrameInWindow: CGRect, windowWidth: CGFloat) -> TVPageChrome {
    TVPageChrome(
      leadingConstant: max(0, tvContentMargin - viewFrameInWindow.minX),
      trailingOverflow: max(0, windowWidth - viewFrameInWindow.maxX)
    )
  }

  /// CURRENT.md: 60 pt top/bottom on the page.
  public static let tvPageVerticalInset: CGFloat = 60

  public static let tvTitledRowSpacing: CGFloat = 60

  /// CURRENT.md: horizontal spacing **always 40 pt**.
  public static let tvHorizontalSpacing: CGFloat = 40

  /// A focused tvOS tile grows about a tenth of its size. Used only to reserve
  /// focus-lift room, not to pick the gutter (that is `tvHorizontalSpacing`).
  public static let tvFocusGrowth: CGFloat = 0.15
  public static let tvMinimumGap: CGFloat = 40

  public static func tvGutter(cardWidth _: CGFloat) -> CGFloat {
    tvHorizontalSpacing
  }

  /// Unfocused poster width that **fills** the content box:
  /// `(collectionWidth − 2×leadingInset − (columns−1)×gutter) / columns`.
  /// At the HIG canvas (1920 / 80 / 40 / 6) this **is** 260 — the 6@260 table
  /// realized from the collection’s current width, not a SwiftUI-pinned point
  /// size. Trailing peek is leftover past that box (trailing section inset 0).
  public static func tvFilledPosterWidth(
    collectionWidth: CGFloat,
    leadingInset: CGFloat,
    columns: Int = tvPosterColumns,
    gutter: CGFloat = tvHorizontalSpacing
  ) -> CGFloat {
    let count = CGFloat(max(columns, 1))
    let usable = max(collectionWidth - leadingInset * 2, 1)
    return max(1, (usable - gutter * (count - 1)) / count)
  }

  /// 6×260 + 5×40 = 1760 in the content box after the 80 pt leading column.
  /// Pin the poster width; drop columns on a narrower container rather than
  /// inventing a size. Peek is a partial next card past that box — not a reason
  /// to delete the leading margin.
  private static func tvPosters(width: CGFloat, safeArea: CGFloat) -> Self {
    let inset = max(tvContentMargin, safeArea)
    let gutter = tvHorizontalSpacing
    let usable = max(width - inset * 2, 1)
    let fitting = Int((usable + gutter) / (tvCardWidth + gutter))
    let columns = max(1, min(tvPosterColumns, fitting))
    return .init(inset: inset,
                 gutter: gutter,
                 columns: columns,
                 fixedCardWidth: tvCardWidth)
  }
#endif

  /// How much width buys one more column past the last named breakpoint. The named
  /// steps sit ~200pt apart for the same reason: that is one poster plus its gutter.
  private static let columnStep: CGFloat = 260

  /// One page of a grid or shelf, from the single number that decides its rhythm.
  ///
  /// The gutter is half the inset, always. The inset is the margin the view deliberately
  /// holds at its left and right edges; the gap between two cards reads as half of that
  /// because neighbours share it, so a card sits the same visual distance from its
  /// neighbour as the row does from the edge of the screen. Hand-picked gutters are what
  /// made the gap between two posters on a phone as wide as the page margin itself, and
  /// then a different width again on every breakpoint.
  private static func page(inset: CGFloat, columns: Int) -> Self {
    .init(inset: inset, gutter: inset / 2 - macGutterTrim, columns: columns)
  }

  /// On the Mac the pointer-sized cards sit close under their section header, so a
  /// half-inset gap between two cards read wider than the header→row gap and the row
  /// looked loose (Sasha, 2026-12-01). Trimmed here, once, so every rail and grid on the
  /// Mac keeps one gap instead of per-screen spacing.
#if os(macOS)
  private static let macGutterTrim: CGFloat = 4
#else
  private static let macGutterTrim: CGFloat = 0
#endif

  /// Landscape shelves (Continue Watching, episode rail): one fewer column so
  /// the wider card still fits the same inset/gutter grid.
  public static func landscape(width: CGFloat,
                               typeSize: DynamicTypeSize,
                               safeArea: CGFloat = 0) -> Self {
    let p = posters(width: width, typeSize: typeSize, safeArea: safeArea)
#if os(tvOS)
    let gutter = tvGutter(cardWidth: tvLandscapeCardWidth)
    // "One fewer column" only tracks the wider card while columns are plentiful. Once a
    // sidebar takes the count down to four, subtracting one overshoots — the tile grows
    // past its full-screen size. Size to the target width here too.
    guard !typeSize.isAccessibilitySize else {
      return .init(inset: p.inset,
                   gutter: gutter,
                   columns: max(2, p.columns - 1),
                   fixedCardWidth: tvLandscapeCardWidth)
    }
    let usable = max(width - p.inset * 2, 1)
    let columns = Int((usable + gutter) / (tvLandscapeCardWidth + gutter))
    return .init(inset: p.inset,
                 gutter: gutter,
                 columns: max(2, columns),
                 fixedCardWidth: tvLandscapeCardWidth)
#else
    return .init(inset: p.inset, gutter: p.gutter, columns: max(2, p.columns - 1))
#endif
  }

  /// Contained 16:9 Home banner cards. Phone fills the width (1 column); wide
  /// canvases keep ~2 columns so each card stays a padded hero with neighbors
  /// peeking — not a full-bleed mural.
  public static func banner(width: CGFloat, typeSize: DynamicTypeSize) -> Self {
    let p = posters(width: width, typeSize: typeSize)
    let columns: Int = width < 900 ? 1 : 2
    // Phone: the still runs to the screen edge. Wider canvases keep the page inset
    // and a neighbour peeking.
    let inset: CGFloat = width < 700 ? 0 : p.inset
    return .init(inset: inset, gutter: p.gutter, columns: columns)
  }

  /// Leading/trailing margin for a **grid**: the page inset plus half of whatever a
  /// pinned card width leaves over at the end of a row, so the rows sit centred rather
  /// than packed left with a hole on the right.
  ///
  /// A section header above that grid must use this same number, not `inset` — that is
  /// the whole reason it is one function instead of a calculation inside the layout.
  /// Shelves keep `inset`: a rail scrolls, so its leftover is not a hole, and centring
  /// it would push the first card away from the header above it.
  public func gridInset(in containerWidth: CGFloat) -> CGFloat {
    guard fixedCardWidth != nil else { return inset }
    let used = cardWidth(in: containerWidth) * CGFloat(columns)
      + gutter * CGFloat(max(columns - 1, 0))
    let remainder = max(0, containerWidth - inset * 2 - used)
    return inset + remainder / 2
  }

  /// Card width implied by this metrics for a given container width.
  public func cardWidth(in containerWidth: CGFloat) -> CGFloat {
    // A pinned width does not divide the leftover among the columns — that is what
    // made the same poster a different size on every screen.
    if let fixedCardWidth { return fixedCardWidth }
    let usable = containerWidth - inset * 2 - gutter * CGFloat(max(columns - 1, 0))
    return max(1, usable / CGFloat(columns))
  }
}
