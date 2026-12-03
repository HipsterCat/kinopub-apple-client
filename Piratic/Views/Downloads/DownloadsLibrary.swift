//
//  DownloadsLibrary.swift
//  Piratic
//
//  What the Downloads page lists, as data: every download, finished or in flight, as
//  one entry; the page's options (group by series, hide watched, sort); and the series
//  groups and seasons built from them. Kept free of views so the rules can be tested.
//

import Foundation
import KinoPubBackend
import PiraticMedia

/// One download on the page, finished or on its way.
struct DownloadEntry: Identifiable {
  enum State {
    /// In flight; the row reads its live progress from the center by this id.
    case active(activityID: String)
    case done(DownloadedTitle)
  }

  let id: String
  let meta: DownloadMeta
  /// When it finished; now for one still downloading, so it leads «Сначала новые».
  let date: Date
  let state: State

  var isEpisode: Bool { meta.metadata.season != nil || meta.episode?.isEmpty == false }
  var season: Int? { meta.metadata.season }
  var episode: Int? { meta.metadata.video }

  var isActive: Bool {
    if case .active = state { return true }
    return false
  }

  var downloadedTitle: DownloadedTitle? {
    if case .done(let title) = state { return title }
    return nil
  }
}

/// The Downloads menu's two orders (Podcasts has the same pair).
enum DownloadsSort: String, CaseIterable, Hashable {
  case downloadDate
  case releaseDate

  var titleKey: String {
    switch self {
    case .downloadDate: "Downloads_SortDownloadDate"
    case .releaseDate: "Downloads_SortReleaseDate"
    }
  }

  var descendingTitleKey: String { "Sort_LatestFirst" }
  var ascendingTitleKey: String { "Sort_EarliestFirst" }
  var prefersDescending: Bool { true }
}

/// The page's options, kept per device.
enum DownloadsOptions {
  static let groupKey = "downloads.groupBySeries"
  static let hideWatchedKey = "downloads.hideWatched"
  static let sortKey = "downloads.sort"
  static let descendingKey = "downloads.sortDescending"
  static let coverStyleKey = "downloads.coverStyle"
}

/// A series (all its downloaded episodes) or a film, as one cell of the grouped grid.
struct DownloadGroup: Identifiable {
  let id: Int
  let title: String
  let entries: [DownloadEntry]

  var isSeries: Bool { entries.contains(where: \.isEpisode) }
  var latestDate: Date { entries.map(\.date).max() ?? .distantPast }
  var year: Int { entries.compactMap(\.meta.year).max() ?? 0 }
  var isDownloading: Bool { entries.contains(where: \.isActive) }
  var poster: String? {
    entries.lazy.compactMap { $0.meta.posterUrl }.first { !$0.isEmpty }
  }
}

/// A season of one series on its page.
struct DownloadSeasonSection: Identifiable {
  let season: Int
  let entries: [DownloadEntry]
  var id: Int { season }
}

enum DownloadsLibrary {

  /// Every download, in flight first by its own order, then the finished ones.
  @MainActor
  static func entries(activities: [DownloadActivity], downloaded: [DownloadedTitle], now: Date = Date()) -> [DownloadEntry] {
    let active = activities.map {
      DownloadEntry(id: "a:" + $0.id, meta: $0.meta, date: now, state: .active(activityID: $0.id))
    }
    // A download that just finished can be in both lists for a beat: the finished one wins.
    let doneKeys = Set(downloaded.map { key($0.meta) })
    let done = downloaded.map {
      DownloadEntry(id: "d:" + $0.id, meta: $0.meta, date: $0.date, state: .done($0))
    }
    return active.filter { !doneKeys.contains(key($0.meta)) } + done
  }

  /// Leaves out finished downloads already watched; one in flight always stays.
  static func visible(_ entries: [DownloadEntry], hidingWatched: Bool, watched: Set<String>) -> [DownloadEntry] {
    guard hidingWatched else { return entries }
    return entries.filter { $0.isActive || !watched.contains(key($0.meta)) }
  }

  /// The flat list: newest download (or newest release) first, or the other way.
  static func sorted(_ entries: [DownloadEntry], by sort: DownloadsSort, descending: Bool) -> [DownloadEntry] {
    entries.sorted { lhs, rhs in
      switch sort {
      // Strict both ways: a negated `<` is true for equal keys, which breaks the
      // sort's contract.
      case .downloadDate:
        if lhs.date == rhs.date { return releaseOrder(lhs, rhs) }
        return descending ? lhs.date > rhs.date : lhs.date < rhs.date
      case .releaseDate:
        if releaseKey(lhs) == releaseKey(rhs) { return lhs.date > rhs.date }
        return descending ? releaseOrder(rhs, lhs) : releaseOrder(lhs, rhs)
      }
    }
  }

  /// One cell per series or film, ordered by its newest download or its year.
  static func groups(_ entries: [DownloadEntry], by sort: DownloadsSort, descending: Bool) -> [DownloadGroup] {
    var order: [Int] = []
    var byID: [Int: [DownloadEntry]] = [:]
    for entry in entries {
      if byID[entry.meta.id] == nil { order.append(entry.meta.id) }
      byID[entry.meta.id, default: []].append(entry)
    }
    let groups = order.compactMap { id -> DownloadGroup? in
      guard let entries = byID[id], let first = entries.first else { return nil }
      return DownloadGroup(id: id, title: first.meta.localizedTitle, entries: entries)
    }
    return groups.sorted { lhs, rhs in
      switch sort {
      case .downloadDate:
        if lhs.latestDate == rhs.latestDate {
          return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
        return descending ? lhs.latestDate > rhs.latestDate : lhs.latestDate < rhs.latestDate
      case .releaseDate:
        if lhs.year == rhs.year {
          return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
        return descending ? lhs.year > rhs.year : lhs.year < rhs.year
      }
    }
  }

  /// A series' page: seasons in order, episodes in order inside each.
  static func seasons(of entries: [DownloadEntry]) -> [DownloadSeasonSection] {
    let bySeason = Dictionary(grouping: entries) { $0.season ?? 0 }
    return bySeason.keys.sorted().map { season in
      DownloadSeasonSection(
        season: season,
        entries: (bySeason[season] ?? []).sorted { ($0.episode ?? 0) < ($1.episode ?? 0) })
    }
  }

  /// One playable, whichever list it is in.
  static func key(_ meta: DownloadMeta) -> String {
    "\(meta.id)|\(meta.metadata.season.map(String.init) ?? "-")|\(meta.metadata.video.map(String.init) ?? "-")"
  }

  // MARK: - Release order

  /// Year, then season, then episode: the order things came out in, as far as a
  /// download knows it.
  private static func releaseKey(_ entry: DownloadEntry) -> [Int] {
    [entry.meta.year ?? 0, entry.season ?? 0, entry.episode ?? 0]
  }

  private static func releaseOrder(_ lhs: DownloadEntry, _ rhs: DownloadEntry) -> Bool {
    releaseKey(lhs).lexicographicallyPrecedes(releaseKey(rhs))
  }
}

/// Whether a download has been watched — on this device (local progress, the optimistic
/// mark) or by the account (the title's last known payload). For «Скрыть просмотренные»
/// and «Удаление старых загрузок».
@MainActor
enum DownloadWatched {
  static func keys(of metas: [DownloadMeta], context: AppContext = .shared) -> Set<String> {
    var snapshots: [Int: MediaItem?] = [:]
    var result = Set<String>()
    for meta in metas {
      let season = meta.metadata.season
      let video = meta.metadata.video
      let ref = MediaRef(itemID: meta.id, season: season, number: video)
      if let mark = context.libraryState.watched(ref) {
        if mark { result.insert(DownloadsLibrary.key(meta)) }
        continue
      }
      if context.localProgressStore.entry(forId: meta.id, season: season, episode: video)?.finished == true {
        result.insert(DownloadsLibrary.key(meta))
        continue
      }
      if snapshots[meta.id] == nil {
        snapshots[meta.id] = .some(context.localProgressStore.snapshot(for: meta.id))
      }
      guard let item = snapshots[meta.id] ?? nil else { continue }
      if let season {
        let episode = item.seasons?.first(where: { $0.number == season })?
          .episodes.first(where: { $0.number == video })
        if episode?.isWatched == true { result.insert(DownloadsLibrary.key(meta)) }
      } else if let film = item.videos?.first(where: { $0.number == video }) ?? item.videos?.first,
                film.isWatched {
        result.insert(DownloadsLibrary.key(meta))
      }
    }
    return result
  }
}

/// «6 серий».
func episodeCount(_ count: Int) -> String {
  String.localizedStringWithFormat("NewEpisodesCount".localized, count)
}
