//
//  MediaLinksResolver.swift
//  Piratic
//
//  Fills in the video links a `nolinks=1` details call left out.
//
//  A series detail response carries a full link ladder for every episode of every
//  season — on a long-running show that is most of the payload, and at most one
//  episode's worth is ever used. So the detail page asks for the item without links
//  (`ItemDetailsRequest(excludeLinks:)`) and the links for a single episode are fetched
//  here, from `/v1/items/media-links?mid=`, at the moment that episode is needed.
//
//  `Episode` is a value: `filled(_:using:)` gives back a copy with its links, and the
//  answer is remembered here, so whoever holds another copy — the seasons rail, the
//  player, next-episode — gets it too. A second play costs no second request.
//

import Foundation
import KinoPubBackend
import PiraticLogging
import OSLog

@MainActor
final class MediaLinksResolver {

  static let shared = MediaLinksResolver()

  /// One request per media id, however many callers ask at once.
  private var inFlight: [Int: Task<MediaLinks?, Never>] = [:]
  private var isWarmingBanner = false

  /// What came back, by media id. The links are signed and expire, so an answer is not
  /// kept for a session that stays open for days.
  private var resolved: [Int: (links: MediaLinks, at: Date)] = [:]
  private static let lifetime: TimeInterval = 30 * 60

  /// At most one speculative banner request globally. Play joins it or uses its cached
  /// answer through `links`, just as it would for any other link lookup.
  func warm(forMediaId id: Int, using service: VideoContentService) async {
    guard !isWarmingBanner, !Task.isCancelled else { return }
    isWarmingBanner = true
    defer { isWarmingBanner = false }
    _ = await links(forMediaId: id, using: service)
  }

  /// Bumped by `clear()`: a fetch started before it (another account, the old server or
  /// stream type) is neither stored nor joined by a later play.
  private var generation = 0

  /// `episode` with its files and subtitles, if it has none. Unchanged when there is still
  /// nothing playable — the caller shows the failure, this does not throw over a stream
  /// that may yet be resolvable from a local download.
  func filled(_ episode: Episode, using service: VideoContentService) async -> Episode {
    // Not `files.isEmpty`: a `nolinks=1` payload still lists the quality ladder, it just
    // gives no links for any rung of it.
    guard !episode.files.hasPlayableURLs else { return episode }
    guard let links = await links(forMediaId: episode.id, using: service) else { return episode }
    var filled = episode
    filled.files = links.files
    // `nolinks` is documented as dropping video links; whether it also drops subtitle
    // links is not, so only fill what is actually missing.
    if filled.subtitles.isEmpty {
      filled.subtitles = links.subtitles
    }
    Logger.app.info(
      "media-links mid=\(episode.id) files=\(links.files.count) subs=\(links.subtitles.count) best=\(links.files.first?.quality ?? "none")"
    )
    return filled
  }

  /// The answer for one media id is stale — the CDN refused its links (they are signed for
  /// the IP that asked, and the IP changed): the next ask goes to kino.pub again.
  func invalidate(_ id: Int) {
    resolved[id] = nil
  }

  /// `episode`'s links from kino.pub's *other* server, for when every link of the usual
  /// one failed twice over — the CDN host refused or never answered (Sasha, 2026-12-10:
  /// «амстердам дерьмовый сервер бывает»). kino.pub picks the server per device
  /// («Расположение сервера», `serverLocation`) and signs the links for it, so the device
  /// is switched for the one `media-links` call and set back straight after. Russia is
  /// the other one when the usual is not; from Dubai it starts 1–4 s slower than
  /// Amsterdam, so it is the backup, never the default. Nil when there is no other server
  /// or it had nothing playable.
  func filledFromOtherServer(_ episode: Episode, using service: VideoContentService,
                             devices: DeviceService) async -> Episode? {
    var switched: (deviceID: Int, settings: DeviceSettings, original: Int)?
    defer {
      if let switched {
        var restored = switched.settings
        restored.serverLocation = switched.original
        Task { try? await devices.updateSettings(deviceId: switched.deviceID, settings: restored) }
      }
    }
    do {
      let device = try await devices.fetchCurrentDevice()
      var settings = try await devices.fetchSettings(deviceId: device.id)
      let original = settings.serverLocation
      let others = settings.serverLocationOptions.filter { $0.id != original }
      guard let other = others.first(where: Self.isRussia) ?? others.first else { return nil }
      settings.serverLocation = other.id
      try await devices.updateSettings(deviceId: device.id, settings: settings)
      switched = (device.id, settings, original)
      Logger.app.notice("media-links mid=\(episode.id): asking server \(other.label, privacy: .public) instead of \(original)")
      // Straight to kino.pub: not the cache, not a fetch already running for the usual server.
      let links = try await service.fetchMediaLinks(mediaId: episode.id)
      guard links.files.hasPlayableURLs else { return nil }
      var filled = episode
      filled.files = links.files
      if filled.subtitles.isEmpty { filled.subtitles = links.subtitles }
      return filled
    } catch {
      Logger.app.error("media-links mid=\(episode.id) from the other server failed: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  private static func isRussia(_ option: DeviceSettingOption) -> Bool {
    let label = option.label.lowercased()
    return label.contains("росс") || label.contains("russia")
  }

  /// Another account's links are not this one's.
  func clear() {
    resolved = [:]
    inFlight = [:]
    generation += 1
  }

  func links(forMediaId id: Int, using service: VideoContentService) async -> MediaLinks? {
    if let known = resolved[id], Date().timeIntervalSince(known.at) < Self.lifetime { return known.links }
    if let existing = inFlight[id] { return await existing.value }
    let task = Task<MediaLinks?, Never> {
      do {
        return try await service.fetchMediaLinks(mediaId: id)
      } catch {
        Logger.app.error("media-links failed for \(id): \(error)")
        return nil
      }
    }
    let started = generation
    inFlight[id] = task
    let result = await task.value
    guard started == generation else { return result }
    inFlight[id] = nil
    if let result, result.files.hasPlayableURLs { resolved[id] = (result, Date()) }
    return result
  }

  /// A fresh link to the file a download was fetching (`meta`: its title, season and
  /// episode, quality), for when the CDN refused the old one — kino.pub signs file links
  /// for about a day, so a download left paused past that cannot go on from its own.
  /// The same file by its path where the ladder still has it, else the same quality,
  /// else the best one. Nil when kino.pub gives nothing playable.
  func freshFileURL(for meta: DownloadMeta, replacing old: URL,
                    using service: VideoContentService) async -> URL? {
    await freshFile(for: meta, replacing: old, using: service).flatMap { URL(string: $0.url.http) }
  }

  /// The file behind `freshFileURL`, with all its links (mp4 and HLS).
  func freshFile(for meta: DownloadMeta, replacing old: URL,
                 using service: VideoContentService) async -> FileInfo? {
    guard let item = try? await service.fetchDetails(for: String(meta.id), excludeLinks: true).item else {
      return nil
    }
    let mediaID: Int?
    if let season = meta.metadata.season {
      mediaID = item.seasons?.first(where: { $0.number == season })?
        .episodes.first(where: { $0.number == meta.metadata.video })?.id
    } else {
      let videos = item.videos ?? []
      mediaID = (videos.first(where: { $0.number == meta.metadata.video }) ?? videos.first)?.id
    }
    guard let mediaID else { return nil }
    invalidate(mediaID)
    guard let files = await links(forMediaId: mediaID, using: service)?.files else { return nil }
    let candidates = files.filter { !$0.url.http.isEmpty }
    let file = candidates.first(where: { URL(string: $0.url.http)?.path == old.path })
      ?? meta.quality.flatMap { quality in
        candidates.first(where: { $0.honestQualityLabel == quality || $0.quality == quality })
      }
      ?? candidates.max(by: { $0.downloadRank < $1.downloadRank })
    return file
  }
}
