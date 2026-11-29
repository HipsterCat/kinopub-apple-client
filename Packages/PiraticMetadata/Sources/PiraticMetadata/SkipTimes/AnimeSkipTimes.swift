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
          let ids = await seasons.ids(mal: mal, season: season) else { return nil }
    let url = Self.url(mal: ids.mal, episode: episode ?? 1)
    let entry = await cache.deduped(key: "aniskip/\(url.path())?\(url.query ?? "")", ttl: SkipTimes.ttl) { [session] in
      await SkipTimes.get(url, session: session)
    }
    guard let entry, !entry.isNegative,
          let dto = try? JSONDecoder().decode(AniSkipResponseDTO.self, from: entry.payload) else { return nil }
    let result = Self.segments(from: dto, durationMs: durationMs)
    return result.isEmpty ? nil : result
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
  let found: Bool?
  let results: [Result]?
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
