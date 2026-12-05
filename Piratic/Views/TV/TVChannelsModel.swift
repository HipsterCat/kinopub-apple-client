//
//  TVChannelsModel.swift
//  Piratic
//

import Foundation
import KinoPubBackend
import PiraticLogging
import OSLog

/// kino.pub's live channels (`GET /v1/tv`) — the whole list in one response, no paging.
///
/// The grid opens on `TVChannelCatalog`: every channel, in title order, with a plate
/// colour and a logo URL, so the first frame is the loaded frame. `/v1/tv` and the
/// guide are asked together; the list replaces the baked one when it arrives (a stream
/// link carries a token), and the guide fills the line under each tile.
///
/// `/v1/tv` is fetched at most once an hour (`freshness`): coming back to the tab reuses
/// the last successful answer (in memory, and on disk under Caches so a relaunch within
/// the hour does not hit the API again). Retry and an expired TTL call `fetch`.
@MainActor
final class TVChannelsModel: ObservableObject {

  @Published private(set) var channels: [TVChannel] {
    didSet { Self.lastPlayable = channels.filter { !$0.stream.isEmpty } }
  }
  @Published private(set) var isLoading: Bool
  @Published private(set) var loadError: Error?
  /// Each channel's schedule, by channel id — filled alongside the list, never blocking it.
  @Published private(set) var schedules: [Int: [EPGProgram]] = [:]

  private let contentService: VideoContentService
  private let epgService: EPGService
  /// Disk file for the last successful `/v1/tv` answer. Injectable so unit tests use a
  /// temp path and cannot pollute the app container's Caches (review on #123).
  private let diskCacheURL: URL?
  private var fetchedAt: Date?
  /// Bumps when a newer `fetch` starts, so a guide asked for the previous list cannot
  /// land on top of the one this fetch is waiting for.
  private var fetchGeneration = UUID()
  /// How long a successful `/v1/tv` answer is reused before the next network fetch.
  static let freshness: TimeInterval = 60 * 60

  init(contentService: VideoContentService,
       epgService: EPGService = EPGServiceImpl.shared,
       initialChannels: [TVChannel] = TVChannelCatalog.channels,
       diskCacheURL: URL? = TVChannelsModel.defaultDiskCacheURL) {
    self.contentService = contentService
    self.epgService = epgService
    self.diskCacheURL = diskCacheURL
    self.channels = initialChannels
    self.isLoading = initialChannels.isEmpty
  }

  /// The last list a grid had with streams in it — the live player's Channels tab reads
  /// it (`playableChannels`), so it offers what the grid offered.
  private static var lastPlayable: [TVChannel] = []

  /// Channels the player can switch to: the grid's list, or the last one saved under
  /// Caches when the player was opened without the grid (Top Shelf, a relaunch). A channel
  /// of the viewer's own playlist offers the rest of that playlist.
  static func playableChannels(playing: TVChannel? = nil) -> [TVChannel] {
    if let playing, TVSourceStore.isOwn(playing) {
      return TVSourceStore.shared.siblings(of: playing) ?? [playing]
    }
    if !lastPlayable.isEmpty { return lastPlayable }
    guard let url = defaultDiskCacheURL, let data = try? Data(contentsOf: url),
          let cached = try? JSONDecoder().decode(CachedList.self, from: data) else { return [] }
    lastPlayable = cached.channels.filter { !$0.stream.isEmpty && !isLegacyFixtureHost($0.stream) }
    return lastPlayable
  }

  /// Default on-disk path under Caches. Tests pass a temp file instead.
  static var defaultDiskCacheURL: URL? {
    FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
      .appendingPathComponent("TVChannels", isDirectory: true)
      .appendingPathComponent("v1-tv.json")
  }

  /// Tab entry: reuse a fresh list (memory, then disk); only hit `/v1/tv` when the TTL
  /// has expired. The guide still runs — it has its own cache.
  func load(now: Date = Date()) async {
    if let fetchedAt, now.timeIntervalSince(fetchedAt) <= Self.freshness {
      await refreshGuide(for: channels)
      return
    }
    if let cached = loadDiskCache(),
       now.timeIntervalSince(cached.fetchedAt) <= Self.freshness,
       !cached.channels.isEmpty {
      channels = cached.channels
      fetchedAt = cached.fetchedAt
      loadError = nil
      isLoading = false
      await refreshGuide(for: channels)
      return
    }
    await fetch()
  }

  func fetch() async {
    let shown = channels
    let generation = UUID()
    fetchGeneration = generation
    isLoading = shown.isEmpty

    // The guide does not need the fresh list: it is keyed by channel id, and the grid
    // is already showing `shown`. It runs beside `/v1/tv`, and publishes on its own
    // when the ids on screen are still the ones it was asked for.
    let guideTask = Task { @MainActor [weak self] in
      guard let self else { return }
      let guide = await self.epgService.schedules(for: shown)
      guard self.fetchGeneration == generation else { return }
      self.schedules.merge(guide) { _, new in new }
    }

    do {
      // A channel with no stream cannot be played, so it is not offered. The baked
      // list keeps its order when the server sends that same set.
      let fetched = try await contentService.fetchTVChannels().filter { !$0.stream.isEmpty }
      let playable = TVChannelCatalog.matching(fetched) ?? fetched
      guard fetchGeneration == generation else { return }
      let sameIDs = playable.map(\.id) == shown.map(\.id)
      channels = playable
      loadError = nil
      let stamped = Date()
      fetchedAt = stamped
      isLoading = false
      if !playable.isEmpty {
        saveDiskCache(channels: playable, fetchedAt: stamped)
      }
      if sameIDs {
        await guideTask.value
      } else {
        // The baked list and the server disagreed. Drop that guide and ask for this one.
        fetchGeneration = UUID()
        schedules = await epgService.schedules(for: playable)
      }
    } catch {
      Logger.app.debug("fetch tv channels error: \(error)")
      // A failed refresh keeps the list it had; only a page with nothing to play shows
      // the error — the baked list's channels carry no stream until the server answers.
      if !channels.contains(where: { !$0.stream.isEmpty }) { loadError = error }
      isLoading = false
      if fetchGeneration == generation { await guideTask.value }
    }
  }

  /// What `channel` has on air at `date`, when the guide knows.
  func nowPlaying(channelID: Int, at date: Date) -> EPGProgram? {
    schedules[channelID]?.live(at: date)
  }

  /// What `channel` shows after the programme on air at `date`, in order, when the guide knows.
  func upcoming(channelID: Int, after date: Date, limit: Int = 3) -> [EPGProgram] {
    Array((schedules[channelID] ?? []).filter { $0.start > date }.prefix(limit))
  }

  func refreshIfStale(now: Date = Date()) async {
    guard let fetchedAt, now.timeIntervalSince(fetchedAt) > Self.freshness else { return }
    await fetch()
  }

  func channel(id: Int) -> TVChannel? {
    channels.first { $0.id == id }
  }

  // MARK: - Guide-only refresh (list still fresh)

  private func refreshGuide(for channels: [TVChannel]) async {
    let generation = fetchGeneration
    let guide = await epgService.schedules(for: channels)
    guard fetchGeneration == generation else { return }
    schedules.merge(guide) { _, new in new }
  }

  // MARK: - Disk cache (Caches/, same shape as EPG)

  private struct CachedList: Codable {
    let fetchedAt: Date
    let channels: [TVChannel]
  }

  private func loadDiskCache() -> CachedList? {
    guard let url = diskCacheURL, let data = try? Data(contentsOf: url),
          let cached = try? JSONDecoder().decode(CachedList.self, from: data),
          !cached.channels.isEmpty else { return nil }
    // Older XCTest runs wrote `cdn.example` into the shared app Caches. Tests now
    // inject a temp URL; drop only the default path when it still has those hosts.
    if url == Self.defaultDiskCacheURL,
       cached.channels.contains(where: { Self.isLegacyFixtureHost($0.stream) }) {
      try? FileManager.default.removeItem(at: url)
      return nil
    }
    return cached
  }

  private func saveDiskCache(channels: [TVChannel], fetchedAt: Date) {
    guard let url = diskCacheURL else { return }
    let directory = url.deletingLastPathComponent()
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let payload = CachedList(fetchedAt: fetchedAt, channels: channels)
    guard let data = try? JSONEncoder().encode(payload) else { return }
    try? data.write(to: url, options: .atomic)
  }

  /// Hosts that older unit tests wrote into the shared simulator Caches. Not a Select
  /// denylist — only used to discard a polluted default on-disk file once.
  private static func isLegacyFixtureHost(_ stream: String) -> Bool {
    guard let host = URL(string: stream)?.host?.lowercased() else { return false }
    return host == "cdn.example" || host.hasSuffix(".example") || host.hasSuffix(".invalid")
  }
}

// MARK: - Order

/// How the TV page lists its channels: kino.pub's own order, the ones watched last or
/// most, or by name (Asana «TV page: контрол сортировки каналов», «TV: frequently
/// watched / recent»). Remembered per device.
enum TVChannelSort: String, CaseIterable, Identifiable {
  case standard, recent, frequent, title

  static let storageKey = "tvChannelSort"

  var id: String { rawValue }

  var title: String {
    switch self {
    case .standard: "TV_Sort_Standard".localized
    case .recent: "TV_Sort_Recent".localized
    case .frequent: "TV_Sort_Frequent".localized
    case .title: "Sort_Title".localized
    }
  }

  /// Ties keep kino.pub's order, so channels never watched stay where they were.
  func sorted(_ channels: [TVChannel], history: TVChannelHistory.Ledger) -> [TVChannel] {
    let indexed = Array(channels.enumerated())
    func ordered(_ before: (TVChannel, TVChannel) -> Bool?) -> [TVChannel] {
      indexed.sorted { lhs, rhs in
        before(lhs.element, rhs.element) ?? (lhs.offset < rhs.offset)
      }.map(\.element)
    }
    switch self {
    case .standard:
      return channels
    case .recent:
      return ordered { lhs, rhs in
        let l = history[lhs.id]?.lastAt ?? .distantPast
        let r = history[rhs.id]?.lastAt ?? .distantPast
        return l == r ? nil : l > r
      }
    case .frequent:
      return ordered { lhs, rhs in
        let l = history[lhs.id]?.plays ?? 0
        let r = history[rhs.id]?.plays ?? 0
        return l == r ? nil : l > r
      }
    case .title:
      return ordered { lhs, rhs in
        switch lhs.title.localizedStandardCompare(rhs.title) {
        case .orderedAscending: true
        case .orderedDescending: false
        case .orderedSame: nil
        }
      }
    }
  }
}

/// Which channels this device played, how often and when last — enough for the
/// «Недавние» and «Частые» orders. Local to the device, a few bytes per channel.
enum TVChannelHistory {
  struct Entry: Codable, Equatable {
    var plays: Int
    var lastAt: Date
  }

  typealias Ledger = [Int: Entry]

  static let storageKey = "tvChannelHistory.v1"

  static func ledger(in defaults: UserDefaults = .standard) -> Ledger {
    defaults.data(forKey: storageKey)
      .flatMap { try? JSONDecoder().decode(Ledger.self, from: $0) } ?? [:]
  }

  /// One play of `channelID`, as the live player opens it.
  static func record(_ channelID: Int, at date: Date = Date(), in defaults: UserDefaults = .standard) {
    var ledger = ledger(in: defaults)
    var entry = ledger[channelID] ?? Entry(plays: 0, lastAt: date)
    entry.plays += 1
    entry.lastAt = date
    ledger[channelID] = entry
    guard let data = try? JSONEncoder().encode(ledger) else { return }
    defaults.set(data, forKey: storageKey)
  }
}
