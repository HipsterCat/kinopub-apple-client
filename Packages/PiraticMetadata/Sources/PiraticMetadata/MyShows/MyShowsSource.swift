import Foundation

/// Whether the viewer has MyShows switched on in Settings › Integrations.
public protocol MyShowsAccessProviding: Sendable {
  var isMyShowsEnabled: Bool { get }
}

/// MyShows.me, the Russian series and film tracker, through its public JSON-RPC API: its
/// own score (0…5) with votes, how many people are watching the show, fresher IMDb
/// numbers, and per episode its own score and comments. No account needed.
///
/// Series: `shows.GetByExternalId` (v2) matches by Kinopoisk id, or by the IMDb id as a
/// bare number (`903747`, not `tt0903747`). The full card comes back in one call and is
/// kept for a day (Sasha, 2026-11-09).
///
/// Films live only in the v3 API the site itself uses (`movies.GetById`,
/// `movies.Comments`), and it cannot look a film up by an outside id. So the film is
/// searched by title (`movies.GetCatalog`), and a hit counts only when its own card
/// names the same Kinopoisk or IMDb id (Sasha, 2026-11-29).
public final class MyShowsSource: MetadataSource, Sendable {
  public let id: MetadataSourceID = .myShows

  public var isConfigured: Bool { access.isMyShowsEnabled }

  public static let rpcURL = URL(string: "https://api.myshows.me/v2/rpc/")!
  /// The site's own API: films, and fuller episode cards.
  public static let rpcV3URL = URL(string: "https://api.myshows.me/v3/rpc/")!

  private let access: MyShowsAccessProviding
  private let session: URLSession
  private let cache: MetadataCache

  private static let ttl: TimeInterval = 60 * 60 * 24
  /// Episode scores and comments move faster than a show's card.
  private static let episodeTTL: TimeInterval = 60 * 60 * 6
  /// Which MyShows film a Kinopoisk / IMDb id is, or that none is: a week (a new film can
  /// appear there later).
  private static let matchTTL: TimeInterval = 60 * 60 * 24 * 7
  /// Comments shown with an episode or a film: the most liked first.
  static let commentLimit = 10

  public init(access: MyShowsAccessProviding,
              session: URLSession = .shared,
              cache: MetadataCache = MetadataCache()) {
    self.access = access
    self.session = session
    self.cache = cache
  }

  public func titleMetadata(for identity: MediaIdentity) async throws -> TitleMetadata? {
    guard isConfigured else { throw MetadataError.notConfigured }
    var meta = TitleMetadata()
    meta.attribution.insert(.myShows)
    guard identity.isSeries else { return await movieMetadata(for: identity, into: meta) }

    var lookups: [(source: String, id: Int)] = []
    if let kinopoisk = identity.kinopoisk, kinopoisk > 0 { lookups.append(("kinopoisk", kinopoisk)) }
    if let imdb = identity.imdb.flatMap(Self.imdbNumber) { lookups.append(("imdb", imdb)) }

    for lookup in lookups {
      let key = "myshows/\(lookup.source)/\(lookup.id)"
      let entry = await cache.deduped(key: key, ttl: Self.ttl, serveStale: true) { [session] in
        await Self.call(session: session, method: "shows.GetByExternalId",
                        params: ["id": lookup.id, "source": lookup.source])
      }
      guard let entry else {
        meta.debugLog.append(Self.debug(lookup, false, "No response."))
        continue
      }
      guard !entry.isNegative, let show = try? JSONDecoder().decode(MyShowsShowDTO.self, from: entry.payload) else {
        meta.debugLog.append(Self.debug(lookup, false, "MyShows does not know this show."))
        continue
      }
      meta.debugLog.append(Self.debug(lookup, true, String(data: entry.payload.prefix(16 * 1024), encoding: .utf8) ?? ""))
      Self.apply(show, to: &meta)
      await addSeasonRatings(showID: show.id, into: &meta)
      return meta
    }
    return meta
  }

  /// The show by MyShows' own id, for a title it cannot find by a Kinopoisk or IMDb id
  /// when the worker knows the id. The same call the episodes use, so they come cached.
  public func showMetadata(showID: Int) async -> TitleMetadata? {
    guard isConfigured else { return nil }
    let entry = await cache.deduped(key: "myshows/show/\(showID)/episodes", ttl: Self.ttl, serveStale: true) { [session] in
      await Self.call(session: session, method: "shows.GetById", params: ["showId": showID, "withEpisodes": true])
    }
    guard let entry, !entry.isNegative,
          let show = try? JSONDecoder().decode(MyShowsShowDTO.self, from: entry.payload) else { return nil }
    var meta = TitleMetadata()
    meta.attribution.insert(.myShows)
    Self.apply(show, to: &meta)
    await addSeasonRatings(showID: showID, into: &meta)
    return meta
  }

  /// Each season's own rating, 0…5 with its votes, as the site's season page shows it
  /// («Рейтинг сезона 4.203 (29 025)»): v3 `shows.SeasonRatings {showId}`, no sign-in
  /// (Sasha, 2026-12-01). Not the episodes' average: MyShows asks for a season's rating apart.
  private func addSeasonRatings(showID: Int, into meta: inout TitleMetadata) async {
    let entry = await cache.deduped(key: "myshows/show/\(showID)/season-ratings", ttl: Self.ttl, serveStale: true) { [session] in
      await Self.call(session: session, url: Self.rpcV3URL, method: "shows.SeasonRatings", params: ["showId": showID])
    }
    guard let entry, !entry.isNegative,
          let ratings = try? JSONDecoder().decode(MyShowsSeasonRatingsDTO.self, from: entry.payload) else { return }
    Self.apply(ratings, showID: showID, to: &meta)
  }

  static func apply(_ ratings: MyShowsSeasonRatingsDTO, showID: Int, to meta: inout TitleMetadata) {
    for season in ratings.seasons ?? [] {
      guard season.seasonNumber > 0, let rating = season.rating, rating > 0,
            let votes = season.votes, votes > 0 else { continue }
      let page = URL(string: "https://myshows.me/view/\(showID)/")
      meta.seasonRatings[season.seasonNumber, default: []]
        .append(ExternalRating(kind: .myShows, value: rating, votes: votes, url: page))
    }
  }

  // MARK: - Mapping

  static func apply(_ show: MyShowsShowDTO, to meta: inout TitleMetadata) {
    let page = URL(string: "https://myshows.me/view/\(show.id)/")
    if let rating = show.rating, rating > 0, let votes = show.voted, votes > 0 {
      meta.externalRatings = [ExternalRating(kind: .myShows, value: rating, votes: votes, url: page)]
    }
    if let rating = show.imdbRating, rating > 0, let votes = show.imdbVoted, votes > 0 {
      meta.relayedIMDbRating = rating
      meta.relayedIMDbVotes = votes
    }
    if (show.watching ?? 0) > 0 || (show.watchingTotal ?? 0) > 0 {
      meta.myShowsStats = MyShowsStats(watching: show.watching ?? 0, watchingTotal: show.watchingTotal ?? 0)
    }
    if let page { meta.externalLinks = [ExternalLink(site: .myShows, url: page)] }
    if meta.kinopoiskID == nil, let id = show.kinopoiskId, id > 0 { meta.kinopoiskID = id }
    meta.myShowsID = show.id
    meta.myShowsIsMovie = false
  }

  // MARK: - Films

  private func movieMetadata(for identity: MediaIdentity, into base: TitleMetadata) async -> TitleMetadata {
    var meta = base
    let kinopoisk = identity.kinopoisk.flatMap { $0 > 0 ? $0 : nil }
    let imdb = identity.imdb?.lowercased()
    guard kinopoisk != nil || imdb != nil else {
      meta.debugLog.append(Self.movieDebug("(no ids)", false, "Skipped — the film has no Kinopoisk or IMDb id."))
      return meta
    }
    // The film this Kinopoisk / IMDb id matched before, or that none did: the search
    // below opens up to three films per name, and a miss used to repeat it on every open
    // (Sasha 2026-12-05: myShows 4.6 s on «Одиссея» with everything else cached).
    let matchKey = "myshows/movie/match/\(kinopoisk.map(String.init) ?? "")/\(imdb ?? "")"
    if let known = await cache.entry(for: matchKey, ttl: Self.matchTTL) {
      guard !known.isNegative, let id = Int(String(decoding: known.payload, as: UTF8.self)),
            let movie = await movie(id: id) else {
        meta.debugLog.append(Self.movieDebug("movies.GetCatalog", false, "No MyShows film names this Kinopoisk / IMDb id (remembered)."))
        return meta
      }
      meta.debugLog.append(Self.movieDebug("movies.GetById \(movie.id)", true, "Matched before."))
      Self.apply(movie, to: &meta)
      return meta
    }
    var queries: [String] = []
    for raw in [identity.originalTitle, identity.title] {
      let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      if !query.isEmpty, !queries.contains(query) { queries.append(query) }
    }
    var tried = Set<Int>()
    var searchedAll = true
    for query in queries {
      let key = "myshows/movies/search/\(query.lowercased())"
      let entry = await cache.deduped(key: key, ttl: Self.ttl, serveStale: true) { [session] in
        await Self.call(session: session, url: Self.rpcV3URL, method: "movies.GetCatalog",
                        params: ["search": ["query": query], "page": 0, "pageSize": 10])
      }
      if entry == nil { searchedAll = false }
      guard let entry, !entry.isNegative,
            let hits = try? JSONDecoder().decode([MyShowsCatalogHitDTO].self, from: entry.payload) else { continue }
      // Only films of about the same year are opened: each one is a call.
      let candidates = hits.map(\.movie)
        .filter { identity.year <= 0 || abs(($0.year ?? 0) - identity.year) <= 1 }
        .prefix(3)
      for candidate in candidates where tried.insert(candidate.id).inserted {
        guard let movie = await movie(id: candidate.id) else { searchedAll = false; continue }
        let sameKinopoisk = kinopoisk != nil && movie.kinopoiskId == kinopoisk
        let sameIMDb = imdb != nil && movie.imdbId?.lowercased() == imdb
        guard sameKinopoisk || sameIMDb else { continue }
        await cache.store(MetadataCache.Entry(payload: Data(String(movie.id).utf8)), for: matchKey)
        meta.debugLog.append(Self.movieDebug("movies.GetById \(movie.id)", true, "Matched «\(query)»."))
        Self.apply(movie, to: &meta)
        // No comments: the page never shows MyShows' film thread, and `movies.Comments`
        // cannot page (Одиссея: 316 comments, 336 KB on every first open). The count comes
        // from the card (`commentsTotal`) (Sasha, 2026-12-05: «нам не нужны комментарии»).
        return meta
      }
    }
    // Remembered only when every search answered: a network failure is no verdict.
    if searchedAll {
      await cache.store(MetadataCache.Entry(payload: Data(), isNegative: true), for: matchKey)
    }
    meta.debugLog.append(Self.movieDebug("movies.GetCatalog", false, "No MyShows film names this Kinopoisk / IMDb id."))
    return meta
  }

  /// One page of a film's comments for its reviews page, the most liked first. MyShows
  /// sends the whole thread in one answer (`movies.Comments` ignores page / limit), so it
  /// is asked only when that page opens, kept in memory while it pages, never on disk
  /// (Sasha, 2026-12-05: «внутри только, и то постранично»).
  public func movieCommentsPage(id: Int, offset: Int, pageSize: Int = 20) async throws -> ReviewPage {
    let all: [Review]
    if let kept = await threads.value(id) {
      all = kept
    } else {
      guard let entry = await Self.call(session: session, url: Self.rpcV3URL, method: "movies.Comments",
                                        params: ["movieId": id]) else { throw MetadataError.httpStatus(-1) }
      let list = entry.isNegative ? nil : try? JSONDecoder().decode(MyShowsCommentsDTO.self, from: entry.payload)
      all = list.map { Self.reviews($0.comments, limit: nil) } ?? []
      await threads.set(id, all)
    }
    let start = min(max(offset, 0), all.count)
    let end = min(start + pageSize, all.count)
    return ReviewPage(reviews: Array(all[start..<end]), next: end < all.count ? end : nil, total: all.count)
  }

  /// Film threads read for the reviews page, while the app runs: the last few only.
  private actor Threads {
    private var kept: [(id: Int, reviews: [Review])] = []
    func value(_ id: Int) -> [Review]? { kept.first { $0.id == id }?.reviews }
    func set(_ id: Int, _ reviews: [Review]) {
      kept.removeAll { $0.id == id }
      kept.append((id, reviews))
      if kept.count > 3 { kept.removeFirst() }
    }
  }

  private let threads = Threads()

  private func movie(id: Int) async -> MyShowsMovieDTO? {
    let entry = await cache.deduped(key: "myshows/movie/\(id)", ttl: Self.ttl, serveStale: true) { [session] in
      await Self.call(session: session, url: Self.rpcV3URL, method: "movies.GetById", params: ["movieId": id])
    }
    guard let entry, !entry.isNegative else { return nil }
    return try? JSONDecoder().decode(MyShowsMovieDTO.self, from: entry.payload)
  }

  static func apply(_ movie: MyShowsMovieDTO, to meta: inout TitleMetadata) {
    let page = URL(string: "https://myshows.me/movie/\(movie.id)/")
    if let rating = movie.rating, rating > 0, let votes = movie.voted, votes > 0 {
      meta.externalRatings = [ExternalRating(kind: .myShows, value: rating, votes: votes, url: page)]
    }
    if let rating = movie.imdbRating, rating > 0, let votes = movie.imdbVoted, votes > 0 {
      meta.relayedIMDbRating = rating
      meta.relayedIMDbVotes = votes
    }
    if let watched = movie.watched, watched > 0 {
      meta.myShowsStats = MyShowsStats(watching: 0, watchingTotal: 0, watched: watched)
    }
    if let total = movie.commentsTotal, total > 0 { meta.reviewTotals[.myShows] = total }
    if let page { meta.externalLinks = [ExternalLink(site: .myShows, url: page)] }
    if meta.kinopoiskID == nil, let id = movie.kinopoiskId, id > 0 { meta.kinopoiskID = id }
    meta.myShowsID = movie.id
    meta.myShowsIsMovie = true
  }

  // MARK: - Episodes

  /// MyShows' own score, its spread over 1…5, and the most liked comments for one
  /// episode of the show `showID` (`TitleMetadata.myShowsID`). Season and episode are
  /// numbered as on TVmaze, which MyShows follows (its episodes link there).
  public func episodeInfo(showID: Int, season: Int, episode: Int) async -> MyShowsEpisodeInfo? {
    guard isConfigured else { return nil }
    let list = await cache.deduped(key: "myshows/show/\(showID)/episodes", ttl: Self.ttl, serveStale: true) { [session] in
      await Self.call(session: session, method: "shows.GetById", params: ["showId": showID, "withEpisodes": true])
    }
    guard let list, !list.isNegative,
          let show = try? JSONDecoder().decode(MyShowsEpisodeListDTO.self, from: list.payload),
          let listed = show.episodes?.first(where: {
            $0.seasonNumber == season && $0.episodeNumber == episode && $0.isSpecial != true
          }) else { return nil }
    let id = listed.id
    async let cardEntry = cache.deduped(key: "myshows/episode/\(id)", ttl: Self.episodeTTL, serveStale: true) { [session] in
      await Self.call(session: session, method: "shows.Episode", params: ["id": id])
    }
    async let commentsEntry = cache.deduped(key: "myshows/episode/\(id)/comments", ttl: Self.episodeTTL, serveStale: true) { [session] in
      await Self.call(session: session, method: "shows.EpisodeComments", params: ["episodeId": id])
    }
    let (card, comments) = await (cardEntry, commentsEntry)
    let dto = card.flatMap { $0.isNegative ? nil : try? JSONDecoder().decode(MyShowsEpisodeDTO.self, from: $0.payload) }
    let thread = comments.flatMap {
      $0.isNegative ? nil : try? JSONDecoder().decode(MyShowsCommentsDTO.self, from: $0.payload)
    }
    var info = MyShowsEpisodeInfo(
      id: id,
      rating: dto?.rating?.rating.flatMap { $0 > 0 ? $0 : nil },
      votes: dto?.rating?.votes.flatMap { $0 > 0 ? $0 : nil },
      distribution: dto?.rating.map { [$0.r1, $0.r2, $0.r3, $0.r4, $0.r5].map { $0 ?? 0 } } ?? [],
      commentsCount: thread?.count ?? dto?.commentsCount ?? 0,
      // The whole thread: the sheet shows the first few, its comments page all of them.
      comments: Self.reviews(thread?.comments ?? [], limit: nil),
      replies: Self.replies(thread?.comments ?? [])
    )
    info.airDate = Self.airDay(listed.airDate)
    return info.isEmpty && info.airDate == nil ? nil : info
  }

  /// «2026-12-04T00:00:00+0300» → 4 December at the viewer's midnight: the calendar day
  /// as MyShows writes it, not the instant (a Moscow midnight is the evening before in
  /// New York).
  static func airDay(_ raw: String?) -> Date? {
    guard let raw, raw.count >= 10 else { return nil }
    let parts = raw.prefix(10).split(separator: "-").compactMap { Int($0) }
    guard parts.count == 3 else { return nil }
    // Gregorian components (a Buddhist-calendar device would read 2026 as its own year),
    // at the viewer's midnight.
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
  }

  /// Top-level comments, the most liked first, as reviews from MyShows.
  static func reviews(_ comments: [MyShowsCommentDTO], limit: Int? = commentLimit) -> [Review] {
    let threads = replies(comments)
    return comments
      .filter { $0.parentId == nil && $0.isDeleted != true && $0.isBad != true && !($0.comment ?? "").isEmpty }
      .sorted { ($0.rating ?? 0) > ($1.rating ?? 0) }
      .prefix(limit ?? .max)
      .map { comment in
        review(comment, replyCount: threads[comment.id]?.count ?? 0)
      }
  }

  /// Each top-level comment's replies, answers to answers included, oldest first, by the
  /// top-level comment's id (`Review.sourceId`).
  static func replies(_ comments: [MyShowsCommentDTO]) -> [Int: [Review]] {
    let live = comments.filter { $0.isDeleted != true && $0.isBad != true && !($0.comment ?? "").isEmpty }
    let parents = Dictionary(comments.compactMap { c in c.parentId.map { (c.id, $0) } },
                             uniquingKeysWith: { first, _ in first })
    func root(of id: Int) -> Int {
      var current = id
      var hops = 0
      while let parent = parents[current], hops < 64 { current = parent; hops += 1 }
      return current
    }
    var result: [Int: [MyShowsCommentDTO]] = [:]
    for comment in live where comment.parentId != nil {
      result[root(of: comment.id), default: []].append(comment)
    }
    return result.mapValues { replies in
      replies
        .sorted { ($0.createdAt ?? "") < ($1.createdAt ?? "") }
        .map { review($0, replyCount: 0) }
    }
  }

  static func review(_ comment: MyShowsCommentDTO, replyCount: Int) -> Review {
    Review(
      author: comment.user?.login ?? "",
      title: "",
      body: decodeEntities(comment.comment ?? ""),
      date: comment.createdAt,
      postedAt: comment.createdAt.flatMap(commentDate),
      // MyShows publishes the sum of pluses and minuses only («+16», «−12»): kept
      // signed across the two counts, so a disliked comment shows its minus (Sasha,
      // 2026-11-30).
      helpfulVotes: max(comment.rating ?? 0, 0),
      unhelpfulVotes: max(-(comment.rating ?? 0), 0),
      sourceId: comment.id,
      source: .myShows,
      language: comment.language,
      replyCount: replyCount,
      authorAvatar: comment.user?.avatar.flatMap { $0.isEmpty ? nil : URL(string: $0) }
    )
  }

  /// `2014-11-04T16:15:48+0300`.
  static func commentDate(_ raw: String) -> Date? {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZ"
    return formatter.date(from: raw)
  }

  /// MyShows sends comments with HTML entities (`&quot;`) and `<br>`.
  static func decodeEntities(_ raw: String) -> String {
    var text = raw.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
    text = text.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
    // MyShows escapes some comments twice («&amp;#34;»): a second pass reads what the
    // first one uncovered (Sasha, 2026-11-29: «&#34;Члены школьного совета&#34;»).
    for _ in 0..<2 {
      let decoded = decodeEntityPass(text)
      if decoded == text { break }
      text = decoded
    }
    return text.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static let namedEntities: [String: String] = [
    "quot": "\"", "apos": "'", "lt": "<", "gt": ">", "nbsp": " ", "amp": "&",
    "laquo": "«", "raquo": "»", "mdash": "—", "ndash": "–", "hellip": "…",
    "ldquo": "“", "rdquo": "”", "lsquo": "‘", "rsquo": "’", "bdquo": "„",
  ]

  /// One pass over `&name;`, `&#34;` and `&#x22;`; anything else stays as written.
  private static func decodeEntityPass(_ text: String) -> String {
    guard text.contains("&") else { return text }
    let pattern = #"&(#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[a-zA-Z]{2,8});"#
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
    let source = text as NSString
    var result = ""
    var cursor = 0
    for match in regex.matches(in: text, range: NSRange(location: 0, length: source.length)) {
      result += source.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
      let name = source.substring(with: match.range(at: 1))
      var replacement: String?
      if name.hasPrefix("#x") || name.hasPrefix("#X") {
        replacement = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
      } else if name.hasPrefix("#") {
        replacement = UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
      } else {
        replacement = namedEntities[name.lowercased()]
      }
      result += replacement ?? source.substring(with: match.range)
      cursor = match.range.location + match.range.length
    }
    result += source.substring(from: cursor)
    return result
  }

  /// `tt0903747` → 903747.
  static func imdbNumber(_ raw: String) -> Int? {
    guard raw.hasPrefix("tt"), let number = Int(raw.dropFirst(2)), number > 0 else { return nil }
    return number
  }

  // MARK: - JSON-RPC

  /// The call's `result`, or a negative entry when MyShows answers "not found".
  static func call(session: URLSession, url: URL = rpcURL, method: String,
                   params: [String: Any]) async -> MetadataCache.Entry? {
    var request = URLRequest(url: url, timeoutInterval: 12)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    // Russian titles and descriptions where MyShows has them.
    request.setValue("ru", forHTTPHeaderField: "Accept-Language")
    request.setValue("Piratic/1.0 (https://github.com/HipsterCat/kinopub-apple-client)",
                     forHTTPHeaderField: "User-Agent")
    let body: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params, "id": 1]
    request.httpBody = try? JSONSerialization.data(withJSONObject: body)
    guard let (data, response) = try? await session.data(for: request),
          (response as? HTTPURLResponse)?.statusCode == 200,
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    if object["error"] != nil { return MetadataCache.Entry(payload: Data(), isNegative: true) }
    guard let result = object["result"], !(result is NSNull),
          let payload = try? JSONSerialization.data(withJSONObject: result) else {
      return MetadataCache.Entry(payload: Data(), isNegative: true)
    }
    return MetadataCache.Entry(payload: payload)
  }

  private static func movieDebug(_ what: String, _ ok: Bool, _ body: String) -> SourceDebugEntry {
    SourceDebugEntry(source: .myShows, endpoint: "movies", url: "\(rpcV3URL.absoluteString) \(what)",
                     proxied: false, succeeded: ok, responseBody: body)
  }

  private static func debug(_ lookup: (source: String, id: Int), _ ok: Bool, _ body: String) -> SourceDebugEntry {
    SourceDebugEntry(source: .myShows, endpoint: "shows.GetByExternalId",
                     url: "\(rpcURL.absoluteString) \(lookup.source)=\(lookup.id)",
                     proxied: false, succeeded: ok, responseBody: body)
  }
}

/// `shows.GetById` / `shows.GetByExternalId` result: the fields the app reads.
struct MyShowsShowDTO: Decodable {
  let id: Int
  let rating: Double?
  let voted: Int?
  let imdbRating: Double?
  let imdbVoted: Int?
  let kinopoiskId: Int?
  let watching: Int?
  let watchingTotal: Int?
}

/// One film in `movies.GetCatalog`'s answer.
struct MyShowsCatalogHitDTO: Decodable {
  struct Movie: Decodable {
    let id: Int
    let year: Int?
  }
  let movie: Movie
}

/// `movies.GetById` (v3): the fields the app reads.
struct MyShowsMovieDTO: Decodable {
  let id: Int
  let rating: Double?
  let voted: Int?
  let imdbId: String?
  let imdbRating: Double?
  let imdbVoted: Int?
  let kinopoiskId: Int?
  /// How many MyShows users have watched it — the film page's «Смотрящих».
  let watched: Int?
  let commentsTotal: Int?
}

/// `shows.GetById` with `withEpisodes`: which episode id is which number.
struct MyShowsEpisodeListDTO: Decodable {
  struct Episode: Decodable {
    let id: Int
    let seasonNumber: Int
    let episodeNumber: Int
    let isSpecial: Bool?
    /// «2026-12-04T00:00:00+0300»: the day, at a Moscow midnight.
    let airDate: String?
  }
  let episodes: [Episode]?
}

/// `shows.Episode`: the episode's own score.
struct MyShowsEpisodeDTO: Decodable {
  struct Rating: Decodable {
    let r1: Int?
    let r2: Int?
    let r3: Int?
    let r4: Int?
    let r5: Int?
    let votes: Int?
    let rating: Double?
  }
  let id: Int
  let rating: Rating?
  let commentsCount: Int?
}

/// `shows.EpisodeComments` / `movies.Comments`.
struct MyShowsCommentsDTO: Decodable {
  let count: Int?
  let comments: [MyShowsCommentDTO]
}

struct MyShowsCommentDTO: Decodable {
  struct User: Decodable {
    let login: String?
    let avatar: String?
  }
  let id: Int
  let user: User?
  let comment: String?
  let parentId: Int?
  let createdAt: String?
  let rating: Int?
  let isBad: Bool?
  let isDeleted: Bool?
  let language: String?
}

/// What MyShows says about one episode: its score over 1…5 and the most liked comments.
public struct MyShowsEpisodeInfo: Sendable, Equatable {
  public let id: Int
  public let rating: Double?
  public let votes: Int?
  /// Votes for 1★…5★.
  public let distribution: [Int]
  public let commentsCount: Int
  public let comments: [Review]
  /// Replies under each comment, by its `sourceId`.
  public let replies: [Int: [Review]]
  /// The day MyShows gives the episode — the viewer's midnight of it, as TVmaze's bare
  /// days are read. One more voice when TMDB and TVmaze disagree (Sasha 2026-12-02).
  public var airDate: Date? = nil

  public init(id: Int, rating: Double?, votes: Int?, distribution: [Int], commentsCount: Int, comments: [Review],
              replies: [Int: [Review]] = [:]) {
    self.replies = replies
    self.id = id
    self.rating = rating
    self.votes = votes
    self.distribution = distribution
    self.commentsCount = commentsCount
    self.comments = comments
  }

  public var isEmpty: Bool { rating == nil && comments.isEmpty }
  public var page: URL? { URL(string: "https://myshows.me/view/episode/\(id)/") }
}

/// v3 `shows.SeasonRatings` (`result`; `call` unwraps it): the show's and each season's rating,
/// 0…5, with votes. Episodes are there too, not read.
struct MyShowsSeasonRatingsDTO: Decodable {
  struct Season: Decodable {
    let seasonNumber: Int
    let rating: Double?
    let votes: Int?
  }
  let totalRating: Double?
  let totalVotes: Int?
  let seasons: [Season]?
}
