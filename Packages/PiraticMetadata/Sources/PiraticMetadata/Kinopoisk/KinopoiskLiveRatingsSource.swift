import Foundation

/// Kinopoisk's and IMDb's scores as Kinopoisk shows them now, through our worker's
/// `GET /v1/ratings/kinopoisk/{id}` (Kinopoisk GraphQL, then kinopoiskapiunofficial.tech
/// with the worker's key; kept 6 h there). kino.pub's own copies lag: a new title can
/// read «no ratings» on kino.pub while Kinopoisk already shows 6.4 from 685 votes
/// (Sasha, 2026-11-29).
///
/// IMDb's own score rides along from `GET /v1/ratings/imdb/{tt}` (IMDb GraphQL, kept 1 h
/// there) whenever the title has an IMDb id: a new series has no Kinopoisk id yet, and read
/// kino.pub's 5.8 from 20 votes while IMDb showed ~47 (Sasha, 2026-12-02).
///
/// Lands as `relayedKinopoisk*` / `relayedIMDb*`, where the copy with more votes wins.
public final class KinopoiskLiveRatingsSource: MetadataSource, Sendable {
  public let id: MetadataSourceID = .kinopoiskLive

  public var isConfigured: Bool { configuration.isConfigured }

  private let configuration: MetadataConfiguration
  private let client: MetadataHTTPClient
  private let cache: MetadataCache

  private static let ttl: TimeInterval = 60 * 60

  /// For `imdbEpisodeScores` (IMDbEpisodeScores.swift).
  var workerBaseURL: URL? { configuration.proxyBaseURL }
  var workerClient: MetadataHTTPClient { client }
  var workerCache: MetadataCache { cache }

  public init(configuration: MetadataConfiguration,
              client: MetadataHTTPClient = MetadataHTTPClient(),
              cache: MetadataCache = MetadataCache()) {
    self.configuration = configuration
    self.client = client
    self.cache = cache
  }

  public func titleMetadata(for identity: MediaIdentity) async throws -> TitleMetadata? {
    guard let base = configuration.proxyBaseURL else { throw MetadataError.notConfigured }
    let kinopub = identity.kinopubId > 0 ? [URLQueryItem(name: "kinopub", value: String(identity.kinopubId))] : []
    async let kinopoiskPart = kinopoiskRatings(identity, base: base, kinopub: kinopub)
    async let imdbPart = imdbRatings(identity, base: base, kinopub: kinopub)
    let (kinopoisk, imdb) = await (kinopoiskPart, imdbPart)
    var meta = TitleMetadata()
    meta.attribution.insert(.kinopoiskLive)
    meta.debugLog = kinopoisk.log + imdb.log
    if let dto = kinopoisk.dto { Self.apply(dto, to: &meta) }
    if let dto = imdb.dto { Self.applyIMDb(dto, to: &meta) }
    return meta
  }

  /// Kinopoisk's page: its own score, its copy of IMDb's, its critics.
  private func kinopoiskRatings(_ identity: MediaIdentity, base: URL,
                                kinopub: [URLQueryItem]) async -> (dto: KinopoiskLiveRatingsDTO?, log: [SourceDebugEntry]) {
    guard let kinopoisk = identity.kinopoisk, kinopoisk > 0 else {
      // A title without kino.pub (TMDB only) has no Kinopoisk id: the worker finds it by the
      // IMDb id (its titles, Wikidata, kinopoiskapiunofficial). The KP score had vanished
      // from such pages once the app's kino.pub account went (Sasha, 2026-12-04).
      if let imdb = identity.imdb, imdb.hasPrefix("tt"), imdb.count > 2 {
        return await fetch(path: "v1/ratings/kinopoisk/by/imdb/\(imdb)", base: base, query: kinopub,
                           cacheKey: "kinopoiskLive/imdb/\(imdb)", endpoint: "ratings",
                           missing: "No Kinopoisk id for this IMDb id, or no rating yet.")
      }
      return (nil, [SourceDebugEntry(source: .kinopoiskLive, endpoint: "ratings", url: "(no kinopoisk id)",
                                     proxied: true, succeeded: false,
                                     responseBody: "Skipped — no Kinopoisk or IMDb id on this title.")])
    }
    return await fetch(path: "v1/ratings/kinopoisk/\(kinopoisk)", base: base, query: kinopub,
                       cacheKey: "kinopoiskLive/\(kinopoisk)", endpoint: "ratings",
                       missing: "Kinopoisk has no rating for this title yet.")
  }

  /// IMDb's own score, as IMDb shows it now.
  private func imdbRatings(_ identity: MediaIdentity, base: URL,
                           kinopub: [URLQueryItem]) async -> (dto: KinopoiskLiveRatingsDTO?, log: [SourceDebugEntry]) {
    guard let imdb = identity.imdb, imdb.hasPrefix("tt"), imdb.count > 2 else { return (nil, []) }
    return await fetch(path: "v1/ratings/imdb/\(imdb)", base: base, query: kinopub,
                       cacheKey: "imdbLive/\(imdb)", endpoint: "imdb",
                       missing: "IMDb has no rating for this title yet.")
  }

  private func fetch(path: String, base: URL, query: [URLQueryItem], cacheKey: String, endpoint: String,
                     missing: String) async -> (dto: KinopoiskLiveRatingsDTO?, log: [SourceDebugEntry]) {
    var components = URLComponents(url: base.appending(path: path), resolvingAgainstBaseURL: false)
    // The worker files the scores under our kino.pub title (title_key / title_score).
    if !query.isEmpty { components?.queryItems = query }
    guard let url = components?.url else { return (nil, []) }
    let start = ContinuousClock().now
    let entry = await cache.deduped(key: cacheKey, ttl: Self.ttl, serveStale: true) { [client] in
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
          let dto = try? client.decode(KinopoiskLiveRatingsDTO.self, from: entry.payload) else {
      return (nil, [SourceDebugEntry(
        source: .kinopoiskLive, endpoint: endpoint, url: url.absoluteString, proxied: true, succeeded: false,
        responseBody: entry == nil ? "No response — network error or the worker could not reach the source."
          : missing,
        elapsedMilliseconds: elapsed)])
    }
    return (dto, [SourceDebugEntry(
      source: .kinopoiskLive, endpoint: endpoint, url: url.absoluteString, proxied: true, succeeded: true,
      responseBody: String(data: entry.payload, encoding: .utf8) ?? "", elapsedMilliseconds: elapsed)])
  }

  /// IMDb's own reading over Kinopoisk's copy of it when it has at least as many votes.
  static func applyIMDb(_ dto: KinopoiskLiveRatingsDTO, to meta: inout TitleMetadata) {
    // IMDb's 1…10 bars (Sasha, 2026-12-06), whoever's copy of the score wins.
    if let bars = dto.distribution, bars.count == 10, bars.allSatisfy({ $0 >= 0 }), bars.contains(where: { $0 > 0 }) {
      meta.imdbDistribution = bars
    }
    guard let imdb = dto.imdb, imdb.value > 0, let votes = imdb.votes, votes > 0,
          votes >= (meta.relayedIMDbVotes ?? 0) else { return }
    meta.relayedIMDbRating = imdb.value
    meta.relayedIMDbVotes = votes
  }

  static func apply(_ dto: KinopoiskLiveRatingsDTO, to meta: inout TitleMetadata) {
    if meta.kinopoiskID == nil, let id = dto.kinopoiskId, id > 0 { meta.kinopoiskID = id }
    if let kp = dto.kinopoisk, kp.value > 0 {
      meta.relayedKinopoiskRating = kp.value
      meta.relayedKinopoiskVotes = kp.votes
    } else if let votes = dto.kinopoiskVotes, votes > 0, meta.relayedKinopoiskRating == nil {
      // Kinopoisk's «недостаточно оценок»: the page draws «?» and how many voted, as it does
      // for kino.pub's own copy (Sasha 2026-12-06).
      meta.relayedKinopoiskVotes = votes
    }
    if let imdb = dto.imdb, imdb.value > 0, let votes = imdb.votes, votes > 0 {
      meta.relayedIMDbRating = imdb.value
      meta.relayedIMDbVotes = votes
    }
    // Kinopoisk's critics, as its page shows them: the world's average out of 10, Russia's
    // favourable share in percent (measured on 326 and 301, 2026-11-29).
    let page = dto.kinopoiskId.flatMap { URL(string: "https://www.kinopoisk.ru/film/\($0)/press/") }
    if let world = dto.critics?.world, world.value > 0 {
      meta.externalRatings.append(ExternalRating(kind: .kinopoiskCritics, value: world.value, votes: world.votes, url: page))
    }
    if let russia = dto.critics?.russia, russia.value > 0 {
      meta.externalRatings.append(ExternalRating(kind: .kinopoiskCriticsRussia, value: russia.value, votes: russia.votes,
                                                 url: page))
    }
  }
}

struct KinopoiskLiveRatingsDTO: Decodable, Sendable {
  struct Value: Decodable, Sendable {
    let value: Double
    let votes: Int?
  }
  struct Critics: Decodable, Sendable {
    let world: Value?
    let russia: Value?
  }
  let kinopoisk: Value?
  let imdb: Value?
  let critics: Critics?
  let source: String?
  let kinopoiskId: Int?
  /// `/v1/ratings/imdb` only: IMDb's votes per score, 1★ first.
  let distribution: [Int]?
  /// Kinopoisk counts votes but shows no score yet (too few): how many.
  let kinopoiskVotes: Int?

  enum CodingKeys: String, CodingKey {
    case kinopoisk, imdb, critics, source, distribution
    case kinopoiskId = "kinopoisk_id"
    case kinopoiskVotes = "kinopoisk_votes"
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    kinopoisk = try container.decodeIfPresent(Value.self, forKey: .kinopoisk)
    imdb = try container.decodeIfPresent(Value.self, forKey: .imdb)
    critics = try container.decodeIfPresent(Critics.self, forKey: .critics)
    source = try container.decodeIfPresent(String.self, forKey: .source)
    kinopoiskId = try container.decodeIfPresent(Int.self, forKey: .kinopoiskId)
    // Read on its own: an odd shape drops only the bars.
    distribution = try? container.decodeIfPresent([Int].self, forKey: .distribution)
    kinopoiskVotes = try? container.decodeIfPresent(Int.self, forKey: .kinopoiskVotes)
  }
}
