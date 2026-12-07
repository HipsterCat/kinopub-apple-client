import Foundation
import PiraticMedia

/// The viewer's own TMDB key, read fresh on every request (Settings can change it while
/// the app runs). Nil means "go through the worker proxy".
public protocol TMDBDirectAccessProviding: Sendable {
  func directAPIKey() -> String?
}

/// TMDB implementation of `MetadataSource`. Talks to the Cloudflare Worker proxy, which
/// holds KinoPub's key — or, while the viewer has their own key switched on, to
/// api.themoviedb.org directly with it. The worker mirrors TMDB's `/3/…` paths, so only
/// the host and the credential change.
public final class TMDBSource: MetadataSource, Sendable {
  public let id: MetadataSourceID = .tmdb

  public var isConfigured: Bool { configuration.isConfigured || directKey != nil }

  public static let directBaseURL = URL(string: "https://api.themoviedb.org")!

  private let configuration: MetadataConfiguration
  private let directAccess: TMDBDirectAccessProviding?
  private let client: MetadataHTTPClient
  private let cache: MetadataCache

  private static let idTTL: TimeInterval = 60 * 60 * 24 * 365 * 50 // ~forever
  private static let detailsTTL: TimeInterval = 60 * 60 * 24 * 30
  private static let seasonTTL: TimeInterval = 60 * 60 * 12
  /// A season that aired lately and is still being filled in on TMDB (no stills, no
  /// synopsis, «Episode 1» names): asked again after this, not after half a day (Sasha
  /// 2026-12-02: a premiere kept kino.pub's frames and no synopsis long after TMDB had them).
  static let unfinishedSeasonTTL: TimeInterval = 60 * 20
  static let recentAirWindow: TimeInterval = 60 * 60 * 24 * 60

  public init(
    configuration: MetadataConfiguration,
    client: MetadataHTTPClient = MetadataHTTPClient(),
    cache: MetadataCache = MetadataCache(),
    directAccess: TMDBDirectAccessProviding? = nil
  ) {
    self.configuration = configuration
    self.directAccess = directAccess
    self.client = client
    self.cache = cache
  }

  // MARK: - MetadataSource

  public func titleMetadata(for identity: MediaIdentity) async throws -> TitleMetadata? {
    guard isConfigured else { throw MetadataError.notConfigured }
    let (resolved, findDebug) = await resolveID(for: identity)
    guard let resolved else {
      var empty = TitleMetadata()
      empty.debugLog = [findDebug]
      return empty
    }
    let (details, detailsDebug) = await fetchDetails(id: resolved.tmdbId, type: resolved.type)
    guard let details else {
      var empty = TitleMetadata()
      empty.debugLog = [findDebug, detailsDebug]
      return empty
    }
    var meta = mapDetails(details, type: resolved.type, tmdbId: resolved.tmdbId)
    meta.debugLog = [findDebug, detailsDebug]
    // The details carry the videos in the app's language and English. A title made in a
    // third language gets its own videos in one more call — Korean teasers are often the
    // only ones a Korean series has.
    if let original = details.originalLanguage?.lowercased(), !original.isEmpty,
       !videoLanguages.contains(original) {
      let (extra, videosDebug) = await fetchVideos(id: resolved.tmdbId, type: resolved.type,
                                                   language: original)
      meta.trailers += extra.compactMap(Self.trailer(from:))
      meta.debugLog.append(videosDebug)
    }
    if resolved.type == .tv {
      await applyEpisodeGroupsIfNeeded(details: details, tmdbId: resolved.tmdbId, meta: &meta)
    }
    return meta
  }

  public func artwork(for identity: MediaIdentity) async throws -> Artwork? {
    try await titleMetadata(for: identity)?.artwork
  }

  public func cast(for identity: MediaIdentity) async throws -> [CastMember] {
    try await titleMetadata(for: identity)?.cast ?? []
  }

  public func nextEpisode(for identity: MediaIdentity) async throws -> EpisodeRef? {
    try await titleMetadata(for: identity)?.nextEpisode
  }

  public func schedule(for identity: MediaIdentity, season: Int) async throws -> [EpisodeSchedule] {
    try await schedule(for: identity, season: season, language: nil)
  }

  /// `language` nil uses the configured one (`ru-RU`). An explicit tag is a second
  /// grid — English titles, cached apart from the first — so a kino.pub episode
  /// named in either language can still match.
  public func schedule(for identity: MediaIdentity, season: Int,
                       language: String?) async throws -> [EpisodeSchedule] {
    guard isConfigured else { throw MetadataError.notConfigured }
    let (resolved, _) = await resolveID(for: identity)
    guard let resolved, resolved.type == .tv else {
      return []
    }
    // Flat season=1 titles: prefer remapped Production groups over /season/N absolute eps.
    if let remapped = await remappedSchedule(tmdbId: resolved.tmdbId, season: season) {
      return remapped
    }
    return try await fetchSeason(tmdbId: resolved.tmdbId, season: season, language: language)
  }

  public func personMetadata(id: Int) async throws -> PersonMetadata? {
    guard isConfigured else { throw MetadataError.notConfigured }
    let details = try await fetchPerson(id: id, language: configuration.language)
    // Second pass in English when the app language is not English — join on credit
    // id so titles/names demote Hangul/CJK when a RU or EN form exists
    // (`docs/providers/tmdb.md`, Sasha person page 2026-11-26).
    let english: TMDBPersonDetails?
    if configuration.language.lowercased().hasPrefix("en") {
      english = details
    } else {
      english = try? await fetchPerson(id: id, language: "en-US")
    }
    return mapPerson(details, english: english)
  }

  // MARK: - Resolve

  private struct Resolved: Sendable {
    let tmdbId: Int
    let type: TMDBMediaType
  }

  /// `tv/343022` → its type and number.
  static func linkedID(_ raw: String?) -> (tmdbId: Int, type: TMDBMediaType)? {
    guard let parts = raw?.split(separator: "/"), parts.count == 2,
          let type = TMDBMediaType(rawValue: String(parts[0])),
          let id = Int(parts[1]), id > 0 else { return nil }
    return (id, type)
  }

  private func resolveID(for identity: MediaIdentity) async -> (Resolved?, SourceDebugEntry) {
    if let linked = Self.linkedID(identity.linkedTMDB) {
      return (Resolved(tmdbId: linked.tmdbId, type: linked.type),
              SourceDebugEntry(source: .tmdb, endpoint: "linked", url: identity.linkedTMDB ?? "",
                               proxied: isConfigured, succeeded: true,
                               responseBody: "TMDB id linked in the worker."))
    }
    guard let imdb = identity.imdb, !imdb.isEmpty else {
      return (nil, SourceDebugEntry(source: .tmdb, endpoint: "find", url: "(no imdb id on this title)",
                                    proxied: isConfigured, succeeded: false, responseBody: "Skipped — no IMDb id from kino.pub."))
    }
    let key = "tmdb/find/\(imdb)"
    let findPath = "/3/find/\(imdb)"

    let entry = await cache.deduped(key: key, ttl: Self.idTTL) { [self] in
      do {
        let url = try makeURL(path: findPath, query: [
          URLQueryItem(name: "external_source", value: "imdb_id"),
          URLQueryItem(name: "language", value: configuration.language),
        ])
        let data = try await fetch(url)
        let response = try client.decode(TMDBFindResponse.self, from: data)
        guard let match = response.match(preferSeries: identity.isSeries) else {
          return MetadataCache.Entry(payload: Data(), isNegative: true)
        }
        let payload = TMDBResolvedID(tmdbId: match.id, type: match.type.rawValue)
        let encoded = try await cache.encode(payload)
        return MetadataCache.Entry(payload: encoded, isNegative: false)
      } catch MetadataError.httpStatus(404) {
        return MetadataCache.Entry(payload: Data(), isNegative: true)
      } catch {
        // Transient — don't cache.
        return nil
      }
    }

    let debugURL = (try? makeURL(path: findPath, query: [])).map(\.absoluteString) ?? findPath
    guard let entry else {
      return (nil, SourceDebugEntry(source: .tmdb, endpoint: "find", url: debugURL, proxied: isConfigured,
                                    succeeded: false, responseBody: "No response — not configured or network error."))
    }
    guard !entry.isNegative else {
      return (nil, SourceDebugEntry(source: .tmdb, endpoint: "find", url: debugURL, proxied: isConfigured,
                                    succeeded: false, responseBody: "No match for this IMDb id."))
    }
    // Only the resolved id is cached (the find response can list many candidates,
    // most irrelevant) — that's also the most useful single fact for debugging:
    // did we even match the right title.
    guard let resolved = try? await cache.decode(TMDBResolvedID.self, from: entry.payload),
          let type = TMDBMediaType(rawValue: resolved.type) else {
      return (nil, SourceDebugEntry(source: .tmdb, endpoint: "find", url: debugURL, proxied: isConfigured,
                                    succeeded: false, responseBody: "Resolved id cache entry failed to decode."))
    }
    let debugBody = "Resolved via /find to tmdbId=\(resolved.tmdbId), type=\(resolved.type) " +
      "(only the resolved id is cached, not the full /find response)."
    let debug = SourceDebugEntry(source: .tmdb, endpoint: "find", url: debugURL, proxied: isConfigured,
                                 succeeded: true, responseBody: debugBody)
    return (Resolved(tmdbId: resolved.tmdbId, type: type), debug)
  }

  // MARK: - Details

  private func fetchDetails(id: Int, type: TMDBMediaType) async -> (TMDBTitleDetails?, SourceDebugEntry) {
    // `egroups-videos-`: bump when episode_groups joined append_to_response so old
    // caches without the list do not stick for a month.
    let key = "tmdb/details/egroups-videos-tr-\(videoLanguages.joined(separator: "-"))/\(type.rawValue)/\(id)"
    let path = "/3/\(type.rawValue)/\(id)"
    // A title still airing or just out gains cast photos, episodes and art by the day: a
    // month-old copy showed initials for actors TMDB has faces for (Sasha, 2026-11-30, Luke
    // J. Morgan). Those are asked again after a day; settled titles keep the month.
    var ttl = Self.detailsTTL
    let peek = await cache.entry(for: key, ttl: Self.detailsTTL)
    if let peek, !peek.isNegative,
       let cached = try? client.decode(TMDBTitleDetails.self, from: peek.payload),
       Self.isFresh(cached) {
      ttl = Self.freshDetailsTTL
    }
    let fetched = await cache.deduped(key: key, ttl: ttl) { [self] in
      do {
        let append: String
        switch type {
        case .movie:
          append = "credits,images,videos,release_dates,keywords,external_ids,translations"
        case .tv:
          // episode_groups: Production / Cours when TMDB dumps everything into season 1.
          append = "aggregate_credits,images,videos,content_ratings,keywords,external_ids,episode_groups,translations"
        }
        let url = try makeURL(path: path, query: [
          URLQueryItem(name: "language", value: configuration.language),
          URLQueryItem(name: "append_to_response", value: append),
          URLQueryItem(name: "include_image_language", value: "ru,en,null"),
          // Without it TMDB lists only the videos in `language`.
          URLQueryItem(name: "include_video_language", value: videoLanguages.joined(separator: ",")),
        ])
        let data = try await fetch(url)
        // Validate before caching.
        _ = try client.decode(TMDBTitleDetails.self, from: data)
        return MetadataCache.Entry(payload: data)
      } catch {
        return nil
      }
    }
    // Offline or failing: the copy we had still beats nothing.
    let entry = fetched ?? peek
    let debugURL = (try? makeURL(path: path, query: [])).map(\.absoluteString) ?? path
    guard let entry else {
      return (nil, SourceDebugEntry(source: .tmdb, endpoint: "details", url: debugURL, proxied: isConfigured,
                                    succeeded: false, responseBody: "No response — not configured or network error."))
    }
    let debugBody = String(data: entry.payload, encoding: .utf8) ?? "<\(entry.payload.count) non-UTF8 bytes>"
    let debug = SourceDebugEntry(source: .tmdb, endpoint: "details", url: debugURL, proxied: isConfigured,
                                 succeeded: !entry.isNegative, responseBody: debugBody)
    guard !entry.isNegative else { return (nil, debug) }
    return (try? client.decode(TMDBTitleDetails.self, from: entry.payload), debug)
  }

  /// The app's language and English: what every title's videos are asked in.
  private var videoLanguages: [String] {
    let app = configuration.language.split(separator: "-").first.map { String($0).lowercased() } ?? "ru"
    return app == "en" ? ["en"] : [app, "en"]
  }

  /// One language's videos of a title (`/videos`), for the original language the details
  /// were not asked in.
  private func fetchVideos(id: Int, type: TMDBMediaType, language: String) async -> ([TMDBVideo], SourceDebugEntry) {
    let key = "tmdb/videos/\(type.rawValue)/\(id)/\(language)"
    let path = "/3/\(type.rawValue)/\(id)/videos"
    let query = [URLQueryItem(name: "language", value: language),
                 URLQueryItem(name: "include_video_language", value: language)]
    let entry = await cache.deduped(key: key, ttl: Self.detailsTTL) { [self] in
      do {
        let data = try await fetch(try makeURL(path: path, query: query))
        _ = try client.decode(TMDBVideos.self, from: data)
        return MetadataCache.Entry(payload: data)
      } catch {
        return nil
      }
    }
    let debugURL = (try? makeURL(path: path, query: query)).map(\.absoluteString) ?? path
    guard let entry, !entry.isNegative,
          let videos = try? client.decode(TMDBVideos.self, from: entry.payload) else {
      return ([], SourceDebugEntry(source: .tmdb, endpoint: "videos", url: debugURL, proxied: isConfigured,
                                   succeeded: false, responseBody: "No response — not configured or network error."))
    }
    let body = String(data: entry.payload, encoding: .utf8) ?? ""
    return (videos.results ?? [], SourceDebugEntry(source: .tmdb, endpoint: "videos", url: debugURL,
                                                   proxied: isConfigured, succeeded: true, responseBody: body))
  }

  private static func trailer(from video: TMDBVideo) -> TrailerRef? {
    guard let key = video.key, let site = video.site, let type = video.type else { return nil }
    return TrailerRef(site: site, key: key, type: type, official: video.official ?? false,
                      language: video.iso6391, name: video.name,
                      publishedAt: video.publishedAt.flatMap(Self.parseTimestamp))
  }

  private static func parseTimestamp(_ raw: String) -> Date? {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = formatter.date(from: raw) { return date }
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.date(from: raw)
  }

  /// Every poster TMDB has for one season, the app's language first, then English, then
  /// textless, the most-voted first within each (`/3/tv/{id}/season/{n}/images`). For
  /// looking through, not for choosing what the rail shows.
  public func seasonPosters(for identity: MediaIdentity, season: Int) async -> [URL] {
    guard isConfigured else { return [] }
    let (resolved, _) = await resolveID(for: identity)
    guard let resolved, resolved.type == .tv else { return [] }
    let tmdbId = resolved.tmdbId
    let language = String(configuration.language.prefix(2))
    let key = "tmdb/season-images/\(tmdbId)/\(season)"
    let entry = await cache.deduped(key: key, ttl: Self.seasonTTL) { [self] in
      do {
        let url = try makeURL(path: "/3/tv/\(tmdbId)/season/\(season)/images", query: [
          URLQueryItem(name: "include_image_language", value: "\(language),en,null"),
        ])
        let data = try await fetch(url)
        _ = try client.decode(TMDBImages.self, from: data)
        return MetadataCache.Entry(payload: data)
      } catch {
        return nil
      }
    }
    guard let entry, let images = try? client.decode(TMDBImages.self, from: entry.payload) else { return [] }
    let order: [String?] = [language, "en", nil]
    func rank(_ entry: TMDBImageEntry) -> Int {
      order.firstIndex { $0 == (entry.iso6391?.isEmpty == false ? entry.iso6391 : nil) } ?? order.count
    }
    return images.posters
      .filter { !($0.filePath ?? "").isEmpty }
      .sorted { lhs, rhs in
        let (l, r) = (rank(lhs), rank(rhs))
        return l != r ? l < r : (lhs.voteAverage ?? 0) > (rhs.voteAverage ?? 0)
      }
      .compactMap { imageURL(path: $0.filePath, size: .posterW780) }
  }

  /// TMDB's page of one season (`/3/tv/{id}/season/{n}` with `aggregate_credits`): its
  /// name, description, date, networks and people, for the Info popup's «Сезон» tab.
  /// The description falls back to English when the app's language has none.
  public func seasonDetails(for identity: MediaIdentity, season: Int) async -> SeasonDetails? {
    guard isConfigured else { return nil }
    let (resolved, _) = await resolveID(for: identity)
    guard let resolved, resolved.type == .tv else { return nil }
    let tmdbId = resolved.tmdbId
    guard let primary = await fetchSeasonFull(tmdbId: tmdbId, season: season,
                                              language: configuration.language) else { return nil }
    var overview = primary.overview?.trimmingCharacters(in: .whitespacesAndNewlines)
    if (overview ?? "").isEmpty, !configuration.language.hasPrefix("en") {
      overview = await fetchSeasonFull(tmdbId: tmdbId, season: season, language: "en-US")?
        .overview?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let networks: [ProductionCompany] = (primary.networks ?? []).compactMap { company in
      guard let name = company.name, !name.isEmpty else { return nil }
      return ProductionCompany(name: name, logoURL: imageURL(path: company.logoPath, size: .logoW500),
                               originCountry: company.originCountry)
    }
    let people = primary.aggregateCredits
    let cast: [SeasonDetails.Credit] = (people?.cast ?? [])
      .sorted { ($0.order ?? .max) < ($1.order ?? .max) }
      .compactMap { person in
        guard let name = person.name, !name.isEmpty else { return nil }
        let role = person.roles?.max { ($0.episodeCount ?? 0) < ($1.episodeCount ?? 0) }
        return SeasonDetails.Credit(personID: person.id, name: name,
                                    part: role?.character.flatMap { $0.isEmpty ? nil : $0 },
                                    department: "Acting",
                                    episodeCount: person.totalEpisodeCount ?? role?.episodeCount,
                                    photo: imageURL(path: person.profilePath, size: .profileW185))
      }
    let crew: [SeasonDetails.Credit] = (people?.crew ?? []).flatMap { person -> [SeasonDetails.Credit] in
      guard let name = person.name, !name.isEmpty else { return [] }
      return (person.jobs ?? []).compactMap { job in
        guard let title = job.job, !title.isEmpty else { return nil }
        return SeasonDetails.Credit(personID: person.id, name: name, part: title,
                                    department: person.department,
                                    episodeCount: job.episodeCount ?? person.totalEpisodeCount,
                                    photo: imageURL(path: person.profilePath, size: .profileW185))
      }
    }
    .enumerated()
    .sorted { lhs, rhs in
      let (l, r) = (lhs.element.episodeCount ?? 0, rhs.element.episodeCount ?? 0)
      return l != r ? l > r : lhs.offset < rhs.offset
    }
    .map(\.element)
    return SeasonDetails(name: primary.name, overview: (overview ?? "").isEmpty ? nil : overview,
                         airDate: Self.parseDate(primary.airDate),
                         networks: networks, cast: cast, crew: crew)
  }

  private func fetchSeasonFull(tmdbId: Int, season: Int, language: String) async -> TMDBSeasonFull? {
    let key = "tmdb/season-full/\(tmdbId)/\(season)/\(language)"
    let entry = await cache.deduped(key: key, ttl: Self.seasonTTL) { [self] in
      do {
        let url = try makeURL(path: "/3/tv/\(tmdbId)/season/\(season)", query: [
          URLQueryItem(name: "language", value: language),
          URLQueryItem(name: "append_to_response", value: "aggregate_credits"),
        ])
        let data = try await fetch(url)
        _ = try client.decode(TMDBSeasonFull.self, from: data)
        return MetadataCache.Entry(payload: data)
      } catch {
        return nil
      }
    }
    guard let entry else { return nil }
    return try? client.decode(TMDBSeasonFull.self, from: entry.payload)
  }

  /// Every frame TMDB has for one episode (`/3/tv/{id}/season/{n}/episode/{e}/images`),
  /// the most-voted first: the episode Info sheet's row of frames. Stills carry no
  /// language, so none is asked for.
  public func episodeStills(for identity: MediaIdentity, season: Int, episode: Int) async -> [URL] {
    guard isConfigured else { return [] }
    let (resolved, _) = await resolveID(for: identity)
    guard let resolved, resolved.type == .tv else { return [] }
    let tmdbId = resolved.tmdbId
    let key = "tmdb/episode-images/\(tmdbId)/\(season)/\(episode)"
    let held = await cache.entry(for: key, ttl: Self.seasonTTL)
    // No frames yet: TMDB usually gains them within hours of an episode's release.
    let empty = held.flatMap { try? client.decode(TMDBImages.self, from: $0.payload) }?.stills.isEmpty == true
    let fetched = await cache.deduped(key: key, ttl: empty ? Self.unfinishedSeasonTTL : Self.seasonTTL) { [self] in
      do {
        let url = try makeURL(path: "/3/tv/\(tmdbId)/season/\(season)/episode/\(episode)/images", query: [])
        let data = try await fetch(url, bypassURLCache: true)
        _ = try client.decode(TMDBImages.self, from: data)
        return MetadataCache.Entry(payload: data)
      } catch {
        return nil
      }
    }
    guard let entry = fetched ?? held,
          let images = try? client.decode(TMDBImages.self, from: entry.payload) else { return [] }
    return images.stills
      .filter { !($0.filePath ?? "").isEmpty }
      .sorted { ($0.voteAverage ?? 0) > ($1.voteAverage ?? 0) }
      // TMDB resizes any image to any of its widths; w780 is sharp in a short row and
      // far lighter than the original.
      .compactMap { imageURL(path: $0.filePath, size: .posterW780) }
  }

  // MARK: - Episode groups

  /// Production groups when TMDB is flat — fills `usesEpisodeGroupSeasons` / schedule.
  private func applyEpisodeGroupsIfNeeded(details: TMDBTitleDetails, tmdbId: Int,
                                          meta: inout TitleMetadata) async {
    let summaries = details.episodeGroups?.results ?? []
    guard TMDBEpisodeGroupsMapper.shouldApplyGroups(
      numberOfSeasons: details.numberOfSeasons,
      seasonSummaries: meta.seasonSummaries,
      groupCount: TMDBEpisodeGroupsMapper.preferredSummary(from: summaries)?.groupCount ?? 0
    ) else { return }
    guard let preferred = TMDBEpisodeGroupsMapper.preferredSummary(from: summaries) else { return }
    guard let detail = await fetchEpisodeGroupDetails(id: preferred.id) else { return }
    let remapped = TMDBEpisodeGroupsMapper.remap(groups: detail.groups ?? []) { [self] path in
      imageURL(path: path, size: .stillW300)
    }
    guard remapped.summaries.count >= 2 else { return }
    meta.usesEpisodeGroupSeasons = true
    meta.episodeGroupSchedule = remapped.schedule
    meta.seasonSummaries = remapped.summaries
    meta.numberOfSeasons = remapped.summaries.count
    meta.numberOfEpisodes = remapped.schedule.values.reduce(0) { $0 + $1.count }
    for (season, episodes) in remapped.schedule {
      meta.schedule[season] = episodes
    }
    // Cache remap so schedule(for:) / episodeGrid hit groups without re-decoding details.
    await cacheEpisodeGroupRemap(tmdbId: tmdbId, schedule: remapped.schedule)
  }

  private func remappedSchedule(tmdbId: Int, season: Int) async -> [EpisodeSchedule]? {
    if let cached = await loadEpisodeGroupRemap(tmdbId: tmdbId) {
      return cached[season]
    }
    // Details may already have applied groups; warm the remap cache from a details hit.
    let (details, _) = await fetchDetails(id: tmdbId, type: .tv)
    guard let details else { return nil }
    var meta = mapDetails(details, type: .tv, tmdbId: tmdbId)
    await applyEpisodeGroupsIfNeeded(details: details, tmdbId: tmdbId, meta: &meta)
    guard meta.usesEpisodeGroupSeasons else { return nil }
    return meta.episodeGroupSchedule[season]
  }

  private func fetchEpisodeGroupDetails(id: String) async -> TMDBEpisodeGroupDetails? {
    let key = "tmdb/episode_group/\(id)/\(configuration.language)"
    let entry = await cache.deduped(key: key, ttl: Self.seasonTTL) { [self] in
      do {
        let url = try makeURL(path: "/3/tv/episode_group/\(id)", query: [
          URLQueryItem(name: "language", value: configuration.language),
        ])
        let data = try await fetch(url)
        _ = try client.decode(TMDBEpisodeGroupDetails.self, from: data)
        return MetadataCache.Entry(payload: data)
      } catch {
        return nil
      }
    }
    guard let entry else { return nil }
    return try? client.decode(TMDBEpisodeGroupDetails.self, from: entry.payload)
  }

  private struct EpisodeGroupRemapPayload: Codable, Sendable {
    var seasons: [String: [EpisodeScheduleDTO]]
  }

  private struct EpisodeScheduleDTO: Codable, Sendable {
    var episodeNumber: Int
    var seasonNumber: Int
    var name: String?
    var overview: String?
    var airDate: Date?
    var runtime: Int?
    var still: URL?
    var voteAverage: Double?
    var voteCount: Int?
    var isSeasonFinale: Bool
  }

  private func cacheEpisodeGroupRemap(tmdbId: Int, schedule: [Int: [EpisodeSchedule]]) async {
    let dto = EpisodeGroupRemapPayload(
      seasons: Dictionary(uniqueKeysWithValues: schedule.map { key, value in
        (String(key), value.map {
          EpisodeScheduleDTO(
            episodeNumber: $0.episodeNumber,
            seasonNumber: $0.seasonNumber,
            name: $0.name,
            overview: $0.overview,
            airDate: $0.airDate,
            runtime: $0.runtime,
            still: $0.still,
            voteAverage: $0.voteAverage,
            voteCount: $0.voteCount,
            isSeasonFinale: $0.isSeasonFinale
          )
        })
      })
    )
    guard let encoded = try? await cache.encode(dto) else { return }
    await cache.store(MetadataCache.Entry(payload: encoded), for: "tmdb/episode_group_remap/\(tmdbId)")
  }

  private func loadEpisodeGroupRemap(tmdbId: Int) async -> [Int: [EpisodeSchedule]]? {
    guard let entry = await cache.entry(for: "tmdb/episode_group_remap/\(tmdbId)", ttl: Self.seasonTTL),
          let dto = try? await cache.decode(EpisodeGroupRemapPayload.self, from: entry.payload)
    else { return nil }
    var result: [Int: [EpisodeSchedule]] = [:]
    for (key, rows) in dto.seasons {
      guard let season = Int(key) else { continue }
      result[season] = rows.map {
        EpisodeSchedule(
          episodeNumber: $0.episodeNumber,
          seasonNumber: $0.seasonNumber,
          name: $0.name,
          overview: $0.overview,
          airDate: $0.airDate,
          runtime: $0.runtime,
          still: $0.still,
          voteAverage: $0.voteAverage,
          voteCount: $0.voteCount,
          isSeasonFinale: $0.isSeasonFinale
        )
      }
    }
    return result.isEmpty ? nil : result
  }

  /// True when a season payload aired in the last two months (or not yet) and an episode
  /// still lacks a still or a synopsis, or carries TMDB's placeholder name («Episode 3»).
  static func seasonLooksUnfinished(_ payload: Data, client: MetadataHTTPClient,
                                    now: Date = Date()) -> Bool {
    guard let details = try? client.decode(TMDBSeasonDetails.self, from: payload) else { return false }
    return (details.episodes ?? []).contains { episode in
      if let aired = parseDate(episode.airDate), now.timeIntervalSince(aired) > recentAirWindow { return false }
      let name = (episode.name ?? "").trimmingCharacters(in: .whitespaces)
      let placeholder = name.range(of: #"^(episode|эпизод|серия)\s*\d+$"#,
                                   options: [.regularExpression, .caseInsensitive]) != nil
      return (episode.stillPath ?? "").isEmpty
        || (episode.overview ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        || placeholder
    }
  }

  private func fetchSeason(tmdbId: Int, season: Int, language: String?) async throws -> [EpisodeSchedule] {
    let lang = language ?? configuration.language
    // The unscoped key is the configured language, so a cache filled before the
    // second language existed still answers the primary fetch.
    let key = language == nil
      ? "tmdb/season/\(tmdbId)/\(season)"
      : "tmdb/season/\(tmdbId)/\(season)/\(lang)"
    let held = await cache.entry(for: key, ttl: Self.seasonTTL)
    let ttl = held.map { Self.seasonLooksUnfinished($0.payload, client: client) } == true
      ? Self.unfinishedSeasonTTL : Self.seasonTTL
    let fetched = await cache.deduped(key: key, ttl: ttl) { [self] in
      do {
        let url = try makeURL(path: "/3/tv/\(tmdbId)/season/\(season)", query: [
          URLQueryItem(name: "language", value: lang),
        ])
        let data = try await fetch(url, bypassURLCache: true)
        _ = try client.decode(TMDBSeasonDetails.self, from: data)
        return MetadataCache.Entry(payload: data)
      } catch {
        return nil
      }
    }
    // A failed early re-ask keeps the list already held.
    guard let entry = fetched ?? held else { return [] }
    let details = try client.decode(TMDBSeasonDetails.self, from: entry.payload)
    let seasonNumber = details.seasonNumber ?? season
    return (details.episodes ?? []).compactMap { ep in
      guard let number = ep.episodeNumber else { return nil }
      return EpisodeSchedule(
        episodeNumber: number,
        seasonNumber: seasonNumber,
        name: ep.name,
        overview: ep.overview,
        airDate: Self.parseDate(ep.airDate),
        runtime: ep.runtime,
        still: imageURL(path: ep.stillPath, size: .stillW300),
        voteAverage: ep.voteAverage,
        voteCount: ep.voteCount,
        isSeasonFinale: ep.episodeType == "finale"
      )
    }
  }

  private func fetchPerson(id: Int, language: String) async throws -> TMDBPersonDetails {
    // `person-credits-v2:` — combined_credits + images (portraits) on one request.
    let key = "tmdb/person-credits-v2/\(id)/\(language)"
    let entry = await cache.deduped(key: key, ttl: Self.detailsTTL) { [self] in
      do {
        let url = try makeURL(path: "/3/person/\(id)", query: [
          URLQueryItem(name: "language", value: language),
          URLQueryItem(name: "append_to_response", value: "combined_credits,images"),
        ])
        let data = try await fetch(url)
        _ = try client.decode(TMDBPersonDetails.self, from: data)
        return MetadataCache.Entry(payload: data)
      } catch MetadataError.httpStatus(404) {
        return MetadataCache.Entry(payload: Data(), isNegative: true)
      } catch {
        return nil
      }
    }
    guard let entry, !entry.isNegative else { throw MetadataError.notFound }
    return try client.decode(TMDBPersonDetails.self, from: entry.payload)
  }

  // MARK: - Mapping

  private func mapPerson(_ details: TMDBPersonDetails,
                         english: TMDBPersonDetails? = nil) -> PersonMetadata {
    let aliases = (details.alsoKnownAs ?? [])
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    let credits = mapPersonCredits(details.combinedCredits, english: english?.combinedCredits)
    let nameCandidates = [details.name, english?.name].compactMap { $0 } + aliases
    var meta = PersonMetadata(
      biography: details.biography.flatMap { $0.isEmpty ? nil : $0 }
        ?? english?.biography.flatMap { $0.isEmpty ? nil : $0 },
      birthday: Self.parseDate(details.birthday) ?? Self.parseDate(english?.birthday),
      deathday: Self.parseDate(details.deathday) ?? Self.parseDate(english?.deathday),
      placeOfBirth: details.placeOfBirth.flatMap { $0.isEmpty ? nil : $0 }
        ?? english?.placeOfBirth.flatMap { $0.isEmpty ? nil : $0 },
      photo: imageURL(path: details.profilePath ?? english?.profilePath, size: .profileW342),
      knownForDepartment: details.knownForDepartment ?? english?.knownForDepartment,
      gender: PersonGender(tmdb: details.gender ?? english?.gender),
      name: LocalePreferredText.preferRuEn(nameCandidates),
      alsoKnownAs: aliases,
      credits: credits,
      attribution: [.tmdb]
    )
    meta.roleCounts = Self.roleCounts(details.combinedCredits ?? english?.combinedCredits)
    let profiles = (details.images ?? english?.images)?.profiles ?? []
    meta.photos = profiles.compactMap { entry -> StillImage? in
      guard let url = imageURL(path: entry.filePath, size: .posterW780) else { return nil }
      return StillImage(url: url, previewURL: imageURL(path: entry.filePath, size: .profileW342), source: "TMDB")
    }
    return meta
  }

  /// Titles per role across every cast and crew row, each title once per role.
  static func roleCounts(_ combined: TMDBPersonCombinedCredits?) -> [PersonCreditRole: Int] {
    guard let combined else { return [:] }
    var seen = Set<String>()
    var counts: [PersonCreditRole: Int] = [:]
    func count(_ credit: TMDBPersonCredit, _ role: PersonCreditRole?) {
      guard let role, let id = credit.id else { return }
      guard seen.insert("\(role.rawValue):\(credit.mediaType ?? ""):\(id)").inserted else { return }
      counts[role, default: 0] += 1
    }
    for credit in combined.cast ?? [] { count(credit, .cast(character: credit.character)) }
    for credit in combined.crew ?? [] { count(credit, .crew(job: credit.job, department: credit.department)) }
    return counts
  }

  /// Cast first (acting filmography), then crew rows not already listed as cast.
  /// Sorted newest / most popular — a person page reads as a timeline with known-for weight.
  private func mapPersonCredits(_ combined: TMDBPersonCombinedCredits?,
                                english: TMDBPersonCombinedCredits? = nil) -> [PersonCredit] {
    guard let combined else { return [] }
    var englishTitles: [String: String] = [:]
    for credit in (english?.cast ?? []) + (english?.crew ?? []) {
      guard let tmdbId = credit.id, tmdbId > 0,
            let title = credit.displayTitle else { continue }
      let mediaType = credit.mediaType ?? (credit.firstAirDate != nil ? "tv" : "movie")
      englishTitles["\(mediaType):\(tmdbId)"] = title
    }
    var seen = Set<String>()
    var rows: [PersonCredit] = []
    var roles: [String: Set<PersonCreditRole>] = [:]
    var episodes: [String: Int] = [:]
    var parts: [String: [PersonCreditPart]] = [:]
    func append(_ credit: TMDBPersonCredit, asCast: Bool) {
      guard let tmdbId = credit.id, tmdbId > 0 else { return }
      let mediaType = credit.mediaType ?? (credit.firstAirDate != nil ? "tv" : "movie")
      let key = "\(mediaType):\(tmdbId)"
      let role = asCast ? PersonCreditRole.cast(character: credit.character)
        : PersonCreditRole.crew(job: credit.job, department: credit.department)
      if let role { roles[key, default: []].insert(role) }
      if asCast, let count = credit.episodeCount, count > 0 {
        episodes[key] = max(episodes[key] ?? 0, count)
      }
      let character = asCast ? credit.character?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
      let part = PersonCreditPart(
        character: character?.isEmpty == false ? character : nil,
        job: asCast ? nil : credit.job,
        department: asCast ? nil : credit.department,
        episodeCount: (credit.episodeCount ?? 0) > 0 ? credit.episodeCount : nil
      )
      if part.character != nil || part.job != nil, !(parts[key] ?? []).contains(part) {
        parts[key, default: []].append(part)
      }
      guard seen.insert(key).inserted else { return }
      guard let title = LocalePreferredText.preferTitle(
        localized: credit.displayTitle,
        english: englishTitles[key],
        original: credit.originalDisplayTitle
      ) else { return }
      rows.append(PersonCredit(
        tmdbId: tmdbId,
        mediaType: mediaType,
        title: title,
        originalTitle: credit.originalDisplayTitle,
        character: asCast ? credit.character : nil,
        job: asCast ? nil : credit.job,
        department: asCast ? nil : credit.department,
        releaseDate: Self.parseDate(credit.airOrReleaseDate),
        // External only — matched titles use the worker poster-by-id route at the card.
        posterURL: TMDBImageURL.cardPoster(path: credit.posterPath,
                                           proxyBase: configuration.proxyBaseURL),
        voteAverage: (credit.voteAverage ?? 0) > 0 ? credit.voteAverage : nil,
        voteCount: credit.voteCount,
        popularity: credit.popularity
      ))
    }
    for credit in combined.cast ?? [] { append(credit, asCast: true) }
    for credit in combined.crew ?? [] { append(credit, asCast: false) }
    for index in rows.indices {
      rows[index].roles = roles[rows[index].id] ?? []
      rows[index].episodeCount = episodes[rows[index].id]
      rows[index].parts = parts[rows[index].id] ?? []
    }
    rows.sort { lhs, rhs in
      switch (lhs.releaseDate, rhs.releaseDate) {
      case let (l?, r?) where l != r: return l > r
      case (_?, nil): return true
      case (nil, _?): return false
      default:
        return (lhs.popularity ?? 0) > (rhs.popularity ?? 0)
      }
    }
    return rows
  }

  private func mapDetails(_ details: TMDBTitleDetails, type: TMDBMediaType, tmdbId: Int) -> TitleMetadata {
    var meta = TitleMetadata()
    meta.attribution.insert(.tmdb)
    // TMDB answers in the language it was asked; a missing translation comes back empty,
    // not in English, so whatever text there is is in this language.
    meta.language = configuration.language
    meta.tmdbId = tmdbId
    meta.tmdbIMDb = details.externalIds?.imdbId.flatMap { $0.hasPrefix("tt") ? $0 : nil }
    meta.status = details.status
    meta.inProduction = details.inProduction
    meta.seriesType = details.type
    meta.keywords = details.keywords?.all.compactMap(\.name) ?? []
    meta.tagline = details.tagline?.isEmpty == false ? details.tagline : nil
    meta.overview = details.overview?.isEmpty == false ? details.overview : nil
    // English, else the original language's own (a Malaysian or Chinese title often has
    // only that one), when the app's language has none (Sasha, 2026-11-30).
    if meta.overview == nil {
      let original = details.originalLanguage?.lowercased()
      meta.overviewEnglish = details.translations?.overview(language: "en")
        ?? original.flatMap { details.translations?.overview(language: $0) }
    }
    let minutes = details.runtime ?? details.episodeRunTime?.first
    meta.runtime = (minutes ?? 0) > 0 ? minutes : nil
    let countries = (details.productionCountries ?? []).compactMap(\.iso31661)
    meta.productionCountries = countries.isEmpty ? (details.originCountry ?? []) : countries
    var genres: [Genre] = []
    for named in details.genres ?? [] {
      guard let id = named.id else { continue }
      for genre in GenreVocabulary.tmdb(id: id, name: named.name) where !genres.contains(genre) {
        genres.append(genre)
      }
    }
    meta.genres = genres
    meta.homepage = details.homepage.flatMap { $0.isEmpty ? nil : URL(string: $0) }
    meta.budget = (details.budget ?? 0) > 0 ? details.budget : nil
    meta.revenue = (details.revenue ?? 0) > 0 ? details.revenue : nil
    // Zero means "nobody voted" here as it does everywhere else in this app, not a
    // title the audience scored 0.0.
    meta.tmdbRating = (details.voteAverage ?? 0) > 0 ? details.voteAverage : nil
    meta.tmdbVotes = (details.voteCount ?? 0) > 0 ? details.voteCount : nil

    // TV shows report their distribution service (HBO, Netflix...) as `networks`,
    // not `production_companies` — that's who made it, not who's streaming it,
    // and "which service is this on" is the more useful signal here.
    let companies = (type == .tv ? details.networks : details.productionCompanies) ?? []
    meta.productionCompanies = companies.compactMap { company in
      guard let name = company.name, !name.isEmpty else { return nil }
      return ProductionCompany(
        name: name,
        logoURL: imageURL(path: company.logoPath, size: .logoW500),
        originCountry: company.originCountry
      )
    }
    meta.studios = (details.productionCompanies ?? []).compactMap { company in
      guard let name = company.name, !name.isEmpty else { return nil }
      return ProductionCompany(
        name: name,
        logoURL: imageURL(path: company.logoPath, size: .logoW500),
        originCountry: company.originCountry
      )
    }
    func handle(_ value: String?) -> String? {
      guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
      return value
    }
    meta.facebookID = handle(details.externalIds?.facebookId)
    meta.instagramID = handle(details.externalIds?.instagramId)
    meta.twitterID = handle(details.externalIds?.twitterId)

    let credits = type == .tv ? (details.aggregateCredits ?? details.credits) : details.credits
    meta.cast = (credits?.cast ?? []).compactMap(mapCast)
    meta.crew = (credits?.crew ?? []).compactMap(mapCrew)

    if let images = details.images {
      meta.artwork = Artwork(
        titleLogo: imageURL(
          path: images.bestLogoPath(preferring: configuration.imageLanguages),
          size: .logoW500
        ),
        poster: imageURL(path: images.bestPosterPath(), size: .posterW780),
        backdrop: imageURL(path: images.bestBackdropPath(), size: .backdropOriginal)
      )
    }

    meta.trailers = (details.videos?.results ?? []).compactMap(Self.trailer(from:))
    meta.originalLanguage = details.originalLanguage
    meta.localizedName = (details.title ?? details.name).flatMap { $0.isEmpty ? nil : $0 }
    meta.originalName = (details.originalTitle ?? details.originalName).flatMap { $0.isEmpty ? nil : $0 }
    meta.spokenLanguages = (details.spokenLanguages ?? []).compactMap(\.iso6391).filter { !$0.isEmpty }

    meta.ageRating = Self.pickAgeRating(
      releaseDates: details.releaseDates,
      contentRatings: details.contentRatings
    )
    let homeCountries = (details.originCountry ?? []) + (details.productionCountries ?? []).compactMap(\.iso31661)
    if let original = Self.ageRating(in: homeCountries + ["US"], releaseDates: details.releaseDates,
                                     contentRatings: details.contentRatings) {
      meta.originalAgeRating = original.rating
      meta.originalAgeRatingCountry = original.country
    }

    if let next = details.nextEpisodeToAir,
       let season = next.seasonNumber,
       let episode = next.episodeNumber {
      meta.nextEpisode = EpisodeRef(
        seasonNumber: season,
        episodeNumber: episode,
        name: next.name,
        airDate: Self.parseDate(next.airDate)
      )
    }
    if let last = details.lastEpisodeToAir,
       let season = last.seasonNumber,
       let episode = last.episodeNumber {
      meta.lastEpisode = EpisodeRef(
        seasonNumber: season,
        episodeNumber: episode,
        name: last.name,
        airDate: Self.parseDate(last.airDate)
      )
    }

    meta.seasonSummaries = (details.seasons ?? []).compactMap { ref in
      guard let number = ref.seasonNumber else { return nil }
      return SeasonSummary(
        seasonNumber: number,
        name: ref.name,
        overview: ref.overview?.isEmpty == false ? ref.overview : nil,
        episodeCount: ref.episodeCount,
        airDate: Self.parseDate(ref.airDate),
        poster: imageURL(path: ref.posterPath, size: .posterW780),
        voteAverage: ref.voteAverage
      )
    }
    meta.numberOfSeasons = details.numberOfSeasons
    meta.numberOfEpisodes = details.numberOfEpisodes
    meta.firstAirDate = Self.parseDate(details.firstAirDate)
    meta.lastAirDate = Self.parseDate(details.lastAirDate)
    meta.releaseDate = Self.parseDate(details.releaseDate)

    return meta
  }

  private func mapCast(_ credit: TMDBCredit) -> CastMember? {
    guard let name = credit.name, !name.isEmpty else { return nil }
    let episodeCount = credit.episodeCount
      ?? credit.roles?.compactMap(\.episodeCount).max()
    return CastMember(
      name: name,
      character: credit.primaryCharacter,
      photo: imageURL(path: credit.profilePath, size: .profileW185),
      department: credit.knownDepartmentOrActing,
      tmdbPersonId: credit.id,
      episodeCount: episodeCount,
      order: credit.order,
      gender: PersonGender(tmdb: credit.gender)
    )
  }

  private func mapCrew(_ credit: TMDBCredit) -> CastMember? {
    guard let name = credit.name, !name.isEmpty else { return nil }
    return CastMember(
      name: name,
      character: credit.job,
      photo: imageURL(path: credit.profilePath, size: .profileW185),
      department: credit.department ?? credit.job,
      tmdbPersonId: credit.id
    )
  }

  private func imageURL(path: String?, size: TMDBImageSize) -> URL? {
    TMDBImageURL.url(path: path, size: size,
                     proxyBase: directKey == nil ? configuration.proxyBaseURL : nil)
  }

  /// The first of `countries` that rated the title, with its certificate as written there.
  static func ageRating(in countries: [String], releaseDates: TMDBReleaseDates?,
                        contentRatings: TMDBContentRatings?) -> (rating: String, country: String)? {
    var seen = Set<String>()
    for country in countries where seen.insert(country).inserted {
      if let rating = contentRatings?.results?.first(where: { $0.iso31661 == country })?.rating,
         !rating.isEmpty {
        return (rating, country)
      }
      // Theatrical (3) first, then any release that carries a certificate.
      let dates = releaseDates?.results?.first(where: { $0.iso31661 == country })?.releaseDates ?? []
      let ordered = dates.filter { $0.type == 3 } + dates.filter { $0.type != 3 }
      if let cert = ordered.first(where: { !($0.certification ?? "").isEmpty })?.certification {
        return (cert, country)
      }
    }
    return nil
  }

  private static func pickAgeRating(
    releaseDates: TMDBReleaseDates?,
    contentRatings: TMDBContentRatings?
  ) -> String? {
    let preferred = ["RU", "US", "GB"]
    if let ratings = contentRatings?.results {
      for country in preferred {
        if let hit = ratings.first(where: { $0.iso31661 == country }),
           let rating = hit.rating, !rating.isEmpty {
          return rating
        }
      }
      if let any = ratings.first(where: { !($0.rating ?? "").isEmpty })?.rating {
        return any
      }
    }
    if let countries = releaseDates?.results {
      for country in preferred {
        if let dates = countries.first(where: { $0.iso31661 == country })?.releaseDates {
          if let cert = dates.first(where: { !($0.certification ?? "").isEmpty })?.certification {
            return cert
          }
        }
      }
    }
    return nil
  }

  // MARK: - URL

  private var directKey: String? {
    guard let key = directAccess?.directAPIKey(), !key.isEmpty else { return nil }
    return key
  }

  /// A v4 read access token is a JWT and goes in the header; a v3 key is a query item.
  private static func isBearerToken(_ key: String) -> Bool { key.hasPrefix("eyJ") }

  /// `bypassURLCache`: for answers this source re-asks early (unfinished seasons, empty
  /// episode images), so URLSession's copy, kept for the response's max-age, cannot hand
  /// back the same stale answer.
  private func fetch(_ url: URL, bypassURLCache: Bool = false) async throws -> Data {
    let policy: URLRequest.CachePolicy = bypassURLCache ? .reloadIgnoringLocalCacheData : .useProtocolCachePolicy
    if let key = directKey, Self.isBearerToken(key) {
      return try await client.getData(url: url, headers: ["Authorization": "Bearer \(key)"], cachePolicy: policy)
    }
    return try await client.getData(url: url, cachePolicy: policy)
  }

  private func makeURL(path: String, query: [URLQueryItem]) throws -> URL {
    var query = query
    let direct = directKey
    if let direct, !Self.isBearerToken(direct) {
      query.append(URLQueryItem(name: "api_key", value: direct))
    }
    guard let base = direct != nil ? Self.directBaseURL : configuration.proxyBaseURL else {
      throw MetadataError.notConfigured
    }
    let baseString = base.absoluteString.hasSuffix("/")
      ? String(base.absoluteString.dropLast())
      : base.absoluteString
    guard var comps = URLComponents(string: baseString + path) else {
      throw MetadataError.badURL
    }
    comps.queryItems = query.isEmpty ? nil : query
    guard let url = comps.url else { throw MetadataError.badURL }
    return url
  }

  private static let dateFormatter: DateFormatter = {
    let f = DateFormatter()
    f.calendar = Calendar(identifier: .gregorian)
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(secondsFromGMT: 0)
    f.dateFormat = "yyyy-MM-dd"
    return f
  }()

  /// A day for titles whose newest date is within half a year or still ahead.
  private static let freshDetailsTTL: TimeInterval = 60 * 60 * 24

  static func isFresh(_ details: TMDBTitleDetails, now: Date = Date()) -> Bool {
    let newest = [details.lastAirDate, details.releaseDate, details.firstAirDate]
      .compactMap(parseDate).max()
    guard let newest else { return true }
    return now.timeIntervalSince(newest) < 60 * 60 * 24 * 183
  }

  static func parseDate(_ raw: String?) -> Date? {
    guard let raw, !raw.isEmpty else { return nil }
    return dateFormatter.date(from: String(raw.prefix(10)))
  }
}

private extension TMDBCredit {
  var knownDepartmentOrActing: String? {
    department ?? "Acting"
  }
}
