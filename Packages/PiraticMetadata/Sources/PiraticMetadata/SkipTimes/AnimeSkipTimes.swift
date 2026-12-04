import Foundation

/// Skip times made for anime: AniSkip by MyAnimeList id, Anime Skip by AniList id. Both
/// count a season as its own anime entry, so a later TMDB season is first walked to its
/// own entry along AniList's sequel links (`AnimeSeasonIDs`).
///
/// Measured from Sasha's Mac, 2026-11-29: AniSkip answered Fullmetal Alchemist:
/// Brotherhood (MAL 5114) ep. 1; Anime Skip found the same show by AniList 5114 and listed
/// its episodes' sections.

/// Whether a key-free anime source may be asked, and Anime Skip's client id.
public protocol AnimeSkipAccessProviding: SkipTimesAccessProviding {
  /// Anime Skip's `X-Client-ID` (anime-skip.com › Account › API clients). Nil asks without one.
  func animeSkipClientID() -> String?
}

/// MyAnimeList and AniList ids of one season of an anime, from AniList's public GraphQL
/// API (no key). Season 1 is the entry the title was matched to; season N follows N − 1
/// `SEQUEL` links that lead to another TV run.
public final class AnimeSeasonIDs: Sendable {
  public struct IDs: Equatable, Sendable {
    public let mal: Int
    public let anilist: Int
  }

  public static let endpoint = URL(string: "https://graphql.anilist.co")!

  private let session: URLSession
  private let cache: MetadataCache

  public init(session: URLSession = .shared, cache: MetadataCache = MetadataCache()) {
    self.session = session
    self.cache = cache
  }

  public func ids(mal: Int, season: Int?) async -> IDs? {
    // Specials are entries of their own, not reachable by sequels.
    if season == 0 { return nil }
    var current = await media(mal: mal)
    let steps = max((season ?? 1) - 1, 0)
    for _ in 0..<steps {
      guard let next = current?.sequel else { return nil }
      current = await media(mal: next)
    }
    guard let current, let malID = current.idMal else { return nil }
    return IDs(mal: malID, anilist: current.id)
  }

  private func media(mal: Int) async -> AniListMediaDTO.Media? {
    let query = """
    query($mal:Int){Media(idMal:$mal,type:ANIME){id idMal format \
    relations{edges{relationType node{id idMal format type}}}}}
    """
    let body = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": ["mal": mal]])
    let entry = await cache.deduped(key: "anilist/mal/\(mal)", ttl: 60 * 60 * 24 * 7) { [session] in
      var request = URLRequest(url: Self.endpoint, timeoutInterval: 8)
      request.httpMethod = "POST"
      request.httpBody = body
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      return await SkipTimes.send(request, session: session)
    }
    guard let entry, !entry.isNegative else { return nil }
    return (try? JSONDecoder().decode(AniListMediaDTO.self, from: entry.payload))?.data?.media
  }
}

/// AniSkip (aniskip.com): openings, endings and recaps of an anime episode by MyAnimeList
/// id, read without a key.
///
/// Asked through our worker first (`GET {worker}/v1/skip/anime/{mal}/{episode}`, the same
/// `{found, results}` shape plus `source`, kept there in KV): its author allowed passing the
/// timings on (aniskip/aniskip-api#728, MIT, 2026-12-04). When the worker cannot answer,
/// AniSkip itself is asked as before.
///
/// `GET https://api.aniskip.com/v2/skip-times/{mal}/{episode}?types=op&types=ed&types=recap
/// &types=mixed-op&types=mixed-ed&episodeLength=0` answers `{found, results: [{interval:
/// {startTime, endTime}, skipType, episodeLength}]}`, times in seconds; `episodeLength=0`
/// takes any cut.
public final class AniSkipSource: MetadataSource, Sendable {
  public let id: MetadataSourceID = .aniSkip
  public var isConfigured: Bool { access.isEnabled(.aniSkip) }

  public static let baseURL = URL(string: "https://api.aniskip.com/v2/skip-times")!
  /// Cuts further apart than this are other releases: their times would land wrong.
  static let lengthTolerance: Double = 20

  private let access: SkipTimesAccessProviding
  private let seasons: AnimeSeasonIDs
  private let worker: MetadataConfiguration?
  private let session: URLSession
  private let cache: MetadataCache

  public init(access: SkipTimesAccessProviding, seasons: AnimeSeasonIDs, worker: MetadataConfiguration? = nil,
              session: URLSession = .shared, cache: MetadataCache = MetadataCache()) {
    self.access = access
    self.seasons = seasons
    self.worker = worker
    self.session = session
    self.cache = cache
  }

  public func segments(for identity: MediaIdentity, season: Int?, episode: Int?,
                       durationMs: Int?) async throws -> SkipSegments? {
    guard isConfigured else { throw MetadataError.notConfigured }
    guard let mal = identity.mal, mal > 0,
          let ids = await seasons.ids(mal: mal, season: season) else { return nil }
    let number = episode ?? 1
    var dto = await workerResponse(mal: ids.mal, episode: number)
    if dto == nil { dto = await directResponse(mal: ids.mal, episode: number) }
    guard let dto else { return nil }
    let result = Self.segments(from: dto, durationMs: durationMs)
    return result.isEmpty ? nil : result
  }

  /// The worker's copy. Nil when there is no worker or it gave no answer of its own (down,
  /// or an older deploy without the route), so AniSkip is asked directly.
  private func workerResponse(mal: Int, episode: Int) async -> AniSkipResponseDTO? {
    guard let base = worker?.proxyBaseURL else { return nil }
    let url = Self.workerURL(base: base, mal: mal, episode: episode)
    let entry = await cache.deduped(key: "aniskip/worker/\(mal)/\(episode)", ttl: SkipTimes.ttl) { [session] in
      await SkipTimes.get(url, session: session)
    }
    guard let entry, !entry.isNegative,
          let dto = try? JSONDecoder().decode(AniSkipResponseDTO.self, from: entry.payload),
          dto.source != nil else { return nil }
    return dto
  }

  private func directResponse(mal: Int, episode: Int) async -> AniSkipResponseDTO? {
    let url = Self.url(mal: mal, episode: episode)
    let entry = await cache.deduped(key: "aniskip/\(url.path())?\(url.query ?? "")", ttl: SkipTimes.ttl) { [session] in
      await SkipTimes.get(url, session: session)
    }
    guard let entry, !entry.isNegative else { return nil }
    return try? JSONDecoder().decode(AniSkipResponseDTO.self, from: entry.payload)
  }

  static func workerURL(base: URL, mal: Int, episode: Int) -> URL {
    base.appending(path: "v1/skip/anime/\(mal)/\(episode)")
  }

  static func url(mal: Int, episode: Int) -> URL {
    var components = URLComponents(url: baseURL.appending(path: "\(mal)/\(episode)"), resolvingAgainstBaseURL: false)!
    var items = ["op", "ed", "recap", "mixed-op", "mixed-ed"].map { URLQueryItem(name: "types", value: $0) }
    // Always 0 (any cut): AniSkip answers 404 for a length a few dozen seconds off its own
    // (MAL 5114 ep. 1 at 1500 s, measured 2026-11-29); the closest cut is picked here.
    items.append(URLQueryItem(name: "episodeLength", value: "0"))
    components.queryItems = items
    return components.url!
  }

  static func segments(from dto: AniSkipResponseDTO, durationMs: Int?) -> SkipSegments {
    let ours = durationMs.map { Double($0) / 1000 }
    let results = (dto.results ?? []).filter { result in
      guard let ours, ours > 0, let theirs = result.episodeLength, theirs > 0 else { return true }
      return abs(theirs - ours) <= lengthTolerance
    }
    func pick(_ types: [String], closesTitle: Bool = false) -> SkipSegments.Segment? {
      for type in types {
        let matching = results.filter { $0.skipType == type }
        let best = matching.min { lhs, rhs in
          guard let ours else { return false }
          return abs((lhs.episodeLength ?? ours) - ours) < abs((rhs.episodeLength ?? ours) - ours)
        }
        guard let best else { continue }
        let start = Int((best.interval.startTime * 1000).rounded())
        var end: Int? = Int((best.interval.endTime * 1000).rounded())
        if closesTitle, let durationMs, let value = end, durationMs - value <= 10_000 { end = nil }
        return SkipSegments.Segment(startMs: max(start, 0), endMs: end, source: .aniSkip)
      }
      return nil
    }
    var result = SkipSegments()
    result[.intro] = pick(["op", "mixed-op"])
    result[.recap] = pick(["recap"])
    result[.credits] = pick(["ed", "mixed-ed"], closesTitle: true)
    return result
  }
}

/// Anime Skip (anime-skip.com): each timestamp marks where a section of an episode starts
/// and what it is (Intro, Recap, Canon, Credits, Preview…), so a section runs to the next
/// timestamp. Found by the season's AniList id over GraphQL.
public final class AnimeSkipSource: MetadataSource, Sendable {
  public let id: MetadataSourceID = .animeSkip
  public var isConfigured: Bool { access.isEnabled(.animeSkip) }

  public static let endpoint = URL(string: "https://api.anime-skip.com/graphql")!
  static let lengthTolerance: Double = 30

  private let access: AnimeSkipAccessProviding
  private let seasons: AnimeSeasonIDs
  private let session: URLSession
  private let cache: MetadataCache

  public init(access: AnimeSkipAccessProviding, seasons: AnimeSeasonIDs, session: URLSession = .shared,
              cache: MetadataCache = MetadataCache()) {
    self.access = access
    self.seasons = seasons
    self.session = session
    self.cache = cache
  }

  public func segments(for identity: MediaIdentity, season: Int?, episode: Int?,
                       durationMs: Int?) async throws -> SkipSegments? {
    guard isConfigured else { throw MetadataError.notConfigured }
    guard let mal = identity.mal, mal > 0,
          let ids = await seasons.ids(mal: mal, season: season) else { return nil }
    let showsQuery = "query($id:String!){findShowsByExternalId(service:ANILIST,serviceId:$id){id}}"
    guard let shows = await graphQL(showsQuery, variables: ["id": String(ids.anilist)],
                                    cacheKey: "animeskip/anilist/\(ids.anilist)", as: AnimeSkipShowsDTO.self),
          let show = shows.data?.findShowsByExternalId?.first else { return nil }
    let episodesQuery = """
    query($id:ID!){findEpisodesByShowId(showId:$id){number absoluteNumber season baseDuration \
    timestamps{at type{name}}}}
    """
    guard let list = await graphQL(episodesQuery, variables: ["id": show.id],
                                   cacheKey: "animeskip/show/\(show.id)", as: AnimeSkipEpisodesDTO.self),
          let episodes = list.data?.findEpisodesByShowId else { return nil }
    let result = Self.segments(episodes: episodes, episode: episode ?? 1, durationMs: durationMs)
    return result.isEmpty ? nil : result
  }

  private func graphQL<T: Decodable>(_ query: String, variables: [String: String], cacheKey: String,
                                     as type: T.Type) async -> T? {
    let body = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
    let clientID = access.animeSkipClientID()
    let entry = await cache.deduped(key: cacheKey, ttl: SkipTimes.ttl) { [session] in
      var request = URLRequest(url: Self.endpoint, timeoutInterval: 8)
      request.httpMethod = "POST"
      request.httpBody = body
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      if let clientID { request.setValue(clientID, forHTTPHeaderField: "X-Client-ID") }
      return await SkipTimes.send(request, session: session)
    }
    guard let entry, !entry.isNegative else { return nil }
    return try? JSONDecoder().decode(T.self, from: entry.payload)
  }

  enum Section {
    case skip(SkipSegments.Kind)
    case other
  }

  static func section(_ name: String) -> Section {
    switch name.lowercased() {
    case "intro", "new intro", "mixed intro": .skip(.intro)
    case "recap": .skip(.recap)
    case "credits", "new credits", "mixed credits": .skip(.credits)
    case "preview": .skip(.preview)
    default: .other
    }
  }

  /// The episode with this number in the season (or the absolute number, which is what
  /// the service fills for many shows), the cut closest to ours.
  static func segments(episodes: [AnimeSkipEpisodesDTO.Episode], episode: Int, durationMs: Int?) -> SkipSegments {
    let ours = durationMs.map { Double($0) / 1000 }
    let wanted = String(episode)
    let candidates = episodes.filter { ($0.number ?? $0.absoluteNumber) == wanted && !($0.timestamps ?? []).isEmpty }
      .filter { candidate in
        guard let ours, ours > 0, let theirs = candidate.baseDuration, theirs > 0 else { return true }
        return abs(theirs - ours) <= lengthTolerance
      }
    let best = candidates.min { lhs, rhs in
      guard let ours else { return false }
      return abs((lhs.baseDuration ?? ours) - ours) < abs((rhs.baseDuration ?? ours) - ours)
    }
    guard let best else { return SkipSegments() }
    let end = best.baseDuration ?? ours
    let marks = (best.timestamps ?? []).sorted { $0.at < $1.at }
    var result = SkipSegments()
    var index = 0
    while index < marks.count {
      guard case .skip(let kind) = section(marks[index].type?.name ?? "") else { index += 1; continue }
      // Back-to-back marks of the same kind are one section.
      var next = index + 1
      while next < marks.count, case .skip(let other) = section(marks[next].type?.name ?? ""), other == kind {
        next += 1
      }
      if result[kind] == nil {
        let start = Int((marks[index].at * 1000).rounded())
        let stop: Int? = next < marks.count ? Int((marks[next].at * 1000).rounded()) : nil
        // Running to the episode's end, a section ends with the stream.
        let endMs = stop.flatMap { value -> Int? in
          guard let end, Double(value) / 1000 < end - 10 else { return nil }
          return value
        }
        result[kind] = SkipSegments.Segment(startMs: max(start, 0), endMs: endMs, source: .animeSkip)
      }
      index = next
    }
    return result
  }
}

/// AniLibria (anilibria.top, no key): its releases mark where the opening and the ending
/// of each episode start and stop (often only the opening). Its cut is its own: the times
/// are taken only when its episode runs as long as ours, give or take `lengthTolerance`.
///
/// `GET /api/v1/app/search/releases?query=` answers a bare array whose hits carry
/// `mal.id`; the one equal to the season's MAL id is the release. `GET
/// /api/v1/anime/releases/{id}` lists `episodes[]` with `ordinal`, `duration` and
/// `opening` / `ending` `{start, stop}`, all in seconds.
public final class AniLibriaSkipSource: MetadataSource, Sendable {
  public let id: MetadataSourceID = .aniLibria
  public var isConfigured: Bool { access.isEnabled(.aniLibria) }

  public static let baseURL = URL(string: "https://anilibria.top/api/v1")!
  static let lengthTolerance: Double = 20

  private let access: SkipTimesAccessProviding
  private let seasons: AnimeSeasonIDs
  private let session: URLSession
  private let cache: MetadataCache

  public init(access: SkipTimesAccessProviding, seasons: AnimeSeasonIDs, session: URLSession = .shared,
              cache: MetadataCache = MetadataCache()) {
    self.access = access
    self.seasons = seasons
    self.session = session
    self.cache = cache
  }

  public func segments(for identity: MediaIdentity, season: Int?, episode: Int?,
                       durationMs: Int?) async throws -> SkipSegments? {
    guard isConfigured else { throw MetadataError.notConfigured }
    guard let mal = identity.mal, mal > 0,
          let ids = await seasons.ids(mal: mal, season: season),
          let release = await releaseID(mal: ids.mal, queries: [identity.originalTitle, identity.title]) else { return nil }
    let url = Self.baseURL.appending(path: "anime/releases/\(release)")
    let entry = await cache.deduped(key: "anilibria/release/\(release)", ttl: SkipTimes.ttl) { [session] in
      await SkipTimes.get(url, session: session)
    }
    guard let entry, !entry.isNegative,
          let dto = try? JSONDecoder().decode(AniLibriaEpisodesDTO.self, from: entry.payload) else { return nil }
    let result = Self.segments(episodes: dto.episodes ?? [], episode: episode ?? 1, durationMs: durationMs)
    return result.isEmpty ? nil : result
  }

  /// The release whose MAL id is this season's, searched by each title in turn.
  private func releaseID(mal: Int, queries: [String]) async -> Int? {
    var seen = Set<String>()
    for raw in queries {
      let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      guard query.count >= 2, seen.insert(query.lowercased()).inserted else { continue }
      var components = URLComponents(url: Self.baseURL.appending(path: "app/search/releases"),
                                     resolvingAgainstBaseURL: false)!
      components.queryItems = [URLQueryItem(name: "query", value: String(query.prefix(80)))]
      guard let url = components.url else { continue }
      let entry = await cache.deduped(key: "anilibria/search/\(query.lowercased())", ttl: SkipTimes.ttl) { [session] in
        await SkipTimes.get(url, session: session)
      }
      guard let entry, !entry.isNegative,
            let hits = try? JSONDecoder().decode([AniLibriaSearchHitDTO].self, from: entry.payload) else { continue }
      if let hit = hits.first(where: { $0.mal?.id == mal }) { return hit.id }
    }
    return nil
  }

  static func segments(episodes: [AniLibriaEpisodesDTO.Episode], episode: Int, durationMs: Int?) -> SkipSegments {
    let ours = durationMs.map { Double($0) / 1000 }
    guard let match = episodes.first(where: { $0.ordinal == Double(episode) }) else { return SkipSegments() }
    // Another cut (a recap trimmed, a longer ending) would put the marks in the wrong place.
    if let ours, ours > 0, let theirs = match.duration, theirs > 0, abs(theirs - ours) > lengthTolerance {
      return SkipSegments()
    }
    func segment(_ mark: AniLibriaEpisodesDTO.Mark?, closesTitle: Bool = false) -> SkipSegments.Segment? {
      guard let start = mark?.start, let stop = mark?.stop, stop > start else { return nil }
      var end: Int? = Int((stop * 1000).rounded())
      if closesTitle, let durationMs, let value = end, durationMs - value <= 10_000 { end = nil }
      return SkipSegments.Segment(startMs: max(Int((start * 1000).rounded()), 0), endMs: end, source: .aniLibria)
    }
    var result = SkipSegments()
    result[.intro] = segment(match.opening)
    result[.credits] = segment(match.ending, closesTitle: true)
    return result
  }
}

// MARK: - DTOs

struct AniListMediaDTO: Decodable {
  struct Media: Decodable {
    struct Relations: Decodable {
      struct Edge: Decodable {
        struct Node: Decodable {
          let id: Int
          let idMal: Int?
          let format: String?
          let type: String?
        }
        let relationType: String?
        let node: Node?
      }
      let edges: [Edge]?
    }
    let id: Int
    let idMal: Int?
    let format: String?
    let relations: Relations?

    /// The next TV run: a sequel that is an anime series, not a film, OVA or special.
    var sequel: Int? {
      relations?.edges?.first { edge in
        edge.relationType == "SEQUEL" && edge.node?.type == "ANIME"
          && ["TV", "TV_SHORT", "ONA"].contains(edge.node?.format ?? "")
      }?.node?.idMal
    }
  }
  struct DataField: Decodable {
    let media: Media?
    enum CodingKeys: String, CodingKey { case media = "Media" }
  }
  let data: DataField?
}

struct AniSkipResponseDTO: Decodable {
  struct Result: Decodable {
    struct Interval: Decodable {
      let startTime: Double
      let endTime: Double
    }
    let interval: Interval
    let skipType: String
    let episodeLength: Double?
  }
  /// Set by our worker only: who the timings come from.
  struct Source: Decodable {
    let name: String?
    let url: String?
  }
  let found: Bool?
  let results: [Result]?
  let source: Source?
}

struct AnimeSkipShowsDTO: Decodable {
  struct Show: Decodable { let id: String }
  struct DataField: Decodable { let findShowsByExternalId: [Show]? }
  let data: DataField?
}

struct AnimeSkipEpisodesDTO: Decodable {
  struct Episode: Decodable {
    struct Timestamp: Decodable {
      struct Kind: Decodable { let name: String }
      let at: Double
      let type: Kind?
    }
    let number: String?
    let absoluteNumber: String?
    let season: String?
    let baseDuration: Double?
    let timestamps: [Timestamp]?
  }
  struct DataField: Decodable { let findEpisodesByShowId: [Episode]? }
  let data: DataField?
}

struct AniLibriaSearchHitDTO: Decodable {
  struct External: Decodable {
    let id: Int?
    init(from decoder: Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      // Sent as a number, at times as a string.
      if let value = try? container.decode(Int.self, forKey: .id) { id = value }
      else { id = (try? container.decode(String.self, forKey: .id)).flatMap(Int.init) }
    }
    enum CodingKeys: String, CodingKey { case id }
  }
  let id: Int
  let mal: External?
}

struct AniLibriaEpisodesDTO: Decodable {
  struct Mark: Decodable {
    let start: Double?
    let stop: Double?
  }
  struct Episode: Decodable {
    let ordinal: Double?
    let duration: Double?
    let opening: Mark?
    let ending: Mark?
  }
  let episodes: [Episode]?
}
