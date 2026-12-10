//
//  DownloadsAutomation.swift
//  Piratic
//
//  The two things the Downloads page's tips turn on (Sasha, 2026-12-03: «типсы на
//  автоматические загрузки» and «тип на удаление загрузок»), each a real setting with
//  its switch in Settings › Storage too:
//
//  - Automatic Downloads, as the TV app has it: the next two episodes of each series in
//    Continue Watching download by themselves, and go once watched.
//  - Remove Watched Downloads, as Podcasts' «Удаление старых загрузок»: a download that
//    has been watched is deleted.
//
//  Deleting never touches what is playing: the sweep skips the title on screen and
//  runs again when the Downloads page opens or the app comes back.
//

import Foundation
import KinoPubBackend
import PiraticKit
import PiraticLogging
import PiraticUI
import OSLog


@MainActor
enum AutoContinueDownloads {
  static let enabledKey = "downloads.autoContinueWatching"
  /// Keys (`DownloadsLibrary.key`) of what this downloaded, so «delete once watched»
  /// removes these and not what the viewer asked for by hand.
  private static let keysKey = "downloads.autoContinueWatching.keys"
  /// How many episodes ahead, from the one Continue Watching offers.
  nonisolated static let episodesAhead = 2

  static var isOn: Bool {
    get { UserDefaults.standard.bool(forKey: enabledKey) }
    set {
      UserDefaults.standard.set(newValue, forKey: enabledKey)
      if newValue { run(force: true) }
    }
  }

  static var downloadedKeys: Set<String> {
    get { Set(UserDefaults.standard.stringArray(forKey: keysKey) ?? []) }
    set { UserDefaults.standard.set(Array(newValue), forKey: keysKey) }
  }

  /// Drops a download from what this fetched (deleted, cancelled), so the same episode
  /// downloaded again by hand is not deleted once watched.
  static func forget(_ meta: DownloadMeta) {
    forget(key: DownloadsLibrary.key(meta))
  }

  static func forget(key: String) {
    var keys = downloadedKeys
    guard keys.remove(key) != nil else { return }
    downloadedKeys = keys
  }

  private static var lastRun: Date = .distantPast
  private static var running = false
  private static var observer: NSObjectProtocol?
  private static var watchObservers: [NSObjectProtocol] = []

  /// Listens for Continue Watching to arrive, and for anything being watched (unfinished
  /// downloads of watched episodes are cancelled); called once at launch.
  static func install() {
    guard observer == nil else { return }
    observer = NotificationCenter.default.addObserver(
      forName: .continueWatchingFetched, object: nil, queue: .main
    ) { _ in
      MainActor.assumeIsolated {
        run()
        DownloadsCleanup.scheduleWatchedCancel()
      }
    }
    // The player writes progress every few seconds and marks the end; a mark from the
    // title page or another device arrives as a refetch of Continue Watching.
    for name in [Notification.Name.localWatchProgressDidChange, .contentStoreDidInvalidateWatch] {
      watchObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
        MainActor.assumeIsolated { DownloadsCleanup.scheduleWatchedCancel() }
      })
    }
    // What was left from before this launch, once the restored downloads are listed.
    DownloadsCleanup.scheduleWatchedCancel(after: 10)
  }

  /// Looks at Continue Watching and downloads what is missing. At most every ten
  /// minutes unless `force`; never on a network Wi‑Fi only rules out.
  static func run(force: Bool = false) {
    guard isOn, FeatureFlags.downloadsEnabled, !running else { return }
    guard force || Date().timeIntervalSince(lastRun) > 600 else { return }
    lastRun = Date()
    running = true
    let cards = AppContext.shared.contentStore.cards(.continueWatching)
      .filter { $0.season != nil && $0.video != nil }
    Task { @MainActor in
      defer { running = false }
      guard await AutoDownloads.networkAllows() else {
        Logger.app.info("[AUTO DL] Continue Watching waits: network not allowed")
        return
      }
      for card in cards {
        // Switched off meanwhile: nothing more starts (what has started keeps going).
        guard isOn else { return }
        guard let season = card.season, let video = card.video else { continue }
        await download(mediaId: card.itemID, from: season, episode: video)
      }
    }
  }

  /// The offered episode and the one after it (into the next season when it ends).
  /// Never one before where the viewer is: the card may be an older snapshot, so the
  /// title's own answer (the episode Play opens, fetched now) is the floor, and watched
  /// episodes are skipped (Sasha, 2026-12-07: «нафига качать серию 1, если продолжаю
  /// с серии 2»). What this fetched earlier and is still on its way before that point
  /// is cancelled.
  private static func download(mediaId: Int, from season: Int, episode: Int) async {
    let center = AppContext.shared.downloadsCenter
    let service = AppContext.shared.contentService
    guard var item = try? await service.fetchDetails(for: "\(mediaId)", excludeLinks: true).item else { return }
    item.stampSeasons()
    let ordered = (item.seasons ?? []).flatMap { block in block.episodes.map { (block, $0) } }
    guard let offered = ordered.firstIndex(where: { $0.0.number == season && $0.1.number == episode }) else { return }
    var start = offered
    if item.playbackAction == .playAgain {
      // Everything watched: nothing ahead to fetch.
      start = ordered.endIndex
    } else if let current = item.primaryEpisode,
              let index = ordered.firstIndex(where: { $0.0.number == current.season.number
                                                      && $0.1.number == current.episode.number }) {
      start = max(offered, index)
    }
    cancelAutomatic(mediaId: mediaId, before: ordered[..<start].map { ($0.0.number, $0.1.number) })
    let wanted = ordered[start...].filter { !$0.1.isWatched }.prefix(episodesAhead).filter { pair in
      !center.isLiveOrStarting(itemID: mediaId, season: pair.0.number, video: pair.1.number)
        && center.activity(itemID: mediaId, season: pair.0.number, video: pair.1.number) == nil
        && center.downloadedTitle(itemID: mediaId, season: pair.0.number, video: pair.1.number) == nil
    }
    guard !wanted.isEmpty, isOn else { return }
    let seasons: [Season] = (item.seasons ?? []).compactMap { block in
      let numbers = Set(wanted.filter { $0.0.number == block.number }.map(\.1.number))
      guard !numbers.isEmpty else { return nil }
      var picked = Season(id: block.id, title: block.title, number: block.number,
                          watching: block.watching,
                          episodes: block.episodes.filter { numbers.contains($0.number) })
      picked.mediaId = block.mediaId
      return picked
    }
    let outcome = await AppContext.shared.seasonDownloadManager.downloadSeasons(
      mediaId: mediaId, seriesTitle: item.localizedTitle, seasons: seasons,
      quality: nil, using: service, title: item)
    switch outcome {
    case .queued(let count):
      Logger.app.info("[AUTO DL] \(mediaId): \(count) episodes queued from S\(season)E\(episode)")
      // Only what this request handed over: none of `wanted` was on the device or on
      // its way before, so what is on its way now is this request's (a manager may skip
      // an episode, and a skipped one the viewer starts by hand stays theirs). Asked of
      // the engines: `activities` lags a quarter of a second, and read here it was
      // always empty, so nothing was ever remembered as automatic and nothing it fetched
      // was cancelled or deleted once watched (2026-12-10).
      let accepted = wanted.filter { pair in
        center.isLiveOrStarting(itemID: mediaId, season: pair.0.number, video: pair.1.number)
      }
      downloadedKeys.formUnion(accepted.map { "\(mediaId)|\($0.0.number)|\($0.1.number)" })
    case .notEnoughSpace:
      // Automatic: no alert for something nobody pressed. Tried again next time.
      Logger.app.info("[AUTO DL] \(mediaId): not enough space, skipped")
    }
  }
}

extension AutoContinueDownloads {
  /// Stops what Automatic Downloads started for these episodes and has not finished
  /// (queued or downloading). Downloads started by hand are left alone; finished ones
  /// go with «delete once watched».
  fileprivate static func cancelAutomatic(mediaId: Int, before episodes: [(Int, Int)]) {
    guard !episodes.isEmpty else { return }
    let center = AppContext.shared.downloadsCenter
    let automatic = downloadedKeys
    for (season, video) in episodes where automatic.contains("\(mediaId)|\(season)|\(video)") {
      guard let activity = center.activity(itemID: mediaId, season: season, video: video) else { continue }
      Logger.app.info("[AUTO DL] \(mediaId): cancel S\(season)E\(video), before the current episode")
      center.cancel(activity)
    }
  }
}

@MainActor
enum DownloadsCleanup {
  static let enabledKey = "downloads.deleteWatched"

  static var isOn: Bool {
    get { UserDefaults.standard.bool(forKey: enabledKey) }
    set {
      UserDefaults.standard.set(newValue, forKey: enabledKey)
      if newValue { sweep() }
    }
  }

  /// Finished downloads that may go now: every watched one with Remove Watched on, the
  /// watched ones Automatic Downloads fetched otherwise. Never the title playing.
  static func removable(center: DownloadsCenter = AppContext.shared.downloadsCenter,
                        watched: Set<String>? = nil) -> [DownloadedTitle] {
    let watched = watched ?? DownloadWatched.keys(of: center.downloaded.map(\.meta))
    let automatic = AutoContinueDownloads.downloadedKeys
    let playing = PlaybackSession.shared.currentManager != nil ? PlaybackSession.shared.request?.itemID : nil
    return center.downloaded.filter { title in
      let key = DownloadsLibrary.key(title.meta)
      guard watched.contains(key), title.meta.id != playing else { return false }
      return isOn || automatic.contains(key)
    }
  }

  private static var watchedCancel: Task<Void, Never>?

  /// `cancelWatchedUnfinished` once things settle: progress arrives every few seconds.
  static func scheduleWatchedCancel(after seconds: Double = 3) {
    watchedCancel?.cancel()
    watchedCancel = Task { @MainActor in
      try? await Task.sleep(for: .seconds(seconds))
      guard !Task.isCancelled else { return }
      cancelWatchedUnfinished()
    }
  }

  /// Unfinished downloads (queued, paused, running) whose episode or film has been
  /// watched since they were asked for: nobody needs them any more (Sasha 2026-12-10,
  /// «че он не отменяет их после просмотра?»). Whoever started them — Automatic
  /// Downloads or a button — and whatever Remove Watched says, which is about finished
  /// files. Kept: one asked for when already watched (a rewatch offline), and the title
  /// playing.
  static func cancelWatchedUnfinished(center: DownloadsCenter = AppContext.shared.downloadsCenter) {
    guard FeatureFlags.downloadsEnabled, !center.activities.isEmpty else { return }
    let watched = DownloadWatched.keys(of: center.activities.map(\.meta))
    guard !watched.isEmpty else { return }
    let playing = PlaybackSession.shared.currentManager != nil ? PlaybackSession.shared.request?.itemID : nil
    let stale = center.activities.filter { activity in
      let key = DownloadsLibrary.key(activity.meta)
      return watched.contains(key) && !center.startedWatched.contains(key) && activity.meta.id != playing
    }
    guard !stale.isEmpty else { return }
    Logger.app.info("[DL CLEANUP] cancelling \(stale.count) unfinished downloads of watched episodes")
    for activity in stale { center.cancel(activity) }
  }

  /// Deletes what `removable` lists.
  static func sweep() {
    let center = AppContext.shared.downloadsCenter
    let titles = removable(center: center)
    guard !titles.isEmpty else { return }
    Logger.app.info("[DL CLEANUP] removing \(titles.count) watched downloads")
    center.delete(titles)
    var automatic = AutoContinueDownloads.downloadedKeys
    automatic.subtract(titles.map { DownloadsLibrary.key($0.meta) })
    AutoContinueDownloads.downloadedKeys = automatic
  }
}

extension Notification.Name {
  /// Continue Watching came from the network (`ContentStore`): Automatic Downloads looks.
  static let continueWatchingFetched = Notification.Name("Piratic.continueWatchingFetched")
}
