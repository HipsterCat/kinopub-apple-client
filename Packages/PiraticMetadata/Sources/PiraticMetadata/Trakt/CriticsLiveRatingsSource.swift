import Foundation

/// Rotten Tomatoes (critics and audience), Metacritic, Letterboxd and Crunchyroll as their
/// own sites show them now, through our worker's `GET /v1/ratings/critics?imdb=` (pages read and
/// kept 24 h there, ids from Wikidata). Trakt and OMDb relay copies that lag by days
/// (Sasha, 2026-11-29).
///
/// Merged **before** Trakt and OMDb: an external rating keeps the first copy of its kind,
/// so these win and the relays only fill what the sites did not answer.
public final class CriticsLiveRatingsSource: MetadataSource, Sendable {
  public let id: MetadataSourceID = .criticsLive

  public var isConfigured: Bool { configuration.isConfigured }

  private let configuration: MetadataConfiguration
  private let client: MetadataHTTPClient
  private let cache: MetadataCache

  private static let ttl: TimeInterval = 60 * 60 * 6

  public init(configuration: MetadataConfiguration,
              client: MetadataHTTPClient = MetadataHTTPClient(),
              cache: MetadataCache = MetadataCache()) {
    self.configuration = configuration
    self.client = client
    self.cache = cache
  }

  public func titleMetadata(for identity: MediaIdentity) async throws -> TitleMetadata? {
    guard let base = configuration.proxyBaseURL else { throw MetadataError.notConfigured }
    var meta = TitleMetadata()
    meta.attribution.insert(.criticsLive)
    guard let imdb = identity.imdb, imdb.hasPrefix("tt") else {
      meta.debugLog = [SourceDebugEntry(source: .criticsLive, endpoint: "critics", url: "(no imdb id)",
                                        proxied: true, succeeded: false,
                                        responseBody: "Skipped — no IMDb id on this title.")]
      return meta
    }
    var components = URLComponents(url: base.appending(path: "v1/ratings/critics"), resolvingAgainstBaseURL: false)
    components?.queryItems = [
      URLQueryItem(name: "imdb", value: imdb),
      URLQueryItem(name: "type", value: identity.isSeries ? "tv" : "movie"),
    ]
    // The worker files these ids and scores under our kino.pub title (title_key / title_score).
    if identity.kinopubId > 0 {
      components?.queryItems?.append(URLQueryItem(name: "kinopub", value: String(identity.kinopubId)))
    }
    guard let url = components?.url else { return meta }
    let start = ContinuousClock().now
    let entry = await cache.deduped(key: "criticsLive/\(imdb)", ttl: Self.ttl, serveStale: true) { [client] in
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
          let dto = try? client.decode(CriticsLiveDTO.self, from: entry.payload) else {
      meta.debugLog = [SourceDebugEntry(
        source: .criticsLive, endpoint: "critics", url: url.absoluteString, proxied: true, succeeded: false,
        responseBody: entry == nil ? "No response — network error." : "Nothing for this title.",
        elapsedMilliseconds: elapsed)]
      return meta
    }
    meta.debugLog = [SourceDebugEntry(
      source: .criticsLive, endpoint: "critics", url: url.absoluteString, proxied: true, succeeded: true,
      responseBody: String(data: entry.payload, encoding: .utf8) ?? "", elapsedMilliseconds: elapsed)]
    meta.externalRatings = Self.ratings(dto)
    return meta
  }

  static func ratings(_ dto: CriticsLiveDTO) -> [ExternalRating] {
    var list: [ExternalRating] = []
    let rtPage = dto.rottenTomatoes?.url.flatMap(URL.init(string:))
    if let critics = dto.rottenTomatoes?.critics, critics.score >= 0 {
      let state = critics.certified == true ? "certified" : (critics.score >= 60 ? "fresh" : "rotten")
      list.append(ExternalRating(kind: .rottenTomatoes, value: critics.score, votes: critics.votes,
                                 state: state, url: rtPage,
                                 tones: tones(positive: critics.positive, mixed: nil, negative: critics.negative)))
    }
    if let audience = dto.rottenTomatoes?.audience, audience.score >= 0 {
      list.append(ExternalRating(kind: .rottenTomatoesAudience, value: audience.score, votes: audience.votes,
                                 state: audience.score >= 60 ? "upright" : "spilled", url: rtPage))
    }
    if let mc = dto.metacritic, mc.score > 0 {
      list.append(ExternalRating(kind: .metacritic, value: mc.score, votes: mc.votes,
                                 url: mc.url.flatMap(URL.init(string:)),
                                 tones: tones(positive: mc.positive, mixed: mc.mixed, negative: mc.negative)))
    }
    if let ebert = dto.rogerEbert, ebert.stars > 0 {
      list.append(ExternalRating(kind: .rogerEbert, value: ebert.stars, url: ebert.url.flatMap(URL.init(string:))))
    }
    if let lb = dto.letterboxd, lb.value > 0 {
      list.append(ExternalRating(kind: .letterboxd, value: lb.value, votes: lb.votes,
                                 url: lb.url.flatMap(URL.init(string:))))
    }
    // Crunchyroll's viewers, five stars (Sasha, 2026-12-05). The worker reads it through an
    // unofficial path and answers null when that fails, so no badge then.
    if let cr = dto.crunchyroll, cr.stars > 0, cr.stars <= 5, (cr.votes ?? 0) > 0 {
      list.append(ExternalRating(kind: .crunchyroll, value: cr.stars, votes: cr.votes,
                                 url: cr.url.flatMap(URL.init(string:))))
    }
    return list
  }

  /// Nil unless the site counted at least one review.
  private static func tones(positive: Int?, mixed: Int?, negative: Int?) -> ExternalRating.Tones? {
    let tones = ExternalRating.Tones(positive: positive ?? 0, mixed: mixed ?? 0, negative: negative ?? 0)
    return tones.total > 0 ? tones : nil
  }
}

struct CriticsLiveDTO: Decodable, Sendable {
  struct RottenTomatoes: Decodable, Sendable {
    struct Side: Decodable, Sendable {
      let score: Double
      let votes: Int?
      let certified: Bool?
      /// Critics only: fresh and rotten reviews.
      let positive: Int?
      let negative: Int?
    }
    let url: String?
    let critics: Side?
    let audience: Side?
  }
  struct Metacritic: Decodable, Sendable {
    let url: String?
    let score: Double
    let votes: Int?
    let positive: Int?
    let mixed: Int?
    let negative: Int?
  }
  struct Letterboxd: Decodable, Sendable {
    let url: String?
    let value: Double
    let votes: Int?
  }
  struct RogerEbert: Decodable, Sendable {
    let url: String?
    let stars: Double
  }
  struct Crunchyroll: Decodable, Sendable {
    let url: String?
    let stars: Double
    let votes: Int?
  }
  let rottenTomatoes: RottenTomatoes?
  let metacritic: Metacritic?
  let letterboxd: Letterboxd?
  let rogerEbert: RogerEbert?
  /// Read on its own: a Crunchyroll shape we do not expect drops only Crunchyroll, never
  /// the sites' scores beside it (the path is unofficial and may change).
  let crunchyroll: Crunchyroll?

  enum CodingKeys: String, CodingKey {
    case rottenTomatoes = "rotten_tomatoes"
    case rogerEbert = "roger_ebert"
    case metacritic, letterboxd, crunchyroll
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    rottenTomatoes = try container.decodeIfPresent(RottenTomatoes.self, forKey: .rottenTomatoes)
    metacritic = try container.decodeIfPresent(Metacritic.self, forKey: .metacritic)
    letterboxd = try container.decodeIfPresent(Letterboxd.self, forKey: .letterboxd)
    rogerEbert = try container.decodeIfPresent(RogerEbert.self, forKey: .rogerEbert)
    crunchyroll = try? container.decodeIfPresent(Crunchyroll.self, forKey: .crunchyroll)
  }
}
