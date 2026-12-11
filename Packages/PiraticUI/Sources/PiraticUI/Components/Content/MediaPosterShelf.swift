//
//  MediaPosterShelf.swift
//  PiraticUI
//
//  One horizontal poster section for Home rows, detail Similar / person shelves,
//  Library shelves — same metrics, same card, optional navigable title.
//

import SwiftUI
import KinoPubBackend
import PiraticMetadata
import PiraticLogging

/// Horizontal poster (or landscape) shelf. Home Hot Movies and detail "More from
/// director" are the same component; only title / destination / data differ.
public struct MediaPosterShelf<FocusKey: Hashable>: View {

  private let title: String
  private let count: String?
  /// As the caller built them. `cards` is what the rail draws: the same titles as wide
  /// covers when Appearance › rails are «Горизонтальные».
  private let sourceCards: [MediaCard]
  private let destination: (any Hashable)?
  /// The header leads somewhere a `NavigationLink` cannot reach — another tab, most of
  /// all. Same chevron, same hover treatment; a `Button` instead of a link. Ignored
  /// when `destination` is set, so a row never claims two ways out.
  private let onOpen: (() -> Void)?
  private let navigationLinkProvider: (MediaCard) -> any Hashable
  private let onPlay: ((MediaCard) -> Void)?
  private let contextMenuProvider: ((MediaCard) -> [MediaCardContextEntry])?
  private let caption: MediaCardCaption
  private let focusedCard: FocusState<FocusKey?>.Binding?
  private let focusKey: ((MediaCard) -> FocusKey)?
  private let onCardFocused: (() -> Void)?
  /// The rail reached its last loaded card. The shelf does not know what "more" means
  /// — it reports the edge and the owner decides whether there is a next page.
  private let onNearEnd: ((MediaCard) -> Void)?
  /// Whether the next page is loading, failed, or there is no next page.
  private let pagination: PaginationState
  private let onRetryPagination: (() -> Void)?
  /// At the header's trailing end, on the page margin: counts that are not the row's size
  /// (a collection's subscribers and views, Sasha 2026-12-03). The `count` capsule stays a
  /// bare number.
  private let headerTrailing: AnyView?
  /// DEBUG `-PIRATICFocusFirstPoster`: Continue Watching must not take focus.
  private let allowsFocus: Bool
  /// DEBUG: this shelf is Hot Movies — first 2:3 cell is the landing.
  private let prefersInitialFocus: Bool
  /// The shelf's header before its cards: skeleton tiles fill the rail (`MediaRow.isPlaceholder`).
  private let isPlaceholder: Bool

  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.usesTVUIKitPosters) private var usesTVUIKitPosters
#if os(tvOS)
  /// The worker route the focused still comes from — the Mac card's hover picture.
  @Environment(\.titleImageRoute) private var titleImageRoute
#endif
  @Environment(\.mediaNavigation) private var mediaNavigation
  @State private var containerWidth: CGFloat = 1920
  /// A bleeding page's margins (`PageMargins`): the columns fit the width nothing covers
  /// and the first card sits clear of the iPad's sidebar or the iPhone's notch.
  @Environment(\.pageMargins) private var pageMargins
  /// The width the columns are laid out in.
  private var layoutWidth: CGFloat { pageMargins?.contentWidth ?? containerWidth }
  /// The container's own horizontal safe-area inset. Zero on a screen that already
  /// sits inside the safe area; the overscan margin on one that ignores it (the detail
  /// page does, horizontally). `ShelfMetrics` takes the larger of the two.
  @State private var containerSafeArea: CGFloat = 0
#if os(tvOS)
  /// 80 pt from the **screen**, not 80 on top of an already-inset host.
  @State private var contentLeadingInset: CGFloat = ShelfMetrics.tvContentMargin
#endif

  public init(
    title: String,
    count: String? = nil,
    cards: [MediaCard],
    destination: (any Hashable)? = nil,
    onOpen: (() -> Void)? = nil,
    navigationLinkProvider: @escaping (MediaCard) -> any Hashable,
    onPlay: ((MediaCard) -> Void)? = nil,
    contextMenuProvider: ((MediaCard) -> [MediaCardContextEntry])? = nil,
    caption: MediaCardCaption? = nil,
    focusedCard: FocusState<FocusKey?>.Binding? = nil,
    focusKey: ((MediaCard) -> FocusKey)? = nil,
    onCardFocused: (() -> Void)? = nil,
    onNearEnd: ((MediaCard) -> Void)? = nil,
    pagination: PaginationState = .idle,
    onRetryPagination: (() -> Void)? = nil,
    headerTrailing: AnyView? = nil,
    allowsFocus: Bool = true,
    prefersInitialFocus: Bool = false,
    isPlaceholder: Bool = false
  ) {
    self.isPlaceholder = isPlaceholder
    self.headerTrailing = headerTrailing
    self.title = title
    self.count = count
    self.sourceCards = cards
    self.destination = destination
    self.onOpen = onOpen
    self.navigationLinkProvider = navigationLinkProvider
    self.onPlay = onPlay
    self.contextMenuProvider = contextMenuProvider
#if os(tvOS)
    self.caption = caption ?? .always
#else
    self.caption = caption ?? .always
#endif
    self.focusedCard = focusedCard
    self.focusKey = focusKey
    self.onCardFocused = onCardFocused
    self.onNearEnd = onNearEnd
    self.pagination = pagination
    self.onRetryPagination = onRetryPagination
    self.allowsFocus = allowsFocus
    self.prefersInitialFocus = prefersInitialFocus
  }

  /// The rail's view (Appearance): posters, or every poster card as its title's wide
  /// cover. A rail of stills (Continue Watching) or collections draws as it came.
  private var cards: [MediaCard] {
    drawsWideTitles ? sourceCards.map { $0.asWideTitleCard() } : sourceCards
  }

  private var drawsWideTitles: Bool {
    if isPlaceholder, sourceCards.isEmpty {
      return MediaCardRailStyle(rawValue: MediaCardDisplaySettings.shared.snapshot.railStyleRaw) == .wide
    }
    guard let first = sourceCards.first, !first.isLandscape, !first.opensCollection else { return false }
    return MediaCardRailStyle(rawValue: MediaCardDisplaySettings.shared.snapshot.railStyleRaw) == .wide
  }

  private var isLandscape: Bool {
    sourceCards.first?.isLandscape == true || drawsWideTitles
  }

  /// Both TVUIKit rails call their `onNearEnd` from `willDisplay` — that is **every**
  /// cell, not the last one. Passing it straight through would page the whole catalogue
  /// the moment a shelf first drew. Filtering here rather than in each caller is what
  /// makes `onNearEnd` mean the same thing on tvOS as it does on the SwiftUI rail.
  private func reportIfLast(_ id: Int) {
    guard CatalogLoadMore.isThresholdID(id, lastID: sourceCards.last?.id),
          let card = sourceCards.last else { return }
    onNearEnd?(card)
  }

  private var metrics: ShelfMetrics {
    isLandscape
      ? .landscape(width: layoutWidth, typeSize: typeSize, safeArea: containerSafeArea)
      : .posters(width: layoutWidth, typeSize: typeSize, safeArea: containerSafeArea)
  }

  /// The artwork box only: captions sit under the card, and the tile has no caption.
  private var tailTileHeight: CGFloat {
    let width = metrics.cardWidth(in: layoutWidth)
    return isLandscape ? width / CardAspect.landscape.ratio : width / CardAspect.poster.ratio
  }

  /// Enough skeleton tiles to run past the rail's trailing edge, as cards would.
  private var placeholderCount: Int {
    let step = metrics.cardWidth(in: layoutWidth) + metrics.gutter
    guard step > 0 else { return 0 }
    return min(Int((layoutWidth / step).rounded(.up)) + 1, 12)
  }

  private var railFocusPadding: CGFloat {
    isLandscape ? Metrics.landscapeFocusPadding : Metrics.focusPadding
  }

  private var leadingInset: CGFloat {
#if os(tvOS)
    contentLeadingInset
#else
    pageMargins?.leading ?? metrics.inset
#endif
  }

  /// Header → cards. tvOS: an inner VStack owns this number so a parent
  /// `VStack(spacing: 80)` cannot sit between the title and the posters.
  private var headerToRailSpacing: CGFloat {
#if os(tvOS)
    Metrics.sectionHeaderToContentSpacing
#else
    Metrics.sectionHeaderSpacing
#endif
  }

  public var body: some View {
    // CURRENT.md: `Section(title) { rail }`. Header is `SectionHeader`
    // (`.headline.weight(.semibold)` + `.secondary`). Title + rail are one
    // VStack inside the Section so header→poster spacing is 4 pt, not the
    // page's 80 pt row spacing.
    Section {
      VStack(alignment: .leading, spacing: headerToRailSpacing) {
        sectionTitle
        rail
      }
    }
#if os(tvOS)
    .modifier(MediaPosterShelfFocusSection(enabled: allowsFocus))
#endif
    .onGeometryChange(for: ShelfGeometry.self) { proxy in
      ShelfGeometry(
        width: proxy.size.width,
        safeArea: max(proxy.safeAreaInsets.leading, proxy.safeAreaInsets.trailing)
      )
    } action: { geometry in
      if geometry.width > 0 { containerWidth = geometry.width }
      containerSafeArea = max(0, geometry.safeArea)
    }
#if os(tvOS)
    // Only the horizontal position: observing the whole global frame fired this action on
    // every frame of the page's vertical scroll, for every shelf on it.
    .onGeometryChange(for: CGFloat?.self) { proxy in
      let frame = proxy.frame(in: .global)
      // Ignore the zero/off-screen first frame (Movies/Series tab create).
      // That frame reported minX=0 → leading 80 while Home had already
      // settled at minX≈80 → leading 0: same rail, two insets, two sizes.
      return frame.width > 100 ? frame.minX : nil
    } action: { minX in
      guard let minX else { return }
      contentLeadingInset = max(0, ShelfMetrics.tvContentMargin - minX)
    }
#endif
  }

  /// tvOS: native `Section` header, leading on the same inset as the first card.
  /// iOS/macOS keep the navigable `header`.
  @ViewBuilder
  private var sectionTitle: some View {
#if os(tvOS)
    // tvOS `Section` measures the header's *ideal* size and centers a compact hug
    // (light shots landed ~795 pt). `frame(maxWidth: .infinity)` still hugs when
    // the proposal is unspecified — that is not a licence for a 1920-wide
    // screen-space canvas. Pin the header to the shelf's measured width (the
    // same `containerWidth` the rail uses) so centering is a no-op, then pad
    // with `leadingInset` (80-from-screen, shared with the first poster).
    HStack(alignment: .firstTextBaseline) {
      SectionHeader(
        title: title,
        count: count,
        showsChevron: false,
        leadingInset: leadingInset
      )
      if let headerTrailing {
        Spacer(minLength: 16)
        headerTrailing
          .padding(.trailing, leadingInset)
      }
    }
    .frame(width: max(containerWidth, 1), alignment: .leading)
    .accessibilityLabel(count.map { "\(title), \($0)" } ?? title)
#else
    // On the first card's inset, outside the link so the margin is not part of it.
    HStack(alignment: .center) {
      header
      if let headerTrailing {
        Spacer(minLength: 16)
        headerTrailing
      }
    }
    .padding(.leading, leadingInset)
    .padding(.trailing, headerTrailing == nil ? 0 : (pageMargins?.trailing ?? metrics.inset))
#endif
  }

  @ViewBuilder
  private var rail: some View {
#if os(tvOS)
    if usesTVUIKitPosters {
      tvUIKitRail
    } else {
      swiftUIRail
    }
#else
    swiftUIRail
#endif
  }

#if !os(tvOS)
  @ViewBuilder
  private var header: some View {
    if let destination {
      NavigationLink(value: destination) {
        SectionHeader(title: title, count: count, showsChevron: true)
      }
      .buttonStyle(RowHeaderButtonStyle())
    } else if let onOpen {
      Button(action: onOpen) {
        SectionHeader(title: title, count: count, showsChevron: true)
      }
      .buttonStyle(RowHeaderButtonStyle())
    } else {
      SectionHeader(title: title, count: count, showsChevron: false)
    }
  }
#endif

#if os(tvOS)
  /// Wide rails ride the system's media-item cell; posters stay on `TVPosterView`
  /// (`TVMediaItemContentConfiguration` ships a 16:9 `wideCell()` only).
  @ViewBuilder
  private var tvUIKitRail: some View {
    if isLandscape {
      TVUIKitMediaItemRail(
        // Focus = hover (Sasha, 2026-12-01): the focused still shows the episode.
        items: cards.map { TVUIKitMediaItem(card: $0).focusingStill(of: $0, images: titleImageRoute) },
        contentInset: leadingInset,
        onSelect: { id in
          if let card = cards.first(where: { $0.id == id }) { open(card) }
        },
        onNearEnd: onNearEnd.map { _ in
          { id in reportIfLast(id) }
        },
        contextMenuProvider: contextMenuProvider.map { provider in
          { id in cards.first(where: { $0.id == id }).map(provider) ?? [] }
        },
        allowsFocus: allowsFocus
      )
      .modifier(MediaPosterShelfFocusSection(enabled: allowsFocus))
    } else {
      tvUIKitPosterRail
    }
  }

  private var tvUIKitPosterRail: some View {
    TVUIKitMediaCollection(
      cards: cards,
      axis: .horizontal,
      containerWidth: containerWidth,
      safeArea: containerSafeArea,
      leadingInset: leadingInset,
      typeSize: typeSize,
      onSelect: { card in open(card) },
      onNearEnd: onNearEnd.map { _ in { card in reportIfLast(card.id) } },
      contextMenuProvider: contextMenuProvider,
      prefersInitialFocus: prefersInitialFocus
    )
    .frame(height: TVUIKitPosterMetrics.railHeight(
      isLandscape: isLandscape,
      containerWidth: containerWidth,
      typeSize: typeSize,
      safeArea: containerSafeArea,
      leadingInset: leadingInset
    ))
    .scrollClipDisabled()
    .focusSection()
  }
#endif

  private var swiftUIRail: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      // LazyHStack: only on-screen cards decode (Home CW can be 20+ wide stills).
      // Width from `ShelfMetrics`; `scrollClipDisabled` keeps focus lift visible.
      LazyHStack(alignment: .top, spacing: metrics.gutter) {
        ForEach(cards) { card in
          if PerfFlags.on("plaincard") {
            VStack(spacing: 6) {
              RoundedRectangle(cornerRadius: 10).fill(.fill.tertiary)
                .aspectRatio(isLandscape ? 16 / 9 : 2 / 3, contentMode: .fit)
              Text(card.title).lineLimit(1)
            }
            .frame(width: metrics.cardWidth(in: layoutWidth))
          } else if PerfFlags.on("nocardmods") {
            cardLink(card)
              .frame(width: metrics.cardWidth(in: layoutWidth))
          } else {
          cardLink(card)
            .keyboardFocusCard(card.id) { open(card) }
            .mediaZoomSource(id: "media-\(card.id)")
            .frame(width: metrics.cardWidth(in: layoutWidth))
            .modifier(MediaPosterShelfFocusModifier(
              focusedCard: allowsFocus ? focusedCard : nil,
              key: focusKey?(card)
            ))
#if os(tvOS)
            .modifier(MediaPosterShelfFocusReporter(onCardFocused: onCardFocused))
#endif
            .modifier(MediaCardContextMenuModifier(
              isEnabled: contextMenuProvider != nil,
              entriesProvider: { contextMenuProvider?(card) ?? [] },
              previewCard: card,
              previewSurface: .shelf
            ))
            // Last loaded card came into view. `isThresholdID` rather than an index
            // lookup on purpose: `firstIndex(of:)` over `MediaCard` from every card's
            // `onAppear` is the O(n^2) deep-compare `CatalogLoadMore` exists to prevent.
            .onAppear {
              guard CatalogLoadMore.isThresholdID(card.id, lastID: sourceCards.last?.id) else { return }
              onNearEnd?(card)
            }
          }
        }

        if isPlaceholder {
          ForEach(0..<placeholderCount, id: \.self) { _ in
            ShelfPlaceholderCard(isLandscape: isLandscape, showsCaption: caption != .none)
              .frame(width: metrics.cardWidth(in: layoutWidth))
          }
        }

        // Where "still loading" / "that's all" / "tap to retry" lives on a rail. Sized
        // like a card so the row keeps its rhythm, and absent entirely when there is
        // nothing to say — a permanent tail tile would read as a broken last card.
        if pagination.isWorthShowing {
          PaginationTailTile(state: pagination, onRetry: onRetryPagination)
            .wrapped()
            .frame(width: metrics.cardWidth(in: layoutWidth))
            .frame(height: tailTileHeight)
        }
      }
#if os(tvOS)
      // Leading 80 pt content column (aligned with the header). Trailing stays
      // open so the next card peeks past that box — not a matching 80 pt pad.
      // Top gap is Section’s, not another focus strip.
      .padding(.leading, leadingInset)
      .padding(.bottom, railFocusPadding)
#else
      .scrollTargetLayout(isEnabled: isLandscape)
      .padding(.vertical, railFocusPadding)
#endif
    }
    .keyboardFocusRail()
    .horizontalPagingArrows(artwork: (top: railFocusPadding, height: tailTileHeight))
#if os(tvOS)
    .buttonStyle(.borderless)
    .scrollClipDisabled()
    .modifier(MediaPosterShelfFocusSection(enabled: allowsFocus))
    .focusSection()
#else
    .pageContentMargins(fallback: metrics.inset)
    .modifier(LandscapeRailSnap(isEnabled: isLandscape))
#endif
  }

  @ViewBuilder
  private func cardLink(_ card: MediaCard) -> some View {
    // Landscape play cards: still → player, title under it → detail (Sasha, 2026-11-26).
    if card.primaryAction == .play, card.isLandscape, let onPlay, caption != .none {
      MediaCardPlaySplitLink(
        card: card,
        caption: caption,
        detail: navigationLinkProvider(card),
        isRailCell: true,
        onPlay: { onPlay(card) }
      )
    } else if card.opensPlayerOnSelect, let onPlay {
      Button {
        onPlay(card)
      } label: {
        MediaCardView(card: card, caption: caption)
      }
      .railCardInnerControl()
#if os(tvOS)
      .buttonStyle(.borderless)
#else
      .buttonStyle(MediaCardButtonStyle())
#endif
    } else {
      NavigationLink(value: navigationLinkProvider(card)) {
        MediaCardView(card: card, caption: caption)
      }
      .railCardInnerControl()
#if os(tvOS)
      .buttonStyle(.borderless)
#else
      .buttonStyle(MediaCardButtonStyle())
#endif
    }
  }

  private func open(_ card: MediaCard) {
    if card.opensPlayerOnSelect, let onPlay {
      onPlay(card)
      return
    }
    mediaNavigation?(navigationLinkProvider(card))
  }
}

/// Convenience when the caller does not need cross-row `@FocusState` keys.
public extension MediaPosterShelf where FocusKey == Int {
  init(
    title: String,
    count: String? = nil,
    cards: [MediaCard],
    destination: (any Hashable)? = nil,
    onOpen: (() -> Void)? = nil,
    navigationLinkProvider: @escaping (MediaCard) -> any Hashable,
    onPlay: ((MediaCard) -> Void)? = nil,
    contextMenuProvider: ((MediaCard) -> [MediaCardContextEntry])? = nil,
    caption: MediaCardCaption? = nil,
    onCardFocused: (() -> Void)? = nil
  ) {
    self.init(
      title: title,
      count: count,
      cards: cards,
      destination: destination,
      onOpen: onOpen,
      navigationLinkProvider: navigationLinkProvider,
      onPlay: onPlay,
      contextMenuProvider: contextMenuProvider,
      caption: caption,
      focusedCard: nil,
      focusKey: nil,
      onCardFocused: onCardFocused
    )
  }
}

// MARK: - Focus helpers

private struct MediaPosterShelfFocusModifier<FocusKey: Hashable>: ViewModifier {
  var focusedCard: FocusState<FocusKey?>.Binding?
  var key: FocusKey?

  @ViewBuilder
  func body(content: Content) -> some View {
#if os(macOS)
    // The Mac card is bound to the shelf's own `keyboardCard`.
    content
#else
    if let focusedCard, let key {
      content.focused(focusedCard, equals: key)
    } else {
      content
    }
#endif
  }
}

#if os(tvOS)
private struct MediaPosterShelfFocusSection: ViewModifier {
  var enabled: Bool

  @ViewBuilder
  func body(content: Content) -> some View {
    if enabled {
      content.focusSection()
    } else {
      content
    }
  }
}

private struct MediaPosterShelfFocusReporter: ViewModifier {
  let onCardFocused: (() -> Void)?
  @Environment(\.isFocused) private var isFocused

  func body(content: Content) -> some View {
    content.onChange(of: isFocused) { _, focused in
      if focused { onCardFocused?() }
    }
  }
}
#endif

#if !os(tvOS)
/// Card-by-card snapping for landscape rails only, matching `scrollTargetLayout(isEnabled:)`:
/// `.viewAligned` over a poster rail with no targets logs "No scroll targets were found"
/// on every scroll.
private struct LandscapeRailSnap: ViewModifier {
  var isEnabled: Bool

  func body(content: Content) -> some View {
    if isEnabled {
      content.scrollTargetBehavior(.viewAligned(limitBehavior: .never))
    } else {
      content
    }
  }
}
#endif

/// A rail card's footprint before the shelf's cards are in: the artwork in the system's
/// placeholder fill, and the caption's two lines redacted under it. Inert.
struct ShelfPlaceholderCard: View {
  let isLandscape: Bool
  let showsCaption: Bool

  private var settings: MediaCardDisplaySettings.Snapshot { MediaCardDisplaySettings.shared.snapshot }
  private var showsTitleLine: Bool { settings.showTitle }
  private var showsMetaLine: Bool { settings.showYear || settings.showGenre || settings.showCountry }

  var body: some View {
    VStack(alignment: .center, spacing: Metrics.cardCaptionSpacing) {
      Color.Piratic.placeholder
        .aspectRatio(isLandscape ? CardAspect.landscape.ratio : CardAspect.poster.ratio, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.cardCornerRadius, style: .continuous))
      // The same lines the cards will reserve, so the rail does not shrink as they land.
      if showsCaption, showsTitleLine || showsMetaLine {
        VStack(spacing: 2) {
          if showsTitleLine {
            Text(verbatim: "Placeholder title")
              .font(TypeScale.cardTitle)
          }
          if showsMetaLine {
            Text(verbatim: "2026 · genre")
              .font(TypeScale.cardMeta)
          }
        }
        .lineLimit(1)
        .redacted(reason: .placeholder)
      }
    }
    .accessibilityHidden(true)
    .allowsHitTesting(false)
  }
}
