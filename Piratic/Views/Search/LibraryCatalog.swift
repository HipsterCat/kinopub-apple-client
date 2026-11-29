//
//  LibraryCatalog.swift
//  Piratic
//

import Foundation
import Combine
import KinoPubBackend
import PiraticUI
import PiraticLogging
import OSLog

/// The Search tab's listing: a search when there is a query, the filtered catalog
/// otherwise. Both feed the same paginated grid.
///
/// # How a query actually reaches the server
///
/// Read this before touching anything in the search path — the pieces live in four
/// files and the order they wake up in is load-bearing.
///
/// **Two endpoints, one grid.** `isSearching` (a non-blank `query`) picks
/// `/v1/items/search?q=`; otherwise it is `/v1/items` with `filter`. There is no third
/// mode. If results look like an arbitrary catalogue rather than the query, the query
/// never arrived and this fell through to the filtered branch — that is the failure to
/// look for first, not a ranking problem on the server. The genre / country requests
/// you see beside it are `loadPickerData()`, which runs for the filter pickers on the
/// first page and is unrelated to searching.
///
/// **Where the text comes from is not the same on every platform.**
/// - iOS / iPadOS: `.searchable` in `SearchView` with
///   `.navigationBarDrawer(displayMode: .always)` so the field is under the large title
///   without a pull-down (tvOS fallback path keeps `.automatic`). Bound to `@State`.
/// - macOS: the field is in the *window toolbar* (`macToolbarSearch`), bound to
///   `NavigationState.macSearchFieldText`, and it exists on every tab — including tabs
///   where `SearchView` is not mounted at all. Typing there is what mounts it.
///
/// **The macOS trap, and why this init takes a query.** `SearchView` reads the field
/// through `onChange`, which by definition only fires for changes made *after* the view
/// is on screen. The user's text is already in the toolbar field before the search
/// surface mounts, so on the first frame `query` was empty, `.task` called `load()`,
/// and the grid filled with the unfiltered catalogue — for every entry, Return
/// included. Only the *next* keystroke reached it. Hence `query:` here: the catalog is
/// born already searching, before `subscribe()` can see the value, so no duplicate
/// refresh is queued behind the first load either.
///
/// **The debounce is not the entry point.** `subscribe()` gives `$query` 0.5 s and then
/// refreshes, which handles typing into an already-mounted view. It cannot start a
/// search on a view that does not exist. Mounting is
/// `NavigationState.beginToolbarSearchIfNeeded()`, on the first non-blank character.
@MainActor
class LibraryCatalog: ObservableObject {
  /// Where the results were scrolled to, for coming back to the section.
  let scrollMemory = ScrollMemory()

  @Published public var items: [MediaItem] = []
  /// True while the first page is on its way. Starts `true` so Search can paint
  /// its placeholder grid on the first frame; paging further down never sets it.
  @Published public private(set) var isLoading: Bool = true
  /// True after the first page fails — the grid has nothing to show, so the view
  /// swaps to a retry state.
  @Published public private(set) var loadFailed: Bool = false
  /// The failure behind `loadFailed`, so the retry state can say what actually went wrong.
  @Published public private(set) var loadError: Error?
  /// True when a page past the first failed — loaded items stay on screen and the
  /// grid offers an inline retry at the bottom instead of swapping to an error screen.
  @Published public private(set) var paginationFailed: Bool = false
  /// A page past the first is in flight — the first page has its own loading state.
  @Published public private(set) var isLoadingMore: Bool = false

  /// What the grid footer should say.
  public var paginationState: PaginationState {
    if isLoadingMore { return PaginationState(phase: .loading, loadedCount: items.count) }
    if paginationFailed { return PaginationState(phase: .failed, loadedCount: items.count) }
    guard let pagination, pagination.current >= pagination.total else { return .idle }
    return PaginationState(phase: .complete, loadedCount: items.count)
  }
  /// Another page exists and nothing stands in the way of asking for it — the grid
  /// ends on a skeleton row and a spinner rather than a ragged last row.
  var hasMorePages: Bool {
    guard !paginationFailed, let pagination else { return false }
    return pagination.current < pagination.total
  }
  @Published public var query: String = ""
  static let pageSize = 20
  @Published public var filter: LibraryFilter = LibraryFilter()
  /// Each loaded title's type, for filing results by kind — `MediaItem.type` is a string.
  var itemTypes: [Int: MediaType] {
    Dictionary(items.compactMap { item in MediaType(rawValue: item.type).map { (item.id, $0) } },
               uniquingKeysWith: { first, _ in first })
  }
  /// Titles only, cast only, directors only — `nil` searches all three.
  @Published public private(set) var searchField: SearchItemsRequest.Field?
  /// Titles that matched only via `field=cast` / `field=director` — mined for people
  /// chips, never shown as title hits (a «Madison» director must not pretend the film
  /// title matched). Cleared on every non-search load.
  @Published public private(set) var creditSearchItems: [MediaItem] = []
  /// Shorter text is not a search: the listing stays the catalog and the field only
  /// offers completions. tvOS search waits for 3 characters; elsewhere any text counts.
  let minimumQueryLength: Int
  /// Where the filter row's picks are kept between launches (the query never is).
  private let savedFilterKey: String?
  /// "Everywhere" as titles + directors + cast, three requests merged: without `field`
  /// the server matches titles only ("табак" → 2 titles; `field=cast` → 112), and it
  /// takes one field per request (a comma list is read as one; 2026-09-26).
  private let searchesEveryField: Bool

  /// Picker contents, loaded once the user is authorized.
  @Published public private(set) var genres: [MediaGenre] = []
  @Published public private(set) var countries: [Country] = []
  @Published public private(set) var pagination: Pagination?
  private var authState: AuthState
  private var errorHandler: ErrorHandler
  private var itemsService: VideoContentService
  private var bag = Set<AnyCancellable>()
  private var isFetching = false
  /// Bumped on every first-page load / refresh. Completions whose generation is
  /// no longer current must not replace items or clear loading state.
  private var loadGeneration = 0
  /// The in-flight first-page or pagination task — cancelled when a newer
  /// first-page load starts, so two overlapping `refresh()` / `.task` loads
  /// cannot paint a stale grid.
  private var inFlight: Task<Void, Never>?
  /// When the painted listing was last fetched. Coming back to Search after
  /// `staleAfter` silently refetches; tests write this to age the page.
  var lastLoadedAt: Date?

  /// How long a painted Search listing is trusted before coming back is worth
  /// a silent refetch. Re-entering the tab always revalidates.
  static let staleAfter: TimeInterval = 5 * 60

  var isStale: Bool {
    guard let lastLoadedAt else { return true }
    return Date().timeIntervalSince(lastLoadedAt) > Self.staleAfter
  }

  var isSearching: Bool { !searchQuery.isEmpty }

  /// The text sent to the server — empty below `minimumQueryLength`.
  var searchQuery: String {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.count >= minimumQueryLength ? trimmed : ""
  }

  /// `query` is for the surface that already holds the user's text when this is built
  /// — the macOS toolbar field. Assigned before `subscribe()` on purpose: `$query`
  /// emits its current value to a new subscriber, and `dropFirst()` there swallows
  /// exactly that, so seeding costs no extra refresh. See the type's doc comment.
  init(itemsService: VideoContentService,
       authState: AuthState,
       errorHandler: ErrorHandler,
       filter: LibraryFilter = LibraryFilter(),
       query: String = "",
       minimumQueryLength: Int = 1,
       savedFilterKey: String? = nil,
       searchesEveryField: Bool = false) {
    self.itemsService = itemsService
    self.authState = authState
    self.errorHandler = errorHandler
    self.minimumQueryLength = minimumQueryLength
    self.savedFilterKey = savedFilterKey
    self.searchesEveryField = searchesEveryField
#if DEBUG
    // UI tests start from a clean filter row unless a test is about the saving itself.
    let arguments = ProcessInfo.processInfo.arguments
    if let savedFilterKey, arguments.contains("-ui-testing"), !arguments.contains("-PIRATICKeepSearchFilter") {
      UserDefaults.standard.removeObject(forKey: savedFilterKey)
    }
#endif
    if let savedFilterKey,
       let data = UserDefaults.standard.data(forKey: savedFilterKey),
       let saved = try? JSONDecoder().decode(LibraryFilter.Saved.self, from: data) {
      self.filter = LibraryFilter(saved: saved)
    } else {
      self.filter = filter
    }
    self.query = query
    subscribe()
  }

  // MARK: - Loading

  func load() async {
    await beginLoad(reset: pagination == nil)
  }

  /// Background revalidation: keep what is on screen, never a loading state, and
  /// only replace the listing when the first page actually changed. `force` is
  /// pull-to-refresh / filter change / empty — tab re-entry uses `force: false`
  /// and waits for `staleAfter` (~5 min).
  func revalidate(force: Bool = false) async {
    if items.isEmpty {
      await load()
      return
    }
    guard force || isStale else { return }
    guard !isFetching else { return }
    await beginLoad(reset: false, silent: true)
  }

  /// Starts a load generation. First-page work cancels whatever was in flight so a
  /// chip change cannot be overwritten by the `.task` that started first. Later
  /// pages still coalesce on `isFetching`. Silent revalidation does not clear the
  /// grid or raise `isLoading`.
  private func beginLoad(reset: Bool, silent: Bool = false) async {
    guard authState.userState == .authorized else {
      isLoading = false
      subscribeForAuth()
      return
    }

    let isFirstPage = silent || reset || pagination == nil
    if !isFirstPage {
      guard !isFetching else { return }
    }
    if silent {
      guard !isFetching, !items.isEmpty else { return }
    }

    loadGeneration += 1
    let generation = loadGeneration
    inFlight?.cancel()

    if reset, !silent {
      isLoading = true
      loadFailed = false
      loadError = nil
      paginationFailed = false
      items = []
      pagination = nil
      errorHandler.reset()
    }

    let task = Task { [weak self] in
      guard let self else { return }
      await self.runLoad(generation: generation, isFirstPage: isFirstPage, silent: silent)
    }
    inFlight = task
    await task.value
  }

  private func runLoad(generation: Int, isFirstPage: Bool, silent: Bool = false) async {
    isFetching = true
    isLoadingMore = !isFirstPage
    if isFirstPage, !silent { isLoading = true }

    defer {
      if generation == loadGeneration {
        isFetching = false
        isLoadingMore = false
        if !silent { isLoading = false }
        inFlight = nil
      }
    }

    // A person's credits take the full filter bar like any catalog, so their pickers
    // load too — the genre list is scoped to the credits' type below. Silent
    // revalidation leaves the pickers as they are: they are chrome, not the listing.
    if !silent, (genres.isEmpty || countries.isEmpty) {
      await loadPickerData()
      guard generation == loadGeneration, !Task.isCancelled else { return }
    }

    do {
      // Page 1 stated, 20 a page — the server's default page is 50, more than a screen
      // of results needs before the next page is asked for. Silent revalidation is
      // always page 1, even when later pages are already painted.
      let page = silent ? 1 : (pagination.map { $0.current + 1 } ?? 1)
      let data: PaginatedData<MediaItem>
      if isSearching {
        // Search takes the catalog's filters and sort (verified live 2026-09-25).
        // tvOS still keeps type-only + relevance while typing; phone/Mac expose the
        // same Filters / Sort chrome as the browse listing.
#if os(tvOS)
        let searchFilter = filter.searchSubset
        let searchSort: MediaSortOrder? = nil
#else
        let searchFilter = filter
        let searchSort: MediaSortOrder? = filter.sort
#endif
        if searchField == nil, searchesEveryField {
          let query = searchQuery
          async let titles = itemsService.search(query: query, filter: searchFilter, sort: searchSort,
                                                 field: .title, page: page, perPage: Self.pageSize)
          async let directors = itemsService.search(query: query, filter: searchFilter, sort: searchSort,
                                                    field: .director, page: page, perPage: Self.pageSize)
          async let cast = itemsService.search(query: query, filter: searchFilter, sort: searchSort,
                                               field: .cast, page: page, perPage: Self.pageSize)
          let titlePage = try await titles
          let directorPage = try await directors
          let castPage = try await cast
          // Title grid = title-field hits only. Cast/director hits feed people chips via
          // `creditSearchItems` so substring noise in credits is not painted as a title match.
          let titleIDs = Set(titlePage.items.map(\.id))
          let creditOnly = (directorPage.items + castPage.items).filter { !titleIDs.contains($0.id) }
          if isFirstPage || silent {
            creditSearchItems = creditOnly
          } else {
            var seen = Set(creditSearchItems.map(\.id))
            creditSearchItems.append(contentsOf: creditOnly.filter { seen.insert($0.id).inserted })
          }
          data = titlePage
        } else {
          creditSearchItems = []
          data = try await itemsService.search(query: searchQuery, filter: searchFilter, sort: searchSort,
                                               field: searchField, page: page, perPage: Self.pageSize)
        }
      } else {
        creditSearchItems = []
        // A person page may carry several Kinopub spellings (kino.pub credit + English +
        // TMDB also_known_as). One name per request — merge page 1 of each.
        if let person = filter.person, person.queryNames.count > 1, page == 1 {
          data = try await fetchPersonFilmography(person: person, filter: filter)
        } else {
          data = try await itemsService.fetchItems(filter: filter, page: page, perPage: Self.pageSize)
        }
      }
      guard generation == loadGeneration, !Task.isCancelled else { return }
      handle(data, isFirstPage: isFirstPage, silent: silent)
      loadFailed = false
      loadError = nil
      paginationFailed = false
    } catch is CancellationError {
      return
    } catch let error as URLError where error.code == .cancelled {
      return
    } catch {
      guard generation == loadGeneration, !Task.isCancelled else { return }
      if silent {
        Logger.app.debug("Search silent refresh failed, keeping loaded items: \(error)")
        return
      }
      if isFirstPage {
        items = []
        loadFailed = true
        loadError = error
        Logger.app.error("Library first page fetch failed: \(error)")
      } else {
        paginationFailed = true
        Logger.app.debug("Library page fetch failed, keeping loaded items: \(error)")
        errorHandler.setError(error)
      }
    }
  }

  /// Retries the page that failed — the grid and its scroll position stay as they are.
  func retryPagination() {
    paginationFailed = false
    Task { await load() }
  }

  /// Ensure a title the viewer navigated from is in the filmography list (first).
  func ensureSeedItem(_ item: MediaItem) {
    guard !items.contains(where: { $0.id == item.id }) else { return }
    items.insert(item, at: 0)
  }

  /// One `/v1/items` request per spelling — commas match nothing on `cast` / `director`.
  /// Newest-year sort is applied by the server on each page; we keep first-seen order
  /// across spellings so a kino.pub credit spelling's hits lead.
  private func fetchPersonFilmography(person: MediaPerson,
                                      filter: LibraryFilter) async throws -> PaginatedData<MediaItem> {
    var seen = Set<Int>()
    var merged: [MediaItem] = []
    var pagination: Pagination?
    // Cap alternate spellings — each is a full listing request.
    for name in person.queryNames.prefix(4) {
      var attempt = filter
      attempt.person = MediaPerson(name: name,
                                   role: person.role,
                                   photoURL: person.photoURL,
                                   tmdbPersonId: person.tmdbPersonId,
                                   catalogNames: [name],
                                   sourceItemID: person.sourceItemID)
      let page = try await itemsService.fetchItems(filter: attempt, page: 1, perPage: Self.pageSize)
      if pagination == nil { pagination = page.pagination }
      for item in page.items where seen.insert(item.id).inserted {
        merged.append(item)
      }
      // A non-empty first spelling is enough for paging; further names only fill gaps.
      if !merged.isEmpty, name == person.preferredCatalogName { break }
    }
    let pages = max(pagination?.total ?? 1, 1)
    return PaginatedData(
      items: merged,
      pagination: Pagination(total: pages, current: 1, perpage: Self.pageSize)
    )
  }

  /// Pickers are chrome: if they fail the listing still works, so this never raises.
  private func loadPickerData() async {
    // kino.pub's public config first: genres labelled by set in its own order, and
    // countries in its popularity order (docs/providers/kinopub/references.md). The API
    // lists are the fallback. A single-type catalog keeps only that type's genre set.
    if let config = await KinoPubConfig.load() {
      let kind = filter.contentType?.genreKind
      genres = config.genres.filter { kind == nil || $0.kind == kind }
      countries = config.countries
      return
    }
    async let genresTask = try? itemsService.fetchGenres(for: filter.contentType).items
    async let countriesTask = try? itemsService.fetchCountries().items
    genres = (await genresTask ?? []).sorted { $0.title < $1.title }
    countries = CountryPopularity.sorted(await countriesTask ?? [])
  }

  /// The 3D encoding of a film is its own kino.pub entry, so a listing can carry the same
  /// film twice. A person's credits get one card per film (any copies); search and the
  /// library grid fold only a 3D copy into its flat card (`collapsing3DCopies`), keeping the
  /// 3D one in a list filtered to 3D — the title page offers the other as a version
  /// (docs/engineering/film-copies.md). Collapsing runs over everything loaded so far,
  /// since the second copy of a film can land a page later.
  private func handle(_ data: PaginatedData<MediaItem>, isFirstPage: Bool, silent: Bool = false) {
    // Pages overlap: the server's order is not stable between requests, and a title on
    // page 1 came back on page 2 (a diffable snapshot aborts on a repeated id — seen
    // with `finished=0`, 20 a page, 2026-09-26). The first copy stays.
    if silent {
      var seen = Set<Int>()
      let fresh = data.items.filter { seen.insert($0.id).inserted }
      applySilent(fresh, pagination: data.pagination)
      return
    }
    var seen = isFirstPage ? Set<Int>() : Set(items.map(\.id))
    let fresh = data.items.filter { seen.insert($0.id).inserted }
    let loaded = isFirstPage ? fresh : items + fresh
    items = collapsingCopies(loaded)
    foldedCopies = loaded.count - items.count
    pagination = data.pagination
    lastLoadedAt = Date()
  }

  /// Cards folded into another copy of their film so far — the server's total counts them,
  /// «Найдено 11» over ten cards does not.
  private var foldedCopies = 0

  private func collapsingCopies(_ list: [MediaItem]) -> [MediaItem] {
    if filter.person != nil && !isSearching { return list.collapsingFilmVariants() }
    let wants3D = filter.contentType == .threeD || filter.contentTypes == [.threeD]
    return list.collapsing3DCopies(preferring3D: wants3D)
  }

  /// Keep extra pages when page 1 is still the same prefix; splice updated facts in
  /// place; only replace the listing when membership or order changed.
  private func applySilent(_ fresh: [MediaItem], pagination newPagination: Pagination) {
    let incoming = collapsingCopies(fresh)
    let prefix = Array(items.prefix(incoming.count))
    if incoming.isEmpty {
      if !items.isEmpty {
        items = incoming
        pagination = newPagination
      }
    } else if prefix.map(\.id) == incoming.map(\.id) {
      if prefix != incoming {
        items = incoming + Array(items.dropFirst(incoming.count))
      }
    } else {
      items = incoming
      foldedCopies = fresh.count - incoming.count
      pagination = newPagination
    }
    lastLoadedAt = Date()
  }

  func loadMoreContent(after item: MediaItem) {
    guard let pagination else { return }
    // O(1) by id — never firstIndex(of:), which deep-compares MediaItem.
    guard CatalogLoadMore.isThresholdItem(item, in: items),
          pagination.current < pagination.total else {
      return
    }
    Task { await load() }
  }

  func refresh() async {
    await beginLoad(reset: true)
  }

#if DEBUG
  /// Skip `KinoPubConfig` on the first test load so the listing fetch is what we time.
  func seedPickersForTesting() {
    if genres.isEmpty { genres = [MediaGenre(id: 1, title: "Drama", kind: .movie)] }
    if countries.isEmpty { countries = [Country(id: 1, title: "USA")] }
  }
#endif

  // MARK: - Filter changes

  func applyExternalFilter(_ filter: LibraryFilter) {
    query = ""
    self.filter = filter
    genres = []
    Task { await refresh() }
  }

  func update(_ transform: (inout LibraryFilter) -> Void) {
    var updated = filter
    transform(&updated)
    guard updated != filter else { return }
    let previous = filter
    let typeChanged = updated.contentType != previous.contentType
      || updated.contentTypes != previous.contentTypes
    let genresWereTouched = updated.genreIDs != previous.genreIDs
      || updated.genreID != previous.genreID
    filter = updated
    // Genres are per content type. Reload the picker list on type change.
    // Wipe genre picks only when the transform didn't set them (live type
    // change); Filter & Sort ✓ applies a whole draft that may keep picks.
    if typeChanged {
      genres = []
      if !genresWereTouched {
        self.filter.genreID = nil
        self.filter.genreIDs = []
      }
    }
    Task { await refresh() }
  }

  func updateSearchField(_ field: SearchItemsRequest.Field?) {
    guard field != searchField else { return }
    searchField = field
    guard isSearching else { return }
    Task { await refresh() }
  }

  func clearFilters() {
    guard filter.hasActiveFilters else { return }
    // The person scope is the page itself, not a filter — clearing keeps it.
    filter = LibraryFilter(sort: filter.sort,
                           sortDescending: filter.sortDescending,
                           person: filter.person)
    genres = []
    Task { await refresh() }
  }

  /// Result count for catalog chrome: prefers the server's `total_items`.
  var resultCount: Int? {
    guard let pagination else {
      return items.isEmpty ? nil : items.count
    }
    let total = pagination.resultCount(loadedItemCount: items.count)
    return pagination.totalItems == nil ? total : max(items.count, total - foldedCopies)
  }

  // MARK: - Subscriptions

  private func subscribe() {
    if let savedFilterKey {
      $filter
        .dropFirst()
        .removeDuplicates()
        .sink { filter in
          guard let data = try? JSONEncoder().encode(filter.saved) else { return }
          UserDefaults.standard.set(data, forKey: savedFilterKey)
        }.store(in: &bag)
    }
    // A search starts at `minimumQueryLength`; the letters before it, and edits that
    // keep it below, reload nothing.
    $query
      .dropFirst()
      .map { [minimumQueryLength] text in
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count >= minimumQueryLength ? trimmed : ""
      }
      .removeDuplicates()
      .debounce(for: .seconds(0.5), scheduler: DispatchQueue.main)
      .sink { [weak self] text in
        // Where to look is per search: a cleared field starts the next one everywhere.
        if text.isEmpty { self?.searchField = nil }
        Task { await self?.refresh() }
      }.store(in: &bag)
  }

  private func subscribeForAuth() {
    authState.$userState.filter { $0 == .authorized }
      .first()
      .removeDuplicates()
      .sink { [weak self] _ in
        Task { await self?.refresh() }
      }.store(in: &bag)
  }
}
