//
//  ContentStore.swift
//  Piratic
//

import Foundation
import KinoPubBackend
import PiraticMedia
import PiraticUI
import OSLog
import PiraticLogging
import Synchronization

/// Owns Home/Library rows so views stop re-fetching them on every tab switch. Views
/// read `cards(_:)` synchronously (paints instantly, even offline); callers kick
/// `refreshIfStale`/`refresh` in the background and read again once it resolves.
///
/// **A row keeps refs; a title's card is worded when the row is read.** A fetch that
/// hands kino.pub titles (`RowItem.title`) puts each into `MediaRecordStore` and keeps
/// only its ref, so a title on several rows is one record and paints the newest payload
/// everywhere. Rows still built from other payloads keep ready-made cards (`.card`).
///
/// **What the viewer has done is read at paint time, not cached.** A title's poster card
/// comes out of `cards(_:)` with watched, progress, follow and folders from `ViewerState`
/// — this device's marks over the payload's word — so a row served from disk never shows
/// yesterday's state. Episode cards (Continue Watching, history) are left to their own
/// rows, which already offer and paint the episode (`ContinueWatchingLocalOverlay`).
///
/// Local mutations (`setItems`, `removeCard`) bump a generation so a slower in-flight
/// fetch that started before them cannot write back over the newer row.
@MainActor
final class ContentStore {
  private(set) var rows: [RowKey: RowState] = [:]
  /// Last refresh failure per key, in memory only. Lets a caller with nothing cached
  /// tell "empty because the fetch failed" apart from "empty because there's genuinely
  /// nothing" — the store itself never surfaces errors, it keeps the stale row.
  private(set) var lastErrors: [RowKey: Error] = [:]
  private var inFlight: [RowKey: Task<Void, Never>] = [:]
  /// Bumped on invalidate / local mutation. An in-flight fetch captures the value
  /// at start and must not write if it changed — that is how "the app requested
  /// constantly but the row never changed": the stale decode landed after a newer
  /// invalidate and stamped `fetchedAt = now`.
  private var generation: [RowKey: Int] = [:]
  private let disk: RowSnapshotStore
  let records: MediaRecordStore
  /// Nil in tests and previews: the cards come out with what their payload reported.
  private let viewer: ViewerStateReading?

  private static let kinopubWideArtworkMigrationKey = "ContentStore.kinopubWideArtwork.v1"

  init(disk: RowSnapshotStore = RowSnapshotStore(),
       records: MediaRecordStore = MediaRecordStore(),
       viewer: ViewerStateReading? = nil) {
    self.disk = disk
    self.records = records
    self.viewer = viewer
    self.rows = disk.loadAll()
    migrateKinopubWideArtworkIfNeeded()
    // Last session's listings, read and decoded before a card or a title page asks.
    Task.detached(priority: .utility) { ListedItemCache.shared.warm() }
  }

  /// Records cached before `kinopubWideSpecified` / `backdropFromSpecifiedWide` existed
  /// read as ineligible for the hero until catalogue rows refresh and re-ingest.
  private func migrateKinopubWideArtworkIfNeeded() {
    guard !UserDefaults.standard.bool(forKey: Self.kinopubWideArtworkMigrationKey) else { return }
    invalidate(family: .catalog)
    UserDefaults.standard.set(true, forKey: Self.kinopubWideArtworkMigrationKey)
  }

  // MARK: - Reading (synchronous, from memory)

  func cards(_ key: RowKey) -> [MediaCard] {
    (rows[key]?.entries ?? []).compactMap(card(for:))
  }

  /// Every card the store holds, row by row — for searching what is already on screen.
  var allCards: [MediaCard] {
    rows.values.flatMap { $0.entries.compactMap(card(for:)) }
  }

  /// A title's card from its record and the viewer's state now. Nil only for a ref whose
  /// record is gone, which a save never leaves behind.
  private func card(for entry: RowEntry) -> MediaCard? {
    switch entry {
    case .title(let ref):
      guard let record = records.record(for: ref) else { return nil }
      let card = MediaCard(ref: ref,
                           entity: record.entity,
                           state: record.reported,
                           kinopubWideSpecified: record.kinopubWideSpecified)
      // The same two steps a cached card took: the payload's card, then today's state
      // over it (the card's builder does not fill watched or progress).
      guard let viewer else { return Self.applyingSubscriptionChrome(card) }
      return Self.applyingSubscriptionChrome(
        card.withViewerState(viewer.state(for: ref, reported: record.reported)))
    case .card(let storedCard):
      let card = Self.withKnownArtworkIDs(storedCard)
      guard let viewer, !card.opensCollection, card.ref.kind == .title else {
        return Self.applyingSubscriptionChrome(card)
      }
      return Self.applyingSubscriptionChrome(
        card.withViewerState(viewer.state(for: card.ref, reported: card.reportedState)))
    }
  }

  /// Watching and history rows can omit IDs present in an already loaded title listing.
  /// Use those hints so sparse rows and the catalogue can resolve the same worker cover.
  private static func withKnownArtworkIDs(_ card: MediaCard) -> MediaCard {
    guard !card.opensCollection, card.itemID > 0,
          (card.imdbID ?? 0) <= 0 || (card.kinopoiskID ?? 0) <= 0,
          let title = ListedItemCache.shared.item(id: card.itemID) else { return card }
    return card.withArtworkIDs(imdb: title.imdb, kinopoisk: title.kinopoisk)
  }

  /// When a series is followed and `WatchingListCache` already holds its watching row,
  /// paint `unwatchedEpisodes` so Appearance chrome works on every cover — Home CW,
  /// Catalog, Search — without another `/v1/watching` hit (Sasha, 2026-11-21).
  private static func applyingSubscriptionChrome(_ card: MediaCard) -> MediaCard {
    guard card.isSeries, card.viewerState.isFollowing == true else { return card }
    guard let item = WatchingListCache.shared.cachedItem(id: card.id, subscribed: true) else {
      return card
    }
    return card.withUnwatchedEpisodes(item.unwatchedCount)
  }

  func lastError(_ key: RowKey) -> Error? {
    lastErrors[key]
  }

  /// When the row was last fetched; nil when nothing is cached. An invalidated row reads
  /// `.distantPast` until it is fetched again.
  func fetchedAt(_ key: RowKey) -> Date? {
    rows[key]?.fetchedAt
  }

  func isStale(_ key: RowKey) -> Bool {
    guard let state = rows[key] else { return true }
    return Date().timeIntervalSince(state.fetchedAt) > key.ttl
  }

  // MARK: - Refreshing

  /// Runs `fetch` only when the cached row is missing or past its TTL. Callers that
  /// need the resolved cards afterward should read `cards(_:)` again — this just
  /// waits for whichever attempt (this one or one already in flight) to finish.
  func refreshIfStale(_ key: RowKey, fetch: @escaping @Sendable () async throws -> [RowItem]) async {
    guard isStale(key) else { return }
    await refresh(key, fetch: fetch)
  }

  /// Unconditional refresh (pull-to-refresh). Two callers asking for the same key at
  /// once share one network request instead of firing two — unless that request was
  /// superseded by an invalidate, in which case we start another.
  func refresh(_ key: RowKey, fetch: @escaping @Sendable () async throws -> [RowItem]) async {
    while true {
      if let existing = inFlight[key] {
        let gen = generation[key] ?? 0
        await existing.value
        if (generation[key] ?? 0) != gen { continue }
        return
      }
      let gen = generation[key] ?? 0
      let task = Task { [weak self] in
        guard let self else { return }
        await self.performFetch(key, fetch: fetch)
      }
      inFlight[key] = task
      await task.value
      inFlight[key] = nil
      // Discarded write (invalidate while we were in flight): the row is still stale.
      // A coalesced waiter already retries; a single caller must too, or Home paints
      // the snapshot it just asked the network to replace.
      if (generation[key] ?? 0) != gen { continue }
      return
    }
  }

  private func performFetch(_ key: RowKey, fetch: @Sendable () async throws -> [RowItem]) async {
    let gen = generation[key] ?? 0
    do {
      let items = try await fetch()
      guard (generation[key] ?? 0) == gen else { return }
      rows[key] = RowState(entries: entries(items), fetchedAt: Date())
      lastErrors[key] = nil
      save()
      if key == .continueWatching {
        NotificationCenter.default.post(name: .continueWatchingFetched, object: nil)
      }
    } catch {
      // Leave whatever's cached alone: a stale row beats a blank one. Cancellations
      // (superseded by a newer request) don't count as failures.
      let cancelled = (error as? APIClientError)?.isCancellation == true || error is CancellationError
      if !cancelled {
        lastErrors[key] = error
      }
      Logger.app.debug("ContentStore: refresh failed for \(String(describing: key)), keeping cached value: \(error)")
    }
  }

  // MARK: - Local mutation

  /// Overwrite a row with a value we already know is current — e.g. after composing
  /// it from several endpoints. Counts as freshly fetched.
  func setItems(_ items: [RowItem], for key: RowKey) {
    bump(key)
    rows[key] = RowState(entries: entries(items), fetchedAt: Date())
    save()
  }

  /// Append the next page of a paginated row.
  ///
  /// **`fetchedAt` is deliberately left alone.** Appending is not a refresh: if every
  /// loaded page pushed the timestamp forward, a row the user keeps scrolling would
  /// never go stale and would stop refreshing entirely. The TTL still measures from
  /// when page 1 landed, and a refresh legitimately returns the row to page 1.
  ///
  /// Deduplicates by id — kino.pub can repeat an item across page boundaries when the
  /// catalog shifts under the cursor, and a duplicate id in a `ForEach` is a silent
  /// SwiftUI defect, not a cosmetic one.
  func appendItems(_ items: [RowItem], for key: RowKey) {
    guard var state = rows[key] else {
      setItems(items, for: key)
      return
    }
    let known = Set(state.entries.map(\.id))
    let fresh = entries(items).filter { !known.contains($0.id) }
    guard !fresh.isEmpty else { return }
    state.entries.append(contentsOf: fresh)
    rows[key] = state
    save()
  }

  /// Optimistic removal: the card disappears immediately, before the network call
  /// that caused it (hide/mark watched/...) even returns.
  func removeCard(id: Int, from key: RowKey) {
    // Every Continue Watching on screen drops the card now — Home's row and the
    // «Продолжить» page, whose longer list may hold cards this row does not — not
    // when the next fetch lands.
    defer {
      if key == .continueWatching {
        NotificationCenter.default.post(name: .continueWatchingCardRemoved, object: nil,
                                        userInfo: [Self.removedCardIDKey: id])
      }
    }
    guard var state = rows[key] else { return }
    bump(key)
    state.entries.removeAll { $0.id == id }
    state.fetchedAt = Date()
    rows[key] = state
    save()
  }

  /// `continueWatchingCardRemoved`'s card id (`MediaCard.id`).
  static let removedCardIDKey = "cardID"

  // MARK: - Records

  /// A fuller payload for a title a row already shows — the detail page's, once it has
  /// loaded. The rows paint it the next time they are read. A title no row shows is not
  /// kept: the store holds what the rows refer to.
  func refreshRecord(with item: MediaItem) {
    guard records.record(for: item.titleRef) != nil else { return }
    records.ingest(item)
    save()
  }

  /// Titles go into the record store, rows keep their refs.
  private func entries(_ items: [RowItem]) -> [RowEntry] {
    items.map { item in
      switch item {
      case .title(let title):
        ListedItemCache.shared.remember([title])
        return .title(records.ingest(title))
      case .card(let card): return .card(card)
      }
    }
  }

  /// A save is asked for after every row fetch, page and record refresh — ten shelves
  /// landing together at launch were ten full passes over every row, record and listing
  /// (and ten encodes of each file). They are folded into one, a moment after the last.
  private var saveTask: Task<Void, Never>?

  private func save() {
    guard saveTask == nil else { return }
    saveTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(400))
      guard let self else { return }
      self.saveTask = nil
      self.saveNow()
    }
  }

  /// Rows and the records they refer to are written together, and a record no row
  /// refers to any more goes with them.
  private func saveNow() {
    disk.saveAll(rows)
    let refs = rows.values.flatMap(\.entries).compactMap { entry -> MediaRef? in
      if case .title(let ref) = entry { return ref }
      return nil
    }
    records.keepOnly(Set(refs))
    ListedItemCache.shared.persist(keeping: Set(refs))
    // Spotlight indexes the personal rows; it coalesces and skips an unchanged set.
    TitleSpotlightIndex.shared.scheduleRefresh()
  }

  // MARK: - Invalidation

  /// After an action taken elsewhere (toggle bookmark on the detail page, mark
  /// watched, ...) that this store can't see directly: force every row in the family
  /// to refetch next time it's asked for, instead of waiting out its TTL.
  func invalidate(family: RowKey.Family) {
    var didWatch = false
    for key in Set(rows.keys).union(inFlight.keys) where key.family == family {
      bump(key)
      rows[key]?.fetchedAt = .distantPast
      if family == .watch { didWatch = true }
    }
    if didWatch {
      WatchingListCache.shared.invalidate()
      NotificationCenter.default.post(name: .contentStoreDidInvalidateWatch, object: nil)
    }
  }

  /// A bookmark change needs fresh folder pages and a new ranking. The cached
  /// watching lists are still current.
  func invalidateBookmarkMembership() {
    invalidate(family: .bookmarks)
    guard ContinueWatchingPreferences.rules.includesBookmarks else { return }
    bump(.continueWatching)
    rows[.continueWatching]?.fetchedAt = .distantPast
    NotificationCenter.default.post(name: .contentStoreDidInvalidateWatch, object: nil)
  }

  /// The same, for named rows only — when one family member must refetch and the rest
  /// (Home's Continue Watching, which overlays local progress itself) must not.
  ///
  /// Only `.continueWatching` posts `contentStoreDidInvalidateWatch`. Marking Library
  /// watchlist / unfinished / history stale (e.g. on a progress tick) must not force
  /// Home to re-hit `/v1/watching/*`, `/v1/history`, and bookmarks — that spam can ban
  /// the account. Family-wide `invalidate(family: .watch)` still notifies.
  ///
  /// Named watchlist / unfinished / continue-watching keys also clear
  /// `WatchingListCache` once (playback-end flush, mark paths) so the next Library /
  /// badge read does not reuse pre-playback lists — without notifying Home unless
  /// `.continueWatching` is in the keys.
  func invalidate(_ keys: [RowKey]) {
    var notifyContinueWatching = false
    var clearWatchingLists = false
    for key in keys {
      bump(key)
      rows[key]?.fetchedAt = .distantPast
      if key == .continueWatching { notifyContinueWatching = true }
      if key == .continueWatching || key == .watchlist || key == .unfinishedSerials {
        clearWatchingLists = true
      }
    }
    if clearWatchingLists {
      WatchingListCache.shared.invalidate()
    }
    if notifyContinueWatching {
      NotificationCenter.default.post(name: .contentStoreDidInvalidateWatch, object: nil)
    }
  }

  /// Drops continue-watching, history, watchlist and bookmark rows for an account
  /// switch. Catalogue shelves stay — they are not personal.
  func clearPersonalAccountData() {
    WatchingListCache.shared.clear()
    NewEpisodesNotifier.shared.reset()
    let personal = rows.keys.filter { $0.family == .watch || $0.family == .bookmarks }
    guard !personal.isEmpty else { return }
    for key in personal {
      bump(key)
      rows[key] = nil
      lastErrors[key] = nil
    }
    // At once: an account's rows must not outlive its sign-out on disk.
    saveTask?.cancel()
    saveTask = nil
    saveNow()
    NotificationCenter.default.post(name: .contentStoreDidInvalidateWatch, object: nil)
  }

  private func bump(_ key: RowKey) {
    generation[key, default: 0] += 1
  }
}

extension Notification.Name {
  /// Posted when Continue Watching must refetch (family `.watch` invalidate, or named
  /// `.continueWatching`). Library-only named invalidates do not post this — Home
  /// overlays local progress until the next foreground / TTL refresh.
  static let contentStoreDidInvalidateWatch = Notification.Name("Piratic.contentStoreDidInvalidateWatch")
  /// A card left Continue Watching by hand (mark watched, hide). Local only: no fetch.
  static let continueWatchingCardRemoved = Notification.Name("Piratic.continueWatchingCardRemoved")
  /// The «Продолжить» page fetched the list afresh and wrote its head over the row
  /// (`HomeCatalog.expandedContinueWatching`); Home repaints from the store.
  static let continueWatchingReplaced = Notification.Name("Piratic.continueWatchingReplaced")
}

/// The listing copy of every title the app has been handed — catalogue shelves, search,
/// Similar, bookmarks — by id, so a title opened from a card that only carries its id
/// (`Route.detailsById`) still paints its page at once from what the card showed
/// (`RouteDestination.detailsView`). In memory and bounded (the oldest half goes when it
/// fills). The titles `ContentStore`'s rows show are also kept on disk beside them: a warm
/// launch paints Home from those rows without asking the API, so nothing else would
/// bring their listing back.
final class ListedItemCache: Sendable {
  static let shared = ListedItemCache()

  private struct State {
    var items: [Int: MediaItem] = [:]
    var order: [Int] = []
    var restored = false
  }

  private let state = Mutex(State())
  private let capacity = 2_000
  private let fileURL: URL = {
    let dir = RowSnapshotStore.defaultDirectory
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("listed-items-v1.json")
  }()

  func remember(_ listed: [MediaItem]) {
    guard !listed.isEmpty else { return }
    state.withLock { state in
      for item in listed {
        if state.items.updateValue(item, forKey: item.id) == nil {
          state.order.append(item.id)
        }
      }
      if state.order.count > capacity {
        let dropped = state.order.prefix(state.order.count - capacity / 2)
        dropped.forEach { state.items[$0] = nil }
        state.order.removeFirst(dropped.count)
      }
    }
  }

  /// The latest titles handed over, newest first (`-PIRATICPerfWalk auto`).
  func recentIDs(limit: Int) -> [Int] {
    state.withLock { Array($0.order.suffix(limit).reversed()) }
  }

  func item(id: Int) -> MediaItem? {
    restoreIfNeeded()
    return state.withLock { $0.items[id] }
  }

  /// Writes the listings of the titles the rows show (`ContentStore.save`), off the main
  /// thread.
  func persist(keeping refs: Set<MediaRef>) {
    // Without this the first save of a warm session wrote only what it had fetched so
    // far over the whole file.
    restoreIfNeeded()
    let kept = state.withLock { $0.items.values.filter { refs.contains($0.titleRef) } }
    let url = fileURL
    Task.detached(priority: .utility) {
      guard let data = try? JSONEncoder().encode(kept) else { return }
      try? data.write(to: url, options: [.atomic])
    }
  }

  /// The rows' listings from the last session, read the first time one is asked for. A
  /// listing fetched since then wins.
  ///
  /// A caller that arrives while another is decoding waits for it: the restored flag used
  /// to go up before the decode, so a title page opened meanwhile found nothing.
  private func restoreIfNeeded() {
    guard !state.withLock({ $0.restored }) else { return }
    restoreLock.lock()
    defer { restoreLock.unlock() }
    guard !state.withLock({ $0.restored }) else { return }
    let saved = (try? Data(contentsOf: fileURL))
      .flatMap { try? JSONDecoder().decode([MediaItem].self, from: $0) } ?? []
    state.withLock { state in
      state.restored = true
      for item in saved where state.items[item.id] == nil {
        state.items[item.id] = item
        state.order.insert(item.id, at: 0)
      }
    }
  }

  /// Reads last session's listings now, off the main thread (`ContentStore.init`).
  func warm() {
    restoreIfNeeded()
  }

  private let restoreLock = NSLock()

  func clear() {
    state.withLock {
      $0.items = [:]
      $0.order = []
    }
    try? FileManager.default.removeItem(at: fileURL)
  }
}
