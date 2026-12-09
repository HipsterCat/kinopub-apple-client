import CryptoKit
import Foundation

/// Whether the viewer has Yandex switched on in Settings › Integrations.
public protocol YandexAccessProviding: Sendable {
  var isYandexEnabled: Bool { get }
}

/// The film card in Yandex search through our worker's `GET /v1/ratings/yandex`: Yandex's
/// own 1…5 star rating with its vote count and its viewers' reviews (Sasha, 2026-11-29).
/// Not Kinopoisk's reviews: other authors, many more of them (Дюна: 13 270 reviews, 225 125
/// ratings). The worker finds Yandex's object by Kinopoisk / IMDb id through Wikipedia
/// (`docs/providers/yandex-reviews.md`); titles without a Wikipedia article answer 404.
public final class YandexReviewsSource: MetadataSource, Sendable {
  public let id: MetadataSourceID = .yandex

  public var isConfigured: Bool { configuration.isConfigured && access.isYandexEnabled }

  private let configuration: MetadataConfiguration
  private let access: YandexAccessProviding
  private let client: MetadataHTTPClient
  private let cache: MetadataCache

  private static let ttl: TimeInterval = 60 * 60 * 12

  public init(configuration: MetadataConfiguration,
              access: YandexAccessProviding,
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
    let kinopoisk = identity.kinopoisk.flatMap { $0 > 0 ? $0 : nil }
    let imdb = identity.imdb.flatMap { $0.hasPrefix("tt") ? $0 : nil }
    guard kinopoisk != nil || imdb != nil else { return meta }
    var components = URLComponents(url: base.appending(path: "v1/ratings/yandex"), resolvingAgainstBaseURL: false)
    var items = [URLQueryItem(name: "limit", value: "20")]
    if let kinopoisk { items.append(URLQueryItem(name: "kp", value: String(kinopoisk))) }
    if let imdb { items.append(URLQueryItem(name: "imdb", value: imdb)) }
    if identity.kinopubId > 0 { items.append(URLQueryItem(name: "kinopub", value: String(identity.kinopubId))) }
    // The worker drops a card whose reviews predate release: another work's (Avatar 5 had the
    // franchise's, 2026-11-30).
    if identity.year > 0 { items.append(URLQueryItem(name: "year", value: String(identity.year))) }
    // When Wikidata has no item with our ids, the worker looks one up by name, year and kind.
    items.append(URLQueryItem(name: "type", value: identity.isSeries ? "show" : "movie"))
    if !identity.title.isEmpty { items.append(URLQueryItem(name: "title", value: identity.title)) }
    if !identity.originalTitle.isEmpty { items.append(URLQueryItem(name: "title_original", value: identity.originalTitle)) }
    components?.queryItems = items
    guard let url = components?.url else { return meta }
    let start = ContinuousClock().now
    let entry = await cache.deduped(key: "yandex3/\(kinopoisk ?? 0)/\(imdb ?? "")/\(Self.queryDigest(url))", ttl: Self.ttl, serveStale: true) { [client] in
      do {
        return MetadataCache.Entry(payload: try await client.getData(url: url))
      } catch MetadataError.httpStatus(404) {
        return MetadataCache.Entry(payload: Data(), isNegative: true)
      } catch {
        return nil
      }
    }
    let elapsed = MetadataTiming.milliseconds(since: start)
    guard let entry, !entry.isNegative, let dto = try? client.decode(YandexReviewsDTO.self, from: entry.payload) else {
      meta.debugLog = [SourceDebugEntry(
        source: .yandex, endpoint: "ratings/yandex", url: url.absoluteString, proxied: true, succeeded: false,
        responseBody: entry == nil ? "No response — network error." : "Yandex has no card for this title.",
        elapsedMilliseconds: elapsed)]
      return meta
    }
    meta.attribution.insert(.yandex)
    meta.debugLog = [SourceDebugEntry(
      source: .yandex, endpoint: "ratings/yandex", url: url.absoluteString, proxied: true, succeeded: true,
      responseBody: String(data: entry.payload, encoding: .utf8) ?? "", elapsedMilliseconds: elapsed)]
    Self.apply(dto, title: identity.title, year: identity.year, isSeries: identity.isSeries, to: &meta)
    return meta
  }

  /// The whole query (names, year, type) as a short hex digest: one cache entry per lookup the
  /// worker could answer differently, with nothing the disk cache's file names would mangle.
  static func queryDigest(_ url: URL) -> String {
    SHA256.hash(data: Data((url.query ?? "").utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
  }

  static func apply(_ dto: YandexReviewsDTO, title: String, year: Int, isSeries: Bool, to meta: inout TitleMetadata) {
    meta.yandexObjectID = dto.objectID
    // Yandex's reviews have no page of their own; the search card they sit on does. A bare
    // «Раскопки отзывы» opened the 2021 film's card for the 2026 series (Sasha, 2026-12-09);
    // «Раскопки сериал 2026 отзывы» opens the series' card, the one the worker read. Yandex's
    // entity link (`ento=`) carries a checksum we cannot make, so the query names kind and year.
    let words = [title, isSeries ? "сериал" : "фильм", year > 0 ? String(year) : "", "отзывы"].filter { !$0.isEmpty }
    var page = URLComponents(string: "https://yandex.ru/search/")
    page?.queryItems = [URLQueryItem(name: "text", value: words.joined(separator: " "))]
    if let rating = dto.rating, let value = rating.value, value > 0 {
      meta.externalRatings = [ExternalRating(kind: .yandex, value: value, votes: rating.votes, url: page?.url)]
    }
    let parser = ISO8601DateFormatter()
    parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    meta.reviews = dto.reviews.map { review in
      Review(
        author: review.author ?? "Яндекс",
        title: "",
        body: review.text,
        date: review.date,
        postedAt: review.date.flatMap { parser.date(from: $0) },
        helpfulVotes: review.likes ?? 0,
        unhelpfulVotes: review.dislikes ?? 0,
        source: .yandex,
        language: review.language?.lowercased(),
        // The author's own score on 10, as Yandex's card shows it (2 stars may be 3 or 4 of 10);
        // answers cached before the worker passed it fall back to the stars doubled.
        authorRating: review.rating10 ?? review.rating.map { $0 * 2 })
    }
  }
}

/// The worker's answer (`workers/tmdb-proxy/src/yandex.js`, `fromDigest`).
struct YandexReviewsDTO: Decodable {
  struct Rating: Decodable {
    let value: Double?
    let votes: Int?
  }
  struct Review: Decodable {
    let author: String?
    let level: String?
    let text: String
    let rating: Int?
    /// The author's score on 10 (`rating` is it rounded to 1…5 stars).
    let rating10: Int?
    let date: String?
    let likes: Int?
    let dislikes: Int?
    let language: String?
  }
  /// Yandex's object id: `ruw…` / `enw…` (Wikipedia page id) or `kin…` (Kinopoisk id).
  let objectID: String?
  let rating: Rating?
  let reviews: [Review]

  enum CodingKeys: String, CodingKey {
    case objectID = "object_id"
    case rating, reviews
  }
}
