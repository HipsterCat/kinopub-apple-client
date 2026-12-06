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
#if os(macOS)
  /// Off where the page is a column beside its own list (Genres): the name is the
  /// column's heading, with a hairline under it, as Music's Artists (Sasha, 2026-12-01).
  @Environment(\.macLargePageTitleInToolbar) private var titleInToolbar
#endif

  init(title: String, catalog: @autoclosure @escaping () -> FilteredShelfCatalog) {
    self.title = title
    _catalog = StateObject(wrappedValue: catalog())
  }

  /// The page names itself in its column, not in the window toolbar.
  private var headsColumn: Bool {
#if os(macOS)
    !titleInToolbar
#else
    false
#endif
  }

  var body: some View {
    @Bindable var errorHandler = errorHandler
    titled(content.pullToRefresh { await catalog.reload() })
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
      ) {
        if headsColumn {
          PaneHeading(Text(verbatim: title))
        }
      }
      // Inside Anime or a genre's page every cover would say it: the caption names the
      // next genre, as the TV catalog does («2026 Фэнтези», not «2026 Аниме-сериал»).
      .environment(\.catalogCaptionOmittedGenreIDs, catalog.filter.captionOmittedGenreIDs)
    }
  }

  /// The toolbar's title sits at the window's leading edge, over the genre list beside
  /// this column: a column page leaves it blank and heads itself.
  @ViewBuilder
  private func titled<Content: View>(_ content: Content) -> some View {
    if headsColumn {
      content.navigationTitle(Text(verbatim: ""))
    } else {
      content.platformNavigationTitle(title)
    }
  }

  static func make(filter: LibraryFilter,
                   title: String,
                   context: AppContextProtocol,
                   authState: AuthState,
                   errorHandler: ErrorHandler) -> FilteredShelfView {
    FilteredShelfView(
      title: title,
      catalog: FilteredShelfCatalog(filter: filter,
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
  private let itemsService: VideoContentService
  private let errorHandler: ErrorHandler
  private let perPage: Int
  private var isFetching = false

  var paginationState: PaginationState {
    if isLoadingMore { return PaginationState(phase: .loading, loadedCount: items.count) }
    if paginationFailed { return PaginationState(phase: .failed, loadedCount: items.count) }
    guard let pagination, pagination.current >= pagination.total else { return .idle }
    return PaginationState(phase: .complete, loadedCount: items.count)
  }

  init(filter: LibraryFilter, itemsService: VideoContentService, errorHandler: ErrorHandler) {
    self.filter = filter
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
      let data = try await itemsService.fetchItems(filter: filter, page: page, perPage: perPage)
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
        errorHandler.setError(error)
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
          cardMenu.play(card) { navigationState.push($0) }
        },
        contextMenuProvider: { card in
          MediaCardContextMenus.entries(
            for: card,
            surface: .shelf,
            menu: cardMenu,
            pushRoute: { navigationState.push($0) },
            openURL: { openURL($0) },
            isContinueWatchingStyle: true,
            includePlay: true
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
          cardMenu.play(card) { navigationState.push($0) }
        },
        contextMenuProvider: { card in
          MediaCardContextMenus.entries(
            for: card,
            surface: .shelf,
            menu: cardMenu,
            pushRoute: { navigationState.push($0) },
            openURL: { openURL($0) },
            isContinueWatchingStyle: true,
            includePlay: true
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
  /// What the list says about itself on its first page: the header's picture and words
  /// (a TMDB collection's), and the whole list's size.
  @State private var listInfo: CatalogTitlesClient.ListInfo?
  @State private var itemCount: Int?
  /// The first titles' TMDB keys: their backdrops are the header's picture when the list
  /// has none of its own.
  @State private var bannerKeys: [String] = []
  @State private var bannerBackdropPaths: [String] = []
#if !os(tvOS)
  @State private var pageWidth: CGFloat = 0
  /// How far the toolbar / bar reaches over the page's top.
  @State private var topChromeInset: CGFloat = 0
  /// The header has gone under the toolbar: the toolbar gets its title and backing back.
  @State private var bannerPast = false
  @State private var showsCoverImporter = false
  private let covers = CollectionHeaderCovers.shared
#endif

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
    page
      .background(Color.Piratic.background)
#if !os(tvOS)
      // As a kino.pub collection's page: View (posters / list), then Sort.
      .toolbar {
        ToolbarItem(placement: .primaryAction) { LibraryViewOptionsMenu() }
        ToolbarItem(placement: .primaryAction) { sortMenu }
      }
      .catalogGridChrome()
#endif
      .task { if cards.isEmpty { await loadNext() } }
      // Any order but the list's own needs the whole list (≤ 20 pages): a sorted page
      // would otherwise end on a card that stays last and never asks for more.
      // Keyed by the failure too: a successful retry starts the loop again.
      .task(id: "\(sort.rawValue)|\(loadFailed)") {
        guard sort != .listOrder else { return }
        while !reachedEnd && !loadFailed && !Task.isCancelled {
          if isLoading { try? await Task.sleep(for: .milliseconds(200)); continue }
          await loadNext()
        }
      }
      .mediaCardNewFolderAlert(cardMenu)
  }

  /// The page with its header and title chrome: a list of the worker's own («Подборки») or
  /// a genre runs its picture band up under the toolbar, Apple's genre / channel page;
  /// anything else is the plain titled grid.
  @ViewBuilder
  private var page: some View {
#if os(tvOS)
    content
#else
    if hasBanner {
      content
        // No header yet (loading, empty): the plain titled toolbar.
        .modifier(BannerPageChrome(title: title, isPast: bannerPast || cards.isEmpty))
        .ignoresSafeArea(edges: .top)
        // Measured on the full-window frame, which overlaps the bars by exactly this much.
        .onGeometryChange(for: CGFloat.self, of: { $0.safeAreaInsets.top }) { inset in
          if abs(inset - topChromeInset) > 0.5 { topChromeInset = inset }
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width in
          if abs(width - pageWidth) > 0.5 { pageWidth = width }
        }
        .onScrollGeometryChange(for: Bool.self) { geometry in
          let height = bannerHeight
          return height > 0 && geometry.contentOffset.y + geometry.contentInsets.top >= height - topChromeInset
        } action: { _, past in
          if past != bannerPast { bannerPast = past }
        }
        .fileImporter(isPresented: $showsCoverImporter, allowedContentTypes: [.image]) { result in
          guard case .success(let url) = result else { return }
          let scoped = url.startAccessingSecurityScopedResource()
          defer { if scoped { url.stopAccessingSecurityScopedResource() } }
          if let data = try? Data(contentsOf: url) {
            withAnimation { covers.setCover(data, for: coverKey) }
          }
        }
    } else {
      content
        .platformNavigationTitle(title)
    }
#endif
  }

#if !os(tvOS)
  /// The worker's own lists («Подборки»: franchises, Trakt, Кинопаб) and genre lists get
  /// the picture header; trending rows' «see all» and «Скоро» stay plain grids.
  private var hasBanner: Bool {
    !coming && (isWorkerList || path.contains("with_genres="))
  }

  private var bannerHeight: CGFloat {
    pageWidth > 0 ? PageBannerHeader<EmptyView>.height(width: pageWidth, topInset: topChromeInset) : 0
  }

  /// The custom cover's name: the list's path after `v1/lists/`, `collection-86311`, or the
  /// genre list's path.
  private var coverKey: String { CollectionHeaderCovers.key(for: path) }

  /// What the band says under the name: the kind of list and its size, «Франшиза · 6 фильмов».
  private var bannerSubtitle: String? {
    var parts: [String] = []
    if let kind = listKindLabel { parts.append(kind) }
    if let count = itemCount ?? (reachedEnd ? cards.count : nil), count > 0 {
      let films = !cards.isEmpty && cards.allSatisfy { !$0.isSeries }
      parts.append(films
                   ? String(localized: "Collection.MovieCount \(count)")
                   : String(localized: "Collection.TitleCount \(count)"))
    }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  private var listKindLabel: String? {
    guard isWorkerList else { return nil }
    let source = path.dropFirst("v1/lists/".count).split(separator: "/").first.map(String.init)
    switch source {
    case "collection": return "Collection.Kind.Franchise".localized
    case "trakt": return "Collection.Kind.TraktList".localized
    case "kinopub": return "Collection.Kind.Kinopub".localized
    default: return "Collection.Kind.List".localized
    }
  }

  /// The list's own backdrop first (a TMDB collection's), then its first titles': the
  /// worker's textless backdrop by TMDB id, TMDB's own as the last rung.
  private var bannerURLs: [URL] {
    let images = AppContext.shared.metadataService.images
    var urls: [URL] = []
    if let own = listInfo?.backdrop_path,
       let url = TMDBImageURL.url(path: own, size: .backdropW1280, proxyBase: images.baseURL) {
      urls.append(url)
    }
    for key in bannerKeys.prefix(2) {
      if let url = images.url(.backdrop, tmdb: key, width: Self.bannerPixelWidth) { urls.append(url) }
    }
    for path in bannerBackdropPaths.prefix(1) {
      if let url = TMDBImageURL.url(path: path, size: .backdropW1280, proxyBase: images.baseURL) { urls.append(url) }
    }
    return urls
  }

  /// The band is the page's width; a wide window draws it near 2000 px.
  private static let bannerPixelWidth = 1920

  private func banner(inset: CGFloat) -> some View {
    PageBannerHeader(title: listInfo?.name.flatMap { $0.isEmpty ? nil : $0 } ?? title,
                     subtitle: bannerSubtitle,
                     urls: bannerURLs,
                     image: covers.image(for: coverKey),
                     height: bannerHeight,
                     topInset: topChromeInset,
                     inset: inset) {
      Button("Collection.Cover.Choose") { showsCoverImporter = true }
      if covers.hasOwnCover(for: coverKey) {
        Button("Collection.Cover.Reset") { withAnimation { covers.removeCover(for: coverKey) } }
      }
    }
    .animation(.default, value: bannerSubtitle)
  }

  /// The header for the grid / list: only on a banner page, and once the page is measured.
  private var gridHeader: ((CGFloat) -> AnyView)? {
    guard hasBanner, bannerHeight > 0 else { return nil }
    return { inset in AnyView(banner(inset: inset)) }
  }

  private var sortMenu: some View {
    Menu {
      SortMenuSections(fields: GuestListItemSort.allCases,
                       field: Binding(get: { sort }, set: { sort = $0; descending = $0.prefersDescending }),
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
  /// One of the worker's own lists: a curated list whose count includes its films still
  /// to come, so it shows them too (dated), where TMDB's charts show only what is out.
  private var isWorkerList: Bool { path.hasPrefix("v1/lists/") }

  private var shownCards: [MediaCard] {
    let ordered: [MediaCard]
    switch sort {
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

  @ViewBuilder
  private var content: some View {
    if cards.isEmpty && (isLoading || (!loadFailed && !reachedEnd)) {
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
      ) {
#if !os(tvOS)
        if let gridHeader { ListHeaderInset { gridHeader($0) } }
#endif
      }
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
        onRetryPagination: { Task { await loadNext() } },
        header: headerForGrid
      )
    }
  }

  private var headerForGrid: ((CGFloat) -> AnyView)? {
#if os(tvOS)
    nil
#else
    gridHeader
#endif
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
    while nextPage <= Self.lastPage {
      guard let listPage = await lookup.tmdbListPage(path, page: nextPage) else {
        loadFailed = true
        return
      }
      let page = listPage.titles
      loadFailed = false
      if nextPage == 1 {
        listInfo = listPage.info
        itemCount = listPage.itemCount
        let released = page.filter { $0.isReleased() }
        bannerKeys = (released.isEmpty ? page : released).map(\.key)
        bannerBackdropPaths = (released.isEmpty ? page : released).compactMap(\.backdropPath)
      }
      nextPage += 1
      if page.isEmpty { break }
      let seen = Set(cards.map(\.id))
      // The worker's own lists whole, films to come included: their card counts them
      // («Всего 6» for «Мстители», 4 out and 2 coming), so the page shows the same six
      // (Sasha, 2026-12-06: «6??»). TMDB's charts keep only what is out.
      let fresh = (isWorkerList ? page : HomeCatalog.guestShown(page, coming: false))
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

#if !os(tvOS)
/// A list's header drawn at the list's own leading margin, which `ContentItemsListView`
/// publishes for its header (`shelfGridInset`).
private struct ListHeaderInset<Header: View>: View {
  @ViewBuilder let header: (CGFloat) -> Header
  @Environment(\.shelfGridInset) private var inset

  var body: some View { header(inset) }
}

/// The toolbar (Mac) or bar (iPhone, iPad) of a page whose picture header runs up under
/// it, as the title page's: bare over the picture — no title, no backing, no scroll edge —
/// and the system's own, with the page's name, once the picture has gone under it. Reads
/// one flag, so only this modifier re-runs when the header crosses.
private struct BannerPageChrome: ViewModifier {
  let title: String
  let isPast: Bool

  func body(content: Content) -> some View {
#if os(macOS)
    content
      // An inner page: no Settings gear (Sasha, 2026-12-06).
      .preference(key: MacHidesSettingsGearKey.self, value: true)
      .navigationTitle(isPast ? title : "")
      .scrollEdgeEffectStyle(.soft, for: .top)
      .scrollEdgeEffectHidden(!isPast, for: .top)
      // A hidden toolbar background took the scroll edge with it: hidden over the
      // picture only.
      .toolbarBackgroundVisibility(isPast ? .automatic : .hidden, for: .windowToolbar)
#else
    // The title is always set (the Back menu lists it) and only taken off the bar over
    // the picture; a blank one drew a lone «.».
    content
      .navigationTitle(title)
      .toolbarTitleDisplayMode(.inline)
      .toolbar(removing: isPast ? nil : .title)
      .scrollEdgeEffectHidden(!isPast, for: .top)
      .toolbarBackgroundVisibility(isPast ? .automatic : .hidden, for: .navigationBar)
#endif
  }
}
#endif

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
}
