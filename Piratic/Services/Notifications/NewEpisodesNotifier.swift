//
//  NewEpisodesNotifier.swift
//  Piratic
//
//  «Вышла новая серия» for the series the viewer follows (Sasha, 2026-11-29).
//
//  kino.pub's own inbox (`api2/v1.1/notifications`) answers, but stays empty on a real
//  account, so the signal is the followed list itself: `/v1/watching/serials?subscribed=1`
//  counts each series' episodes (`total`). Every time that list is fetched — opening the
//  app, coming back to it, the system's background refresh — the totals are compared
//  with the last ones seen; a series that grew gets one notification, «Раскопки: 7 новых
//  серий», with the series' localized wide cover. A later check replaces it while it is
//  still in Notification Center, so the count adds up instead of stacking. A series just followed and
//  the very first list only set the baseline, so nothing floods in.
//
//  iPhone, iPad and Mac. tvOS has no notification banners (the icon badge covers it).
//

import Foundation
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import OSLog
import PiraticLogging
import Observation
import Network
import SwiftUI
import PiraticUI
import ImageIO
import UniformTypeIdentifiers
#if canImport(UserNotifications)
@preconcurrency import UserNotifications
#endif
#if canImport(BackgroundTasks) && (os(iOS) || os(visionOS))
import BackgroundTasks
#endif

@MainActor
final class NewEpisodesNotifier {
  static let shared = NewEpisodesNotifier()

  /// Settings › Notifications › New Episodes and Seasons. On by default: the system asks
  /// for permission the first time there is something followed to watch.
  nonisolated static let enabledKey = "settings.notifications.newEpisodes"
  static var isEnabled: Bool {
    UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
  }

  nonisolated static let category = "piratic.newEpisode"
  nonisolated static let watchAction = "piratic.newEpisode.watch"
  nonisolated static let downloadAction = "piratic.newEpisode.download"

  private static let totalsKey = "notifications.newEpisodes.totals"

  /// Series id → episodes kino.pub counted the last time the followed list was seen.
  private var totals: [Int: Int] {
    didSet {
      let encoded = Dictionary(uniqueKeysWithValues: totals.map { (String($0.key), $0.value) })
      UserDefaults.standard.set(encoded, forKey: Self.totalsKey)
    }
  }
  private var hasBaseline: Bool
  private var announcing: Task<Void, Never>?
#if DEBUG
  private var simulated = false
#endif

  private init() {
    let stored = UserDefaults.standard.dictionary(forKey: Self.totalsKey) as? [String: Int]
    hasBaseline = stored != nil
    totals = Dictionary(uniqueKeysWithValues: (stored ?? [:]).compactMap { key, value in
      Int(key).map { ($0, value) }
    })
  }

  /// Told every followed list fetched from the network.
  func observe(_ items: [WatchingItem]) {
#if os(tvOS)
    return
#else
    var grown: [(item: WatchingItem, before: Int)] = []
#if DEBUG
    // `-PIRATICSimulateNewEpisode YES`: the first followed series' last episode counts as
    // new on the first list fetched, for checking the notification without waiting.
    if UserDefaults.standard.bool(forKey: "PIRATICSimulateNewEpisode"), !simulated,
       let first = items.first(where: { ($0.total ?? 0) > 1 }), let total = first.total {
      simulated = true
      hasBaseline = true
      totals[first.id] = total - 1
    }
#endif
    var next: [Int: Int] = [:]
    for item in items {
      guard let total = item.total else { continue }
      next[item.id] = total
      if hasBaseline, let before = totals[item.id], total > before {
        grown.append((item, before))
      }
    }
    totals = next
    hasBaseline = true
    Logger.app.info("[NEW EPISODES] followed list: \(items.count) series, \(grown.count) grew")
    let auto = AutoDownloads.shared
    grown = grown.filter { Self.isEnabled || auto.isOn($0.item.id) }
    guard !grown.isEmpty else { return }
    let previous = announcing
    announcing = Task { @MainActor in
      await previous?.value
      let notify = Self.isEnabled ? await NotificationPermission.shared.allowsDelivery() : false
      for entry in grown {
        await announce(entry.item, before: entry.before,
                       notify: notify, download: auto.isOn(entry.item.id))
      }
    }
#endif
  }

  /// Waits for notifications being posted — the background refresh holds its task
  /// open until they are.
  func finishAnnouncing() async {
    await announcing?.value
  }

  /// Account switch: the next account starts from its own baseline.
  func reset() {
    totals = [:]
    hasBaseline = false
    UserDefaults.standard.removeObject(forKey: Self.totalsKey)
  }

  // MARK: - Posting

  /// The episodes beyond the first `before` (kino.pub's order) are the new ones: told
  /// about when `notify`, downloaded when `download`.
  private func announce(_ item: WatchingItem, before: Int, notify: Bool, download: Bool) async {
#if canImport(UserNotifications) && !os(tvOS)
    let details: MediaItem
    do {
      details = try await AppContext.shared.contentService
        .fetchDetails(for: "\(item.id)", excludeLinks: true).item
    } catch {
      Logger.app.error("[NEW EPISODES] details for \(item.id) failed: \(error.localizedDescription)")
      return
    }
    let seasons = details.seasons ?? []
    let all = seasons.flatMap { season in season.episodes.map { (season: season.number, episode: $0) } }
    guard all.count > before else { return }
    func released(after count: Int) -> [(season: Int, episode: Episode)] {
      all.dropFirst(count).filter { !$0.episode.files.isEmpty || $0.episode.duration >= 60 }
    }
    let fresh = released(after: before)
    guard !fresh.isEmpty else { return }
    if download { await autoDownload(fresh, of: details) }
    guard notify else { return }

    // One notification per series: one for this series still in Notification Center is
    // replaced, and the count runs from the episodes it already announced.
    let center = UNUserNotificationCenter.current()
    let identifier = "new-episodes-\(details.id)"
    var start = before
    if let earlier = await center.deliveredNotifications()
      .first(where: { $0.request.identifier == identifier }),
       let earlierBefore = earlier.request.content.userInfo["before"] as? Int {
      start = min(start, earlierBefore)
    }
    let announced = released(after: start)
    guard let first = announced.first else { return }
    let seasonBefore = all.prefix(start).map(\.season).max() ?? 0
    let opens = first.season > seasonBefore && seasonBefore > 0

    // «Раскопки: 7 новых серий» and nothing listed (Sasha, 2026-12-01). One episode
    // names itself under the title; a new season says so.
    let content = UNMutableNotificationContent()
    let count = NewEpisodesCountText(announced.count)?.formatted() ?? ""
    content.title = "\(details.localizedTitle): \(count)"
    if opens {
      content.body = "NewEpisodes_Season".localized
    } else if announced.count == 1 {
      let name = await Self.episodeName(first.episode, season: first.season, of: details)
      content.body = EpisodeText(season: first.season, number: first.episode.number,
                                 name: name, seasonCount: seasons.count).formatted(.long)
    }
    content.sound = .default
    content.threadIdentifier = "series-\(details.id)"
    content.categoryIdentifier = Self.category
    content.userInfo = [
      "mediaId": details.id, "before": start,
      "season": first.season, "episode": first.episode.number,
      "episodes": announced.map { [$0.season, $0.episode.number] },
    ]
    // The series' own wide cover in the cover language (ru cover → en cover → textless
    // backdrop → kino.pub wide, the worker's chain), never an episode still.
    if let cover = Self.seriesCoverURL(details),
       let attachment = await Self.attachment(from: cover, id: "\(details.id)-\(announced.count)") {
      content.attachments = [attachment]
    }
    center.removeDeliveredNotifications(withIdentifiers: [identifier])
    let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
    do {
      try await center.add(request)
      Logger.app.info("[NEW EPISODES] \(details.id): \(announced.count) new from S\(first.season)E\(first.episode.number)")
    } catch {
      Logger.app.error("[NEW EPISODES] post failed: \(error.localizedDescription)")
    }
#endif
  }

  /// The episode's name in the app's language. A fresh episode often comes from kino.pub
  /// with only its English name («How to Tell If You Are a Demigod», Sasha 2026-12-01);
  /// in Russian, TMDB's Russian name takes its place when TMDB has one.
  private static func episodeName(_ episode: Episode, season: Int, of title: MediaItem) async -> String? {
    let supplied = episode.displayName
    guard MediaLanguage.current == .ru, !(supplied?.containsCyrillic ?? false) else { return supplied }
    let schedule = await AppContext.shared.metadataService
      .schedule(for: MediaIdentity(mediaItem: title), season: season, language: "ru")
    let russian = EpisodeTitle.meaningful(
      schedule.first(where: { $0.seasonNumber == season && $0.episodeNumber == episode.number })?.name)
    return russian?.containsCyrillic == true ? russian : supplied
  }

  /// The title's wide cover as every wide title card asks for it.
  private static func seriesCoverURL(_ item: MediaItem) -> URL? {
    let card = MediaCard(item).withLandscapeImage(MediaCard.titleWideArtwork(posters: item.posters))
    return URL(string: card.landscapeArtworkURL ?? card.posterURL)
  }

#if canImport(UserNotifications) && !os(tvOS)
  /// The picture re-encoded as JPEG (the worker may answer WebP, which a notification
  /// attachment does not take), saved where the notification can take it (it moves the file).
  private static func attachment(from url: URL, id: String) async -> UNNotificationAttachment? {
    do {
      let (data, response) = try await URLSession.shared.data(from: url)
      guard (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty,
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
      let file = FileManager.default.temporaryDirectory
        .appendingPathComponent("new-episodes-\(id)-\(UUID().uuidString)").appendingPathExtension("jpg")
      guard let destination = CGImageDestinationCreateWithURL(
        file as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
      CGImageDestinationAddImage(destination, image,
                                 [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
      guard CGImageDestinationFinalize(destination) else { return nil }
      return try UNNotificationAttachment(identifier: id, url: file,
                                          options: [UNNotificationAttachmentOptionsTypeHintKey: UTType.jpeg.identifier])
    } catch {
      return nil
    }
  }

  /// Watch / Download on a new-episode notification.
  static func registerCategory() {
    // Only Sendable values cross into the completion handler, which runs off the main
    // actor; the category itself is built there.
    let identifier = category
    let watch = (id: watchAction, title: "NewEpisodes_Watch".localized)
    let download = FeatureFlags.downloadsEnabled
      ? (id: downloadAction, title: "NewEpisodes_Download".localized) : nil
    UNUserNotificationCenter.current().getNotificationCategories { existing in
      var actions = [UNNotificationAction(identifier: watch.id, title: watch.title, options: [.foreground])]
      if let download {
        actions.append(UNNotificationAction(identifier: download.id, title: download.title, options: []))
      }
      var all = existing.filter { $0.identifier != identifier }
      all.insert(UNNotificationCategory(identifier: identifier, actions: actions,
                                        intentIdentifiers: [], options: []))
      UNUserNotificationCenter.current().setNotificationCategories(all)
    }
  }
#endif

  // MARK: - Download from a notification

  /// Downloads the episodes a notification announced, by their numbers — Download on the
  /// notification. A shortage of space comes back as a notification, since there is no
  /// page to show it on.
  func downloadEpisodes(mediaId: Int, _ numbers: [(season: Int, episode: Int)]) async {
#if !os(tvOS)
    let service = AppContext.shared.contentService
    guard var item = try? await service.fetchDetails(for: "\(mediaId)", excludeLinks: true).item else { return }
    item.stampSeasons()
    let seasons: [Season] = (item.seasons ?? []).compactMap { season in
      let wanted = Set(numbers.filter { $0.season == season.number }.map(\.episode))
      let episodes = season.episodes.filter { wanted.contains($0.number) }
      guard !episodes.isEmpty else { return nil }
      var picked = Season(id: season.id, title: season.title, number: season.number,
                          watching: season.watching, episodes: episodes)
      picked.mediaId = season.mediaId
      return picked
    }
    guard !seasons.isEmpty else { return }
    let outcome = await AppContext.shared.seasonDownloadManager.downloadSeasons(
      mediaId: mediaId, seriesTitle: item.localizedTitle, seasons: seasons,
      quality: nil, using: service, title: item)
    if case .notEnoughSpace(let shortage) = outcome {
      Self.postShortage(shortage, title: item.localizedTitle)
    }
#endif
  }

  /// Hands the new episodes to the season downloader, grouped by season.
  private func autoDownload(_ episodes: [(season: Int, episode: Episode)], of title: MediaItem) async {
#if !os(tvOS)
    guard FeatureFlags.downloadsEnabled, !episodes.isEmpty else { return }
    var item = title
    let id = item.id
    guard await AutoDownloads.networkAllows() else {
      Logger.app.info("[NEW EPISODES] auto-download of \(id) waits: network not allowed")
      return
    }
    item.stampSeasons()
    let seasons: [Season] = (item.seasons ?? []).compactMap { season in
      let wanted = Set(episodes.filter { $0.season == season.number }.map(\.episode.number))
      guard !wanted.isEmpty else { return nil }
      var picked = Season(id: season.id, title: season.title, number: season.number,
                          watching: season.watching,
                          episodes: season.episodes.filter { wanted.contains($0.number) })
      picked.mediaId = season.mediaId
      return picked
    }
    let outcome = await AppContext.shared.seasonDownloadManager.downloadSeasons(
      mediaId: item.id, seriesTitle: item.localizedTitle, seasons: seasons,
      quality: nil, using: AppContext.shared.contentService, title: item)
    switch outcome {
    case .queued(let count):
      Logger.app.info("[NEW EPISODES] auto-download of \(id): \(count) queued")
    case .notEnoughSpace(let shortage):
      Self.postShortage(shortage, title: item.localizedTitle)
    }
#endif
  }

  static func postShortage(_ shortage: DownloadSpaceShortage, title: String) {
#if canImport(UserNotifications) && !os(tvOS)
    let content = UNMutableNotificationContent()
    content.title = "Downloads_NoSpaceTitle".localized
    content.subtitle = title
    content.body = shortage.message
    content.sound = .default
    UNUserNotificationCenter.current().add(
      UNNotificationRequest(identifier: "no-space-\(shortage.id)", content: content, trigger: nil))
#endif
  }
}

// MARK: - Taps

/// Where a tapped notification leads. A tap can arrive before any window exists (the app
/// launched by it), so the title waits here until a library window takes it.
@MainActor
@Observable
final class NotificationRoute {
  static let shared = NotificationRoute()
  var pendingTitleID: Int?
}

#if canImport(UserNotifications) && !os(tvOS)
/// The app's one notification delegate: banners while the app is open, a new-episode
/// tap opens its title, Download starts it, any other tap opens Downloads (what the
/// download notifications always did).
final class AppNotificationDelegate: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
  static let shared = AppNotificationDelegate()

  @MainActor
  static func install() {
    UNUserNotificationCenter.current().delegate = shared
    NewEpisodesNotifier.registerCategory()
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter,
                              willPresent notification: UNNotification,
                              withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
    completionHandler([.banner, .list, .sound])
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter,
                              didReceive response: UNNotificationResponse,
                              withCompletionHandler completionHandler: @escaping () -> Void) {
    let info = response.notification.request.content.userInfo
    let mediaId = info["mediaId"] as? Int
    // Every announced episode; a notification from before 2026-12-01 names only its first.
    let listed: [(season: Int, episode: Int)] = (info["episodes"] as? [[Int]] ?? []).compactMap { pair in
      pair.count == 2 ? (season: pair[0], episode: pair[1]) : nil
    }
    let episodes: [(season: Int, episode: Int)]
    if listed.isEmpty, let season = info["season"] as? Int, let episode = info["episode"] as? Int {
      episodes = [(season: season, episode: episode)]
    } else {
      episodes = listed
    }
    let action = response.actionIdentifier
    Task { @MainActor in
      if let mediaId {
        if action == NewEpisodesNotifier.downloadAction, !episodes.isEmpty {
#if os(iOS) || os(visionOS)
          // Launched in the background for the button: a few seconds to queue it.
          let work = BackgroundWork("New episode download")
          await NewEpisodesNotifier.shared.downloadEpisodes(mediaId: mediaId, episodes)
          work.end()
#else
          await NewEpisodesNotifier.shared.downloadEpisodes(mediaId: mediaId, episodes)
#endif
        } else if action != UNNotificationDismissActionIdentifier {
          NotificationRoute.shared.pendingTitleID = mediaId
        }
      } else {
        NotificationCenter.default.post(name: .openDownloads, object: nil)
      }
    }
    completionHandler()
  }
}
#endif

// MARK: - Background refresh

/// Looks at the followed list now and then while the app is not in front: iOS's
/// `BGAppRefreshTask` (the system picks the moment, usually a few times a day), and on
/// the Mac `NSBackgroundActivityScheduler` while the app runs.
///
/// A few times a day, not hourly (2026-12-03, after the kino.pub ban): an account asking
/// for its followed list every hour around the clock reads as a script, not a person.
/// Nothing is asked without a kino.pub session.
@MainActor
enum NewEpisodesBackgroundRefresh {
  static let identifier = "com.soda.kinopub.newEpisodes"
  /// The least time between two background looks, on every platform.
  static let minimumInterval: TimeInterval = 5 * 60 * 60
  private static let lastRunKey = "newEpisodes.background.lastRun"

#if os(macOS)
  private static var scheduler: NSBackgroundActivityScheduler?
#endif

  /// At launch, before the first scene.
  static func register() {
#if os(iOS) || os(visionOS)
    BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
      MainActor.assumeIsolated { handle(task) }
    }
#elseif os(macOS)
    let activity = NSBackgroundActivityScheduler(identifier: identifier)
    activity.repeats = true
    activity.interval = minimumInterval
    activity.tolerance = 60 * 60
    activity.qualityOfService = .utility
    activity.schedule { completion in
      Task { @MainActor in
        await refresh()
        completion(.finished)
      }
    }
    scheduler = activity
#endif
  }

  /// Asks for the next run, `minimumInterval` away at least — when the app goes to the
  /// background.
  static func schedule() {
#if os(iOS) || os(visionOS)
    let request = BGAppRefreshTaskRequest(identifier: identifier)
    request.earliestBeginDate = Date(timeIntervalSinceNow: minimumInterval)
    do {
      try BGTaskScheduler.shared.submit(request)
    } catch {
      Logger.app.debug("[NEW EPISODES] background refresh not scheduled: \(error.localizedDescription)")
    }
#endif
  }

  /// The followed list, fetched fresh — its observers post what is new.
  static func refresh() async {
    guard NewEpisodesNotifier.isEnabled,
          (AppContext.shared.accessTokenService.token() as AccessToken?) != nil else { return }
    // The system may run the task early or twice in a row (a relaunch reschedules it).
    let defaults = UserDefaults.standard
    if let last = defaults.object(forKey: lastRunKey) as? Date,
       Date().timeIntervalSince(last) < minimumInterval - 30 * 60 { return }
    defaults.set(Date(), forKey: lastRunKey)
    _ = try? await WatchingListCache.shared.serials(
      subscribedOnly: true, using: AppContext.shared.contentService, force: true)
    await NewEpisodesNotifier.shared.finishAnnouncing()
  }

#if os(iOS) || os(visionOS)
  private static func handle(_ task: BGTask) {
    schedule()
    let work = Task { @MainActor in
      await refresh()
      task.setTaskCompleted(success: !Task.isCancelled)
    }
    task.expirationHandler = { work.cancel() }
  }
#endif
}

// MARK: - Auto-download

/// «Скачивать новые серии» on a series' Download menu (Sasha, 2026-11-29): a new episode
/// of that series is downloaded as soon as the followed list shows it — the same check
/// that posts the notification — through the free-space check. Wi‑Fi only by default.
@MainActor
@Observable
final class AutoDownloads {
  static let shared = AutoDownloads()

  private static let seriesKey = "downloads.autoNewEpisodes"
  static let wifiOnlyKey = "downloads.autoNewEpisodes.wifiOnly"

  static var wifiOnly: Bool {
    UserDefaults.standard.object(forKey: wifiOnlyKey) as? Bool ?? true
  }

  private(set) var series: Set<Int> {
    didSet { UserDefaults.standard.set(Array(series), forKey: Self.seriesKey) }
  }

  private init() {
    series = Set(UserDefaults.standard.array(forKey: Self.seriesKey) as? [Int] ?? [])
  }

  func isOn(_ id: Int) -> Bool { series.contains(id) }

  func set(_ id: Int, _ on: Bool) {
    if on { series.insert(id) } else { series.remove(id) }
    // A new episode downloaded on its own is announced — ask now, in context.
    if on { NotificationPermission.shared.requestInContext() }
  }

  func binding(for id: Int) -> Binding<Bool> {
    Binding(get: { self.isOn(id) }, set: { self.set(id, $0) })
  }

  /// True when the network may carry an automatic download now: not cellular or a
  /// personal hotspot when Wi‑Fi only is on, and not Low Data Mode ever.
  static func networkAllows() async -> Bool {
    let path = await withCheckedContinuation { (done: CheckedContinuation<NWPath, Never>) in
      let monitor = NWPathMonitor()
      monitor.pathUpdateHandler = { path in
        monitor.cancel()
        done.resume(returning: path)
      }
      monitor.start(queue: DispatchQueue(label: "piratic.autodownload.path"))
    }
    guard path.status == .satisfied, !path.isConstrained else { return false }
    return !(wifiOnly && path.isExpensive)
  }
}

private extension String {
  var containsCyrillic: Bool {
    unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
  }
}
