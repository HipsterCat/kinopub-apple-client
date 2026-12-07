//
//  MediaCardsListView.swift
//

import Foundation
import PiraticMedia
import SwiftUI

/// Vertical poster-column grid of `MediaCard`s — History, Watchlist, and any other
/// card-backed catalog that is not a full `MediaItem` list.
public struct MediaCardsListView: View {

  public var cards: [MediaCard]
  public var onLoadMoreContent: (MediaCard) -> Void
  public var navigationLinkProvider: (MediaCard) -> any Hashable
  /// When set, play-primary landscape cards open the player from the still.
  public var onPlay: ((MediaCard) -> Void)?
  public var contextMenuProvider: ((MediaCard) -> [MediaCardContextEntry])?
  /// Loading / failed / complete for the page after the last one shown.
  private let pagination: PaginationState
  /// Optional headed groups. Empty means one flat grid — the shape every caller had
  /// before, and still the default.
  private let sections: [MediaCardSection]
  private let onRetryPagination: (() -> Void)?
  /// Content above the grid, in the same scroll (Search's people rail). Given the grid's
  /// leading page margin, so what it draws starts where the first card does.
  private let header: ((_ inset: CGFloat) -> AnyView)?
  /// The heading of the section whose title has scrolled up past the top, or nil while
  /// the first heading is still on screen. History puts it in the window title.
  private let onTopSectionChange: ((String?) -> Void)?
  /// Section ids whose heading is above the top edge. Plain state, written only when a
  /// heading crosses that edge.
  @State private var sectionsAboveTop: Set<String> = []

  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.usesTVUIKitPosters) private var usesTVUIKitPosters
  @Environment(\.mediaNavigation) private var mediaNavigation
  @State private var containerWidth: CGFloat = 1920

#if os(tvOS)
  @FocusState private var focusedItemID: Int?
#endif

#if os(tvOS)
  static var cardCaption: MediaCardCaption { .onFocus }
#else
  static var cardCaption: MediaCardCaption { .always }
#endif

  /// Poster cards: the same columns as `ContentItemsListView` / Movies. A grid of
  /// landscape stills (Continue Watching, History) takes the landscape shelf's columns
  /// instead, so a card here is the size of the same card on the Home rail: two
  /// across on an iPhone, not three postage stamps (Sasha, 2026-11-28).
  private var metrics: ShelfMetrics {
    isLandscapeGrid
      ? .landscape(width: containerWidth, typeSize: dynamicTypeSize)
      : .posters(width: containerWidth, typeSize: dynamicTypeSize)
  }

  /// First card decides, as on `MediaPosterShelf`: a list is all stills or all posters,
  /// and `metrics` is read per cell, so no walk over the whole list here.
  /// iOS / iPadOS and the Mac: History's stills were postage stamps in the poster
  /// columns there too (Sasha, 2026-12-02). tvOS keeps its own grid.
  private var isLandscapeGrid: Bool {
#if os(tvOS)
    false
#else
    (cards.first ?? sections.first?.cards.first)?.isLandscape == true
#endif
  }

  /// A still grid on iOS breathes more than a poster grid: the columns read tighter
  /// than the Home rail, and the rows ran into each other (Sasha, 2026-11-28).
  /// 1.5 gutters between columns; between rows 3 gutters was too much, 30% less
  /// (2.1). Poster grids keep one gutter both ways, and so does the Mac, whose
  /// gutter is already trimmed to sit tight (`ShelfMetrics.macGutterTrim`).
  private var widensStillSpacing: Bool {
#if os(iOS) || os(visionOS)
    isLandscapeGrid
#else
    false
#endif
  }

  /// The Mac's still grids (History, Unwatched, Continue Watching) sit on the TV page's
  /// side margins — the window's own scene padding — rather than the 40 pt shelf inset
  /// (Sasha, 2026-12-02: «такие же отступы слева справа как у ТВ»).
  private var usesScenePadding: Bool {
#if os(macOS)
    isLandscapeGrid
#else
    false
#endif
  }

  /// Leading/trailing page margin for a grid or its section header.
  @ViewBuilder
  private func pageInset(_ content: some View) -> some View {
    if usesScenePadding {
      content.scenePadding(.horizontal)
    } else {
      content.safeAreaPadding(.horizontal, metrics.inset)
    }
  }

  private var columnSpacing: CGFloat {
    widensStillSpacing ? metrics.gutter * 1.5 : metrics.gutter
  }

  private var rowSpacing: CGFloat {
    widensStillSpacing ? metrics.gutter * 2.1 : metrics.gutter
  }

  private var gridColumns: [GridItem] {
    Array(
      repeating: GridItem(.flexible(), spacing: columnSpacing, alignment: .top),
      count: metrics.columns
    )
  }

  public init(cards: [MediaCard],
              onLoadMoreContent: @escaping (MediaCard) -> Void,
              navigationLinkProvider: @escaping (MediaCard) -> any Hashable,
              onPlay: ((MediaCard) -> Void)? = nil,
              contextMenuProvider: ((MediaCard) -> [MediaCardContextEntry])? = nil,
              sections: [MediaCardSection] = [],
              pagination: PaginationState = .idle,
              onRetryPagination: (() -> Void)? = nil,
              header: ((_ inset: CGFloat) -> AnyView)? = nil,
              onTopSectionChange: ((String?) -> Void)? = nil) {
    self.cards = cards
    self.onLoadMoreContent = onLoadMoreContent
    self.navigationLinkProvider = navigationLinkProvider
    self.onPlay = onPlay
    self.contextMenuProvider = contextMenuProvider
    self.sections = sections
    self.pagination = pagination
    self.onRetryPagination = onRetryPagination
    self.header = header
    self.onTopSectionChange = onTopSectionChange
  }

  public var body: some View {
#if os(tvOS)
    if usesTVUIKitPosters {
      tvUIKitGrid
    } else {
      swiftUIGrid
    }
#else
    swiftUIGrid
#endif
  }

#if os(tvOS)
  private var tvUIKitGrid: some View {
    VStack(spacing: 0) {
      TVUIKitMediaCollection(
        cards: cards,
        axis: .vertical,
        containerWidth: containerWidth,
        typeSize: dynamicTypeSize,
        onSelect: { card in
          if card.opensPlayerOnSelect, let onPlay {
            onPlay(card)
          } else {
            mediaNavigation?(navigationLinkProvider(card))
          }
        },
        onNearEnd: { card in
          onLoadMoreContent(card)
        },
        contextMenuProvider: contextMenuProvider
      )
      .frame(maxWidth: .infinity, maxHeight: .infinity)

      PaginationFooter(state: pagination, onRetry: onRetryPagination)
    }
    .onGeometryChange(for: CGFloat.self) { proxy in
      proxy.size.width
    } action: { width in
      if width > 0 { containerWidth = width }
    }
  }
#endif

  private func grid(of cards: [MediaCard]) -> some View {
    LazyVGrid(columns: gridColumns, spacing: rowSpacing) {
      ForEach(cards) { card in
        cardCell(card)
          .onAppear { onLoadMoreContent(card) }
          // Same source id as Home shelves (`media-{id}`) so a stack with
          // `RouteStack(…, zoom: true)` can morph into the title page on iPhone/iPad.
          .mediaZoomSource(id: "media-\(card.id)")
#if os(tvOS)
          .focused($focusedItemID, equals: card.id)
#endif
          .modifier(MediaCardContextMenuModifier(
            isEnabled: contextMenuProvider != nil,
            entriesProvider: { contextMenuProvider?(card) ?? [] },
            previewCard: card,
            previewSurface: .shelf
          ))
      }
    }
  }

  @ViewBuilder
  private func cardCell(_ card: MediaCard) -> some View {
    if card.primaryAction == .play, card.isLandscape, let onPlay {
      MediaCardPlaySplitLink(
        card: card,
        caption: Self.cardCaption,
        detail: navigationLinkProvider(card),
        onPlay: { onPlay(card) }
      )
    } else if card.opensPlayerOnSelect, let onPlay {
      Button {
        onPlay(card)
      } label: {
        MediaCardView(card: card, caption: Self.cardCaption)
      }
#if os(tvOS)
      .buttonStyle(.borderless)
#else
      .buttonStyle(MediaCardButtonStyle())
#endif
    } else {
      NavigationLink(value: navigationLinkProvider(card)) {
        MediaCardView(card: card, caption: Self.cardCaption)
      }
#if os(tvOS)
      .buttonStyle(.borderless)
#else
      .buttonStyle(MediaCardButtonStyle())
#endif
    }
  }

  /// A section heading, in the flow of the page.
  ///
  /// Not pinned: what History wanted at the top was the window's own title turning into
  /// the heading that has scrolled away under it — «Недавно смотрели» → «Вчера» — as
  /// Music titles its window «Last 3 Months» (Sasha, 2026-12-07). A heading parked over
  /// the grid cut the cards under it. Each heading reports when it has gone up past the
  /// top edge; only that crossing changes anything, so scrolling stays free of updates.
  private func sectionHeader(_ section: MediaCardSection) -> some View {
    Group {
      if usesScenePadding {
        SectionHeader(title: section.title).scenePadding(.horizontal)
      } else {
        SectionHeader(title: section.title, leadingInset: metrics.inset)
      }
    }
    .onGeometryChange(for: Bool.self) { proxy in
      proxy.frame(in: .scrollView(axis: .vertical)).maxY <= 0
    } action: { isAbove in
      guard onTopSectionChange != nil else { return }
      if isAbove {
        sectionsAboveTop.insert(section.id)
      } else {
        sectionsAboveTop.remove(section.id)
      }
      onTopSectionChange?(sections.last { sectionsAboveTop.contains($0.id) }?.title)
    }
  }

  private var swiftUIGrid: some View {
    ScrollView {
      if let header {
        header(metrics.inset)
      }
      if sections.isEmpty {
        pageInset(grid(of: cards))
          .padding(.vertical, Metrics.focusPadding)
      } else {
        // One `LazyVGrid` per section rather than pinned headers over a single grid:
        // a section header inside a grid spans one column, not the row.
        LazyVStack(alignment: .leading, spacing: metrics.gutter) {
          ForEach(sections) { section in
            sectionHeader(section)
            pageInset(grid(of: section.cards))
              .environment(\.mediaCardWatchedStyle, section.watchedStyle)
          }
        }
        .padding(.vertical, Metrics.focusPadding)
      }

      PaginationFooter(state: pagination, onRetry: onRetryPagination)
    }
#if !os(tvOS)
    .remembersScroll()
#endif

    .onGeometryChange(for: CGFloat.self) { proxy in
      proxy.size.width
    } action: { width in
      if width > 0 { containerWidth = width }
    }
#if os(tvOS)
    .defaultFocus($focusedItemID, cards.first?.id)
#endif
  }

}

/// One headed group in a card grid — history broken up by day or month.
///
/// The heading is a plain string, already formatted: the package has no business
/// knowing this app's date rules, the same reason `MediaCard+Episode` takes its
/// `dateLabel` pre-formatted.
public struct MediaCardSection: Identifiable {
  public let id: String
  public let title: String
  public let cards: [MediaCard]
  /// What a card's watched line still says under this heading (`mediaCardWatchedStyle`).
  public let watchedStyle: HistoryEventText.Style

  public init(id: String, title: String, cards: [MediaCard],
              watchedStyle: HistoryEventText.Style = .dayAndTime) {
    self.id = id
    self.title = title
    self.cards = cards
    self.watchedStyle = watchedStyle
  }
}
