import Foundation

/// Whether the viewer has Must switched on in Settings › Integrations.
public protocol MustAccessProviding: Sendable {
  var isMustEnabled: Bool { get }
}

/// Must (mustapp.com) through our worker's `GET /v1/must`: its users' score with the number
/// of rates, and their reviews, many of them Russian (Sasha, 2026-11-29). Must has no TMDB /
/// IMDb ids; the worker's cron has matched our cards by name already (`kinopub=`), and
/// searches by name only for a title it has not reached.
public final class MustSource: MetadataSource, Sendable {
  public let id: MetadataSourceID = .must

  public var isConfigured: Bool { configuration.isConfigured && access.isMustEnabled }

  private let configuration: MetadataConfiguration
  private let access: MustAccessProviding
  private let client: MetadataHTTPClient
  private let cache: MetadataCache

  private static let ttl: TimeInterval = 60 * 60 * 12
  private static let pendingTTL: TimeInterval = 60 * 10

  public init(configuration: MetadataConfiguration,
              access: MustAccessProviding,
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
    meta.attribution.insert(.must)
    var components = URLComponents(url: base.appending(path: "v1/must"), resolvingAgainstBaseURL: false)
    var items = [URLQueryItem(name: "type", value: identity.isSeries ? "show" : "movie")]
    if identity.kinopubId > 0 { items.append(URLQueryItem(name: "kinopub", value: String(identity.kinopubId))) }
    if let imdb = identity.imdb, imdb.hasPrefix("tt") { items.append(URLQueryItem(name: "imdb", value: imdb)) }
    if !identity.title.isEmpty { items.append(URLQueryItem(name: "title_ru", value: identity.title)) }
    if !identity.originalTitle.isEmpty { items.append(URLQueryItem(name: "title", value: identity.originalTitle)) }
    if identity.year > 0 { items.append(URLQueryItem(name: "year", value: String(identity.year))) }
    if let runtime = identity.runtimeMinutes, runtime > 0, !identity.isSeries {
      items.append(URLQueryItem(name: "runtime", value: String(runtime)))
    }
    components?.queryItems = items
    guard let url = components?.url else { return meta }
    let start = ContinuousClock().now
    // v2: the worker's own score (2026-12-01). An answer whose rates the worker is still
    // reading (score null, count known) is asked again after PENDING_TTL, not half a day.
    let key = "must/v2/\(identity.kinopubId)/\(identity.imdb ?? identity.originalTitle)"
    var ttl = Self.ttl
    if let held = await cache.entry(for: key, ttl: Self.ttl), !held.isNegative,
       let dto = try? client.decode(MustTitleDTO.self, from: held.payload), dto.isPending {
      ttl = Self.pendingTTL
    }
    let entry = await cache.deduped(key: key, ttl: ttl, serveStale: true) { [client] in
      do {
        // Its own cache above (12 h, a pending answer 10 min): not URLSession's hour on top.
        return MetadataCache.Entry(payload: try await client.getData(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
      } catch MetadataError.httpStatus(404) {
        return MetadataCache.Entry(payload: Data(), isNegative: true)
      } catch {
        return nil
      }
    }
    let elapsed = MetadataTiming.milliseconds(since: start)
    guard let entry, !entry.isNegative, let dto = try? client.decode(MustTitleDTO.self, from: entry.payload) else {
      meta.debugLog = [SourceDebugEntry(
        source: .must, endpoint: "must", url: url.absoluteString, proxied: true, succeeded: false,
        responseBody: entry == nil ? "No response — network error." : "Must does not know this title.",
        elapsedMilliseconds: elapsed)]
      return meta
    }
    meta.debugLog = [SourceDebugEntry(
      source: .must, endpoint: "must", url: url.absoluteString, proxied: true, succeeded: true,
      responseBody: String(data: entry.payload, encoding: .utf8) ?? "", elapsedMilliseconds: elapsed)]
    Self.apply(dto, to: &meta)
    return meta
  }

  static func apply(_ dto: MustTitleDTO, to meta: inout TitleMetadata) {
    let page = dto.url.flatMap(URL.init(string:))
    if let value = dto.rating?.must, value > 0 {
      meta.externalRatings = [ExternalRating(kind: .must, value: value, votes: dto.rating?.votes, url: page)]
    }
    meta.reviews = (dto.reviews ?? []).map(review(from:))
    meta.mustID = dto.id
    meta.mustIsShow = dto.type == "show"
    if let total = dto.reviewsCount, total > 0 { meta.reviewTotals[.must] = total }
    for season in dto.rating?.seasons ?? [] {
      guard let value = season.value, value > 0 else { continue }
      meta.seasonRatings[season.season, default: []].append(
        ExternalRating(kind: .must, value: value, votes: season.votes, url: page))
    }
  }

  /// The reviews after `offset` watches (Must counts watches, not reviews), from the worker's
  /// `/v1/must/{id}/reviews`: the reviews list pages on with it (Sasha, 2026-11-30).
  public func reviewsPage(mustID: Int, isShow: Bool, offset: Int) async throws -> ReviewPage {
    guard let base = configuration.proxyBaseURL else { throw MetadataError.notConfigured }
    var components = URLComponents(url: base.appending(path: "v1/must/\(mustID)/reviews"),
                                   resolvingAgainstBaseURL: false)
    components?.queryItems = [URLQueryItem(name: "type", value: isShow ? "show" : "movie"),
                              URLQueryItem(name: "offset", value: String(max(offset, 0)))]
    guard let url = components?.url else { throw MetadataError.decodingFailed }
    let page = try await client.get(MustReviewsPageDTO.self, url: url)
    return ReviewPage(reviews: page.reviews.map(Self.review(from:)), next: page.next, total: page.total)
  }

  static func review(from review: MustTitleDTO.Review) -> Review {
    let parser = ISO8601DateFormatter()
    parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return Review(
        author: review.user?.name ?? review.user?.uri ?? "Must",
        title: "",
        body: review.body,
        date: review.date,
        postedAt: review.date.flatMap { parser.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) },
        helpfulVotes: review.likes ?? 0,
        source: .must,
        language: review.body.range(of: "[а-яёА-ЯЁ]", options: .regularExpression) != nil ? "ru" : nil,
        authorRating: review.rate,
        authorAvatar: review.user?.avatar.flatMap(URL.init(string:)))
  }
}

/// `GET /v1/must/{id}/reviews` (`workers/tmdb-proxy/src/must.js`, `mustReviewsPage`).
struct MustReviewsPageDTO: Decodable {
  let total: Int?
  let next: Int?
  let reviews: [MustTitleDTO.Review]
}

/// The worker's answer (`workers/tmdb-proxy/src/must.js`, `compactTitle`).
struct MustTitleDTO: Decodable {
  /// `must` is the worker's own score from every rate (IMDb's published weighted formula),
  /// `votes` the number of rates, films and every season (src/mustrates.js in piratic-watch).
  struct Rating: Decodable {
    let must: Double?
    let votes: Int?
    let seasons: [Season]?
  }
  struct Season: Decodable {
    let season: Int
    let value: Double?
    let votes: Int?
  }
  struct User: Decodable {
    let uri: String?
    let name: String?
    /// Full URL of the profile picture (worker: Must's `image_uri` on its CDN).
    let avatar: String?
  }
  struct Review: Decodable {
    let rate: Int?
    let body: String
    let date: String?
    let season: Int?
    let likes: Int?
    let user: User?
  }
  let id: Int
  let url: String?
  let type: String?
  let rating: Rating?
  let reviewsCount: Int?
  let reviews: [Review]?

  /// The worker is still reading the rates: a count without a score.
  var isPending: Bool { rating?.must == nil && (rating?.votes ?? 0) > 0 }
}
