import Foundation

/// The app's Trakt Client ID, read on every request: nil while the viewer has Trakt's
/// ratings and reviews switched off in Settings › Integrations.
public protocol TraktAccessProviding: Sendable {
  func traktClientID() -> String?
}

/// Trakt as a metadata source: its own score, the scores it relays from Rotten Tomatoes,
/// Metacritic, Letterboxd and MyAnimeList (`/ratings?extended=all`), and its users'
/// comments as reviews. Public data: the Client ID alone, no sign-in.
///
/// Trakt takes an IMDb id wherever it takes its own, so there is no lookup step. Three
/// calls per title — summary (for the page link), ratings, comments — each cached; the
/// unauthenticated limit is 500 calls per 5 minutes per Client ID and address.
///
/// Trakt's API terms ask for "uses Trakt but is not endorsed or certified by Trakt"
/// beside the data: Settings › Integrations › Trakt carries it.
public final class TraktSource: MetadataSource, Sendable {
  public let id: MetadataSourceID = .trakt

  public var isConfigured: Bool { access.traktClientID() != nil }

  public static let baseURL = URL(string: "https://api.trakt.tv")!
  public static let webBaseURL = URL(string: "https://trakt.tv")!

  private let access: TraktAccessProviding
  private let client: MetadataHTTPClient
  private let cache: MetadataCache
  /// Fallback when `selectedLanguage` is unset (tests / first launch).
  private let languageFallback: String

  /// The app's language first among the comments — follows in-app language changes.
  private var language: String {
    UserDefaults.standard.string(forKey: "selectedLanguage") ?? languageFallback
  }

  private static let summaryTTL: TimeInterval = 60 * 60 * 24 * 30
  private static let ratingsTTL: TimeInterval = 60 * 60 * 24
  private static let commentsTTL: TimeInterval = 60 * 60 * 24
  /// Trakt re-reads a title's comments for the summary now and then, not daily.
  private static let sentimentsTTL: TimeInterval = 60 * 60 * 24 * 7
  /// What a title page shows; the rest stays on Trakt.
  static let reviewLimit = 20

  public init(access: TraktAccessProviding,
              language: String = Locale.current.language.languageCode?.identifier ?? "ru",
              client: MetadataHTTPClient = MetadataHTTPClient(),
              cache: MetadataCache = MetadataCache()) {
    self.access = access
    self.languageFallback = language
    self.client = client
    self.cache = cache
  }

  // MARK: - MetadataSource

  public func titleMetadata(for identity: MediaIdentity) async throws -> TitleMetadata? {
    guard let clientID = access.traktClientID() else { throw MetadataError.notConfigured }
    var meta = TitleMetadata()
    meta.attribution.insert(.trakt)
    guard let imdb = identity.imdb, !imdb.isEmpty else {
      meta.debugLog = [SourceDebugEntry(source: .trakt, endpoint: "summary", url: "(no imdb id on this title)",
                                        proxied: false, succeeded: false,
                                        responseBody: "Skipped — no IMDb id from kino.pub.")]
      return meta
    }
    let kind = identity.isSeries ? "shows" : "movies"
    let headers = Self.headers(clientID: clientID)

    async let summaryCall = fetch(path: "/\(kind)/\(imdb)",
                                  query: [URLQueryItem(name: "extended", value: "full")],
                                  key: "trakt/summary-full/\(kind)/\(imdb)", ttl: Self.summaryTTL,
                                  headers: headers, endpoint: "summary")
    async let ratingsCall = fetch(path: "/\(kind)/\(imdb)/ratings",
                                  query: [URLQueryItem(name: "extended", value: "all")],
                                  key: "trakt/ratings/\(kind)/\(imdb)", ttl: Self.ratingsTTL,
                                  headers: headers, endpoint: "ratings")
    async let commentsCall = fetch(path: "/\(kind)/\(imdb)/comments/likes",
                                   query: [URLQueryItem(name: "limit", value: "50")],
                                   key: "trakt/comments/likes/\(kind)/\(imdb)", ttl: Self.commentsTTL,
                                   headers: headers, endpoint: "comments")
    async let statsCall = fetch(path: "/\(kind)/\(imdb)/stats", query: [],
                                key: "trakt/stats/\(kind)/\(imdb)", ttl: Self.ratingsTTL,
                                headers: headers, endpoint: "stats")
    async let sentimentsCall = fetch(path: "/\(kind)/\(imdb)/sentiments", query: [],
                                     key: "trakt/sentiments/\(kind)/\(imdb)", ttl: Self.sentimentsTTL,
                                     headers: headers, endpoint: "sentiments")
    let (summary, ratings, comments) = await (summaryCall, ratingsCall, commentsCall)
    let (stats, sentiments) = await (statsCall, sentimentsCall)
    meta.debugLog = [summary.debug, ratings.debug, comments.debug, stats.debug, sentiments.debug]

    if let data = summary.data, let dto = try? client.decode(TraktSummaryDTO.self, from: data) {
      if let slug = dto.ids?.slug, !slug.isEmpty {
        meta.traktURL = Self.webBaseURL.appending(path: "\(kind)/\(slug)")
        meta.traktSlug = slug
      }
      meta.traktID = dto.ids?.trakt
      if let guid = dto.ids?.plex?.guid, guid.count == 24 { meta.plexID = guid.lowercased() }
      if let slug = dto.ids?.plex?.slug, !slug.isEmpty { meta.plexSlug = slug }
      meta.hasAfterCreditsScene = dto.afterCredits
      meta.hasDuringCreditsScene = dto.duringCredits
    }
    if let data = ratings.data, let dto = try? client.decode(TraktRatingsDTO.self, from: data) {
      meta.externalRatings = Self.ratings(from: dto, traktURL: meta.traktURL)
      meta.traktDistribution = Self.distribution(from: dto)
      if let imdb = dto.imdb, let rating = imdb.rating, rating > 0, (imdb.votes ?? 0) > 0 {
        meta.relayedIMDbRating = rating
        meta.relayedIMDbVotes = imdb.votes
      }
    }
    if let data = stats.data, let dto = try? client.decode(TraktStatsDTO.self, from: data) {
      meta.audienceStats = AudienceStats(watchers: dto.watchers ?? 0, plays: dto.plays ?? 0,
                                         collectors: dto.collectors ?? 0, comments: dto.comments ?? 0,
                                         lists: dto.lists ?? 0, votes: dto.votes ?? 0,
                                         favorited: dto.favorited, recommended: dto.recommended)
      if let comments = dto.comments, comments > 0 { meta.reviewTotals[.trakt] = comments }
    }
    if let data = sentiments.data, let dto = try? client.decode(TraktSentimentsDTO.self, from: data) {
      let insights = ReviewInsights(good: dto.good?.map(\.sentiment) ?? [],
                                    bad: dto.bad?.map(\.sentiment) ?? [],
                                    commentCount: dto.commentCount ?? 0,
                                    analyzedAt: dto.analyzedAt.flatMap(Self.parseDate))
      meta.reviewInsights = insights.isEmpty ? nil : insights
    }
    if let data = comments.data, let dto = try? client.decode([TraktCommentDTO].self, from: data) {
      meta.reviews = Self.reviews(from: dto, preferredLanguage: language)
    }
    return meta
  }

  // MARK: - Mapping

  static func ratings(from dto: TraktRatingsDTO, traktURL: URL?) -> [ExternalRating] {
    var list: [ExternalRating] = []
    func url(_ link: String?) -> URL? { link.flatMap(URL.init(string:)) }
    // A score with nobody behind it is not a score: Trakt returns `rating: 0, votes: 0`
    // for a title nobody rated, and `null` for an outside source it has no figure from.
    if let trakt = dto.trakt ?? dto.ownFallback, (trakt.votes ?? 0) > 0, let value = trakt.rating, value > 0 {
      list.append(ExternalRating(kind: .trakt, value: value, votes: trakt.votes, url: traktURL))
    }
    if let rt = dto.rottenTomatoes {
      if let value = rt.rating, value > 0 {
        list.append(ExternalRating(kind: .rottenTomatoes, value: value, state: rt.state, url: url(rt.link)))
      }
      if let value = rt.userRating, value > 0 {
        list.append(ExternalRating(kind: .rottenTomatoesAudience, value: value, state: rt.userState,
                                   url: url(rt.link)))
      }
    }
    if let meta = dto.metascore, let value = meta.rating, value > 0 {
      list.append(ExternalRating(kind: .metacritic, value: value, url: url(meta.link)))
    }
    if let lb = dto.letterboxd, let value = lb.rating, value > 0 {
      list.append(ExternalRating(kind: .letterboxd, value: value, votes: lb.votes, url: url(lb.link)))
    }
    if let mal = dto.mal, let value = mal.rating, value > 0 {
      list.append(ExternalRating(kind: .myAnimeList, value: value, votes: mal.votes, url: url(mal.link)))
    }
    return list
  }

  /// Votes per score, 1…10. `extended=all` nests it under `trakt`; the plain response
  /// has it at the top level. Trakt sends the counts as numbers that may be floats.
  static func distribution(from dto: TraktRatingsDTO) -> [Int: Int] {
    let raw = dto.trakt?.distribution ?? dto.distribution ?? [:]
    var result: [Int: Int] = [:]
    for (key, value) in raw {
      guard let score = Int(key), (1...10).contains(score) else { continue }
      result[score] = Int(value.rounded())
    }
    return result
  }

  /// Trakt's comments, most liked first, as reviews. Spoilers are left out — the whole
  /// comment flagged, or one with a `[spoiler]` tag inside — and so are one-liners
  /// that are not reviews of anything. The app's language comes first.
  static func reviews(from comments: [TraktCommentDTO], preferredLanguage: String) -> [Review] {
    let kept = comments.filter(isReview)
    let preferred = preferredLanguage.lowercased()
    let ordered = kept.enumerated().sorted { lhs, rhs in
      let l = lhs.element.language?.lowercased() == preferred ? 0 : 1
      let r = rhs.element.language?.lowercased() == preferred ? 0 : 1
      return l != r ? l < r : lhs.offset < rhs.offset
    }.map(\.element)
    return ordered.prefix(reviewLimit).map(review(from:))
  }

  static func isReview(_ comment: TraktCommentDTO) -> Bool {
    let text = comment.comment.trimmingCharacters(in: .whitespacesAndNewlines)
    return !(comment.spoiler ?? false)
      && !text.localizedCaseInsensitiveContains("[spoiler]")
      && text.count >= 40
  }

  /// Page `page` (from 1) of a title's comments, most liked first, kept as the title page
  /// keeps them: the reviews list pages on with it (Sasha, 2026-11-30).
  public func commentsPage(imdb: String, isSeries: Bool, page: Int) async throws -> ReviewPage {
    guard let clientID = access.traktClientID() else { throw MetadataError.notConfigured }
    let kind = isSeries ? "shows" : "movies"
    var components = URLComponents(url: Self.baseURL.appending(path: "\(kind)/\(imdb)/comments/likes"),
                                   resolvingAgainstBaseURL: false)
    components?.queryItems = [URLQueryItem(name: "page", value: String(max(page, 1))),
                              URLQueryItem(name: "limit", value: String(Self.pageSize))]
    guard let url = components?.url else { throw MetadataError.decodingFailed }
    let data = try await client.getData(url: url, headers: Self.headers(clientID: clientID))
    let comments = try client.decode([TraktCommentDTO].self, from: data)
    return ReviewPage(reviews: comments.filter(Self.isReview).map(Self.review(from:)),
                      next: comments.count < Self.pageSize ? nil : page + 1,
                      total: nil)
  }

  static let pageSize = 50

  static func review(from comment: TraktCommentDTO) -> Review {
    let author = comment.user?.name.flatMap { $0.isEmpty ? nil : $0 } ?? comment.user?.username ?? "Trakt"
    let rating = [comment.userRating, comment.userStats?.rating].compactMap { $0 }
      .first { (1...10).contains($0) }
    return Review(
      author: author,
      title: "",
      body: comment.comment.trimmingCharacters(in: .whitespacesAndNewlines),
      sentiment: sentiment(forUserRating: rating),
      date: comment.createdAt,
      postedAt: comment.createdAt.flatMap(parseDate),
      helpfulVotes: max(0, comment.likes ?? 0),
      sourceId: comment.id,
      source: .trakt,
      language: comment.language,
      replyCount: max(0, comment.replies ?? 0),
      authorRating: rating,
      authorAvatar: avatar(comment.user?.images?.avatar?.full)
    )
  }

  /// A Trakt user's picture: Gravatar with Trakt's cartoon as the default. Asked with
  /// `d=404` instead, so someone without a picture gets initials, not a stock face.
  static func avatar(_ raw: String?) -> URL? {
    guard let raw, var components = URLComponents(string: raw) else { return nil }
    if components.host?.contains("gravatar.com") == true {
      var items = (components.queryItems ?? []).filter { $0.name != "d" }
      items.append(URLQueryItem(name: "d", value: "404"))
      components.queryItems = items
    }
    return components.url
  }

  /// The author's own score of the title (1…10) is the review's tone, in Kinopoisk's
  /// words so the cards colour it the same way. No score, no tone.
  static func sentiment(forUserRating rating: Int?) -> String? {
    guard let rating, rating > 0 else { return nil }
    switch rating {
    case 7...: return "POSITIVE"
    case ...4: return "NEGATIVE"
    default: return "NEUTRAL"
    }
  }

  static func parseDate(_ raw: String) -> Date? {
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = fractional.date(from: raw) { return date }
    return ISO8601DateFormatter().date(from: raw)
  }

  // MARK: - HTTP

  static func headers(clientID: String) -> [String: String] {
    ["trakt-api-version": "2", "trakt-api-key": clientID, "Content-Type": "application/json"]
  }

  private struct Fetched {
    let data: Data?
    let debug: SourceDebugEntry
  }

  /// One cached GET. A 404 is cached as a miss (Trakt does not know the title); a
  /// network error or a 5xx is not cached.
  private func fetch(path: String, query: [URLQueryItem], key: String, ttl: TimeInterval,
                     headers: [String: String], endpoint: String) async -> Fetched {
    var components = URLComponents(url: Self.baseURL.appending(path: path), resolvingAgainstBaseURL: false)
    components?.queryItems = query.isEmpty ? nil : query
    guard let url = components?.url else {
      return Fetched(data: nil, debug: SourceDebugEntry(source: .trakt, endpoint: endpoint, url: path,
                                                        proxied: false, succeeded: false, responseBody: "Bad URL."))
    }
    let start = ContinuousClock().now
    let entry = await cache.deduped(key: key, ttl: ttl, serveStale: true) { [client] in
      do {
        let data = try await client.getData(url: url, headers: headers)
        return MetadataCache.Entry(payload: data)
      } catch MetadataError.httpStatus(404) {
        return MetadataCache.Entry(payload: Data(), isNegative: true)
      } catch {
        return nil
      }
    }
    let elapsed = MetadataTiming.milliseconds(since: start)
    guard let entry else {
      return Fetched(data: nil, debug: SourceDebugEntry(
        source: .trakt, endpoint: endpoint, url: url.absoluteString, proxied: false, succeeded: false,
        responseBody: "No response — network error or Trakt refused the request.", elapsedMilliseconds: elapsed))
    }
    guard !entry.isNegative else {
      return Fetched(data: nil, debug: SourceDebugEntry(
        source: .trakt, endpoint: endpoint, url: url.absoluteString, proxied: false, succeeded: false,
        responseBody: "Trakt does not know this title (404).", elapsedMilliseconds: elapsed))
    }
    let body = String(data: entry.payload.prefix(64 * 1024), encoding: .utf8) ?? "(\(entry.payload.count) bytes)"
    return Fetched(data: entry.payload, debug: SourceDebugEntry(
      source: .trakt, endpoint: endpoint, url: url.absoluteString, proxied: false, succeeded: true,
      responseBody: body, elapsedMilliseconds: elapsed))
  }
}

// MARK: - DTOs (trakt/trakt-api contracts: ratingsResponseSchema, commentResponseSchema)

struct TraktSummaryDTO: Decodable {
  struct IDs: Decodable {
    struct Plex: Decodable {
      let guid: String?
      let slug: String?
    }
    let trakt: Int?
    let slug: String?
    let plex: Plex?
  }
  let ids: IDs?
  let afterCredits: Bool?
  let duringCredits: Bool?

  enum CodingKeys: String, CodingKey {
    case ids
    case afterCredits = "after_credits"
    case duringCredits = "during_credits"
  }
}

struct TraktStatsDTO: Decodable {
  let watchers: Int?
  let plays: Int?
  let collectors: Int?
  let comments: Int?
  let lists: Int?
  let votes: Int?
  let favorited: Int?
  let recommended: Int?
}

struct TraktSentimentsDTO: Decodable {
  struct Point: Decodable {
    let sentiment: String
  }
  let good: [Point]?
  let bad: [Point]?
  let analyzedAt: String?
  let commentCount: Int?

  enum CodingKeys: String, CodingKey {
    case good, bad
    case analyzedAt = "analyzed_at"
    case commentCount = "comment_count"
  }
}

struct TraktRatingsDTO: Decodable {
  struct Own: Decodable {
    let rating: Double?
    let votes: Int?
    var distribution: [String: Double]? = nil
  }
  struct External: Decodable {
    let rating: Double?
    let votes: Int?
    let link: String?
  }
  struct RottenTomatoes: Decodable {
    let rating: Double?
    let state: String?
    let userRating: Double?
    let userState: String?
    let link: String?

    enum CodingKeys: String, CodingKey {
      case rating, state, link
      case userRating = "user_rating"
      case userState = "user_state"
    }
  }

  /// `extended=all` nests Trakt's own score under `trakt`; the plain response has it at
  /// the top level.
  let rating: Double?
  let votes: Int?
  let distribution: [String: Double]?
  let trakt: Own?
  let imdb: External?
  let metascore: External?
  let rottenTomatoes: RottenTomatoes?
  let letterboxd: External?
  let mal: External?

  var ownFallback: Own? { rating == nil && votes == nil ? nil : Own(rating: rating, votes: votes) }

  enum CodingKeys: String, CodingKey {
    case rating, votes, distribution, trakt, imdb, metascore, letterboxd, mal
    case rottenTomatoes = "rotten_tomatoes"
  }
}

struct TraktCommentDTO: Decodable {
  struct UserStats: Decodable {
    let rating: Int?
  }

  struct User: Decodable {
    struct Images: Decodable {
      struct Avatar: Decodable { let full: String? }
      let avatar: Avatar?
    }
    let username: String?
    let name: String?
    let images: Images?
  }
  let id: Int?
  let comment: String
  let spoiler: Bool?
  let review: Bool?
  let likes: Int?
  let replies: Int?
  let language: String?
  let userRating: Int?
  let userStats: UserStats?
  let createdAt: String?
  let user: User?

  enum CodingKeys: String, CodingKey {
    case id, comment, spoiler, review, likes, replies, language, user
    case userRating = "user_rating"
    case userStats = "user_stats"
    case createdAt = "created_at"
  }
}
