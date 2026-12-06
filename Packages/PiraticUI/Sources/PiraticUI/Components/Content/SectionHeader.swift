//
//  SectionHeader.swift
//  PiraticUI
//
//  Shared section title for rows, detail, person and grids.
//

import SwiftUI

/// Semantic section header with optional count, classic chevron and focusable link.
public struct SectionHeader: View {
  private let title: Text
  private let count: String?
  private let showsChevron: Bool
  private let chevronSymbol: String
  private let leadingInset: CGFloat?

  @Environment(\.cardFocused) private var focused
  /// Half the cap-height difference between `rowHeader` and `rowChevron`
  /// (iOS title3 20 pt vs subheadline 15 pt; Mac title2 22 vs title3 20; tvOS both
  /// headline-sized).
#if os(macOS)
  @ScaledMetric(relativeTo: .title2) private var chevronLift: CGFloat = 0.7
#elseif os(tvOS)
  @ScaledMetric(relativeTo: .headline) private var chevronLift: CGFloat = 0
#else
  @ScaledMetric(relativeTo: .title3) private var chevronLift: CGFloat = 1.8
#endif

  public init(
    _ titleKey: LocalizedStringKey,
    count: String? = nil,
    showsChevron: Bool = false,
    chevronSymbol: String = "chevron.forward",
    leadingInset: CGFloat? = nil
  ) {
    self.title = Text(titleKey)
    self.count = count
    self.showsChevron = showsChevron
    self.chevronSymbol = chevronSymbol
    self.leadingInset = leadingInset
  }

  public init(
    title: String,
    count: String? = nil,
    showsChevron: Bool = false,
    chevronSymbol: String = "chevron.forward",
    leadingInset: CGFloat? = nil
  ) {
    self.title = Text(title)
    self.count = count
    self.showsChevron = showsChevron
    self.chevronSymbol = chevronSymbol
    self.leadingInset = leadingInset
  }

  public var body: some View {
    content
    // Hugs its own words. This used to be `maxWidth: .infinity` with the tap shape
    // over all of it, so the "see all" link — and anything hovering it — covered the
    // full width of the grid: a click level with the title but four columns to the
    // right navigated. The leading inset stays *outside* the shape for the same
    // reason. Callers that want the header to fill a row say so themselves.
    .contentShape(Rectangle())
    .padding(.leading, leadingInset ?? 0)
  }

  /// The chevron is a glyph *inside* the title's text, after its last word — not a
  /// view beside the text block. Beside it, a title that wraps («Самые просматриваемые
  /// документалки с 2020») got the chevron centred between its two lines at the far
  /// edge; Music and TV put it after the last word, on the last line (Sasha,
  /// 2026-12-05). A no-break space keeps it from wrapping onto a line of its own.
  @ViewBuilder
  private var content: some View {
    if let count, !count.isEmpty {
      // The count capsule can't live inside a `Text`, so a counted header stays a row:
      // title, capsule, chevron. These are short titles («Продолжить просмотр 8 ›»).
      HStack(alignment: .center, spacing: 4) {
        styledTitle
        countCapsule(count)
        if showsChevron { chevronText }
      }
    } else if showsChevron {
      Text("\(styledTitle)\u{00A0}\(chevronText)")
        .font(TypeScale.rowHeader)
    } else {
      styledTitle
    }
  }

  // `.secondary` the *hierarchical shape style*, not `Color.secondary`. They resolve to
  // the same colour over an opaque background, but only the shape style gets the
  // system's vibrancy treatment when the header sits over a `Material` — which is what
  // makes it read as part of the material rather than painted on top of it.
  private var styledTitle: Text {
    title
      .font(TypeScale.rowHeader)
      .foregroundStyle(.primary)
  }

  /// The smaller, bolder chevron face, lifted so its middle sits where it sat when it
  /// was a separate view centred on the title's line — on the title's cap middle, not
  /// on its own smaller one. The lift scales with Dynamic Type.
  private var chevronText: Text {
    Text(Image(systemName: chevronSymbol))
      .font(TypeScale.rowChevron)
      .foregroundStyle(.secondary.opacity(0.7 * chevronOpacity))
      .baselineOffset(chevronLift)
  }

  private func countCapsule(_ count: String) -> some View {
    Text(count)
      .font(TypeScale.rowCount)
      .foregroundStyle(.secondary)
      .padding(.horizontal, 7)
      .padding(.vertical, 1)
      .background {
        Capsule().fill(.fill.secondary)
      }
  }

  private var chevronOpacity: Double {
#if os(tvOS)
    focused ? 1 : 0
#else
    1
#endif
  }
}

#Preview("Section header") {
  VStack(alignment: .leading, spacing: 16) {
    SectionHeader("Continue Watching", count: "8", showsChevron: true)
      .environment(\.cardFocused, true)
    SectionHeader(title: "Credits", count: "24")
    SectionHeader(title: "New & Returning Series", showsChevron: true)
    SectionHeader(title: "Самые просматриваемые документалки с 2020", showsChevron: true)
      .frame(width: 300, alignment: .leading)

  }
  .padding()
  .background(Color.Piratic.background)
  // .preferredColorScheme(.dark)
}
