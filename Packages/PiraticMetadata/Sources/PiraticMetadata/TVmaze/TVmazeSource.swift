import Foundation

/// Whether the viewer has TVmaze switched on in Settings › Integrations.
public protocol TVmazeAccessProviding: Sendable {
  var isTVmazeEnabled: Bool { get }
}

/// TVmaze through our worker's `GET /v1/tvmaze/show?imdb=` (kept there 6 h, 3 days
/// for an ended show). Keyless (Sasha, 2026-11-29).
///
/// What it is for: the minute each episode airs (`airstamp`, in UTC from the channel's
/// own time zone). TMDB gives only a calendar day, and for a US evening show that is
/// the day before the one a viewer in Moscow can watch it. TVmaze's times go over
/// TMDB's dates (`TVmazeOverlay`); where TMDB has no episodes at all, TVmaze's names,
/// descriptions and stills stand in for them.
public final class TVmazeSource: MetadataSource, Sendable {
  public let id: MetadataSourceID = .tvmaze

  public var isConfigured: Bool { configuration.isConfigured && access.isTVmazeEnabled }

  private let configuration: MetadataConfiguration
  private let access: TVmazeAccessProviding
  private let client: MetadataHTTPClient
  private let cache: MetadataCache

  private static let ttl: TimeInterval = 60 * 60

  public init(configuration: MetadataConfiguration,
              access: TVmazeAccessProviding,
              client: MetadataHTTPClient = MetadataHTTPClient(),
              cache: MetadataCache = MetadataCache()) {
    self.configuration = configuration
    self.access = access
    self.client = client
    self.cache = cache
  }

  /// The show, or nil when it is not a series, has no IMDb id, or TVmaze does not know it.
  public func show(for identity: MediaIdentity) async -> (show: TVmazeShow?, debug: SourceDebugEntry) {
    guard let base = configuration.proxyBaseURL else {
      return (nil, Self.debug(url: "(no proxy)", ok: false, body: "Worker URL is not configured."))
    }
    guard identity.isSeries, let imdb = identity.imdb, !imdb.isEmpty else {
      return (nil, Self.debug(url: "(no imdb id)", ok: false, body: "Skipped — not a series or no IMDb id."))
    }
    var components = URLComponents(url: base.appending(path: "v1/tvmaze/show"), resolvingAgainstBaseURL: false)
    components?.queryItems = [URLQueryItem(name: "imdb", value: imdb)]
    guard let url = components?.url else { return (nil, Self.debug(url: "(bad url)", ok: false, body: "")) }
    let start = ContinuousClock().now
    let entry = await cache.deduped(key: "tvmaze/imdb/\(imdb)", ttl: Self.ttl, serveStale: true) { [client] in
      do {
        return MetadataCache.Entry(payload: try await client.getData(url: url))
      } catch MetadataError.httpStatus(404) {
        return MetadataCache.Entry(payload: Data(), isNegative: true)
      } catch {
        return nil
      }
    }
    let elapsed = MetadataTiming.milliseconds(since: start)
    guard let entry, !entry.isNegative,
          let show = try? client.decode(TVmazeShow.self, from: entry.payload) else {
      return (nil, Self.debug(url: url.absoluteString, ok: false,
                              body: entry == nil ? "No response." : "TVmaze does not know this show.",
                              elapsed: elapsed))
    }
    return (show, Self.debug(url: url.absoluteString, ok: true,
                             body: String(data: entry.payload.prefix(16 * 1024), encoding: .utf8) ?? "",
                             elapsed: elapsed))
  }

  /// Next and last episode with their times, and the show's page. The schedule itself is
  /// laid over the other sources' by `MetadataService` (`TVmazeOverlay`), not merged.
  public func titleMetadata(for identity: MediaIdentity) async throws -> TitleMetadata? {
    guard isConfigured else { throw MetadataError.notConfigured }
    var meta = TitleMetadata()
    meta.attribution.insert(.tvmaze)
    let (show, debug) = await show(for: identity)
    meta.debugLog = [debug]
    guard let show else { return meta }
    meta.tvmaze = show
    meta.nextEpisode = show.next.flatMap(TVmazeOverlay.ref)
    meta.lastEpisode = show.previous.flatMap(TVmazeOverlay.ref)
    return meta
  }

  /// One season from TVmaze alone: what the episode list falls back to when no other
  /// source has it.
  public func schedule(for identity: MediaIdentity, season: Int) async throws -> [EpisodeSchedule] {
    guard isConfigured, let show = await show(for: identity).show else { return [] }
    return show.episodes.filter { $0.season == season }.map { TVmazeOverlay.schedule($0, network: show.network) }
  }

  private static func debug(url: String, ok: Bool, body: String, elapsed: Int? = nil) -> SourceDebugEntry {
    SourceDebugEntry(source: .tvmaze, endpoint: "v1/tvmaze/show", url: url, proxied: true,
                     succeeded: ok, responseBody: body, elapsedMilliseconds: elapsed)
  }
}

/// The worker's `/v1/tvmaze/show` answer.
public struct TVmazeShow: Decodable, Sendable, Hashable {
  public struct Episode: Decodable, Sendable, Hashable {
    public let id: Int
    public let season: Int
    public let number: Int
    public let name: String?
    public let airdate: String?
    /// «21:00» on the channel's clock; empty when TVmaze does not know the minute — then
    /// `airstamp` is a stand-in noon UTC (every Paramount+ drop says 12:00Z), not a time.
    public let airtime: String?
    public let airstamp: String?
    public let runtime: Int?
    public let image: String?
    public let summary: String?
  }

  public let id: Int
  public let url: String?
  public let name: String?
  public let status: String?
  public let timezone: String?
  /// The channel or service: «Paramount+», «HBO».
  public let network: String?
  public let next: Episode?
  public let previous: Episode?
  public let episodes: [Episode]
  /// Every season TVmaze lists, announced ones too. Absent in copies the worker kept
  /// from before it sent them.
  public let seasons: [Season]?

  public struct Season: Decodable, Sendable, Hashable {
    public let number: Int
    public let name: String?
    public let episodeOrder: Int?
    /// «2027-02-04», or nil while TVmaze knows no day.
    public let premiereDate: String?
    /// The year the season page announces when there is no day (worker reads it there).
    public let premiereYear: Int?
    public let image: String?
  }
}

/// TVmaze laid over what TMDB (through the title card or directly) already said.
///
/// The two number seasons the same way for nearly every show, but not all (anime,
/// split seasons). So TVmaze only speaks for an episode when its numbering is shown to
/// agree: the same season and episode number with a day no more than two apart. Then
/// its time replaces TMDB's midnight, and it fills a name, description or still TMDB
/// left empty (never the runtime: TVmaze's is a broadcast slot). Where TMDB has no episodes at all, TVmaze's are used as they are.
public enum TVmazeOverlay {
  /// The day apart a matching episode may be: TMDB's date is the channel's calendar day,
  /// TVmaze's the instant, which for a US evening show is the next day in UTC.
  static let toleranceDays: TimeInterval = 2 * 24 * 3600

  private nonisolated(unsafe) static let stampFormatter: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter
  }()

  private static let dayFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter
  }()

  /// The airstamp when TVmaze knows the minute; else the bare date (the viewer's
  /// midnight of the channel's day). A streaming drop has no `airtime`, and its airstamp
  /// is then noon UTC by convention — said as a time it read «пт в 16:00» in Dubai for an
  /// episode nobody had timed (Sasha 2026-12-02).
  static func airDate(_ episode: TVmazeShow.Episode) -> (date: Date, exact: Bool)? {
    let timed = episode.airtime?.trimmingCharacters(in: .whitespaces).isEmpty == false
    if timed, let stamp = episode.airstamp, let date = stampFormatter.date(from: stamp) { return (date, true) }
    if let day = episode.airdate, let date = dayFormatter.date(from: day) { return (date, false) }
    if let stamp = episode.airstamp, let date = stampFormatter.date(from: stamp) { return (date, false) }
    return nil
  }

  static func ref(_ episode: TVmazeShow.Episode) -> EpisodeRef? {
    let air = airDate(episode)
    return EpisodeRef(seasonNumber: episode.season, episodeNumber: episode.number,
                      name: nonEmpty(episode.name), airDate: air?.date, hasAirTime: air?.exact ?? false)
  }

  static func schedule(_ episode: TVmazeShow.Episode, network: String? = nil) -> EpisodeSchedule {
    let air = airDate(episode)
    var row = EpisodeSchedule(
      episodeNumber: episode.number,
      seasonNumber: episode.season,
      name: nonEmpty(episode.name),
      overview: nonEmpty(episode.summary),
      airDate: air?.date,
      runtime: episode.runtime,
      still: episode.image.flatMap(URL.init(string:))
    )
    row.hasAirTime = air?.exact ?? false
    // Named as TVmaze's, so the episode Info never calls it TMDB's.
    if let air { row.airDates = [airDateEntry(air, network: network)] }
    if row.overview != nil { row.overviewSource = "TVmaze" }
    return row
  }

  static func airDateEntry(_ air: (date: Date, exact: Bool), network: String?) -> EpisodeAirDate {
    EpisodeAirDate(source: "TVmaze", network: network, date: air.date, hasTime: air.exact)
  }

  /// `rows` with TVmaze's times and gaps filled where the numbering agrees.
  public static func overlay(_ rows: [EpisodeSchedule], with show: TVmazeShow) -> [EpisodeSchedule] {
    let byNumber = Dictionary(show.episodes.map { ("\($0.season):\($0.number)", $0) },
                              uniquingKeysWith: { first, _ in first })
    return rows.map { row in
      guard let episode = byNumber["\(row.seasonNumber):\(row.episodeNumber)"],
            let air = airDate(episode), agrees(row.airDate, air.date) else { return row }
      var merged = row
      // Both days side by side for the episode Info, TMDB's first.
      if merged.airDates.isEmpty, let own = row.airDate {
        merged.airDates = [EpisodeAirDate(source: "TMDB", date: own, hasTime: row.hasAirTime)]
      }
      merged.airDates.removeAll { $0.source == "TVmaze" }
      merged.airDates.append(airDateEntry(air, network: show.network))
      if air.exact {
        merged.airDate = air.date
        merged.hasAirTime = true
      } else if merged.airDate.map({ startOfDay(air.date) < startOfDay($0) }) ?? true {
        // The earlier day wins: TMDB often keeps a show's broadcast day while TVmaze has
        // the streaming drop days before it, and kino.pub follows the drop (Dexter:
        // Resurrection — Paramount+ on Friday, Showtime on Sunday).
        merged.airDate = air.date
        merged.hasAirTime = false
      }
      if merged.name == nil { merged.name = nonEmpty(episode.name) }
      if merged.overview == nil {
        merged.overview = nonEmpty(episode.summary)
        if merged.overview != nil { merged.overviewSource = "TVmaze" }
      }
      if merged.still == nil { merged.still = episode.image.flatMap(URL.init(string:)) }
      // Never TVmaze's runtime: for a broadcast show it is the slot with ads (CBS's 60 for
      // a 43-minute episode). Filling TMDB's gap with it made the episode's runtime
      // disagree with kino.pub's file, so the grid match left the episode kino.pub has as
      // a «Недоступно» card beside the playable one (Cupertino 1x08, Sasha 2026-12-09).
      return merged
    }
  }

  private static func startOfDay(_ date: Date) -> Date { Calendar.current.startOfDay(for: date) }

  /// Whether a TMDB row and TVmaze agree on when an episode airs. A row with no date
  /// cannot disagree.
  static func agrees(_ tmdb: Date?, _ tvmaze: Date) -> Bool {
    guard let tmdb else { return true }
    return abs(tmdb.timeIntervalSince(tvmaze)) <= toleranceDays
  }

  /// Whether TVmaze numbers this show's episodes the way `schedule` does: some episode
  /// both list airs within the tolerance, and none of them is days apart.
  public static func numberingAgrees(_ schedule: [Int: [EpisodeSchedule]], with show: TVmazeShow) -> Bool {
    let byNumber = Dictionary(show.episodes.map { ("\($0.season):\($0.number)", $0) },
                              uniquingKeysWith: { first, _ in first })
    var matched = 0
    var mismatched = 0
    for row in schedule.values.joined() {
      guard let tmdb = row.airDate, let episode = byNumber["\(row.seasonNumber):\(row.episodeNumber)"],
            let air = airDate(episode) else { continue }
      if agrees(tmdb, air.date) { matched += 1 } else { mismatched += 1 }
    }
    return matched > 0 && mismatched * 5 <= matched
  }

  /// The whole title: schedule, next and last episode. TVmaze alone when nothing else
  /// had episodes; laid over the others when its numbering agrees; left out otherwise.
  public static func apply(_ show: TVmazeShow, to meta: inout TitleMetadata) {
    let hasOwnEpisodes = meta.schedule.values.contains { !$0.isEmpty }
    if !hasOwnEpisodes {
      meta.schedule = Dictionary(grouping: show.episodes.map { schedule($0, network: show.network) },
                                 by: \.seasonNumber)
      if let next = show.next.flatMap(ref) { meta.nextEpisode = keepingName(next, meta.nextEpisode) }
      if let last = show.previous.flatMap(ref) { meta.lastEpisode = keepingName(last, meta.lastEpisode) }
      meta.announcedSeasons = announced(show)
      return
    }
    guard numberingAgrees(meta.schedule, with: show) else { return }
    meta.announcedSeasons = announced(show)
    for (season, rows) in meta.schedule {
      meta.schedule[season] = overlay(rows, with: show)
    }
    if let next = show.next.flatMap(ref) { meta.nextEpisode = keepingName(next, meta.nextEpisode) }
    if let last = show.previous.flatMap(ref) { meta.lastEpisode = keepingName(last, meta.lastEpisode) }
  }

  /// Seasons past every one that has aired an episode: listed by TVmaze, with no aired
  /// episode yet. The day is TVmaze's premiere date when it knows one.
  static func announced(_ show: TVmazeShow, now: Date = Date()) -> [SeasonSummary] {
    let today = startOfDay(now)
    let aired = show.episodes.filter { episode in
      guard let air = airDate(episode) else { return false }
      return startOfDay(air.date) <= today
    }
    let lastAired = aired.map(\.season).max() ?? 0
    return (show.seasons ?? [])
      .filter { $0.number > lastAired }
      .sorted { $0.number < $1.number }
      .map { season in
        SeasonSummary(seasonNumber: season.number,
                      name: nonEmpty(season.name),
                      episodeCount: season.episodeOrder.flatMap { $0 > 0 ? $0 : nil },
                      airDate: season.premiereDate.flatMap(day),
                      poster: season.image.flatMap(URL.init(string:)),
                      premiereYear: season.premiereYear)
      }
  }

  /// «2027-02-04» as that day's start in the viewer's calendar.
  private static func day(_ raw: String) -> Date? {
    let parts = raw.split(separator: "-").compactMap { Int($0) }
    guard parts.count == 3 else { return nil }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = Calendar.current.timeZone
    return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
  }

  /// TVmaze's episode and time, with the name the other source gave the same episode
  /// (TMDB's is in the viewer's language; TVmaze's is English).
  private static func keepingName(_ tvmaze: EpisodeRef, _ other: EpisodeRef?) -> EpisodeRef {
    var ref = tvmaze
    if let other, other.seasonNumber == tvmaze.seasonNumber, other.episodeNumber == tvmaze.episodeNumber,
       let name = other.name {
      ref.name = name
    }
    return ref
  }

  private static func nonEmpty(_ raw: String?) -> String? {
    guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
    return raw
  }
}
