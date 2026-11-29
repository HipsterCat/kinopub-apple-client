import Foundation

/// Kinopoisk's and IMDb's scores as Kinopoisk shows them now, through our worker's
/// `GET /v1/ratings/kinopoisk/{id}` (Kinopoisk GraphQL, then kinopoiskapiunofficial.tech
/// with the worker's key; kept 6 h there). kino.pub's own copies lag: a new title can
/// read «no ratings» on kino.pub while Kinopoisk already shows 6.4 from 685 votes
/// (Sasha, 2026-11-29).
///
/// Lands as `relayedKinopoisk*` / `relayedIMDb*`, where the copy with more votes wins.
public final class KinopoiskLiveRatingsSource: MetadataSource, Sendable {
  public let id: MetadataSourceID = .kinopoiskLive

  public var isConfigured: Bool { configuration.isConfigured }

  private let configuration: MetadataConfiguration
  private let client: MetadataHTTPClient
  private let cache: MetadataCache

  private static let ttl: TimeInterval = 60 * 60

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
    meta.attribution.insert(.kinopoiskLive)
    guard let kinopoisk = identity.kinopoisk, kinopoisk > 0 else {
      meta.debugLog = [SourceDebugEntry(source: .kinopoiskLive, endpoint: "ratings", url: "(no kinopoisk id)",
                                        proxied: true, succeeded: false,
                                        responseBody: "Skipped — no Kinopoisk id on this title.")]
      return meta
    }
    var components = URLComponents(url: base.appending(path: "v1/ratings/kinopoisk/\(kinopoisk)"),
                                   resolvingAgainstBaseURL: false)
    // The worker files the scores under our kino.pub title (title_key / title_score).
    if identity.kinopubId > 0 { components?.queryItems = [URLQueryItem(name: "kinopub", value: String(identity.kinopubId))] }
    guard let url = components?.url else { return meta }
    let start = ContinuousClock().now
    let entry = await cache.deduped(key: "kinopoiskLive/\(kinopoisk)", ttl: Self.ttl) { [client] in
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
      meta.debugLog = [SourceDebugEntry(
        source: .kinopoiskLive, endpoint: "ratings", url: url.absoluteString, proxied: true, succeeded: false,
        responseBody: entry == nil ? "No response — network error or the worker could not reach Kinopoisk."
          : "Kinopoisk has no rating for this title yet.",
        elapsedMilliseconds: elapsed)]
      return meta
    }
    meta.debugLog = [SourceDebugEntry(
      source: .kinopoiskLive, endpoint: "ratings", url: url.absoluteString, proxied: true, succeeded: true,
      responseBody: String(data: entry.payload, encoding: .utf8) ?? "", elapsedMilliseconds: elapsed)]
    Self.apply(dto, to: &meta)
    return meta
  }

  static func apply(_ dto: KinopoiskLiveRatingsDTO, to meta: inout TitleMetadata) {
    if let kp = dto.kinopoisk, kp.value > 0 {
      meta.relayedKinopoiskRating = kp.value
      meta.relayedKinopoiskVotes = kp.votes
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

  enum CodingKeys: String, CodingKey {
    case kinopoisk, imdb, critics, source
    case kinopoiskId = "kinopoisk_id"
  }
}
