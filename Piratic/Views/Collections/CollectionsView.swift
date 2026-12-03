//
//  CollectionsView.swift
//  Piratic
//

import SwiftUI
import PiraticUI
import KinoPubBackend

/// The full collections browser, pushed from Home's collections row or opened from the
/// sidebar. Three looks (`CollectionsLayout`, View menu):
///
/// - **cards** (default): each collection a horizontal card holding a fan of its own
///   titles' covers, which hop apart under the pointer / focus, its title and subscriber
///   counts under it — the TV page's cards for collections (Sasha, 2026-12-03);
/// - **shelves**: each collection a shelf of its titles;
/// - **list**: the rows the page had before (title + counts), kept as a mode.
///
/// Sort sits in the same View menu (views, subscribers, updated, created, name). «По
/// категориям» (one checkmark) cuts the page into a section per kpapp category
/// (`CollectionCategory`, the snapshot of kpapp's `categories.html`) — in the cards look
/// a rail of cards per category.
struct CollectionsView: View {
  @Environment(ErrorHandler.self) var errorHandler
  @Environment(\.mediaNavigation) private var mediaNavigation
  @StateObject private var model: CollectionsModel
  @AppStorage(CollectionsLayout.storageKey) private var layout = CollectionsLayout.cards
  @AppStorage(CollectionsGrouping.storageKey) private var groupsByCategory = false

  init(model: @autoclosure @escaping () -> CollectionsModel) {
    _model = StateObject(wrappedValue: model())
  }

  var body: some View {
    @Bindable var errorHandler = errorHandler
    content
      .platformNavigationTitle("Collections")
      .background(Color.Piratic.background)
#if !os(tvOS)
      .toolbar {
        ToolbarItem(placement: .primaryAction) { viewOptions }
      }
#endif
      .task { await model.fetch() }
      // Category sections want every collection; by popularity the grid pages as it scrolls.
      .task(id: groupsByCategory) { await model.setGroupsByCategory(groupsByCategory) }
      .refreshable { await model.refresh() }
      .handleError(state: $errorHandler.state)
  }

  @ViewBuilder
  private var content: some View {
    if model.collections.isEmpty && !model.isLoaded {
      LoadingIndicatorView()
    } else if model.collections.isEmpty && model.loadFailed {
      UnavailableView(title: "Couldn't Load",
                      systemImage: "wifi.exclamationmark",
                      message: model.loadError?.userFacingMessage ?? "Check your connection and try again.".localized,
                      retryTitle: "Try Again",
                      onRetry: {
        Task { await model.refresh() }
      })
    } else if model.collections.isEmpty {
      UnavailableView(title: "No Results", systemImage: "rectangle.stack")
    } else {
      switch layout {
#if os(tvOS)
      case .cards: tvCards
#else
      case .cards: cards
#endif
      case .shelves: shelves
      case .list: list
      }
    }
  }

  // MARK: - View options

  /// Look and grouping, as the catalog's View Options menu holds posters / list.
  private var viewOptions: some View {
    Menu {
      Picker(selection: $layout) {
        ForEach(CollectionsLayout.allCases) { layout in
          Label(layout.titleKey, systemImage: layout.systemImage).tag(layout)
        }
      } label: {
        Text("View Options")
      }
      .pickerStyle(.inline)
      Divider()
      Toggle(isOn: $groupsByCategory) {
        Text("Collections_GroupCategories")
      }
      // Sort as one item of the same menu, a submenu (Sasha, 2026-12-03: «один пункт, а не
      // три»): inside, the order first, then the field, as the catalog's Sort menu lists them.
      Menu {
        Picker(selection: sortDescending) {
          ForEach(model.filter.sort.prefersDescending ? [true, false] : [false, true], id: \.self) { descending in
            Text(LocalizedStringKey(descending ? model.filter.sort.descendingTitleKey
                                               : model.filter.sort.ascendingTitleKey))
              .tag(descending)
          }
        } label: {
          Text("Sort_Order")
        }
        .pickerStyle(.inline)
        Picker(selection: sortOrder) {
          ForEach(model.sortOrders) { order in
            Text(LocalizedStringKey(order.titleKey)).tag(order)
          }
        } label: {
          Text("Sort_By")
        }
        .pickerStyle(.inline)
      } label: {
        Label("Sort_By", systemImage: "arrow.up.arrow.down")
      }
    } label: {
      Label(layout.titleKey, systemImage: layout.systemImage)
        .labelStyle(.iconOnly)
    }
    .help(Text(layout.titleKey))
    .accessibilityLabel(Text("View Options"))
  }

  private var sortDescending: Binding<Bool> {
    Binding(get: { model.filter.sortDescending },
            set: { descending in model.update { $0.sortDescending = descending } })
  }

  private var sortOrder: Binding<MediaSortOrder> {
    Binding(get: { model.filter.sort },
            set: { order in
              model.update {
                $0.sort = order
                $0.sortDescending = order.prefersDescending
              }
            })
  }

  /// tvOS has no toolbar: the same menu heads the page.
  @ViewBuilder
  private var pageHeader: some View {
#if os(tvOS)
    HStack {
      viewOptions
      Spacer(minLength: 0)
    }
    .focusSection()
#endif
  }

  /// Sections in page order: one untitled run, or a section per category.
  private var sections: [(id: String, title: String?, collections: [Collection])] {
    guard groupsByCategory else { return [("all", nil, model.collections)] }
    return model.categorySections.map { ($0.category.id, $0.category.title, $0.collections) }
  }

  // MARK: - Cards

  @ViewBuilder
  private var cards: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: Self.sectionSpacing) {
        pageHeader
          .padding(.horizontal, Self.horizontalInset)
        if !groupsByCategory {
          LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.cardMinimumWidth),
                                       spacing: Self.cardSpacing, alignment: .top)],
                    alignment: .leading, spacing: Self.cardRowSpacing) {
            ForEach(model.collections) { collection in
              card(for: collection)
                .onAppear { model.loadMoreIfNeeded(after: collection) }
            }
          }
          .padding(.horizontal, Self.horizontalInset)
        } else {
          ForEach(sections, id: \.id) { section in
            VStack(alignment: .leading, spacing: Metrics.sectionHeaderSpacing) {
              if let title = section.title {
                SectionHeader(title: title, count: section.collections.count.formatted())
                  .pageMarginPadding(fallback: Self.horizontalInset)
              }
              BlockRail(inset: Self.horizontalInset, spacing: Self.cardSpacing) {
                ForEach(section.collections) { collection in
                  card(for: collection)
                    .containerRelativeFrame(.horizontal, count: Self.railCount,
                                            span: Self.railSpan, spacing: Self.cardSpacing)
                }
              }
            }
          }
        }
        PaginationFooter(state: model.paginationState, onRetry: { model.retryPagination() })
      }
      .padding(.vertical, Self.verticalInset)
    }
#if os(tvOS)
    .scrollClipDisabled()
#endif
  }

#if os(tvOS)
  // MARK: - Cards (tvOS)

  /// The cards on tvOS: a `TVPage` collection of the system's wide cells (focus, parallax,
  /// press, caption by TVUIKit), each picture the fan of the collection's covers drawn by
  /// `TVUIKitCollectionFan` — spread apart while focused, focus = hover. The View menu is
  /// the page's first row, a pull-down chip.
  private var tvCards: some View {
    // Before the page configures its first cells (a `.task` runs after them, and those
    // cards would keep the grey fan). Idempotent: it only points at this page's model.
    installFanProvider()
    return TVPage(
      sections: tvSections,
      accessibilityID: "piratic.page.collections",
      onSelect: { _, item in
        guard case .tile(let tile) = item, let id = tile.fanID,
              let collection = model.collections.first(where: { $0.id == id }) else { return }
        mediaNavigation?(Route.collection(collection))
      },
      onChipOption: { _, option in applyTVViewOption(option) },
      onNearEnd: { _ in
        if let last = model.collections.last { model.loadMoreIfNeeded(after: last) }
      },
      onRetry: { Task { await model.refresh() } },
      // A new sort or grouping starts the page at its top; pages appended keep focus.
      contentID: "\(groupsByCategory)|\(model.filter.sort.rawValue)|\(model.filter.sortDescending)"
    )
    .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
  }

  private var tvSections: [TVPageSection] {
    var sections: [TVPageSection] = [.chips(id: "collections.view", title: nil, chips: [tvViewChip])]
    if groupsByCategory {
      for section in model.categorySections {
        sections.append(.tiles(id: "collections.\(section.category.id)",
                               title: section.category.title,
                               count: section.collections.count.formatted(),
                               columns: Self.tvColumns,
                               flow: .rail,
                               tiles: section.collections.map(tvTile)))
      }
    } else {
      sections.append(.tiles(id: "collections.all", title: nil, columns: Self.tvColumns, flow: .grid,
                             loadsMore: model.hasMorePages,
                             tiles: model.collections.map(tvTile)))
    }
    return sections
  }

  /// Four across: the HIG's «featured» 410 pt still, room for the fan to read.
  private static let tvColumns = 4

  private func tvTile(_ collection: Collection) -> TVPageTile {
    let count = CollectionPreviewStore.shared.cached(collection)?.count ?? collection.itemsCount
    var lines: [String] = []
    if let count, count > 0 { lines.append(CollectionCounts.titles(count)) }
    if let watchers = collection.watchers, watchers > 0 { lines.append(CollectionCounts.subscribers(watchers)) }
    return TVPageTile(id: "collection.\(collection.id)",
                      title: collection.displayTitle,
                      symbol: "rectangle.stack",
                      subtitle: lines.isEmpty ? nil : lines.joined(separator: " · "),
                      fanID: collection.id)
  }

  /// What a card draws: the custom cover where there is one, else its first titles' covers.
  private func installFanProvider() {
    let service = model.collectionsService
    TVUIKitCollectionFan.provider = { [weak model] id in
      if let art = UIImage(named: "collection-art-\(id)") { return .art(art) }
      if let logo = UIImage(named: "collection-logo-\(id)") { return .logo(logo) }
      guard let model, let collection = model.collections.first(where: { $0.id == id }),
            let preview = await CollectionPreviewStore.shared.preview(for: collection, service: service),
            !preview.cards.isEmpty else { return nil }
      return .covers(preview.cards.prefix(3).map(\.coverLadder))
    }
  }

  // The View menu as a pull-down chip: look, «По категориям», and Sort as one submenu.
  private static let layoutOption = "layout."
  private static let groupOption = "group"
  private static let sortOption = "sort."
  private static let orderOption = "order."

  private var tvViewChip: TVPageChip {
    let sort = model.filter.sort
    let orders = sort.prefersDescending ? [true, false] : [false, true]
    let orderTitle = { (descending: Bool) in
      (descending ? sort.descendingTitleKey : sort.ascendingTitleKey).localized
    }
    return TVPageChip(
      id: "collections.view",
      title: "View Options".localized,
      systemImage: layout.systemImage,
      menu: .init(nodes: [
        .section(title: nil, children: CollectionsLayout.allCases.map { option in
          .option(.init(id: Self.layoutOption + option.rawValue, title: option.titleString,
                        systemImage: option.systemImage),
                  isSelected: option == layout)
        }),
        .section(title: nil, children: [
          .option(.init(id: Self.groupOption, title: "Collections_GroupCategories".localized),
                  isSelected: groupsByCategory)
        ]),
        .submenu(title: "Sort_By".localized, subtitle: sort.titleKey.localized, children: [
          .section(title: "Sort_Order".localized, children: orders.map { descending in
            .option(.init(id: Self.orderOption + (descending ? "desc" : "asc"), title: orderTitle(descending)),
                    isSelected: model.filter.sortDescending == descending)
          }),
          .section(title: "Sort_By".localized, children: model.sortOrders.map { order in
            .option(.init(id: Self.sortOption + order.rawValue, title: order.titleKey.localized),
                    isSelected: order == sort)
          })
        ])
      ]),
      showsTitle: false
    )
  }

  private func applyTVViewOption(_ id: String) {
    if id == Self.groupOption {
      groupsByCategory.toggle()
    } else if id.hasPrefix(Self.layoutOption),
              let picked = CollectionsLayout(rawValue: String(id.dropFirst(Self.layoutOption.count))) {
      layout = picked
    } else if id.hasPrefix(Self.orderOption) {
      let descending = id.hasSuffix("desc")
      model.update { $0.sortDescending = descending }
    } else if id.hasPrefix(Self.sortOption),
              let order = model.sortOrders.first(where: { Self.sortOption + $0.rawValue == id }) {
      model.update {
        $0.sort = order
        $0.sortDescending = order.prefersDescending
      }
    }
  }
#endif

  private func card(for collection: Collection) -> some View {
    CollectionCardLink(collection: collection,
                       service: model.collectionsService,
                       open: { mediaNavigation?(Route.collection(collection)) })
  }

  // MARK: - Shelves

  private var shelves: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: Self.sectionSpacing) {
        pageHeader
          .padding(.horizontal, Self.horizontalInset)
        ForEach(sections, id: \.id) { section in
          if let title = section.title {
            Text(title)
              .font(.title2.weight(.bold))
              .pageMarginPadding(fallback: Self.horizontalInset)
          }
          ForEach(section.collections) { collection in
            CollectionShelf(collection: collection, service: model.collectionsService)
              .onAppear { model.loadMoreIfNeeded(after: collection) }
          }
        }
        PaginationFooter(state: model.paginationState, onRetry: { model.retryPagination() })
      }
      .padding(.vertical, Self.verticalInset)
    }
#if os(tvOS)
    .scrollClipDisabled()
#endif
  }

  // MARK: - List (the page as it was)

  private var list: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: Self.rowSpacing) {
        pageHeader
        ForEach(model.collections) { collection in
          row(for: collection)
            .onAppear { model.loadMoreIfNeeded(after: collection) }
        }
        PaginationFooter(state: model.paginationState, onRetry: { model.retryPagination() })
      }
      .padding(.horizontal, Self.horizontalInset)
      .padding(.vertical, Self.verticalInset)
    }
#if os(tvOS)
    // A focused row's lift draws outside its frame; the page's edges must not cut it.
    .scrollClipDisabled()
#endif
  }

  @ViewBuilder
  private func row(for collection: Collection) -> some View {
    let label = MediaListRowView(
      title: collection.displayTitle,
      meta: meta(for: collection)
      // `backgroundArtURL:` stays nil on purpose — the hook for the collection's own
      // cover (`posters.big`) behind the row, when that design lands.
    )
#if os(tvOS)
    Button {
      mediaNavigation?(Route.collection(collection))
    } label: {
      label
    }
    .buttonStyle(.card)
#else
    NavigationLink(value: Route.collection(collection)) {
      label
    }
    .buttonStyle(.plain)
//    .pointingHandCursorOnHover()
#endif
  }

  /// "250 titles · 5.1K views" — whichever of the two the collection carries.
  private func meta(for collection: Collection) -> String? {
    var parts: [String] = []
    if let count = collection.itemsCount, count > 0 {
      parts.append(CollectionCounts.titles(count))
    }
    if let views = collection.views, views > 0 {
      parts.append("\(CompactCountFormat.string(views)) \("MediaItem_CatalogViews".localized)")
    }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

#if os(tvOS)
  private static let sectionSpacing: CGFloat = 48
  private static let cardMinimumWidth: CGFloat = 380
  private static let cardSpacing: CGFloat = 48
  private static let cardRowSpacing: CGFloat = 56
  /// Cards a rail shows: count / span across the page.
  private static let railCount = 4
  private static let railSpan = 1
  private static let rowSpacing: CGFloat = 16
  /// The system overscan already insets this scroll; adding the HIG 80 pt example
  /// on top doubled the margin (CURRENT.md). iOS/macOS still pick their own inset.
  private static let horizontalInset: CGFloat = 0
  private static let verticalInset: CGFloat = 24
#elseif os(macOS)
  private static let sectionSpacing: CGFloat = 28
  /// The TV page's card is 180 pt at least; a fan wants a little more room.
  private static let cardMinimumWidth: CGFloat = 240
  private static let cardSpacing: CGFloat = 20
  private static let cardRowSpacing: CGFloat = 24
  /// Four and a half cards: the half says the rail goes on.
  private static let railCount = 9
  private static let railSpan = 2
  private static let rowSpacing: CGFloat = 8
  private static let horizontalInset: CGFloat = 32
  private static let verticalInset: CGFloat = 12
#else
  private static let sectionSpacing: CGFloat = 24
  private static let cardMinimumWidth: CGFloat = 160
  private static let cardSpacing: CGFloat = 14
  private static let cardRowSpacing: CGFloat = 20
  /// Two and a half on a phone, more where there is room (`containerRelativeFrame`).
  private static let railCount = 5
  private static let railSpan = 2
  private static let rowSpacing: CGFloat = 8
  private static let horizontalInset: CGFloat = 20
  private static let verticalInset: CGFloat = 12
#endif

  static func make(context: AppContextProtocol,
                   authState: AuthState,
                   errorHandler: ErrorHandler) -> CollectionsView {
    CollectionsView(model: CollectionsModel(collectionsService: context.collectionsService,
                                            authState: authState,
                                            errorHandler: errorHandler))
  }
}

// MARK: - Counts

/// The words under a collection: «Всего 48», «1 204 подписчика» — counts in the
/// system's number format, units declined (`localizedPluralForm`).
enum CollectionCounts {
  /// «Всего 14» — never «тайтлов» (Sasha, 2026-12-03).
  static func titles(_ count: Int) -> String {
    String(format: "Collections_Total".localized, count.formatted())
  }

  static func subscribers(_ count: Int) -> String {
    "\(count.formatted()) " + unit(count, one: "Collections_SubscriberOne",
                                   few: "Collections_SubscriberFew", many: "Collections_SubscriberMany")
  }

  /// Subscribers with `person.2.fill`, views with the hero's eyes (Sasha, 2026-12-03).
  static func stats(watchers: Int?, views: Int?) -> [CollectionTileStat] {
    var stats: [CollectionTileStat] = []
    if let watchers, watchers > 0 {
      stats.append(.init(systemImage: "person.2.fill", value: watchers.formatted(),
                         help: "Collections_Subscribers".localized))
    }
    if let views, views > 0 {
      stats.append(.init(systemImage: "eyes", value: CompactCountFormat.views(views),
                         help: "Scores.viewsTooltip".localized))
    }
    return stats
  }

  private static func unit(_ count: Int, one: String, few: String, many: String) -> String {
    switch localizedPluralForm(count) {
    case 0: return one.localized
    case 1: return few.localized
    default: return many.localized
    }
  }
}

// MARK: - Card

/// One collection's card and what it opens. Fetches its preview itself, so a preview
/// arriving redraws this card only, never the page.
private struct CollectionCardLink: View {
  let collection: Collection
  let service: CollectionsService
  let open: () -> Void

  @State private var preview: CollectionPreview?

  init(collection: Collection, service: CollectionsService, open: @escaping () -> Void) {
    self.collection = collection
    self.service = service
    self.open = open
    _preview = State(initialValue: CollectionPreviewStore.shared.cached(collection))
  }

  var body: some View {
    let count = preview?.count ?? collection.itemsCount
    let tile = CollectionTile(title: collection.displayTitle,
                              total: count.flatMap { $0 > 0 ? CollectionCounts.titles($0) : nil },
                              stats: CollectionCounts.stats(watchers: collection.watchers,
                                                            views: collection.views),
                              posters: preview?.cards ?? [],
                              cover: CollectionCoverArt.cover(for: collection.id))
#if os(tvOS)
    Button(action: open) { tile }
      .buttonStyle(.borderless)
      .task(id: CollectionRevision(collection)) { await load() }
#else
    NavigationLink(value: Route.collection(collection)) { tile }
      .railCardInnerControl()
      .buttonStyle(MediaCardButtonStyle())
      // One keyboard stop per collection; its focus wears the hover look (focus = hover).
      .keyboardFocusCard(collection.id, action: open)
#if os(iOS)
      // Long press shows a peek of the collection above the menu (Sasha, 2026-12-03).
      .contextMenu { menu } preview: { CollectionPeek(collection: collection, preview: preview) }
#else
      .contextMenu { menu }
#endif
      .task(id: CollectionRevision(collection)) { await load() }
#endif
  }

#if !os(tvOS)
  @AppStorage(CollectionFanStyle.storageKey) private var fanStyle = CollectionFanStyle.fan

  /// Open, and the covers' layout for every card — the fan, or Sasha's four-cover stack
  /// to try (2026-12-03); the fan stays the default.
  @ViewBuilder
  private var menu: some View {
    Button(action: open) {
      Label("Collections_Open", systemImage: "rectangle.stack")
    }
    Picker(selection: $fanStyle) {
      Label("Collections_FanStyleFan", systemImage: "rectangle.on.rectangle.angled")
        .tag(CollectionFanStyle.fan)
      Label("Collections_FanStyleStack", systemImage: "square.stack")
        .tag(CollectionFanStyle.stack)
    } label: {
      Text("Collections_FanStyle")
    }
    .pickerStyle(.inline)
  }
#endif

  private func load() async {
    if let loaded = await CollectionRevision.loadPreview(preview, for: collection, service: service) {
      preview = loaded
    }
  }
}

#if os(iOS)
/// The long-press peek of a collection: its name, size and first titles' covers, so the
/// collection can be judged without opening it.
private struct CollectionPeek: View {
  let collection: Collection
  let preview: CollectionPreview?

  /// Two rows of covers at most; how many fit a row comes from the width.
  private static let coverLimit = 8

  var body: some View {
    let cards = Array((preview?.cards ?? []).prefix(Self.coverLimit))
    let count = preview?.count ?? collection.itemsCount
    VStack(alignment: .leading, spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        Text(collection.displayTitle)
          .font(.headline)
          .foregroundStyle(Color.Piratic.text)
          .lineLimit(2)
        if let count, count > 0 {
          Text(CollectionCounts.titles(count))
            .font(.subheadline)
            .foregroundStyle(Color.Piratic.subtitle)
        }
      }
      if !cards.isEmpty {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 8)],
                  spacing: 8) {
          ForEach(cards) { card in
            let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
            shape
              .fill(.fill.quaternary)
              .aspectRatio(2 / 3, contentMode: .fit)
              .overlay {
                FallbackRemoteImage(urls: card.coverLadder, paintsFromMemory: true)
              }
              .clipShape(shape)
          }
        }
      }
    }
    .padding(16)
    // The menu's own width, not a fixed one: ideal for the peek, narrower where it must be.
    .frame(idealWidth: 320, maxWidth: 360)
    .background(Color.Piratic.background)
  }
}
#endif

/// A collection's id and `updated`: the preview tasks rerun when the curator edits it,
/// and a preview of an older revision is fetched again instead of kept.
private struct CollectionRevision: Hashable {
  let id: Int
  let updated: Int?

  init(_ collection: Collection) {
    id = collection.id
    updated = collection.updated
  }

  /// Nil when `current` already matches the collection, or the fetch finished for a
  /// revision that is no longer current.
  @MainActor
  static func loadPreview(_ current: CollectionPreview?, for collection: Collection,
                          service: CollectionsService) async -> CollectionPreview? {
    if let current, collection.updated == nil || current.updated == collection.updated { return nil }
    let loaded = await CollectionPreviewStore.shared.preview(for: collection, service: service)
    guard !Task.isCancelled else { return nil }
    return loaded
  }
}

// MARK: - Shelf

/// One collection as a shelf of its first titles; the header opens the whole collection.
private struct CollectionShelf: View {
  let collection: Collection
  let service: CollectionsService

  @State private var preview: CollectionPreview?

  init(collection: Collection, service: CollectionsService) {
    self.collection = collection
    self.service = service
    _preview = State(initialValue: CollectionPreviewStore.shared.cached(collection))
  }

  var body: some View {
    MediaPosterShelf<Int>(
      title: collection.displayTitle,
      // The row's size as a bare number in the header's capsule, as every shelf has it;
      // subscribers and views at the header's trailing end (Sasha, 2026-12-03).
      count: (preview?.count ?? collection.itemsCount).flatMap { $0 > 0 ? $0.formatted() : nil },
      // Placeholder posters until the titles come, so the shelf keeps its height.
      cards: preview?.cards ?? (0..<8).map { MediaCard.placeholder(id: -1 - $0) },
      destination: Route.collection(collection),
      navigationLinkProvider: { card in Route.detailsById(card.itemID) },
      headerTrailing: AnyView(
        CollectionStatsLine(stats: CollectionCounts.stats(watchers: collection.watchers,
                                                          views: collection.views))
          .font(TypeScale.cardMeta)
          .foregroundStyle(Color.Piratic.subtitle)
      )
    )
    .task(id: CollectionRevision(collection)) {
      if let loaded = await CollectionRevision.loadPreview(preview, for: collection, service: service) {
        preview = loaded
      }
    }
  }
}

struct CollectionsView_Previews: PreviewProvider {
  static var previews: some View {
    NavigationStack {
      CollectionsView(model: CollectionsModel(collectionsService: CollectionsServiceMock(),
                                              authState: AuthState(authService: AuthorizationServiceMock(),
                                                                   accessTokenService: AccessTokenServiceMock()),
                                              errorHandler: ErrorHandler()))
    }
  }
}
