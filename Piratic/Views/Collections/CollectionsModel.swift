//
//  CollectionsModel.swift
//  Piratic
//

import Foundation
import KinoPubBackend
import PiraticMedia
import PiraticUI
import OSLog
import PiraticLogging
import Combine
import SwiftUI

/// The full collections browser: every curated collection (`GET /v1/collections`, all
/// pages, most viewed first). The first page shows at once; the rest follow in the
/// background, since the category grouping needs the whole list. What each collection
/// holds (its covers, its count) comes per card from `CollectionPreviewStore`.
@MainActor
class CollectionsModel: ObservableObject {

  @Published public private(set) var collections: [Collection] = []
  @Published public private(set) var isLoaded: Bool = false
  @Published public private(set) var loadFailed: Bool = false
  @Published public private(set) var loadError: Error?
  @Published public private(set) var paginationError: Bool = false
  /// A page past the first is in flight. Published so the list footer can say so —
  /// `isFetchingMore` below is the reentrancy guard and stays private.
  @Published public private(set) var isLoadingMore: Bool = false
  /// Sort only (the catalog's Sort menu, `LibrarySortMenu`): the fields `/v1/collections`
  /// sorts on. Most viewed first, as the page always opened.
  @Published public private(set) var filter = LibraryFilter(sort: .views)

  /// What the list footer should say.
  var paginationState: PaginationState {
    if isLoadingMore { return PaginationState(phase: .loading, loadedCount: collections.count) }
    if paginationError { return PaginationState(phase: .failed, loadedCount: collections.count) }
    guard let pagination, pagination.current >= pagination.total else { return .idle }
    return PaginationState(phase: .complete, loadedCount: collections.count)
  }

  /// More pages to come: the tvOS grid tops its last row up with skeleton tiles and asks
  /// for the next page near its end. Still true after a failed page, so reaching the end
  /// again retries it (the TV grid has no footer Retry button).
  var hasMorePages: Bool {
    guard let pagination else { return false }
    return pagination.current < pagination.total
  }

  private var authState: AuthState
  private var errorHandler: ErrorHandler
  private(set) var collectionsService: CollectionsService
  private var pagination: Pagination?
  private var isFetchingMore = false
  private var bag = Set<AnyCancellable>()

  init(collectionsService: CollectionsService,
       authState: AuthState,
       errorHandler: ErrorHandler) {
    self.collectionsService = collectionsService
    self.authState = authState
    self.errorHandler = errorHandler
    CollectionPreviewStore.shared.warmUp()
  }

  func fetch() async {
    guard authState.userState == .authorized else {
      subscribeForAuth()
      return
    }
    // The page's own `.task` and the grouping task both call this at launch: the second
    // joins the first request, so a late duplicate first page can't land after the
    // all-pages loop and cut the list back to page one.
    if let firstPageTask { return await firstPageTask.value }
    guard !isLoaded else { return }
    let task = Task { await loadFirstPage() }
    firstPageTask = task
    await task.value
    firstPageTask = nil
  }

  private var firstPageTask: Task<Void, Never>?

  func refresh() async {
    errorHandler.reset()
    isLoaded = false
    pagination = nil
    collections = []
    paginationError = false
    generation += 1
    shownState = nil
    await loadFirstPage()
    if wantsAllPages { await loadAllPages() }
  }

  /// Fires from the list's last row appearing — pages in more collections.
  func loadMoreIfNeeded(after collection: Collection) {
    guard collection.id == collections.last?.id,
          let pagination, pagination.current < pagination.total,
          !isFetchingMore else { return }
    Task { await fetchNextPage() }
  }

  func retryPagination() {
    guard !isFetchingMore else { return }
    Task {
      await fetchNextPage()
      // Grouped, the sections need the rest too: Retry picks the whole drain back up.
      if wantsAllPages { await loadAllPages() }
    }
  }

  private func loadFirstPage() async {
    let requested = generation
    do {
      let data = try await collectionsService.fetchCollections(page: nil, sort: filter.sortAPIValue,
                                                               perpage: Self.pageSize)
      // A newer sort or refresh started meanwhile: its answer wins, not this one.
      guard requested == generation else { return }
      pagination = data.pagination
      collections = data.collections
      loadFailed = false
      loadError = nil
      paginationError = false
    } catch {
      guard requested == generation else { return }
      Logger.app.debug("fetch collections error: \(error)")
      loadFailed = true
      loadError = error
    }
    isLoaded = true
  }

  // MARK: - Sort

  /// A new order is a new list from the server, from its first page.
  func update(_ transform: (inout LibraryFilter) -> Void) {
    var updated = filter
    transform(&updated)
    guard updated.sort != filter.sort || updated.sortDescending != filter.sortDescending else { return }
    // The state of the cards on screen: kept from the first of overlapping sorts, so a
    // failed second sort doesn't restore the first one's pending filter and empty cursor.
    if shownState == nil {
      shownState = ShownState(filter: filter, pagination: pagination, paginationError: paginationError)
    }
    filter.sort = updated.sort
    filter.sortDescending = updated.sortDescending
    // The cards stay until the reordered first page replaces them: no empty page between.
    generation += 1
    sortTask?.cancel()
    // Cleared now, not in the task: a queued next-page fetch must not pair the old
    // cursor with the new order.
    pagination = nil
    paginationError = false
    let requested = generation
    sortTask = Task {
      await loadFirstPage()
      // The new order didn't come and the old cards are still up: put the old order and
      // its cursor back, so the menu matches the cards and paging/Retry keep working.
      guard requested == generation else { return }
      let shown = shownState
      shownState = nil
      if loadFailed, !collections.isEmpty, let shown {
        filter = shown.filter
        pagination = shown.pagination
        paginationError = shown.paginationError
        loadFailed = false
        if let loadError { errorHandler.setError(loadError) }
        // A grouped drain the sort interrupted picks up from the restored cursor.
        if wantsAllPages, !Task.isCancelled { await loadAllPages() }
        return
      }
      if wantsAllPages, !Task.isCancelled { await loadAllPages() }
    }
  }

  /// The category sections want the whole list; a re-sort or refresh fetches it again.
  /// Follows the grouping toggle, so the ungrouped page goes back to paging on scroll.
  private var wantsAllPages = false

  /// Bumped by every re-sort and refresh; a page answer from an older one is dropped,
  /// so a slow response can't put the previous order back or append to the new one.
  private var generation = 0
  private var sortTask: Task<Void, Never>?
  private struct ShownState {
    let filter: LibraryFilter
    let pagination: Pagination?
    let paginationError: Bool
  }
  /// What the visible cards were loaded with, while a re-sort is pending.
  private var shownState: ShownState?

  /// The grouping toggle: category sections need every collection.
  func setGroupsByCategory(_ grouped: Bool) async {
    wantsAllPages = grouped
    guard grouped else { return }
    await fetch()
    await loadAllPages()
  }

  func clearFilters() {
    update {
      $0.sort = .views
      $0.sortDescending = true
    }
  }

  /// ~600 collections at 100 a page: a handful of requests, one after another.
  private static let pageSize = 100

  /// The rest of the list, so the category sections are whole — only for that grouping:
  /// by popularity the grid pages in as it scrolls, and opening the page costs one
  /// request, not six (Sasha, 2026-12-03: lag at the start). Stops at the first error;
  /// the footer's Retry picks up from there.
  private func loadAllPages() async {
    // `wantsAllPages` each turn: turning grouping off stops a drain a sort or refresh started.
    while wantsAllPages, let pagination, pagination.current < pagination.total, !paginationError,
          !Task.isCancelled {
      // A page already in flight (scroll paging, an older sort): wait for it, don't spin —
      // `fetchNextPage` returns at once then, and the loop would hold the main actor.
      if isFetchingMore {
        try? await Task.sleep(for: .milliseconds(100))
        continue
      }
      await fetchNextPage()
    }
  }

  /// Collections in kpapp's categories, in kpapp's order; the ones the snapshot does not
  /// list (newer than it) close the page under «Другие».
  var categorySections: [(category: CollectionCategory, collections: [Collection])] {
    var byCategory: [String: [Collection]] = [:]
    var uncategorised: [Collection] = []
    for collection in collections {
      if let category = CollectionCategory.containing(collectionID: collection.id) {
        byCategory[category.id, default: []].append(collection)
      } else {
        uncategorised.append(collection)
      }
    }
    var sections: [(CollectionCategory, [Collection])] = []
    for category in CollectionCategory.catalog {
      var members = byCategory[category.id] ?? []
      if category.id == CollectionCategory.catalog.last?.id { members += uncategorised }
      if !members.isEmpty { sections.append((category, members)) }
    }
    return sections
  }

  private func fetchNextPage() async {
    guard let pagination, !isFetchingMore else { return }
    isFetchingMore = true
    isLoadingMore = true
    defer { isLoadingMore = false }
    defer { isFetchingMore = false }
    let requested = generation
    do {
      let data = try await collectionsService.fetchCollections(page: pagination.current + 1,
                                                               sort: filter.sortAPIValue,
                                                               perpage: Self.pageSize)
      guard requested == generation else { return }
      // A page that doesn't move the cursor would have the all-pages loop ask for it forever.
      if let next = data.pagination, next.current <= pagination.current {
        paginationError = true
        return
      }
      self.pagination = data.pagination
      collections.append(contentsOf: data.collections)
      paginationError = false
    } catch {
      guard requested == generation else { return }
      Logger.app.debug("fetch more collections error: \(error)")
      paginationError = true
      errorHandler.setError(error)
    }
  }

  private func subscribeForAuth() {
    authState.$userState.filter({ $0 == .authorized })
      .first()
      .removeDuplicates()
      .sink { [weak self] _ in
        Task { [weak self] in
          guard let self else { return }
          await self.fetch()
          // Grouped cards opened before sign-in: their drain had no cursor to start from.
          if self.wantsAllPages { await self.loadAllPages() }
        }
      }.store(in: &bag)
  }
}

/// Shared mapping from curated `Collection` metadata → poster `MediaCard` used by
/// Home's preview row and the full Collections grid.
enum CollectionMediaCard {

  static func make(from collection: Collection) -> MediaCard {
    MediaCard(
      id: collection.id,
      posterURL: collection.posters?.medium
        ?? collection.posters?.big
        ?? collection.posters?.small
        ?? "",
      title: collection.displayTitle,
      subtitle: updatedSubtitle(from: collection.updated),
      opensCollection: true,
      captionStats: captionStats(for: collection)
    )
  }

  /// Route payload for a collection cover — id + title are enough for detail; the
  /// screen refetches `/v1/collections/view` for the full item list.
  static func routeCollection(from card: MediaCard) -> Collection {
    Collection(
      id: card.id,
      title: card.title,
      posters: Collection.Posters(small: card.posterURL, medium: card.posterURL, big: card.posterURL)
    )
  }

  private static func captionStats(for collection: Collection) -> [MediaCardCaptionStat] {
    var stats: [MediaCardCaptionStat] = []
//    if let watchers = collection.watchers, watchers > 0 {
//      stats.append(MediaCardCaptionStat(systemImage: "person.2.fill", value: compact(watchers)))
//    }
    if let views = collection.views, views > 0 {
      stats.append(MediaCardCaptionStat(systemImage: "eye.fill", value: compact(views)))
    }
    return stats
  }

  private static func updatedSubtitle(from timestamp: Int?) -> String? {
    guard let timestamp, timestamp > 0 else { return nil }
    let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
    return date.formattedForDisplay(.init(date: .abbreviated, time: .omitted, locale: AppLanguage.lookupLocale))
  }

  /// Compact count, e.g. 12_345 → "12.3k". Always Latin `k` / `M`.
  private static func compact(_ value: Int) -> String {
    CompactCountFormat.string(value)
  }
}

extension CollectionsModel: FilterBarDriver {
  var genres: [MediaGenre] { [] }
  var countries: [Country] { [] }
  /// What `/v1/collections` sorts on.
  var sortOrders: [MediaSortOrder] { [.views, .watchers, .recentlyUpdated, .recentlyAdded, .title] }
}

// MARK: - Layout

/// How the Collections page draws the collections (Sasha, 2026-12-03). The cards are the
/// new look; the list is the page as it was, kept as a mode (rule: the old variant stays,
/// the new one beside it).
enum CollectionsLayout: String, CaseIterable, Identifiable {
  /// Horizontal cards with a fan of each collection's covers.
  case cards
  /// Each collection a shelf of its own titles.
  case shelves
  /// Name and counts, one row each — the page before the cards.
  case list

  var id: String { rawValue }
  static let storageKey = "collections.layout"

  var titleKey: LocalizedStringKey {
    switch self {
    case .cards: return "Collections_LayoutCards"
    case .shelves: return "Collections_LayoutShelves"
    case .list: return "List"
    }
  }

  /// `titleKey` as a string, for UIKit menus (the tvOS View chip).
  var titleString: String {
    switch self {
    case .cards: return "Collections_LayoutCards".localized
    case .shelves: return "Collections_LayoutShelves".localized
    case .list: return "List".localized
    }
  }

  var systemImage: String {
    switch self {
    case .cards: return "rectangle.grid.2x2"
    case .shelves: return "rectangle.split.1x2"
    case .list: return "list.bullet"
    }
  }
}

/// Whether the page is cut into a section per kpapp category (one checkmark item in the
/// View menu, Sasha 2026-12-03); off, the collections run in the chosen sort.
enum CollectionsGrouping {
  static let storageKey = "collections.groupsByCategory"
}

// MARK: - What a collection holds

/// A collection's size and its first titles: what a card fans and a shelf shows.
struct CollectionPreview: Codable, Equatable, Sendable {
  /// The collection's `updated` when this was fetched: a collection that changed since
  /// is fetched again, one that did not never is.
  let updated: Int?
  let count: Int
  /// The first titles in the curator's order, as many as a shelf shows.
  let cards: [MediaCard]
}

/// Fetches `/v1/collections/view` once per collection and keeps the answer, in memory
/// and on disk, keyed by the collection's id and checked against its `updated` — so a
/// page of cards costs a request per collection only the first time, or after the
/// curator edited it. A few at a time, so scrolling a grid does not fire fifty at once.
///
/// Later the worker can hand out the same previews for every user (Asana); this store
/// then reads from it first.
@MainActor
final class CollectionPreviewStore {
  static let shared = CollectionPreviewStore()

  /// A shelf's worth: more than a card needs, few enough to keep the file small.
  static let keptCards = 20
  private static let maxConcurrent = 4

  private var previews: [Int: CollectionPreview] = [:]
  /// A request for an older revision of the collection is not joined by a newer one.
  private struct InFlightKey: Hashable { let id: Int; let updated: Int? }
  private var inFlight: [InFlightKey: Task<CollectionPreview?, Never>] = [:]
  private var running = 0
  private var waiters: [CheckedContinuation<Void, Never>] = []
  private var loadedFromDisk = false
  /// The file decoded off the main thread, started when the store is first touched: a
  /// few hundred previews decoded synchronously in the first card's init was a hitch.
  private let diskLoad: Task<[Int: CollectionPreview], Never>

  private init() {
    let url = Self.fileURL
    diskLoad = Task.detached(priority: .userInitiated) {
      guard let url, let data = try? Data(contentsOf: url),
            let decoded = try? JSONDecoder().decode([Int: CollectionPreview].self, from: data)
      else { return [:] }
      return decoded
    }
  }

  /// Starts reading the file now, so it is ready by the time the first cards ask.
  func warmUp() {}
  private var saveTask: Task<Void, Never>?

  private static var fileURL: URL? {
    FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
      .appendingPathComponent("collection-previews-v1.json")
  }

  /// What is already known, without a request — the first frame of a card scrolled back to.
  func cached(_ collection: Collection) -> CollectionPreview? {
    guard let preview = previews[collection.id] else { return nil }
    return preview.updated == collection.updated || collection.updated == nil ? preview : nil
  }

  func preview(for collection: Collection,
               service: CollectionsService) async -> CollectionPreview? {
    await loadFromDiskIfNeeded()
    if let cached = cached(collection) { return cached }
    let key = InFlightKey(id: collection.id, updated: collection.updated)
    if let task = inFlight[key] { return await task.value }
    let task = Task<CollectionPreview?, Never> { [weak self] in
      guard let self else { return nil }
      await self.acquire()
      defer { self.release() }
      guard !Task.isCancelled else { return nil }
      do {
        let (fetched, items) = try await service.fetchCollection(id: collection.id)
        let preview = CollectionPreview(updated: collection.updated ?? fetched.updated,
                                        count: items.count,
                                        cards: items.prefix(Self.keptCards).map(MediaCard.init))
        self.store(preview, id: collection.id)
        return preview
      } catch {
        Logger.app.debug("collection preview \(collection.id) error: \(error)")
        return nil
      }
    }
    inFlight[key] = task
    let result = await task.value
    inFlight[key] = nil
    return result
  }

  private func acquire() async {
    if running < Self.maxConcurrent {
      running += 1
      return
    }
    await withCheckedContinuation { waiters.append($0) }
  }

  private func release() {
    if waiters.isEmpty {
      running -= 1
    } else {
      waiters.removeFirst().resume()
    }
  }

  private func store(_ preview: CollectionPreview, id: Int) {
    previews[id] = preview
    scheduleSave()
  }

  private func loadFromDiskIfNeeded() async {
    guard !loadedFromDisk else { return }
    let decoded = await diskLoad.value
    guard !loadedFromDisk else { return }
    loadedFromDisk = true
    previews.merge(decoded) { current, _ in current }
  }

  /// One write a couple of seconds after the last answer, off the main thread.
  private func scheduleSave() {
    saveTask?.cancel()
    saveTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(2))
      guard !Task.isCancelled, let self, let url = Self.fileURL else { return }
      let snapshot = self.previews
      await Task.detached(priority: .utility) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: url, options: .atomic)
      }.value
    }
  }
}

// MARK: - Custom covers

/// A collection's own cover, made by hand, in place of the fan (Sasha, 2026-12-03: a
/// Marvel logo…). An image set in the asset catalog named by the collection's id:
///
/// - `collection-logo-<id>` — a transparent mark, drawn whole on the card's plate;
/// - `collection-art-<id>` — a 16:9 picture that fills the card.
///
/// The id is the one in the collection's kino.pub link (`/collections/<id>`). Adding a
/// cover is dropping the image into `Assets.xcassets › CollectionCovers`; nothing else.
enum CollectionCoverArt {
  static func cover(for id: Int) -> CollectionCover? {
    if let image = image(named: "collection-art-\(id)") { return .art(image) }
    if let image = image(named: "collection-logo-\(id)") { return .logo(image) }
    return nil
  }

  private static func image(named name: String) -> Image? {
#if os(macOS)
    NSImage(named: name).map(Image.init(nsImage:))
#else
    UIImage(named: name).map(Image.init(uiImage:))
#endif
  }
}

// MARK: - Collection page header covers

/// The picture of a collection page's header (`PageBannerHeader`) when it is not the
/// list's own (Sasha, 2026-12-06: «чтобы туда можно было картинку добавить»). In order:
///
/// 1. one the person chose on this device (the header's context menu, «Выбрать обложку…»),
///    kept in Application Support › CollectionHeaders;
/// 2. an image set in the asset catalog, `collection-header-<key>` — `collection-header-
///    collection-86311` for TMDB's «Мстители» — and for a Кинопаб collection its card's
///    `collection-art-<id>` (`CollectionCoverArt`).
///
/// `key` is the list's path after `v1/lists/` with `/` as `-` (`collection-86311`,
/// `trakt-123`, `kinopub-45`); any other list's path made safe for a file name.
@MainActor
@Observable
final class CollectionHeaderCovers {
  static let shared = CollectionHeaderCovers()

  /// Pictures read once per key; `nil` stored as a miss.
  @ObservationIgnored private var loaded: [String: Image?] = [:]
  /// Bumped on every change, so the headers that read a key draw again.
  private var revision = 0

  static func key(for path: String) -> String {
    let trimmed = path.hasPrefix("v1/lists/") ? String(path.dropFirst("v1/lists/".count)) : path
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
    return String(trimmed.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
  }

  func image(for key: String) -> Image? {
    _ = revision
    if let cached = loaded[key] { return cached }
    let image = ownImage(for: key) ?? Self.assetImage(for: key)
    loaded[key] = image
    return image
  }

  func hasOwnCover(for key: String) -> Bool {
    _ = revision
    return FileManager.default.fileExists(atPath: fileURL(for: key).path)
  }

  func setCover(_ data: Data, for key: String) {
    guard Self.platformImage(data) != nil else { return }
    let url = fileURL(for: key)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? data.write(to: url, options: .atomic)
    loaded[key] = nil
    revision += 1
  }

  func removeCover(for key: String) {
    try? FileManager.default.removeItem(at: fileURL(for: key))
    loaded[key] = nil
    revision += 1
  }

  private func ownImage(for key: String) -> Image? {
    guard let data = try? Data(contentsOf: fileURL(for: key)) else { return nil }
    return Self.platformImage(data)
  }

  private func fileURL(for key: String) -> URL {
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    return base.appending(path: "CollectionHeaders", directoryHint: .isDirectory).appending(path: key)
  }

  private static func assetImage(for key: String) -> Image? {
    if let image = named("collection-header-\(key)") { return image }
    if key.hasPrefix("kinopub-"), let id = Int(key.dropFirst("kinopub-".count)) {
      return named("collection-art-\(id)")
    }
    return nil
  }

  private static func named(_ name: String) -> Image? {
#if os(macOS)
    NSImage(named: name).map(Image.init(nsImage:))
#else
    UIImage(named: name).map(Image.init(uiImage:))
#endif
  }

  private static func platformImage(_ data: Data) -> Image? {
#if os(macOS)
    NSImage(data: data).map(Image.init(nsImage:))
#else
    UIImage(data: data).map(Image.init(uiImage:))
#endif
  }
}
