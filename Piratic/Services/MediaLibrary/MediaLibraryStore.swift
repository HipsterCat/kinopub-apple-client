//
//  MediaLibraryStore.swift
//  Piratic
//
//  Port of dungeon-master-xx's optimistic *item* library — one object the rest of
//  the app can ask about a title without re-querying:
//   • watchlist membership — owned, optimistic, persisted
//   • watched overrides (movie / episode) — win over the server until it agrees
//   • the viewer's own like/dislike (kino.pub votes are one-shot with no read-back)
//   • download status — façade over the existing HLS / mp4 stores
//  Watch progress is LocalWatchProgressStore's, read through ViewerStateReader.
//
//  Not a ContentStore replacement: Home/Library *rows* stay on ContentStore.
//  Not a bookmark replacement: folder membership stays on BookmarkMembershipStore
//  and the folder list on BookmarkFoldersStore (detail pages still never fetch
//  GET /v1/bookmarks). This store is the missing per-item half.
//

import Foundation
import Combine
import KinoPubBackend
import PiraticKit
import PiraticMedia

@MainActor
final class MediaLibraryStore: ObservableObject {

  // MARK: - Owned optimistic state (persisted)

  private struct Record: Codable {
    var inWatchlist: Bool?
  }

  @Published private var records: [Int: Record] = [:]
  /// Optimistic "watched" overrides, by `MediaRef.watchRef` — a film's under its title,
  /// an episode under itself. Win over the server's value until a fetch reconciles them
  /// away (so the server can still drive auto-watched / cross-device).
  @Published private var watchedOverride: [MediaRef: Bool] = [:]
  /// The user's like (`true`) / dislike (`false`) per item id.
  @Published private var userVotes: [Int: Bool] = [:]

  /// In-memory index of completed downloads (`id|video|season`) so per-card status
  /// checks are O(1) instead of reading plists on every render.
  private var downloadedKeys: Set<String> = []

  private struct Persisted: Codable {
    var records: [Int: Record] = [:]
    var watched: [MediaRef: Bool]?
    var userVotes: [Int: Bool]?
    /// Before `MediaRef`: a film's override by item id. Read once, then folded into `watched`.
    var movieWatched: [Int: Bool]?
    // `episodeWatched` (by an episode's server id) is not read back: nothing ever read it,
    // and a server id cannot be turned into a season and a number without the payload.
  }

  // MARK: - Façade dependencies (not owned)

  private let downloadManager: DownloadManager<DownloadMeta>
  private let hlsDownloadManager: HLSAssetDownloadManager
  private let hlsStore: HLSDownloadsStore
  private let downloadedFilesDatabase: DownloadedFilesDatabase<DownloadMeta>

  private let fileURL: URL
  private var cancellables = Set<AnyCancellable>()

  /// UserDefaults key the detail page used before this store existed.
  private static let legacyVoteDefaultsKey = "mediaItemUserVotes"

  init(downloadManager: DownloadManager<DownloadMeta>,
       hlsDownloadManager: HLSAssetDownloadManager,
       hlsStore: HLSDownloadsStore,
       downloadedFilesDatabase: DownloadedFilesDatabase<DownloadMeta>) {
    self.downloadManager = downloadManager
    self.hlsDownloadManager = hlsDownloadManager
    self.hlsStore = hlsStore
    self.downloadedFilesDatabase = downloadedFilesDatabase
    let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    fileURL = directory.appendingPathComponent("media_library.json")
    load()
    rebuildDownloadedIndex()

    downloadManager.$activeDownloads
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in
        self?.rebuildDownloadedIndex()
        self?.objectWillChange.send()
        self?.changes.send(nil)
      }
      .store(in: &cancellables)
    hlsDownloadManager.objectWillChange
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in self?.hlsDownloadsChanged() }
      .store(in: &cancellables)
    // Follow, watch marks and votes can concern any page's title (a watch mark is often an
    // episode's), so they name none.
    Publishers.Merge3($records.map { _ in () }, $watchedOverride.map { _ in () }, $userVotes.map { _ in () })
      .dropFirst(3)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in self?.changes.send(nil) }
      .store(in: &cancellables)
  }

  /// Which title a change concerns, after it landed; nil when it may concern any. A title
  /// page listens to this rather than to `objectWillChange`: every HLS progress tick of
  /// one download used to redraw every open title page (and the Mac keeps pages of the
  /// whole back stack alive).
  let changes = PassthroughSubject<Int?, Never>()

  /// The download keys of the HLS downloads under way at the last tick.
  private var activeHLSKeys: Set<String> = []

  /// HLS progress ticks several times a second per download. The completed-download index
  /// reads two files from disk and checks each package on disk, so it is rebuilt only when
  /// a download starts, finishes or goes; a tick names the titles that are downloading.
  private func hlsDownloadsChanged() {
    let active = hlsDownloadManager.activeDownloads
    let keys = Set(active.map(\.id))
    objectWillChange.send()
    if keys != activeHLSKeys {
      activeHLSKeys = keys
      rebuildDownloadedIndex()
      changes.send(nil)
    } else {
      for id in Set(active.map(\.meta.id)) { changes.send(id) }
    }
  }

  // MARK: - Watchlist

  /// Optimistic watchlist membership, or nil if unknown (caller falls back to the payload).
  func inWatchlist(itemId: Int) -> Bool? {
    records[itemId]?.inWatchlist
  }

  /// When this session last toggled follow on a title — what tells a server answer that
  /// left before the toggle (stale) from one after it. Not persisted: a mark from an
  /// earlier launch is older than any request this launch makes.
  private var watchlistToggledAt: [Int: Date] = [:]

  /// The user's toggle: stands until a server answer requested after it says otherwise.
  func setWatchlist(itemId: Int, value: Bool) {
    watchlistToggledAt[itemId] = Date()
    writeWatchlist(itemId: itemId, value: value)
  }

  /// Seed from a payload in hand the first time we see it — a card's copy, before the
  /// details answer. The details reconcile it (`reconcileWatchlist`).
  func seedWatchlistIfAbsent(itemId: Int, value: Bool) {
    if records[itemId]?.inWatchlist != nil { return }
    writeWatchlist(itemId: itemId, value: value)
  }

  /// The server's follow marks, from a request sent at `requestedAt`: they replace the
  /// local mark unless the user toggled after that request left. The mark used to be
  /// seeded once and never corrected, so a title followed again from another device (or
  /// seeded from a stale copy) read «not following» here for good: Яга and Ноктюрн lost
  /// their counts on «Новые серии» while the badge counted them (2026-11-22).
  /// `onlyKnown`: touch titles this store already has a mark for, and no others — a list
  /// says nothing new about a title it holds no mark on.
  func reconcileWatchlist(_ reported: [Int: Bool], requestedAt: Date, onlyKnown: Bool = false) {
    var changed = false
    for (id, server) in reported {
      let local = records[id]?.inWatchlist
      if onlyKnown, local == nil { continue }
      let kept = Self.reconciledFollow(local: local, toggledAt: watchlistToggledAt[id],
                                       server: server, requestedAt: requestedAt)
      guard kept != local else { continue }
      var record = records[id] ?? Record()
      record.inWatchlist = kept
      records[id] = record
      changed = true
    }
    if changed { persist() }
  }

  /// The follow mark to keep once the server has answered: the server's, unless the
  /// local one is a toggle made after the request left (the answer predates it).
  nonisolated static func reconciledFollow(local: Bool?, toggledAt: Date?,
                               server: Bool, requestedAt: Date) -> Bool? {
    if let toggledAt, toggledAt >= requestedAt { return local }
    return server
  }

  private func writeWatchlist(itemId: Int, value: Bool) {
    var record = records[itemId] ?? Record()
    record.inWatchlist = value
    records[itemId] = record
    persist()
  }

  // MARK: - Watched (optimistic override over the server value)

  /// The local watched mark for a thing, or nil when the server's flag stands.
  /// Read it through `ViewerStateReader`, which applies it over the payload.
  func watched(_ ref: MediaRef) -> Bool? {
    watchedOverride[ref.watchRef]
  }

  func setWatched(_ ref: MediaRef, _ value: Bool) {
    watchedOverride[ref.watchRef] = value
    persist()
  }

  /// Drop overrides that fresh server data now confirms, so the server drives again.
  func reconcileWatched(_ reported: [MediaRef: Bool]) {
    var changed = false
    for (ref, server) in reported where watchedOverride[ref.watchRef] == server {
      watchedOverride[ref.watchRef] = nil
      changed = true
    }
    if changed { persist() }
  }

  // MARK: - Like / dislike

  /// `true` = liked, `false` = disliked, nil = not voted.
  func userVote(itemId: Int) -> Bool? {
    userVotes[itemId]
  }

  func setUserVote(itemId: Int, up: Bool) {
    guard userVotes[itemId] != up else { return }
    userVotes[itemId] = up
    persist()
  }

  func clearUserVote(itemId: Int) {
    guard userVotes[itemId] != nil else { return }
    userVotes[itemId] = nil
    persist()
  }

  // MARK: - Downloads (façade)

  /// DESIGN: poster/card download chrome can read `downloadStatus(itemId:video:season:)` —
  /// do not invent a second card overlay; pair with the existing badge/scrim if it lands.
  func downloadStatus(itemId: Int, video: Int?, season: Int?) -> ViewerState.Download {
    if isDownloaded(itemId: itemId, video: video, season: season) { return .downloaded }
    if let progress = activeDownloadProgress(itemId: itemId, video: video, season: season) {
      return .downloading(progress)
    }
    return .none
  }

  func isDownloaded(itemId: Int, video: Int?, season: Int?) -> Bool {
    if downloadedKeys.contains(Self.downloadKey(itemId, video, season)) { return true }
    // A film whose page was painted offline from a listing knows no video number:
    // any download of the title counts (same rule as the player's lookup).
    if video == nil, season == nil {
      let prefix = "\(itemId)|"
      return downloadedKeys.contains { $0.hasPrefix(prefix) && $0.hasSuffix("|-") }
    }
    return false
  }

  /// Whether the title has any completed download (any episode/video) — for poster cards.
  func isDownloadedAny(itemId: Int) -> Bool {
    let prefix = "\(itemId)|"
    return downloadedKeys.contains { $0.hasPrefix(prefix) }
  }

  func isDownloadingAny(itemId: Int) -> Bool {
    if hlsDownloadManager.activeDownloads.contains(where: { $0.meta.id == itemId }) { return true }
    return downloadManager.activeDownloads.values.contains(where: { $0.metadata.id == itemId })
  }

  private static func downloadKey(_ id: Int, _ video: Int?, _ season: Int?) -> String {
    "\(id)|\(video.map(String.init) ?? "-")|\(season.map(String.init) ?? "-")"
  }

  private func rebuildDownloadedIndex() {
    var keys = Set<String>()
    for asset in hlsStore.readData() where asset.fileExists {
      keys.insert(Self.downloadKey(asset.meta.id, asset.meta.metadata.video, asset.meta.metadata.season))
    }
    for file in (downloadedFilesDatabase.readData() ?? [])
    where FileManager.default.fileExists(atPath: file.localFileURL.path) {
      keys.insert(Self.downloadKey(file.metadata.id, file.metadata.metadata.video, file.metadata.metadata.season))
    }
    downloadedKeys = keys
  }

  func activeDownloadProgress(itemId: Int, video: Int?, season: Int?) -> Double? {
    if let hls = hlsDownloadManager.activeDownloads.first(where: {
      $0.meta.id == itemId && $0.meta.metadata.video == video && $0.meta.metadata.season == season
    }) {
      return Double(hls.progress)
    }
    if let mp4 = downloadManager.activeDownloads.values.first(where: {
      $0.metadata.id == itemId && $0.metadata.metadata.video == video && $0.metadata.metadata.season == season
    }) {
      return Double(mp4.progress)
    }
    return nil
  }

  /// Removes a completed download (HLS and/or mp4) for this playable and refreshes the index.
  func deleteDownload(itemId: Int, video: Int?, season: Int?) {
    if let asset = hlsStore.asset(forId: itemId, video: video, season: season) {
      hlsStore.remove(asset)
    }
    if let file = (downloadedFilesDatabase.readData() ?? []).first(where: {
      $0.metadata.id == itemId
        && $0.metadata.metadata.video == video
        && $0.metadata.metadata.season == season
    }) {
      downloadedFilesDatabase.remove(fileInfo: file)
    }
    rebuildDownloadedIndex()
    objectWillChange.send()
    changes.send(itemId)
  }

  // MARK: - Account change

  /// Drops per-account optimistic state. Bookmark stores and ResponseCache are
  /// cleared (or not) by their own owners — genres/countries stay.
  func clear() {
    records = [:]
    watchedOverride = [:]
    userVotes = [:]
    try? FileManager.default.removeItem(at: fileURL)
    UserDefaults.standard.removeObject(forKey: Self.legacyVoteDefaultsKey)
    objectWillChange.send()
  }

  // MARK: - Persistence

  private func load() {
    if let data = try? Data(contentsOf: fileURL),
       let decoded = try? JSONDecoder().decode(Persisted.self, from: data) {
      records = decoded.records
      watchedOverride = decoded.watched ?? [:]
      for (itemID, value) in decoded.movieWatched ?? [:] where watchedOverride[.title(itemID)] == nil {
        watchedOverride[.title(itemID)] = value
      }
      userVotes = decoded.userVotes ?? [:]
    }
    migrateLegacyVotesIfNeeded()
  }

  /// The detail page used to keep votes in UserDefaults. Fold them in once so a
  /// highlight the viewer already cast isn't lost on the first launch of this store.
  private func migrateLegacyVotesIfNeeded() {
    guard let raw = UserDefaults.standard.dictionary(forKey: Self.legacyVoteDefaultsKey) as? [String: String]
    else { return }
    var changed = false
    for (key, value) in raw {
      guard let id = Int(key), userVotes[id] == nil else { continue }
      switch value {
      case "up": userVotes[id] = true; changed = true
      case "down": userVotes[id] = false; changed = true
      default: break
      }
    }
    if changed { persist() }
  }

  private func persist() {
    let snapshot = Persisted(records: records,
                             watched: watchedOverride,
                             userVotes: userVotes)
    guard let data = try? JSONEncoder().encode(snapshot) else { return }
    try? data.write(to: fileURL, options: .atomic)
  }
}

protocol MediaLibraryProvider {
  var libraryState: MediaLibraryStore { get }
}
