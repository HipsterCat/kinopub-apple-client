//
//  ShortcutItemsView.swift
//  Piratic
//

import SwiftUI
import PiraticUI
import KinoPubBackend
import PiraticMetadata

/// One Watch Now catalog shelf ("Hot Movies", "Fresh Series", …) opened as its own full,
/// paginated grid — the row header's "see all". Reuses `MediaCatalog` pinned to one
/// shortcut + content type, so paging, retry and context menus come for free. No sort
/// control: the shelf already stands for one specific shortcut, and a picker would make
/// the pushed page's title a lie.
///
/// iOS/macOS only. A tvOS row header never shows a chevron (see `MediaPosterShelf`), so
/// this is never pushed there.
struct ShortcutItemsView: View {
  private let title: String

  @Environment(NavigationState.self) var navigationState
  @Environment(ErrorHandler.self) var errorHandler
  @Environment(\.openURL) private var openURL
  @StateObject private var catalog: MediaCatalog
  @StateObject private var cardMenu = MediaCardMenuCoordinator()

  init(title: String, catalog: @autoclosure @escaping () -> MediaCatalog) {
    self.title = title
    _catalog = StateObject(wrappedValue: catalog())
  }

  var body: some View {
    @Bindable var errorHandler = errorHandler
    content
      .pullToRefresh { await catalog.reload() }
      .platformNavigationTitle(title)
      .background(Color.Piratic.background)
      .task {
        cardMenu.bind(errorHandler: errorHandler)
        await catalog.fetchItems()
      }
      .task { await cardMenu.refreshFolders() }
      .mediaCardNewFolderAlert(cardMenu)
      .handleError(state: $errorHandler.state)
  }

  @ViewBuilder
  private var content: some View {
    if catalog.items.isEmpty && catalog.isLoading {
      LoadingIndicatorView()
    } else if catalog.items.isEmpty && catalog.loadFailed {
      UnavailableView(title: "Couldn't Load",
                      systemImage: "wifi.exclamationmark",
                      message: catalog.loadError?.userFacingMessage ?? "Check your connection and try again.".localized,
                      retryTitle: "Try Again",
                      onRetry: {
        catalog.refresh()
      })
    } else if catalog.items.isEmpty {
      UnavailableView(title: "No Results", systemImage: "rectangle.stack")
    } else {
      grid
    }
  }

  private var grid: some View {
    ContentItemsListView(
      items: $catalog.items,
      onLoadMoreContent: { item in
        catalog.loadMoreContent(after: item)
      },
      navigationLinkProvider: { item in
        CatalogRoutesLinkProvider().link(for: item)
      },
      contextMenuProvider: { item in
        MediaCardContextMenus.entries(
          for: item,
          menu: cardMenu,
          pushRoute: { navigationState.push($0) },
          openURL: { openURL($0) }
        )
      },
      pagination: catalog.paginationState,
      onRetryPagination: {
        catalog.retryPagination()
      }
    )
  }

  static func make(shortcut: MediaShortcut,
                   contentType: MediaType,
                   title: String,
                   context: AppContextProtocol,
                   authState: AuthState,
                   errorHandler: ErrorHandler) -> ShortcutItemsView {
    ShortcutItemsView(
      title: title,
      catalog: MediaCatalog(itemsService: context.contentService,
                            authState: authState,
                            errorHandler: errorHandler,
                            contentType: contentType,
                            shortcut: shortcut))
  }
}

/// A Home filter shelf (`Новинки`, `Топ недели`, …) as its own paginated grid.
/// iOS and macOS only — tvOS row headers have no chevron.
struct FilteredShelfView: View {
  private let title: String

  @Environment(NavigationState.self) var navigationState
  @Environment(ErrorHandler.self) var errorHandler
  @Environment(\.openURL) private var openURL
  @StateObject private var catalog: FilteredShelfCatalog
  @StateObject private var cardMenu = MediaCardMenuCoordinator()

  init(title: String, catalog: @autoclosure @escaping () -> FilteredShelfCatalog) {
    self.title = title
    _catalog = StateObject(wrappedValue: catalog())
  }

  var body: some View {
    @Bindable var errorHandler = errorHandler
    content.pullToRefresh { await catalog.reload() }
      .platformNavigationTitle(title)
#if os(macOS)
      // Podcasts' count under the page's name in the toolbar («Всего 1 234»).
      .navigationSubtitle(catalog.resultCount.map {
        String(format: String(localized: "Catalog_Total"), $0.formatted(.number.grouping(.automatic)))
      } ?? "")
#endif
      .background(Color.Piratic.background)
      .task {
        cardMenu.bind(errorHandler: errorHandler)
        await catalog.fetchItems()
      }
      .task { await cardMenu.refreshFolders() }
      .mediaCardNewFolderAlert(cardMenu)
      .handleError(state: $errorHandler.state)
  }

  @ViewBuilder
  private var content: some View {
    if catalog.items.isEmpty && catalog.isLoading {
      LoadingIndicatorView()
    } else if catalog.items.isEmpty && catalog.loadFailed {
      UnavailableView(title: "Couldn't Load",
                      systemImage: "wifi.exclamationmark",
                      message: catalog.loadError?.userFacingMessage ?? "Check your connection and try again.".localized,
                      retryTitle: "Try Again",
                      onRetry: { catalog.refresh() })
    } else if catalog.items.isEmpty {
      UnavailableView(title: "No Results", systemImage: "rectangle.stack")
    } else {
      ContentItemsListView(
        items: $catalog.items,
        onLoadMoreContent: { item in
          catalog.loadMoreContent(after: item)
        },
        navigationLinkProvider: { item in
          CatalogRoutesLinkProvider().link(for: item)
        },
        contextMenuProvider: { item in
          MediaCardContextMenus.entries(
            for: item,
            menu: cardMenu,
            pushRoute: { navigationState.push($0) },
            openURL: { openURL($0) }
          )
        },
        pagination: catalog.paginationState,
        onRetryPagination: { catalog.retryPagination() }
      )
      // Inside Anime or a genre's page every cover would say it: the caption names the
      // next genre, as the TV catalog does («2026 Фэнтези», not «2026 Аниме-сериал»).
      .environment(\.catalogCaptionOmittedGenreIDs, catalog.filter.captionOmittedGenreIDs)
    }
  }

  static func make(filter: LibraryFilter,
                   shortcut: MediaShortcut? = nil,
                   title: String,
                   context: AppContextProtocol,
                   authState: AuthState,
                   errorHandler: ErrorHandler) -> FilteredShelfView {
    FilteredShelfView(
      title: title,
      catalog: FilteredShelfCatalog(filter: filter,
                                    shortcut: shortcut,
                                    itemsService: context.contentService,
                                    errorHandler: errorHandler))
  }
}

@MainActor
final class FilteredShelfCatalog: ObservableObject {
  @Published var items: [MediaItem] = []
  @Published private(set) var isLoading = false
  @Published private(set) var loadFailed = false
  @Published private(set) var loadError: Error?
  @Published private(set) var paginationFailed = false
  @Published private(set) var isLoadingMore = false
  @Published var pagination: Pagination?

  let filter: LibraryFilter
  /// kino.pub's own list (hot / fresh / popular) in its order, narrowed by `filter`'s
  /// types and genre; nil = `/v1/items` with the filter's sort.
  private let shortcut: MediaShortcut?
  private let itemsService: VideoContentService
  private let errorHandler: ErrorHandler
  private let perPage: Int
  private var isFetching = false

  /// How many titles the listing holds, once page 1 says.
  var resultCount: Int? {
    pagination?.resultCount(loadedItemCount: items.count)
  }

  var paginationState: PaginationState {
    if isLoadingMore { return PaginationState(phase: .loading, loadedCount: items.count) }
    if paginationFailed { return PaginationState(phase: .failed, loadedCount: items.count) }
    guard let pagination, pagination.current >= pagination.total else { return .idle }
    return PaginationState(phase: .complete, loadedCount: items.count)
  }

  init(filter: LibraryFilter, shortcut: MediaShortcut? = nil,
       itemsService: VideoContentService, errorHandler: ErrorHandler) {
    self.filter = filter
    self.shortcut = shortcut
    self.itemsService = itemsService
    self.errorHandler = errorHandler
    self.perPage = CatalogPageSize.grid
  }

  func fetchItems() async {
    let isFirstPage = pagination == nil
    if !isFirstPage {
      guard !isFetching else { return }
    }
    isFetching = true
    defer { isFetching = false }
    isLoadingMore = !isFirstPage
    defer { isLoadingMore = false }
    if isFirstPage { isLoading = true }
    defer { isLoading = false }

    do {
      let page = isFirstPage ? nil : pagination!.current + 1
      let data = if let shortcut {
        try await itemsService.fetch(shortcut: shortcut, filter: filter, page: page, perPage: perPage)
      } else {
        try await itemsService.fetchItems(filter: filter, page: page, perPage: perPage)
      }
      if isFirstPage {
        items = data.items
      } else {
        items.append(contentsOf: data.items)
      }
      pagination = data.pagination
      loadFailed = false
      loadError = nil
      paginationFailed = false
    } catch {
      if isFirstPage {
        loadFailed = true
        loadError = error
      } else {
        paginationFailed = true
      }
    }
  }

  func loadMoreContent(after item: MediaItem) {
    guard let pagination,
          CatalogLoadMore.isThresholdItem(item, in: items),
          pagination.current <= pagination.total else { return }
    Task { await fetchItems() }
  }

  func retryPagination() {
    paginationFailed = false
    Task { await fetchItems() }
  }

  func refresh() {
    items = []
    pagination = nil
    loadFailed = false
    loadError = nil
    paginationFailed = false
    Task { await fetchItems() }
  }

  /// Pull-to-refresh: page 1 again over the grid on screen — no spinner, no blank page.
  func reload() async {
    guard !isFetching else { return }
    pagination = nil
    paginationFailed = false
    await fetchItems()
  }
}

/// The Library's «Недосмотрено» (Mac / iPad sidebar): kino.pub's unfinished series and
/// films, each in the server's order (`HomeCatalog.unfinishedCards`), in one grid. Not the
/// Home row's «see all» — that one ranks bookmarks and new episodes in (Sasha, 2026-11-29).
/// On the Mac the sidebar's Series / Films rows are the filter (`kind` comes from the
/// sidebar selection); without such rows (iPad) it is a segmented control in the toolbar.
struct UnfinishedListView: View {
  @Environment(NavigationState.self) var navigationState
  @Environment(ErrorHandler.self) var errorHandler
  @Environment(\.openURL) private var openURL
  @StateObject private var catalog: HomeCatalog
  @StateObject private var cardMenu = MediaCardMenuCoordinator()
  @State private var serials: [MediaCard] = []
  @State private var movies: [MediaCard] = []
  @State private var isLoading = true
  @State private var loadFailed = false
  @State private var loadError: Error?
  @State private var localKind: MediaKindFilter = .all
  private let externalKind: Binding<MediaKindFilter>?

  init(catalog: @autoclosure @escaping () -> HomeCatalog, kind: Binding<MediaKindFilter>? = nil) {
    _catalog = StateObject(wrappedValue: catalog())
    externalKind = kind
  }

  private var kind: Binding<MediaKindFilter> { externalKind ?? $localKind }

  /// Series first, then films, as kino.pub lists them; the filter only hides one half.
  private var cards: [MediaCard] {
    switch kind.wrappedValue {
    case .all: serials + movies
    case .series: serials
    case .movies: movies
    }
  }

  var body: some View {
    content
      .pullToRefresh { await reloadFromServer() }
      .platformNavigationTitle("Library_Unfinished".localized)
      .background(Color.Piratic.background)
      .toolbar {
        // Only where the sidebar has no Series / Films rows (iPad, iPhone): on the Mac the
        // rows are the filter, and a second control for it is noise (Sasha, 2026-11-29).
        if externalKind == nil {
          ToolbarItem(placement: .primaryAction) {
            Picker("Show", selection: kind) {
              ForEach(MediaKindFilter.allCases) { option in
                Text(option.title).tag(option)
              }
            }
            .pickerStyle(.segmented)
            .fixedSize()
          }
#if !os(tvOS) && !os(visionOS)
          // The segmented control is its own capsule: no toolbar glass around it, or it
          // reads as a capsule in a capsule (Sasha, 2026-12-06).
          .sharedBackgroundVisibility(.hidden)
#endif
        }
      }
      .task {
        cardMenu.bind(errorHandler: errorHandler)
        await load()
      }
      .task { await cardMenu.refreshFolders() }
      .continueWatchingChanges(
        removed: { id in
          guard (serials + movies).contains(where: { $0.id == id }) else { return }
          withAnimation {
            serials.removeAll { $0.id == id }
            movies.removeAll { $0.id == id }
          }
        },
        invalidated: { Task { await load() } }
      )
      .mediaCardNewFolderAlert(cardMenu)
  }

  /// Pull-to-refresh: the watching lists again, not the copy cached a minute ago.
  private func reloadFromServer() async {
    WatchingListCache.shared.invalidate()
    await load()
  }

  @ViewBuilder
  private var content: some View {
    let hasAny = !(serials.isEmpty && movies.isEmpty)
    if !hasAny && isLoading {
      LoadingIndicatorView()
    } else if !hasAny && loadFailed {
      UnavailableView(title: "Couldn't Load",
                      systemImage: "wifi.exclamationmark",
                      message: loadError?.userFacingMessage ?? "Check your connection and try again.".localized,
                      retryTitle: "Try Again",
                      onRetry: { Task { await load() } })
    } else if cards.isEmpty {
      UnavailableView(title: "Library_EmptyContinue",
                      systemImage: "play.circle",
                      message: "Library_EmptyContinueMessage".localized)
    } else {
      MediaCardsListView(
        cards: cards,
        onLoadMoreContent: { _ in },
        navigationLinkProvider: { card in
          Route.detailsById(card.itemID)
        },
        onPlay: { card in
          cardMenu.play(card, navigation: navigationState)
        },
        contextMenuProvider: { card in
          MediaCardContextMenus.entries(
            for: card,
            surface: .shelf,
            menu: cardMenu,
            pushRoute: { navigationState.push($0) },
            openURL: { openURL($0) },
            isContinueWatchingStyle: true,
            onPlay: { cardMenu.play(card, navigation: navigationState) }
          )
        }
      )
    }
  }

  private func load() async {
    isLoading = serials.isEmpty && movies.isEmpty
    do {
      (serials, movies) = try await catalog.unfinishedCards()
      loadFailed = false
      loadError = nil
    } catch {
      loadError = error
      loadFailed = serials.isEmpty && movies.isEmpty
    }
    isLoading = false
  }

  static func make(context: AppContextProtocol,
                   authState: AuthState,
                   errorHandler: ErrorHandler,
                   kind: Binding<MediaKindFilter>? = nil) -> UnfinishedListView {
    UnfinishedListView(
      catalog: HomeCatalog(itemsService: context.contentService,
                           authState: authState,
                           errorHandler: errorHandler,
                           watchesHome: false),
      kind: kind)
  }
}

/// Continue Watching past the sideways cap: the same ranking, on its own page.
struct ContinueWatchingListView: View {
  @Environment(NavigationState.self) var navigationState
  @Environment(ErrorHandler.self) var errorHandler
  @Environment(\.openURL) private var openURL
  @StateObject private var catalog: HomeCatalog
  @StateObject private var cardMenu = MediaCardMenuCoordinator()
  @State private var cards: [MediaCard] = []
  @State private var isLoading = true
  @State private var loadFailed = false
  @State private var loadError: Error?

  init(catalog: @autoclosure @escaping () -> HomeCatalog) {
    _catalog = StateObject(wrappedValue: catalog())
  }

  var body: some View {
    content
      .pullToRefresh { await reloadFromServer() }
      .platformNavigationTitle("Continue Watching")
      .background(Color.Piratic.background)
      .task {
        cardMenu.bind(errorHandler: errorHandler)
        await load()
      }
      .task { await cardMenu.refreshFolders() }
      .continueWatchingChanges(
        removed: { id in
          guard cards.contains(where: { $0.id == id }) else { return }
          withAnimation { cards.removeAll { $0.id == id } }
        },
        invalidated: { Task { await load() } }
      )
      .mediaCardNewFolderAlert(cardMenu)
  }

  /// Pull-to-refresh: the watching lists again, not the copy cached a minute ago.
  private func reloadFromServer() async {
    WatchingListCache.shared.invalidate()
    await load()
  }

  @ViewBuilder
  private var content: some View {
    if cards.isEmpty && isLoading {
      LoadingIndicatorView()
    } else if cards.isEmpty && loadFailed {
      UnavailableView(title: "Couldn't Load",
                      systemImage: "wifi.exclamationmark",
                      message: loadError?.userFacingMessage ?? "Check your connection and try again.".localized,
                      retryTitle: "Try Again",
                      onRetry: { Task { await load() } })
    } else if cards.isEmpty {
      UnavailableView(title: "No Results", systemImage: "rectangle.stack")
    } else {
      MediaCardsListView(
        cards: cards,
        onLoadMoreContent: { _ in },
        navigationLinkProvider: { card in
          Route.detailsById(card.itemID)
        },
        onPlay: { card in
          cardMenu.play(card, navigation: navigationState)
        },
        contextMenuProvider: { card in
          MediaCardContextMenus.entries(
            for: card,
            surface: .shelf,
            menu: cardMenu,
            pushRoute: { navigationState.push($0) },
            openURL: { openURL($0) },
            isContinueWatchingStyle: true,
            onPlay: { cardMenu.play(card, navigation: navigationState) }
          )
        }
      )
    }
  }

  private func load() async {
    isLoading = cards.isEmpty
    do {
      cards = try await catalog.expandedContinueWatching()
      loadFailed = false
      loadError = nil
      isLoading = false
    } catch {
      loadError = error
      loadFailed = cards.isEmpty
      isLoading = false
    }
  }

  static func make(context: AppContextProtocol,
                   authState: AuthState,
                   errorHandler: ErrorHandler) -> ContinueWatchingListView {
    ContinueWatchingListView(
      catalog: HomeCatalog(itemsService: context.contentService,
                           authState: authState,
                           errorHandler: errorHandler,
                           watchesHome: false))
  }
}

private extension View {
  /// The «Продолжить» pages keep their own copy of the list (a longer cut than Home's
  /// row), so they follow the same two signals Home's row does: a card taken off by a
  /// menu anywhere (drop it now, no request) and a watch mark that reached the server
  /// (load again; not while the player is up — progress must not refetch shelves).
  func continueWatchingChanges(removed: @escaping (Int) -> Void,
                               invalidated: @escaping () -> Void) -> some View {
    onReceive(NotificationCenter.default.publisher(for: .continueWatchingCardRemoved)) { note in
      guard let id = note.userInfo?[ContentStore.removedCardIDKey] as? Int else { return }
      removed(id)
    }
    .onReceive(NotificationCenter.default.publisher(for: .contentStoreDidInvalidateWatch)) { _ in
      guard PlaybackSession.shared.currentManager == nil else { return }
      invalidated()
    }
  }
}

/// A guest page's TMDB row (no source connected) opened as its own grid, page after page
/// of the same list — the row header's «see all» (Sasha, 2026-12-04). Cards and the title
/// page they open are the row's own (`HomeCatalog.guestEntry`).
struct GuestListView: View {
  let path: String
  let title: String
  let coming: Bool

  @Environment(NavigationState.self) private var navigationState
  @Environment(\.openURL) private var openURL
  @State private var cards: [MediaCard] = []
  @State private var items: [Int: MediaItem] = [:]
  @State private var nextPage = 1
  @State private var isLoading = false
  @State private var loadFailed = false
  @State private var reachedEnd = false
  /// Hosts Change Images for the cards' menus (admin only).
  @StateObject private var cardMenu = MediaCardMenuCoordinator()

  /// TMDB serves at most 500 pages; a grid nobody scrolls that far needs far fewer.
  private static let lastPage = 20
  /// «Скоро»: the most awaited 60 of TMDB's films still to come (20 a page); further down
  /// TMDB's popularity is noise (2026-12-04: festival shorts led the grid).
  private static let comingPages = 3

  /// Posters or rows, the one switch every listing shares (`MediaGridLayout`).
  @AppStorage(MediaGridLayout.storageKey) private var layoutRaw = MediaGridLayout.posters.rawValue
  @AppStorage(GuestListItemSort.storageKey) private var sort = GuestListItemSort.listOrder
  @AppStorage(GuestListItemSort.descendingKey) private var descending = false

  var body: some View {
    content
      .platformNavigationTitle(title)
      .background(Color.Piratic.background)
#if !os(tvOS)
      // As a kino.pub collection's page: View (posters / list), then Sort.
      .toolbar {
        ToolbarItem(placement: .primaryAction) { LibraryViewOptionsMenu() }
        // TMDB's trending / popular / top lists come in their own order only: no Sort.
        if offeredSorts.count > 1 {
          ToolbarItem(placement: .primaryAction) { sortMenu }
        }
      }
      .catalogGridChrome()
#endif
      .task { if cards.isEmpty { await loadNext() } }
      // TMDB's discover sorts on the server (Sasha, 2026-12-06: loading every page and
      // sorting here made the grid jump until the last one, then a giant list): another
      // order is another list, from its first page.
      .onChange(of: serverPath) {
        cards = []
        items = [:]
        nextPage = 1
        reachedEnd = false
        loadFailed = false
        Task {
          // A page of the old order still on its way gives up when it lands (`loadNext`).
          while isLoading { try? await Task.sleep(for: .milliseconds(100)) }
          await loadNext()
        }
      }
      // The worker's own lists are short (a franchise, a curator's list): sorted here,
      // they load whole first and show once, in order (`shownCards`).
      // Keyed by the failure too: a successful retry starts the loop again.
      .task(id: "\(effectiveSort.rawValue)|\(loadFailed)") {
        guard sorting == .device, effectiveSort != .listOrder else { return }
        while !reachedEnd && !loadFailed && !Task.isCancelled {
          if isLoading { try? await Task.sleep(for: .milliseconds(200)); continue }
          await loadNext()
        }
      }
      .mediaCardNewFolderAlert(cardMenu)
  }

#if !os(tvOS)
  private var sortMenu: some View {
    Menu {
      SortMenuSections(fields: offeredSorts,
                       field: Binding(get: { effectiveSort }, set: { sort = $0; descending = $0.prefersDescending }),
                       descending: $descending,
                       titleKey: \.titleKey,
                       descendingTitleKey: \.descendingTitleKey,
                       ascendingTitleKey: \.ascendingTitleKey,
                       hasDirection: { $0 != .listOrder })
    } label: {
      Label("Sort_By", systemImage: "arrow.up.arrow.down")
        .labelStyle(.iconOnly)
    }
    .help(Text("Sort_By"))
  }
#endif

  /// The loaded cards in the chosen order; the list's own order is the source's.
  private var shownCards: [MediaCard] {
    // Sorted on the server, or the list's own order: as it came.
    guard sorting == .device else { return cards }
    let ordered: [MediaCard]
    switch effectiveSort {
    case .listOrder:
      // No direction, as Podcasts' «Manual»: the source's order as it is.
      return cards
    case .title:
      ordered = cards.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    case .year:
      ordered = cards.sorted { ($0.year ?? 0) < ($1.year ?? 0) }
    case .rating:
      ordered = cards.sorted { ($0.scores.tmdb ?? 0) < ($1.scores.tmdb ?? 0) }
    }
    return descending ? ordered.reversed() : ordered
  }

  private var sorting: GuestListItemSort.Source { .of(path: path, coming: coming) }

  /// The orders this list can really be shown in (`GuestListItemSort.Source`).
  /// tvOS draws no Sort here, so a choice made on another device does not reorder it.
  private var offeredSorts: [GuestListItemSort] {
#if os(tvOS)
    []
#else
    sorting.offered
#endif
  }

  /// The stored order, where this list offers it (the choice is shared by every guest
  /// list); the list's own order where it does not.
  private var effectiveSort: GuestListItemSort {
    offeredSorts.contains(sort) ? sort : .listOrder
  }

  /// The list as asked of TMDB: discover's own `sort_by` for the chosen order.
  private var serverPath: String {
    guard sorting == .server else { return path }
    return GuestListItemSort.serverPath(path, sort: effectiveSort, descending: descending)
  }

  /// A list sorted here shows nothing until it is whole: no grid that jumps as each
  /// page lands in the middle of it.
  private var waitsForWholeList: Bool {
    sorting == .device && effectiveSort != .listOrder && !reachedEnd && !loadFailed
  }

  @ViewBuilder
  private var content: some View {
    if (cards.isEmpty && (isLoading || (!loadFailed && !reachedEnd))) || waitsForWholeList {
      LoadingIndicatorView()
    } else if cards.isEmpty && loadFailed {
      UnavailableView(title: "Couldn't Load",
                      systemImage: "wifi.exclamationmark",
                      message: "Check your connection and try again.".localized,
                      retryTitle: "Try Again",
                      onRetry: { Task { await loadNext() } })
    } else if cards.isEmpty {
      UnavailableView(title: "No Results", systemImage: "rectangle.stack")
    } else if MediaGridLayout.resolved(from: layoutRaw) == .list {
      let shown = shownCards
      let cardsByID = Dictionary(shown.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
      ContentItemsListView(
        items: .constant(shown.compactMap { items[$0.id] }),
        onLoadMoreContent: { item in
          guard item.id == shown.last?.id else { return }
          Task { await loadNext() }
        },
        navigationLinkProvider: { item in Route.details(item) },
        contextMenuProvider: { item in
          guard let card = cardsByID[item.id] else { return [] }
          return MediaCardContextMenus.externalEntries(
            for: card,
            menu: cardMenu,
            onGoToTitle: { navigationState.push(.details(item)) },
            openURL: { openURL($0) })
        },
        pagination: pagination,
        onRetryPagination: { Task { await loadNext() } },
        // The rows keep the cards' TMDB scores and dates.
        rowCard: { item in cardsByID[item.id] ?? MediaCard(item) }
      ) { EmptyView() }
    } else {
      let shown = shownCards
      MediaCardsListView(
        cards: shown,
        onLoadMoreContent: { card in
          guard card.id == shown.last?.id else { return }
          Task { await loadNext() }
        },
        navigationLinkProvider: { card in
          items[card.id].map { Route.details($0) } ?? Route.detailsById(card.id)
        },
        // As on the guest rows: the title's page and its pictures' URLs.
        contextMenuProvider: { card in
          MediaCardContextMenus.externalEntries(
            for: card,
            menu: cardMenu,
            onGoToTitle: { if let item = items[card.id] { navigationState.push(.details(item)) } },
            openURL: { openURL($0) })
        },
        pagination: pagination,
        onRetryPagination: { Task { await loadNext() } }
      )
    }
  }

  private var pagination: PaginationState {
    if isLoading && !cards.isEmpty { return PaginationState(phase: .loading, loadedCount: cards.count) }
    if loadFailed { return PaginationState(phase: .failed, loadedCount: cards.count) }
    if reachedEnd { return PaginationState(phase: .complete, loadedCount: cards.count) }
    return .idle
  }

  private func loadNext() async {
    guard !isLoading, !reachedEnd else { return }
    let metadata = AppContext.shared.metadataService
    guard let lookup = metadata.catalogTitles else {
      loadFailed = true
      return
    }
    isLoading = true
    defer { isLoading = false }
    if coming {
      await loadComing(lookup, images: metadata.images)
      return
    }
    let list = serverPath
    while nextPage <= Self.lastPage {
      guard let page = await lookup.tmdbList(list, page: nextPage) else {
        guard list == serverPath else { return }
        loadFailed = true
        return
      }
      // The order changed while this page was on its way: it belongs to the old list.
      guard list == serverPath else { return }
      loadFailed = false
      nextPage += 1
      if page.isEmpty { break }
      let seen = Set(cards.map(\.id))
      let fresh = HomeCatalog.guestShown(page, coming: false)
        .map { HomeCatalog.guestEntry($0, images: metadata.images) }
        .filter { !seen.contains($0.card.id) }
      for entry in fresh { items[entry.card.id] = entry.item }
      cards += fresh.map(\.card)
      // A short page is the last (a franchise, a list's tail): no empty page asked after it.
      if page.count < 20 { break }
      if !fresh.isEmpty { return }
    }
    reachedEnd = true
  }

  /// «Скоро»: the list is by popularity, so the first pages are the films people wait
  /// for and the tail is obscure. Those pages at once, then one order by day, soonest
  /// first — a page at a time sorted only each page, and all of them took ~10 s.
  private func loadComing(_ lookup: CatalogTitlesClient, images: TitleImageRoute) async {
    let list = path
    let pages = await withTaskGroup(of: (Int, [CatalogTitlesClient.ListTitle]?).self) { group in
      for number in 1...Self.comingPages {
        group.addTask { (number, await lookup.tmdbList(list, page: number)) }
      }
      var out: [Int: [CatalogTitlesClient.ListTitle]] = [:]
      for await (number, titles) in group { out[number] = titles ?? [] }
      return out
    }
    let titles = (1...Self.comingPages).flatMap { pages[$0] ?? [] }
    guard !titles.isEmpty else {
      loadFailed = true
      return
    }
    loadFailed = false
    var seen = Set<Int>()
    let entries = HomeCatalog.guestShown(titles, coming: true)
      .map { HomeCatalog.guestEntry($0, images: images) }
      .filter { seen.insert($0.card.id).inserted }
    for entry in entries { items[entry.card.id] = entry.item }
    cards = entries.map(\.card)
    reachedEnd = true
  }
}

/// How an opened guest list orders what it has loaded (its Sort menu). The list's own
/// order first: a franchise in story order, a curator's ranking.
enum GuestListItemSort: String, CaseIterable, Hashable {
  case listOrder
  case title
  case year
  case rating

  static let storageKey = "guestList.sort"
  static let descendingKey = "guestList.sortDescending"

  var titleKey: String {
    switch self {
    case .listOrder: return "Sort_ListOrder"
    case .title: return "Sort_Title"
    case .year: return "Sort_Year"
    case .rating: return "Sort_TMDBRating"
    }
  }
  var descendingTitleKey: String {
    switch self {
    case .title: return "Sort_ZtoA"
    case .year: return "Sort_LatestFirst"
    default: return "Sort_HighToLow"
    }
  }
  var ascendingTitleKey: String {
    switch self {
    case .title: return "Sort_AtoZ"
    case .year: return "Sort_EarliestFirst"
    default: return "Sort_LowToHigh"
    }
  }
  var prefersDescending: Bool { self == .year || self == .rating }

  /// Where a list's order can come from — only orders that really work are offered
  /// (Sasha, 2026-12-06).
  enum Source: Equatable {
    /// TMDB's discover: `sort_by` on the server, page after page as before. No
    /// «Название»: a whole genre from «0» to «Я» is a list nobody reads.
    case server
    /// The worker's own lists (`v1/lists/…`: franchises, Trakt, Кинопаб's copies) are
    /// short: loaded whole, sorted here.
    case device
    /// TMDB's trending / popular / top rated / now playing and «Скоро»: one order.
    case none

    static func of(path: String, coming: Bool) -> Source {
      if coming { return .none }
      if path.hasPrefix("discover/") { return .server }
      if path.hasPrefix("v1/lists/") { return .device }
      return .none
    }

    var offered: [GuestListItemSort] {
      switch self {
      case .server: return [.listOrder, .year, .rating]
      case .device: return GuestListItemSort.allCases
      case .none: return []
      }
    }
  }

  /// A discover list with the order's own `sort_by`: release date up to today (no
  /// announced films with no date or poster ahead of the released), rating among titles
  /// with enough votes (a single 10 is not a top). The list's own order is the path.
  static func serverPath(_ path: String, sort: GuestListItemSort, descending: Bool,
                         today: Date = Date()) -> String {
    guard sort != .listOrder else { return path }
    let parts = path.split(separator: "?", maxSplits: 1).map(String.init)
    let route = parts[0]
    var query = parts.count == 2 ? parts[1].split(separator: "&").map(String.init) : []
    func value(_ key: String) -> String? {
      query.first { $0.hasPrefix(key + "=") }.map { String($0.dropFirst(key.count + 1)) }
    }
    func set(_ key: String, _ newValue: String) {
      query.removeAll { $0.hasPrefix(key + "=") }
      query.append("\(key)=\(newValue)")
    }
    func atLeast(_ key: String, _ floor: Int) {
      if let current = value(key).flatMap(Int.init), current >= floor { return }
      set(key, String(floor))
    }
    let direction = descending ? "desc" : "asc"
    switch sort {
    case .year:
      let field = route == "discover/tv" ? "first_air_date" : "primary_release_date"
      set("sort_by", "\(field).\(direction)")
      if value("\(field).lte") == nil { set("\(field).lte", dayString(today)) }
      atLeast("vote_count.gte", 20)
    case .rating:
      set("sort_by", "vote_average.\(direction)")
      atLeast("vote_count.gte", 100)
    case .title, .listOrder:
      return path
    }
    return route + "?" + query.joined(separator: "&")
  }

  private static func dayString(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.string(from: date)
  }
}
