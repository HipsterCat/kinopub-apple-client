import Foundation

/// Rotten Tomatoes (critics and audience, with their consensus), Metacritic (critics and users),
/// Letterboxd, Crunchyroll and film.ru as their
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
    // film.ru is found by its own search: the Russian and original names and the year.
    let russian = identity.title.trimmingCharacters(in: .whitespacesAndNewlines)
    let original = identity.originalTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    if !russian.isEmpty { components?.queryItems?.append(URLQueryItem(name: "title_ru", value: russian)) }
    if !original.isEmpty { components?.queryItems?.append(URLQueryItem(name: "title", value: original)) }
    if identity.year > 0 { components?.queryItems?.append(URLQueryItem(name: "year", value: String(identity.year))) }
    // The worker files these ids and scores under our kino.pub title (title_key / title_score).
    if identity.kinopubId > 0 {
      components?.queryItems?.append(URLQueryItem(name: "kinopub", value: String(identity.kinopubId)))
    }
    guard let url = components?.url else { return meta }
    let start = ContinuousClock().now
    let key = "criticsLive/\(imdb)"
    let entry = await cache.deduped(key: key, ttl: Self.ttl, serveStale: true) { [client] in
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
    // The worker answered a title it had not stored within its 4 s and is still reading the
    // late sites: drawn now, not kept, so the next visit gets the whole answer (2026-12-09).
    if dto.pending == true { await cache.remove(key: key) }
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
      var rating = ExternalRating(kind: .rottenTomatoes, value: critics.score, votes: critics.votes,
                                  state: state, url: rtPage,
                                  tones: tones(positive: critics.positive, mixed: nil, negative: critics.negative))
      rating.consensus = critics.consensus.flatMap { $0.isEmpty ? nil : $0 }
      list.append(rating)
    }
    if let audience = dto.rottenTomatoes?.audience, audience.score >= 0 {
      var rating = ExternalRating(kind: .rottenTomatoesAudience, value: audience.score, votes: audience.votes,
                                  state: audience.score >= 60 ? "upright" : "spilled", url: rtPage)
      rating.consensus = audience.consensus.flatMap { $0.isEmpty ? nil : $0 }
      list.append(rating)
    }
    if let mc = dto.metacritic, mc.score > 0 {
      list.append(ExternalRating(kind: .metacritic, value: mc.score, votes: mc.votes,
                                 url: mc.url.flatMap(URL.init(string:)),
                                 tones: tones(positive: mc.positive, mixed: mc.mixed, negative: mc.negative)))
    } else if let tbd = dto.metacriticTBD, let url = tbd.url.flatMap(URL.init(string:)) {
      // «tbd»: no Metascore until enough critics are in, yet the page and its reviews are
      // there (Sasha 2026-12-06): value 0 draws «?» with the review count, a link all the same.
      list.append(ExternalRating(kind: .metacritic, value: 0, votes: tbd.reviews.flatMap { $0 > 0 ? $0 : nil },
                                 url: url,
                                 tones: tones(positive: tbd.positive, mixed: tbd.mixed, negative: tbd.negative)))
    }
    // Metacritic's users, out of 10, under «Зрители» (Sasha, 2026-12-06).
    if let users = dto.metacriticUser, users.score > 0, users.score <= 10, (users.votes ?? 0) > 0 {
      list.append(ExternalRating(kind: .metacriticUser, value: users.score, votes: users.votes.map { Self.bounded($0) },
                                 url: users.url.flatMap(URL.init(string:)),
                                 tones: tones(positive: users.positive, mixed: users.mixed, negative: users.negative)))
    }
    // film.ru's viewers, out of 10, with their 1…10 bars (Sasha, 2026-12-06).
    if let filmRu = dto.filmRu, filmRu.value > 0, filmRu.value <= 10 {
      var rating = ExternalRating(kind: .filmRu, value: filmRu.value, votes: filmRu.votes.map { Self.bounded($0) },
                                  url: filmRu.url.flatMap(URL.init(string:)))
      rating.distribution = Self.bars(filmRu.distribution, count: 10)
      list.append(rating)
    }
    if let ebert = dto.rogerEbert, ebert.stars > 0 {
      list.append(ExternalRating(kind: .rogerEbert, value: ebert.stars, url: ebert.url.flatMap(URL.init(string:))))
    }
    if let lb = dto.letterboxd, lb.value > 0 {
      var rating = ExternalRating(kind: .letterboxd, value: lb.value, votes: lb.votes,
                                  url: lb.url.flatMap(URL.init(string:)))
      rating.reviews = lb.reviews.flatMap { $0 > 0 ? $0 : nil }
      list.append(rating)
    }
    // Crunchyroll's viewers, five stars (Sasha, 2026-12-05). The worker reads it through an
    // unofficial path and answers null when that fails, so no badge then.
    if let cr = dto.crunchyroll, cr.stars > 0, cr.stars <= 5, (cr.votes ?? 0) > 0 {
      var rating = ExternalRating(kind: .crunchyroll, value: cr.stars, votes: cr.votes,
                                  url: cr.url.flatMap(URL.init(string:)))
      rating.distribution = cr.distribution.flatMap(Self.crunchyrollBars)
      list.append(rating)
    }
    return list
  }

  /// `count` vote counts with at least one vote, else nil.
  static func bars(_ raw: [Int]?, count: Int) -> [Int]? {
    guard let raw, raw.count == count, raw.allSatisfy({ $0 >= 0 }), raw.contains(where: { $0 > 0 }) else { return nil }
    return raw
  }

  /// The worker's `{"1": 2, … "5": 93}`: each star's share in percent, 1★ first, as whole
  /// percents (only proportions are drawn).
  static func crunchyrollBars(_ raw: [String: Double]) -> [Int]? {
    let shares = (1...5).map { min(max(raw[String($0)] ?? 0, 0), 100) }
    return shares.contains(where: { $0 > 0 }) ? shares.map { Int($0.rounded()) } : nil
  }

  /// Nil unless the site counted at least one review.
  private static func tones(positive: Int?, mixed: Int?, negative: Int?) -> ExternalRating.Tones? {
    let tones = ExternalRating.Tones(positive: bounded(positive), mixed: bounded(mixed), negative: bounded(negative))
    return tones.total > 0 ? tones : nil
  }

  /// A review count kept in 0…1e9, so a bad reply can never overflow the total.
  static func bounded(_ value: Int?) -> Int { min(max(value ?? 0, 0), 1_000_000_000) }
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
      /// Critics Consensus / Audience Says.
      let consensus: String?

      enum CodingKeys: String, CodingKey { case score, votes, certified, positive, negative, consensus }

      init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        score = try c.decode(Double.self, forKey: .score)
        votes = try c.decodeIfPresent(Int.self, forKey: .votes)
        certified = try c.decodeIfPresent(Bool.self, forKey: .certified)
        positive = try c.decodeIfPresent(Int.self, forKey: .positive)
        negative = try c.decodeIfPresent(Int.self, forKey: .negative)
        // Enrichment: an odd shape drops only the line, never the score.
        consensus = try? c.decodeIfPresent(String.self, forKey: .consensus)
      }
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
    let reviews: Int?

    enum CodingKeys: String, CodingKey { case url, value, votes, reviews }

    init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      url = try c.decodeIfPresent(String.self, forKey: .url)
      value = try c.decode(Double.self, forKey: .value)
      votes = try c.decodeIfPresent(Int.self, forKey: .votes)
      reviews = try? c.decodeIfPresent(Int.self, forKey: .reviews)
    }
  }
  struct FilmRu: Decodable, Sendable {
    let url: String?
    let value: Double
    let votes: Int?
    let distribution: [Int]?

    enum CodingKeys: String, CodingKey { case url, value, votes, distribution }

    init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      url = try c.decodeIfPresent(String.self, forKey: .url)
      value = try c.decode(Double.self, forKey: .value)
      votes = try c.decodeIfPresent(Int.self, forKey: .votes)
      // The bars are extra: an odd shape drops only them, never the score.
      distribution = try? c.decodeIfPresent([Int].self, forKey: .distribution)
    }
  }
  struct RogerEbert: Decodable, Sendable {
    let url: String?
    let stars: Double
  }
  struct Crunchyroll: Decodable, Sendable {
    let url: String?
    let stars: Double
    let votes: Int?
    let distribution: [String: Double]?

    init(from decoder: Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      url = try container.decodeIfPresent(String.self, forKey: .url)
      stars = try container.decode(Double.self, forKey: .stars)
      votes = try container.decodeIfPresent(Int.self, forKey: .votes)
      distribution = try? container.decodeIfPresent([String: Double].self, forKey: .distribution)
    }

    enum CodingKeys: String, CodingKey { case url, stars, votes, distribution }
  }
  let rottenTomatoes: RottenTomatoes?
  let metacritic: Metacritic?
  let letterboxd: Letterboxd?
  let rogerEbert: RogerEbert?
  /// Read on its own: a Crunchyroll shape we do not expect drops only Crunchyroll, never
  /// the sites' scores beside it (the path is unofficial and may change).
  let crunchyroll: Crunchyroll?
  /// Read on their own too: new fields, a shape we do not expect drops only them.
  let metacriticUser: Metacritic?
  let filmRu: FilmRu?
  /// Metacritic before its Metascore («tbd»): the page and the reviews it lists.
  let metacriticTBD: MetacriticTBD?
  /// The worker's quick answer for a title not stored yet: some sites are still being read.
  let pending: Bool?

  struct MetacriticTBD: Decodable, Sendable {
    let url: String?
    let reviews: Int?
    let positive: Int?
    let mixed: Int?
    let negative: Int?
  }

  enum CodingKeys: String, CodingKey {
    case rottenTomatoes = "rotten_tomatoes"
    case rogerEbert = "roger_ebert"
    case metacriticUser = "metacritic_user"
    case filmRu = "filmru"
    case metacriticTBD = "metacritic_tbd"
    case metacritic, letterboxd, crunchyroll, pending
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    rottenTomatoes = try container.decodeIfPresent(RottenTomatoes.self, forKey: .rottenTomatoes)
    metacritic = try container.decodeIfPresent(Metacritic.self, forKey: .metacritic)
    letterboxd = try container.decodeIfPresent(Letterboxd.self, forKey: .letterboxd)
    rogerEbert = try container.decodeIfPresent(RogerEbert.self, forKey: .rogerEbert)
    crunchyroll = try? container.decodeIfPresent(Crunchyroll.self, forKey: .crunchyroll)
    metacriticUser = try? container.decodeIfPresent(Metacritic.self, forKey: .metacriticUser)
    filmRu = try? container.decodeIfPresent(FilmRu.self, forKey: .filmRu)
    metacriticTBD = try? container.decodeIfPresent(MetacriticTBD.self, forKey: .metacriticTBD)
    pending = try? container.decodeIfPresent(Bool.self, forKey: .pending)
  }
}
