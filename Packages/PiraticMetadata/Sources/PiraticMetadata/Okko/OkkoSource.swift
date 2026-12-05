import Foundation

/// Whether the viewer has Okko switched on in Settings › Integrations.
public protocol OkkoAccessProviding: Sendable {
  var isOkkoEnabled: Bool { get }
}

/// Okko (okko.tv) through our worker's `GET /v1/okko` (Sasha, 2026-11-29: «окко да давай через
/// русский»): its viewers' average out of 10 (Okko shows no vote count) and its reviews. Okko
/// answers Russian addresses only, so the worker asks through its Russian proxy; Okko's card
/// carries no external ids, so the worker finds it by Kinopoisk's own Okko link. Kinopoisk id
/// only. Provider sheet: docs/providers/okko.md.
public final class OkkoSource: MetadataSource, Sendable {
  public let id: MetadataSourceID = .okko

  public var isConfigured: Bool { configuration.isConfigured && access.isOkkoEnabled }

  private let configuration: MetadataConfiguration
  private let access: OkkoAccessProviding
  private let client: MetadataHTTPClient
  private let cache: MetadataCache

  private static let ttl: TimeInterval = 60 * 60 * 12

  public init(configuration: MetadataConfiguration,
              access: OkkoAccessProviding,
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
    guard let kp = identity.kinopoisk, kp > 0 else { return meta }
    meta.attribution.insert(.okko)
    var components = URLComponents(url: base.appending(path: "v1/okko"), resolvingAgainstBaseURL: false)
    components?.queryItems = [URLQueryItem(name: "kp", value: String(kp))]
    guard let url = components?.url else { return meta }
    let start = ContinuousClock().now
    let entry = await cache.deduped(key: "okko/\(kp)", ttl: Self.ttl, serveStale: true) { [client] in
      do {
        return MetadataCache.Entry(payload: try await client.getData(url: url))
      } catch {
        return nil
      }
    }
    let elapsed = MetadataTiming.milliseconds(since: start)
    guard let entry, let dto = try? client.decode(OkkoTitleDTO.self, from: entry.payload), dto.alias != nil else {
      meta.debugLog = [SourceDebugEntry(
        source: .okko, endpoint: "okko", url: url.absoluteString, proxied: true, succeeded: false,
        responseBody: entry == nil ? "No response — network error." : "Okko does not carry this title.",
        elapsedMilliseconds: elapsed)]
      return meta
    }
    meta.debugLog = [SourceDebugEntry(
      source: .okko, endpoint: "okko", url: url.absoluteString, proxied: true, succeeded: true,
      responseBody: String(data: entry.payload, encoding: .utf8) ?? "", elapsedMilliseconds: elapsed)]
    Self.apply(dto, to: &meta)
    return meta
  }

  static func apply(_ dto: OkkoTitleDTO, to meta: inout TitleMetadata) {
    if let value = dto.score, value > 0 {
      meta.externalRatings = [ExternalRating(kind: .okko, value: value, url: dto.url.flatMap(URL.init(string:)))]
    }
    let parser = ISO8601DateFormatter()
    parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    meta.reviews = (dto.reviews ?? []).map { review in
      Review(
        author: review.author ?? "Okko",
        title: review.verdict ?? "",
        body: review.text,
        date: review.date,
        postedAt: review.date.flatMap { parser.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) },
        helpfulVotes: review.likes ?? 0,
        unhelpfulVotes: review.dislikes ?? 0,
        source: .okko,
        language: "ru",
        authorRating: review.rating)
    }
  }
}

/// The worker's answer (`workers/tmdb-proxy/src/okko.js`, `fromCard`); `{ "alias": null }` on a miss.
struct OkkoTitleDTO: Decodable {
  struct Review: Decodable {
    let author: String?
    let date: String?
    let verdict: String?
    let text: String
    let rating: Int?
    let likes: Int?
    let dislikes: Int?
  }
  let alias: String?
  let url: String?
  let score: Double?
  let reviews: [Review]?
}
