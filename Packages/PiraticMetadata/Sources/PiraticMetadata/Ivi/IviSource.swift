import Foundation

/// Whether the viewer has Иви switched on in Settings › Integrations.
public protocol IviAccessProviding: Sendable {
  var isIviEnabled: Bool { get }
}

/// Иви (ivi.ru) through our worker's `GET /v1/ivi` (Sasha, 2026-11-29: «оценки получить?»):
/// its viewers' score out of 10 with votes. ivi has no lookup by id, so the worker searches the
/// Russian name and keeps the hit whose Kinopoisk id is ours; without a Kinopoisk id it asks
/// nothing. «Где смотреть» gets ivi's paid types from the worker's `/v1/watch`, not from here.
/// Provider sheet: docs/providers/ivi.md.
public final class IviSource: MetadataSource, Sendable {
  public let id: MetadataSourceID = .ivi

  public var isConfigured: Bool { configuration.isConfigured && access.isIviEnabled }

  private let configuration: MetadataConfiguration
  private let access: IviAccessProviding
  private let client: MetadataHTTPClient
  private let cache: MetadataCache

  private static let ttl: TimeInterval = 60 * 60 * 12

  public init(configuration: MetadataConfiguration,
              access: IviAccessProviding,
              client: MetadataHTTPClient = MetadataHTTPClient(),
              cache: MetadataCache = MetadataCache()) {
    self.configuration = configuration
    self.access = access
    self.client = client
    self.cache = cache
  }

  public func titleMetadata(for identity: MediaIdentity) async throws -> TitleMetadata? {
    guard isConfigured, let base = configuration.proxyBaseURL else { throw MetadataError.notConfigured }
    var meta = TitleMetadata()
    // Matched by Kinopoisk id only: a name alone finds look-alikes (ivi carries many talk shows).
    guard let kp = identity.kinopoisk, kp > 0, !identity.title.isEmpty else { return meta }
    meta.attribution.insert(.ivi)
    var items = [URLQueryItem(name: "kp", value: String(kp)),
                 URLQueryItem(name: "ru", value: identity.title),
                 URLQueryItem(name: "series", value: identity.isSeries ? "1" : "0")]
    if !identity.originalTitle.isEmpty { items.append(URLQueryItem(name: "title", value: identity.originalTitle)) }
    if identity.year > 0 { items.append(URLQueryItem(name: "year", value: String(identity.year))) }
    if identity.kinopubId > 0 { items.append(URLQueryItem(name: "kinopub", value: String(identity.kinopubId))) }
    var components = URLComponents(url: base.appending(path: "v1/ivi"), resolvingAgainstBaseURL: false)
    components?.queryItems = items
    guard let url = components?.url else { return meta }
    let start = ContinuousClock().now
    let entry = await cache.deduped(key: "ivi/\(kp)", ttl: Self.ttl, serveStale: true) { [client] in
      do {
        return MetadataCache.Entry(payload: try await client.getData(url: url))
      } catch {
        return nil
      }
    }
    let elapsed = MetadataTiming.milliseconds(since: start)
    guard let entry, let dto = try? client.decode(IviTitleDTO.self, from: entry.payload), dto.id != nil else {
      meta.debugLog = [SourceDebugEntry(
        source: .ivi, endpoint: "ivi", url: url.absoluteString, proxied: true, succeeded: false,
        responseBody: entry == nil ? "No response — network error." : "Иви does not carry this title.",
        elapsedMilliseconds: elapsed)]
      return meta
    }
    meta.debugLog = [SourceDebugEntry(
      source: .ivi, endpoint: "ivi", url: url.absoluteString, proxied: true, succeeded: true,
      responseBody: String(data: entry.payload, encoding: .utf8) ?? "", elapsedMilliseconds: elapsed)]
    Self.apply(dto, to: &meta)
    return meta
  }

  static func apply(_ dto: IviTitleDTO, to meta: inout TitleMetadata) {
    guard let value = dto.score, value > 0 else { return }
    meta.externalRatings = [ExternalRating(kind: .ivi, value: value, votes: dto.votes,
                                           url: dto.url.flatMap(URL.init(string:)))]
  }
}

/// The worker's answer (`workers/tmdb-proxy/src/ivi.js`, `compact`); `{ "id": null }` on a miss.
struct IviTitleDTO: Decodable {
  let id: Int?
  let kind: String?
  let url: String?
  let score: Double?
  let votes: Int?
  let paid: [String]?
}
