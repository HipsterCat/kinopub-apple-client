import Foundation

/// Simkl's viewers' score out of 10, with its votes, through our worker's
/// `GET /v1/ratings/simkl` (Sasha 2026-12-09: «а чего симкл оценок нет?»). The worker takes the
/// title's Simkl id from the Title IDs sheet first (a manual id of the other kind, a film on a
/// series, is set aside), else Simkl's own IMDb / TMDB / MAL match, and keeps the answer 12 h.
/// Keyless here: the worker sends Simkl's public client id. Shown under «Зрители».
public final class SimklSource: MetadataSource, Sendable {
  public let id: MetadataSourceID = .simkl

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
    guard isConfigured, let base = configuration.proxyBaseURL else { throw MetadataError.notConfigured }
    var meta = TitleMetadata()
    guard let url = Self.url(base: base, identity: identity) else { return meta }
    meta.attribution.insert(.simkl)
    let start = ContinuousClock().now
    let entry = await cache.deduped(key: "simkl/\(url.query ?? "")", ttl: Self.ttl, serveStale: true) { [client] in
      do {
        return MetadataCache.Entry(payload: try await client.getData(url: url))
      } catch {
        return nil
      }
    }
    let elapsed = MetadataTiming.milliseconds(since: start)
    guard let entry, let dto = try? client.decode(SimklRatingDTO.self, from: entry.payload),
          let rating = Self.rating(dto) else {
      meta.debugLog = [SourceDebugEntry(
        source: .simkl, endpoint: "ratings/simkl", url: url.absoluteString, proxied: true, succeeded: false,
        responseBody: entry.flatMap { String(data: $0.payload, encoding: .utf8) } ?? "No response — network error.",
        elapsedMilliseconds: elapsed)]
      return meta
    }
    meta.debugLog = [SourceDebugEntry(
      source: .simkl, endpoint: "ratings/simkl", url: url.absoluteString, proxied: true, succeeded: true,
      responseBody: String(data: entry.payload, encoding: .utf8) ?? "", elapsedMilliseconds: elapsed)]
    meta.externalRatings = [rating]
    return meta
  }

  /// The worker's address for this title; nil when it has no id the worker can go by.
  static func url(base: URL, identity: MediaIdentity) -> URL? {
    var items: [URLQueryItem] = []
    if identity.kinopubId > 0 { items.append(URLQueryItem(name: "kinopub", value: String(identity.kinopubId))) }
    if let imdb = identity.imdb, imdb.hasPrefix("tt") { items.append(URLQueryItem(name: "imdb", value: imdb)) }
    if let tmdb = identity.linkedTMDB?.split(separator: "/").last, tmdb.allSatisfy(\.isNumber) {
      items.append(URLQueryItem(name: "tmdb", value: String(tmdb)))
    }
    if let mal = identity.mal, mal > 0 { items.append(URLQueryItem(name: "mal", value: String(mal))) }
    guard !items.isEmpty else { return nil }
    let kind = identity.isAnime && identity.mal != nil ? "anime" : identity.isSeries ? "show" : "movie"
    items.append(URLQueryItem(name: "kind", value: kind))
    var components = URLComponents(url: base.appending(path: "v1/ratings/simkl"), resolvingAgainstBaseURL: false)
    components?.queryItems = items
    return components?.url
  }

  static func rating(_ dto: SimklRatingDTO) -> ExternalRating? {
    guard let simkl = dto.simkl, let value = simkl.rating, value > 0, value <= 10 else { return nil }
    return ExternalRating(kind: .simkl, value: value, votes: simkl.votes.flatMap { $0 > 0 ? $0 : nil },
                          url: simkl.url.flatMap(URL.init(string:)))
  }
}

/// The worker's answer (`workers/tmdb-proxy/src/simkl.js`); `simkl` is null on a miss.
struct SimklRatingDTO: Decodable {
  struct Score: Decodable {
    let rating: Double?
    let votes: Int?
    let url: String?
  }
  let simkl: Score?
}
