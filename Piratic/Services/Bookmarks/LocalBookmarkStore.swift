//
//  LocalBookmarkStore.swift
//  Piratic
//
//  Bookmarks that need no account: a title kino.pub does not have (a TMDB page), and
//  everything while no source is connected (Sasha, 2026-12-06: «не скрывай»). One list,
//  «Закладки», kept on the device and carried to the viewer's other devices by the iCloud
//  key-value store, as settings and watch stats are (`SettingsCloudSync`).
//
//  Each title keeps its last change with a date, removals too, so two devices that
//  changed different titles both win, and one that removed a title is not undone by
//  another's older copy.
//

import Foundation
import OSLog
import KinoPubBackend
import PiraticUI

/// One title in the local «Закладки», with what its card needs to draw without a request.
struct LocalBookmark: Codable, Equatable, Identifiable, Sendable {
  /// The page's item id — for a TMDB page the app's stand-in (`ExternalTitle.itemID`).
  var itemID: Int
  var title: String
  var year: Int?
  var posterURL: String?
  var isSeries: Bool
  /// When it was added, or — once `removed` — taken out.
  var changedAt: Date
  var removed = false

  var id: Int { itemID }

  init(itemID: Int, title: String, year: Int?, posterURL: String?, isSeries: Bool,
       changedAt: Date = Date(), removed: Bool = false) {
    self.itemID = itemID
    self.title = title
    self.year = year
    self.posterURL = posterURL
    self.isSeries = isSeries
    self.changedAt = changedAt
    self.removed = removed
  }

  /// From a card in a guest row or search. Only a TMDB title (stand-in id) has one.
  init?(card: MediaCard) {
    guard let external = ExternalTitle(itemID: card.id) else { return nil }
    self.init(itemID: card.id, title: card.title,
              year: card.releaseDate.map { Calendar.current.component(.year, from: $0) },
              posterURL: card.posterURL.isEmpty ? nil : card.posterURL, isSeries: external.isSeries)
  }

  /// From a TMDB title's detail page.
  init?(item: MediaItem) {
    guard let external = ExternalTitle(itemID: item.id) else { return nil }
    self.init(itemID: item.id, title: item.localizedTitle, year: item.year > 0 ? item.year : nil,
              posterURL: item.posters.medium.isEmpty ? nil : item.posters.medium,
              isSeries: external.isSeries)
  }
}

@MainActor
final class LocalBookmarkStore: ObservableObject {

  static let shared = LocalBookmarkStore()

  /// What membership calls the local list, so `isBookmarked` and the hero's filled glyph
  /// work the same as for a kino.pub folder. kino.pub's folder ids start at 1.
  static let folderID = 0

  /// Every title ever touched here, removed ones as tombstones.
  @Published private(set) var records: [Int: LocalBookmark] = [:] {
    didSet {
      let any = records.values.contains { !$0.removed }
      if any != hasBookmarks { hasBookmarks = any }
    }
  }

  /// Whether the list has any title, for the menus' row (changes far less than `records`).
  @Published private(set) var hasBookmarks = false

  /// The list, newest first.
  var bookmarks: [LocalBookmark] {
    records.values.filter { !$0.removed }.sorted { $0.changedAt > $1.changedAt }
  }

  private let defaults: UserDefaults
  /// The iCloud store, whether or not sync is on now; `cloud` is it while sync is on.
  private let cloudStore: NSUbiquitousKeyValueStore?
  private var syncEnabled: Bool
  private var cloud: NSUbiquitousKeyValueStore? { syncEnabled ? cloudStore : nil }
  static let storageKey = "localBookmarks.v1"
  private var cloudObserver: NSObjectProtocol?

  /// Off in tests: a change also goes to the signed-in sources' watchlists.
  private let mirrorsToSources: Bool

  init(defaults: UserDefaults = .standard, cloud: NSUbiquitousKeyValueStore? = .default,
       mirrorsToSources: Bool = true) {
    self.defaults = defaults
    self.mirrorsToSources = mirrorsToSources
    self.cloudStore = cloud
    self.syncEnabled = CloudDevice.isSyncEnabled(in: defaults)
    records = Self.decode(defaults.data(forKey: Self.storageKey))
    hasBookmarks = records.values.contains { !$0.removed } // `didSet` does not run in `init`
    guard let cloud else { return }
    // Always listening; `mergeFromCloud` does nothing while sync is off.
    cloudObserver = NotificationCenter.default.addObserver(
      forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: cloud, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.mergeFromCloud() }
    }
    mergeFromCloud()
  }

  /// The Settings switch (`SettingsCloudSync.setEnabled`): off stops reading and writing
  /// iCloud at once; on merges what the other devices kept meanwhile.
  func setCloudSyncEnabled(_ enabled: Bool) {
    guard enabled != syncEnabled else { return }
    syncEnabled = enabled
    if enabled { mergeFromCloud() }
  }

  func contains(_ itemID: Int) -> Bool {
    records[itemID].map { !$0.removed } ?? false
  }

  /// In if it was out, out if it was in. Returns whether it is in now.
  @discardableResult
  func toggle(_ entry: LocalBookmark) -> Bool {
    var next = entry
    next.changedAt = Date()
    next.removed = contains(entry.itemID)
    records[entry.itemID] = next
    persist()
    announce(entry.itemID)
    if mirrorsToSources { BookmarkSourceMirror.mirror(next) }
    return !next.removed
  }

  func remove(_ itemID: Int) {
    guard var record = records[itemID], !record.removed else { return }
    record.removed = true
    record.changedAt = Date()
    records[itemID] = record
    persist()
    announce(itemID)
    if mirrorsToSources { BookmarkSourceMirror.mirror(record) }
  }

  /// Out of the list because kino.pub now holds the title in a folder of its own
  /// (`LocalBookmarkPromotion`). The title is still bookmarked, so the watchlists the add
  /// went to (Trakt, Plex, Jellyfin) keep it: nothing is mirrored.
  func promote(_ itemID: Int) {
    guard var record = records[itemID], !record.removed else { return }
    record.removed = true
    record.changedAt = Date()
    records[itemID] = record
    persist()
    announce(itemID)
  }

  /// The same note a kino.pub folder change sends, so an open detail page's glyph and the
  /// card menus follow a change made elsewhere. kino.pub lists never hold these ids.
  private func announce(_ itemID: Int) {
    let folders: Set<Int> = contains(itemID) ? [Self.folderID] : []
    NotificationCenter.default.post(name: .bookmarkMembershipDidChange, object: nil,
                                    userInfo: [BookmarkFolderToggle.itemIDKey: itemID,
                                               BookmarkFolderToggle.folderIDsKey: folders])
  }

  // MARK: - Storage

  /// Newer change per title wins.
  static func merged(_ mine: [Int: LocalBookmark], _ theirs: [Int: LocalBookmark]) -> [Int: LocalBookmark] {
    mine.merging(theirs) { a, b in a.changedAt >= b.changedAt ? a : b }
  }

  private func mergeFromCloud() {
    guard let cloud else { return }
    let theirs = Self.decode(cloud.data(forKey: Self.storageKey))
    let next = Self.merged(records, theirs)
    if next != records {
      let before = records
      records = next
      defaults.set(Self.encode(records), forKey: Self.storageKey)
      // An open TMDB page follows a change made on another device.
      for (itemID, record) in next where (before[itemID].map { !$0.removed } ?? false) != !record.removed {
        announce(itemID)
      }
    }
    if next != theirs { cloud.set(Self.encode(next), forKey: Self.storageKey) }
  }

  private func persist() {
    let data = Self.encode(records)
    defaults.set(data, forKey: Self.storageKey)
    cloud?.set(data, forKey: Self.storageKey)
  }

  private static func decode(_ data: Data?) -> [Int: LocalBookmark] {
    guard let data, let list = try? JSONDecoder().decode([LocalBookmark].self, from: data) else { return [:] }
    return Dictionary(list.map { ($0.itemID, $0) }, uniquingKeysWith: { a, b in a.changedAt >= b.changedAt ? a : b })
  }

  private static func encode(_ records: [Int: LocalBookmark]) -> Data? {
    try? JSONEncoder().encode(records.values.sorted { $0.itemID < $1.itemID })
  }
}

/// The local bookmarks kino.pub has after all, moved into its «Закладки». A TMDB title
/// bookmarked before kino.pub carried it (or before the worker matched it) stayed in
/// «Не на Кинопабе» for good, and its card opened the TMDB page with «Где смотреть»
/// instead of kino.pub's (Sasha, 2026-12-09: «Купертино», «Trust Me, I'm a Doctor»).
/// The worker's catalogue (`/v1/title?tmdb=`) says which; a title kino.pub already keeps
/// in any folder just leaves the local list, the rest go into the default folder first.
@MainActor
enum LocalBookmarkPromotion {
  private static var running = false
  private static var lastRun: Date?
  /// A sidebar sync can come every two minutes; the worker's answers are kept six hours.
  static let interval: TimeInterval = 10 * 60

  /// kino.pub's card for each local bookmark the worker places there, by local id.
  static func kinoPubIDs(for bookmarks: [LocalBookmark]) async -> [Int: Int] {
    let titles = bookmarks.compactMap { b in ExternalTitle(itemID: b.itemID).map { (b.itemID, $0.tmdbKey) } }
    guard !titles.isEmpty,
          let found = await AppContext.shared.metadataService.catalogTitles?.byTMDB(titles.map(\.1))
    else { return [:] }
    var out: [Int: Int] = [:]
    for (itemID, key) in titles {
      if let id = found[key]?.kinopubIDs.first { out[itemID] = id }
    }
    return out
  }

  /// Signed in to kino.pub only: moves what it can, leaves the rest. Errors keep the local copy.
  static func run(force: Bool = false, store: LocalBookmarkStore = .shared,
                  services: BookmarkQuickAdd.Services = .app) async {
    guard !running else { return }
    if !force, let lastRun, Date().timeIntervalSince(lastRun) < interval { return }
    let bookmarks = store.bookmarks
    guard !bookmarks.isEmpty else { return }
    running = true
    defer { running = false; lastRun = Date() }
    let matched = await kinoPubIDs(for: bookmarks)
    for bookmark in bookmarks {
      guard let kinopubID = matched[bookmark.itemID], store.contains(bookmark.itemID) else { continue }
      do {
        let held = try await services.content.fetchItemFolders(itemId: kinopubID).items.map(\.id)
        if held.isEmpty {
          let folderID = try await defaultFolderID(services: services)
          try await services.content.toggleBookmark(itemId: kinopubID, folderId: folderID)
          let membership = BookmarkMembershipStore.shared
          membership.replace(itemID: kinopubID, folderIDs: [folderID])
          membership.confirmToggle(itemID: kinopubID, folderID: folderID, addedAt: bookmark.changedAt)
          NotificationCenter.default.post(name: .bookmarkMembershipDidChange, object: nil,
                                          userInfo: [BookmarkFolderToggle.itemIDKey: kinopubID,
                                                     BookmarkFolderToggle.folderIDsKey: Set([folderID])])
          BookmarkFoldersStore.shared.invalidate()
          services.contentStore.invalidateBookmarkMembership()
        }
        store.promote(bookmark.itemID)
        log.info("local bookmark \(bookmark.itemID, privacy: .public) → kino.pub \(kinopubID, privacy: .public) held=\(held.count, privacy: .public)")
      } catch {
        log.error("local bookmark \(bookmark.itemID, privacy: .public) → kino.pub \(kinopubID, privacy: .public) failed: \(String(describing: error), privacy: .public)")
      }
    }
  }

  /// The viewer's «Закладки», made in the system language when the account has none
  /// (as the hero's one-press add does).
  private static func defaultFolderID(services: BookmarkQuickAdd.Services) async throws -> Int {
    let folders = await BookmarkFoldersStore.shared.ensureLoaded(using: services.content)
    if let folder = BookmarkQuickAdd.defaultFolder(in: folders) { return folder.id }
    let id = try await services.actions.createBookmarkFolder(title: BookmarkQuickAdd.defaultFolderTitle)
    _ = await BookmarkFoldersStore.shared.reload(using: services.content)
    return id
  }

  private static let log = Logger(subsystem: "com.soda.kinopub", category: "bookmarks")
}
