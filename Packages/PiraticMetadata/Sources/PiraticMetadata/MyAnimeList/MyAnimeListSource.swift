import Foundation

/// The app's MyAnimeList Client ID for public anime reads (`X-MAL-CLIENT-ID`).
/// Nil while the viewer has MAL ratings switched off, or no Client ID is configured.
public protocol MyAnimeListAccessProviding: Sendable {
  func malClientID() -> String?
  /// The viewer's «Оценки» switch. Without a Client ID the worker still answers.
  var isMyAnimeListEnabled: Bool { get }
}

public extension MyAnimeListAccessProviding {
  var isMyAnimeListEnabled: Bool { malClientID() != nil }
}

/// Official MyAnimeList API v2 as a metadata source: mean score, rank, popularity,
/// `num_scoring_users`, and list `statistics`. Public anime details need only the
/// Client ID header — no user OAuth.
///
/// Replaces Trakt-relayed MAL votes when both answer: `TitleMetadata.merge` keeps the
/// MyAnimeList score with more votes. Answers are cached 12–24h (18h here).
///
/// Credential **name** only in source (`MALClientID` / `MAL_CLIENT_ID`); the value
/// comes from Info.plist substitution, process env, or CI secrets — never committed.
public final class MyAnimeListSource: MetadataSource, Sendable {
  public let id: MetadataSourceID = .myAnimeList

  /// Through our worker (`/v1/ratings/anime`) whenever it is configured: it resolves the
  /// id (AniList, Shikimori), reads MAL (its own Client ID secret, else Jikan, else
  /// Shikimori) and keeps the answer 12 h for everyone. The app never shipped a Client ID,
  /// so the direct path below was silent and only Trakt's stale relay showed
  /// (Sasha, 2026-11-29). The direct path stays for a build with `MAL_CLIENT_ID` and no worker.
  public var isConfigured: Bool {
    access.isMyAnimeListEnabled && (worker?.isConfigured == true || access.malClientID() != nil)
  }

  public static let apiBaseURL = URL(string: "https://api.myanimelist.net/v2")!
  public static let webBaseURL = URL(string: "https://myanimelist.net")!
  /// Fields requested on every detail call (Sasha, 2026-11-26).
  public static let detailFields =
    "mean,rank,popularity,num_scoring_users,statistics,alternative_titles,start_date,start_season,media_type"

  private let access: MyAnimeListAccessProviding
  private let worker: MetadataConfiguration?
  private let client: MetadataHTTPClient
  private let cache: MetadataCache

  /// Midpoint of the 12–24h freshness window for rating counts.
  private static let ttl: TimeInterval = 60 * 60 * 18
  private static let searchTTL: TimeInterval = 60 * 60 * 24 * 7

  public init(access: MyAnimeListAccessProviding,
              worker: MetadataConfiguration? = nil,
              client: MetadataHTTPClient = MetadataHTTPClient(),
              cache: MetadataCache = MetadataCache()) {
    self.access = access
    self.worker = worker
    self.client = client
    self.cache = cache
  }

  public func titleMetadata(for identity: MediaIdentity) async throws -> TitleMetadata? {
    guard access.isMyAnimeListEnabled else { throw MetadataError.notConfigured }
    if let worker, worker.isConfigured, let base = worker.proxyBaseURL {
      return await workerMetadata(for: identity, base: base)
    }
    guard let clientID = access.malClientID() else { throw MetadataError.notConfigured }
    var meta = TitleMetadata()
    meta.attribution.insert(.myAnimeList)
    let headers = Self.headers(clientID: clientID)

    let animeID: Int?
    if let known = identity.mal, known > 0 {
      animeID = known
    } else if identity.isAnime || identity.mal != nil {
      animeID = await resolveID(identity: identity, headers: headers, meta: &meta)
    } else {
      meta.debugLog.append(SourceDebugEntry(
        source: .myAnimeList, endpoint: "resolve", url: "(not anime)",
        proxied: false, succeeded: false,
        responseBody: "Skipped — not marked anime and no MAL id on this title."))
      return meta
    }

    guard let animeID else { return meta }
    await fetchDetails(animeID: animeID, headers: headers, into: &meta)
    return meta
  }

  // MARK: - Worker

  private func workerMetadata(for identity: MediaIdentity, base: URL) async -> TitleMetadata {
    var meta = TitleMetadata()
    meta.attribution.insert(.myAnimeList)
    guard let url = Self.workerURL(base: base, identity: identity) else {
      meta.debugLog.append(SourceDebugEntry(
        source: .myAnimeList, endpoint: "worker", url: "(not anime)",
        proxied: true, succeeded: false,
        responseBody: "Skipped — not marked anime and no MAL id on this title."))
      return meta
    }
    let start = ContinuousClock().now
    let entry = await cache.deduped(key: "mal/worker/\(url.query ?? "")", ttl: 60 * 60, serveStale: true) { [client] in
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
          let dto = try? client.decode(MALAnimeDetailsDTO.self, from: entry.payload) else {
      meta.debugLog.append(SourceDebugEntry(
        source: .myAnimeList, endpoint: "worker", url: url.absoluteString,
        proxied: true, succeeded: false,
        responseBody: entry == nil ? "No response — network error or no anime source answered the worker."
          : "No MyAnimeList entry for this title.",
        elapsedMilliseconds: elapsed))
      return meta
    }
    meta.debugLog.append(SourceDebugEntry(
      source: .myAnimeList, endpoint: "worker", url: url.absoluteString,
      proxied: true, succeeded: true,
      responseBody: String(data: entry.payload.prefix(8 * 1024), encoding: .utf8) ?? "",
      elapsedMilliseconds: elapsed))
    Self.apply(dto, to: &meta)
    // AniList refuses our worker (403 «manually blocked», 2026-11-29); it answers the
    // device, no key. Asked here only when the worker came without it.
    if dto.anilist == nil, let mal = dto.id, mal > 0, let aniList = await aniListScore(mal: mal) {
      Self.apply(AniListOnly(anilist: aniList), to: &meta)
    }
    return meta
  }

  static let aniListEndpoint = URL(string: "https://graphql.anilist.co")!

  /// AniList's average score and voters (its score distribution summed) for a MAL id.
  private func aniListScore(mal: Int) async -> AniListScoreDTO? {
    let query = "query($mal:Int){Media(idMal:$mal,type:ANIME){id siteUrl averageScore meanScore popularity favourites stats{scoreDistribution{score amount}}}}"
    guard let body = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": ["mal": mal]])
    else { return nil }
    let entry = await cache.deduped(key: "anilist/score/\(mal)", ttl: Self.ttl, serveStale: true) {
      var request = URLRequest(url: Self.aniListEndpoint, timeoutInterval: 8)
      request.httpMethod = "POST"
      request.httpBody = body
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.setValue("application/json", forHTTPHeaderField: "Accept")
      guard let result = try? await URLSession.shared.data(for: request),
            let http = result.1 as? HTTPURLResponse else { return nil }
      if http.statusCode == 404 { return MetadataCache.Entry(payload: Data(), isNegative: true) }
      guard (200..<300).contains(http.statusCode) else { return nil }
      return MetadataCache.Entry(payload: result.0)
    }
    guard let entry, !entry.isNegative,
          let media = (try? JSONDecoder().decode(AniListScoreResponseDTO.self, from: entry.payload))?.data?.media
    else { return nil }
    return media.score
  }

  /// `/v1/ratings/anime?mal=` when the id is known, else by the original and Russian
  /// titles and the year. Nil for a title that is neither anime nor has a MAL id.
  static func workerURL(base: URL, identity: MediaIdentity) -> URL? {
    var items: [URLQueryItem] = []
    let original = identity.originalTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    let russian = identity.title.trimmingCharacters(in: .whitespacesAndNewlines)
    // The titles go along with a known id too: AniLibria is searched by name and matched
    // on the MAL id.
    func titles() {
      if !original.isEmpty { items.append(URLQueryItem(name: "title", value: original)) }
      if !russian.isEmpty, russian != original { items.append(URLQueryItem(name: "title_ru", value: russian)) }
      if identity.year > 0 { items.append(URLQueryItem(name: "year", value: String(identity.year))) }
    }
    if let mal = identity.mal, mal > 0 {
      items.append(URLQueryItem(name: "mal", value: String(mal)))
      titles()
    } else if identity.isAnime {
      guard original.count >= 2 || russian.count >= 2 else { return nil }
      titles()
    } else {
      return nil
    }
    // The worker files the MAL id and score under our kino.pub title (title_key / title_score).
    if identity.kinopubId > 0 { items.append(URLQueryItem(name: "kinopub", value: String(identity.kinopubId))) }
    var components = URLComponents(url: base.appending(path: "v1/ratings/anime"), resolvingAgainstBaseURL: false)
    components?.queryItems = items
    return components?.url
  }

  // MARK: - Resolve

  /// Prefer an already-known id; otherwise search by original title and match year.
  private func resolveID(identity: MediaIdentity, headers: [String: String],
                         meta: inout TitleMetadata) async -> Int? {
    let query = identity.originalTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    guard query.count >= 3 else {
      meta.debugLog.append(SourceDebugEntry(
        source: .myAnimeList, endpoint: "search", url: "(title too short)",
        proxied: false, succeeded: false,
        responseBody: "Skipped — original title shorter than MAL's three-character minimum."))
      return nil
    }
    var components = URLComponents(url: Self.apiBaseURL.appending(path: "anime"), resolvingAgainstBaseURL: false)
    components?.queryItems = [
      URLQueryItem(name: "q", value: String(query.prefix(64))),
      URLQueryItem(name: "limit", value: "8"),
      URLQueryItem(name: "fields", value: "id,title,alternative_titles,start_date,start_season,media_type"),
    ]
    guard let url = components?.url else { return nil }
    let key = "mal/search/\(query.lowercased())/\(identity.year)"
    let start = ContinuousClock().now
    let entry = await cache.deduped(key: key, ttl: Self.searchTTL, serveStale: true) { [client] in
      do {
        return MetadataCache.Entry(payload: try await client.getData(url: url, headers: headers))
      } catch MetadataError.httpStatus(404) {
        return MetadataCache.Entry(payload: Data(), isNegative: true)
      } catch {
        return nil
      }
    }
    let elapsed = MetadataTiming.milliseconds(since: start)
    guard let entry, !entry.isNegative,
          let dto = try? client.decode(MALAnimeSearchDTO.self, from: entry.payload) else {
      meta.debugLog.append(SourceDebugEntry(
        source: .myAnimeList, endpoint: "search", url: url.absoluteString,
        proxied: false, succeeded: false,
        responseBody: entry == nil ? "No response — network error or MAL refused the request."
          : "MAL search returned nothing useful.",
        elapsedMilliseconds: elapsed))
      return nil
    }
    let picked = Self.pick(from: dto.data ?? [], year: identity.year, title: query)
    meta.debugLog.append(SourceDebugEntry(
      source: .myAnimeList, endpoint: "search", url: url.absoluteString,
      proxied: false, succeeded: picked != nil,
      responseBody: picked.map { "picked id=\($0)" }
        ?? (String(data: entry.payload.prefix(8 * 1024), encoding: .utf8) ?? ""),
      elapsedMilliseconds: elapsed))
    return picked
  }

  /// Prefer a start-year match, then an exact / alternative title match.
  static func pick(from rows: [MALAnimeSearchDTO.Row], year: Int, title: String) -> Int? {
    let needle = normalize(title)
    func yearOf(_ node: MALAnimeNodeDTO) -> Int? {
      if let y = node.startSeason?.year, y > 0 { return y }
      if let raw = node.startDate, raw.count >= 4, let y = Int(raw.prefix(4)), y > 0 { return y }
      return nil
    }
    let scored: [(Int, Int)] = rows.compactMap { row in
      guard let node = row.node, let id = node.id, id > 0 else { return nil }
      var score = 0
      if let y = yearOf(node), y == year { score += 100 }
      let titles = ([node.title] + (node.alternativeTitles?.allTitles ?? [])).compactMap { $0 }
      if titles.contains(where: { normalize($0) == needle }) { score += 50 }
      else if titles.contains(where: { normalize($0).contains(needle) || needle.contains(normalize($0)) }) {
        score += 10
      }
      return score > 0 ? (score, id) : (1, id) // first hit as weak fallback
    }
    return scored.max(by: { $0.0 < $1.0 })?.1
  }

  private static func normalize(_ raw: String) -> String {
    raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  // MARK: - Details

  private func fetchDetails(animeID: Int, headers: [String: String],
                            into meta: inout TitleMetadata) async {
    var components = URLComponents(
      url: Self.apiBaseURL.appending(path: "anime/\(animeID)"),
      resolvingAgainstBaseURL: false)
    components?.queryItems = [URLQueryItem(name: "fields", value: Self.detailFields)]
    guard let url = components?.url else { return }
    let start = ContinuousClock().now
    let entry = await cache.deduped(key: "mal/anime/\(animeID)", ttl: Self.ttl, serveStale: true) { [client] in
      do {
        return MetadataCache.Entry(payload: try await client.getData(url: url, headers: headers))
      } catch MetadataError.httpStatus(404) {
        return MetadataCache.Entry(payload: Data(), isNegative: true)
      } catch {
        return nil
      }
    }
    let elapsed = MetadataTiming.milliseconds(since: start)
    guard let entry, !entry.isNegative,
          let dto = try? client.decode(MALAnimeDetailsDTO.self, from: entry.payload) else {
      meta.debugLog.append(SourceDebugEntry(
        source: .myAnimeList, endpoint: "anime", url: url.absoluteString,
        proxied: false, succeeded: false,
        responseBody: entry == nil ? "No response — network error or MAL refused the request."
          : "MAL does not know this anime id.",
        elapsedMilliseconds: elapsed))
      return
    }
    meta.debugLog.append(SourceDebugEntry(
      source: .myAnimeList, endpoint: "anime", url: url.absoluteString,
      proxied: false, succeeded: true,
      responseBody: String(data: entry.payload.prefix(16 * 1024), encoding: .utf8) ?? "",
      elapsedMilliseconds: elapsed))
    Self.apply(dto, to: &meta)
  }

  /// AniList's part alone, added to what MAL's answer already gave.
  private struct AniListOnly { let anilist: AniListScoreDTO }

  private static func apply(_ part: AniListOnly, to meta: inout TitleMetadata) {
    let aniList = part.anilist
    let page = aniList.url.flatMap(URL.init(string:)) ?? URL(string: "https://anilist.co/anime/\(aniList.id)")
    if let page, !meta.externalLinks.contains(where: { $0.site == .aniList }) {
      meta.externalLinks.append(ExternalLink(site: .aniList, url: page))
    }
    if let score = aniList.score, score > 0, !meta.externalRatings.contains(where: { $0.kind == .aniList }) {
      var rating = ExternalRating(
        kind: .aniList, value: score, votes: aniList.votes.flatMap { $0 > 0 ? $0 : nil }, url: page)
      rating.distribution = aniList.bars
      meta.externalRatings.append(rating)
    }
  }

  static func apply(_ dto: MALAnimeDetailsDTO, to meta: inout TitleMetadata) {
    let id = dto.id
    meta.malID = id
    let page = id.map { webBaseURL.appending(path: "anime/\($0)") }
    if let page {
      meta.externalLinks = [ExternalLink(site: .myAnimeList, url: page)]
    }
    if let mean = dto.mean, mean > 0 {
      let votes = dto.numScoringUsers.flatMap { $0 > 0 ? $0 : nil }
      meta.externalRatings = [
        ExternalRating(kind: .myAnimeList, value: mean, votes: votes, url: page)
      ]
    }
    // Shikimori's own users (the worker reads them off AniLibria's release), and the release.
    if let shikimori = dto.shikimori, shikimori.id > 0 {
      let shikimoriPage = shikimori.url.flatMap(URL.init(string:))
        ?? URL(string: "https://shikimori.io/animes/\(shikimori.id)")
      if let shikimoriPage { meta.externalLinks.append(ExternalLink(site: .shikimori, url: shikimoriPage)) }
      if let score = shikimori.score, score > 0 {
        meta.externalRatings.append(ExternalRating(
          kind: .shikimori, value: score, votes: shikimori.votes.flatMap { $0 > 0 ? $0 : nil }, url: shikimoriPage))
      }
    }
    if let release = dto.anilibria, let page = release.url.flatMap(URL.init(string:)) {
      meta.externalLinks.append(ExternalLink(site: .aniLibria, url: page))
      meta.aniLibriaRelease = AniLibriaRelease(id: release.id, alias: release.alias, url: page,
                                               episodes: release.episodes, isOngoing: release.ongoing ?? false)
      // AniLibria's viewers, out of 10, under «Зрители» (Sasha, 2026-12-06).
      if let score = release.score, score > 0, score <= 10 {
        meta.externalRatings.append(ExternalRating(
          kind: .aniLibria, value: score, votes: release.votes.flatMap { $0 > 0 ? min($0, 1_000_000_000) : nil }, url: page))
      }
    }
    // AniList's own score, which the worker reads by the MAL id (no key).
    if let aniList = dto.anilist, aniList.id > 0 {
      let aniListPage = aniList.url.flatMap(URL.init(string:))
        ?? URL(string: "https://anilist.co/anime/\(aniList.id)")
      if let aniListPage { meta.externalLinks.append(ExternalLink(site: .aniList, url: aniListPage)) }
      if let score = aniList.score, score > 0 {
        var rating = ExternalRating(
          kind: .aniList, value: score, votes: aniList.votes.flatMap { $0 > 0 ? $0 : nil }, url: aniListPage)
        rating.distribution = aniList.bars
        meta.externalRatings.append(rating)
      }
    }
    // AniDB: its page (Wikidata may already link it) and its rating, when the worker read one.
    if let aniDB = dto.anidb, aniDB.id > 0 {
      let aniDBPage = aniDB.url.flatMap(URL.init(string:)) ?? URL(string: "https://anidb.net/anime/\(aniDB.id)")
      if let aniDBPage { meta.externalLinks.append(ExternalLink(site: .aniDB, url: aniDBPage)) }
      if let score = aniDB.score, score > 0 {
        meta.externalRatings.append(ExternalRating(
          kind: .aniDB, value: score, votes: aniDB.votes.flatMap { $0 > 0 ? $0 : nil }, url: aniDBPage))
      }
    }
    let status = dto.statistics?.status
    let stats = MyAnimeListStats(
      rank: dto.rank,
      popularity: dto.popularity,
      watching: status?.watching,
      completed: status?.completed,
      onHold: status?.onHold,
      dropped: status?.dropped,
      planToWatch: status?.planToWatch,
      numListUsers: dto.statistics?.numListUsers
    )
    meta.myAnimeListStats = stats.isEmpty ? nil : stats
  }

  static func headers(clientID: String) -> [String: String] {
    ["X-MAL-CLIENT-ID": clientID, "Accept": "application/json"]
  }

  /// `https://myanimelist.net/anime/5114/…` → `5114`.
  public static func animeID(from url: URL?) -> Int? {
    guard let url else { return nil }
    let parts = url.path.split(separator: "/")
    guard let anime = parts.firstIndex(of: "anime"), anime + 1 < parts.count,
          let id = Int(parts[anime + 1]), id > 0 else { return nil }
    return id
  }

  public static func animeID(fromLink link: String?) -> Int? {
    animeID(from: link.flatMap(URL.init(string:)))
  }
}

// MARK: - DTOs (api.myanimelist.net/v2)

struct MALAnimeSearchDTO: Decodable {
  struct Row: Decodable {
    let node: MALAnimeNodeDTO?
  }
  let data: [Row]?
}

struct MALAnimeNodeDTO: Decodable {
  let id: Int?
  let title: String?
  let alternativeTitles: MALAlternativeTitlesDTO?
  let startDate: String?
  let startSeason: MALStartSeasonDTO?
  let mediaType: String?

  enum CodingKeys: String, CodingKey {
    case id, title
    case alternativeTitles = "alternative_titles"
    case startDate = "start_date"
    case startSeason = "start_season"
    case mediaType = "media_type"
  }
}

struct MALAlternativeTitlesDTO: Decodable {
  let synonyms: [String]?
  let en: String?
  let ja: String?

  var allTitles: [String] {
    (synonyms ?? []) + [en, ja].compactMap { $0 }.filter { !$0.isEmpty }
  }
}

struct MALStartSeasonDTO: Decodable {
  let year: Int?
  let season: String?
}

struct MALAnimeDetailsDTO: Decodable {
  let id: Int?
  let title: String?
  let mean: Double?
  let rank: Int?
  let popularity: Int?
  let numScoringUsers: Int?
  let statistics: MALStatisticsDTO?
  let alternativeTitles: MALAlternativeTitlesDTO?
  let startDate: String?
  let startSeason: MALStartSeasonDTO?
  let mediaType: String?
  /// Added by our worker: AniList's numbers for the same anime.
  let anilist: AniListScoreDTO?
  /// Added by our worker from AniLibria's release: Shikimori's own users.
  let shikimori: ShikimoriScoreDTO?
  let anilibria: AniLibriaReleaseDTO?
  /// Added by our worker: AniDB's id (Fribb's anime-lists) and its rating, when it has one.
  let anidb: AniDBScoreDTO?

  enum CodingKeys: String, CodingKey {
    case id, title, mean, rank, popularity, statistics, anilist, shikimori, anilibria, anidb
    case numScoringUsers = "num_scoring_users"
    case alternativeTitles = "alternative_titles"
    case startDate = "start_date"
    case startSeason = "start_season"
    case mediaType = "media_type"
  }
}

/// `anilist` in the worker's `/v1/ratings/anime` answer.
struct AniListScoreDTO: Decodable {
  let id: Int
  let url: String?
  /// AniList's average score, 0…100.
  let score: Double?
  /// The voters: AniList's score distribution summed.
  let votes: Int?
  let popularity: Int?
  let favourites: Int?
  /// Votes per score, 10…100 in steps of 10.
  let distribution: [AniListScoreResponseDTO.Media.Stats.Row]?

  enum CodingKeys: String, CodingKey { case id, url, score, votes, popularity, favourites, distribution }

  init(id: Int, url: String?, score: Double?, votes: Int?, popularity: Int?, favourites: Int?,
       distribution: [AniListScoreResponseDTO.Media.Stats.Row]? = nil) {
    self.id = id
    self.url = url
    self.score = score
    self.votes = votes
    self.popularity = popularity
    self.favourites = favourites
    self.distribution = distribution
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(Int.self, forKey: .id)
    url = try c.decodeIfPresent(String.self, forKey: .url)
    score = try c.decodeIfPresent(Double.self, forKey: .score)
    votes = try c.decodeIfPresent(Int.self, forKey: .votes)
    popularity = try c.decodeIfPresent(Int.self, forKey: .popularity)
    favourites = try c.decodeIfPresent(Int.self, forKey: .favourites)
    // The bars are extra: an odd shape drops only them.
    distribution = try? c.decodeIfPresent([AniListScoreResponseDTO.Media.Stats.Row].self, forKey: .distribution)
  }

  /// Ten bars, 10 first; nil without votes.
  var bars: [Int]? {
    var counts = Array(repeating: 0, count: 10)
    for row in distribution ?? [] {
      guard let score = row.score, let amount = row.amount, score >= 10, score <= 100, score % 10 == 0 else { continue }
      // Bounded so repeated rows can never overflow a bucket.
      counts[score / 10 - 1] = min(counts[score / 10 - 1] + min(max(amount, 0), 1_000_000_000), 1_000_000_000)
    }
    return counts.contains(where: { $0 > 0 }) ? counts : nil
  }
}

/// AniList's own answer to `Media(idMal:)`, read on the device.
struct AniListScoreResponseDTO: Decodable {
  struct Payload: Decodable {
    let media: Media?
    enum CodingKeys: String, CodingKey { case media = "Media" }
  }
  struct Media: Decodable {
    struct Stats: Decodable {
      struct Row: Decodable { let score: Int?; let amount: Int? }
      let scoreDistribution: [Row]?
    }
    let id: Int
    let siteUrl: String?
    let averageScore: Double?
    let meanScore: Double?
    let popularity: Int?
    let favourites: Int?
    let stats: Stats?

    /// The worker's shape: AniList's site shows `averageScore`; voters = the distribution summed.
    var score: AniListScoreDTO {
      let votes = (stats?.scoreDistribution ?? []).compactMap(\.amount).reduce(0, +)
      return AniListScoreDTO(id: id, url: siteUrl, score: averageScore ?? meanScore,
                             votes: votes > 0 ? votes : nil, popularity: popularity, favourites: favourites,
                             distribution: stats?.scoreDistribution)
    }
  }
  let data: Payload?
}

/// `shikimori` in the worker's answer: Shikimori's users' score, 0…10.
struct ShikimoriScoreDTO: Decodable {
  let id: Int
  let url: String?
  let score: Double?
  let votes: Int?
}

/// `anidb` in the worker's answer: AniDB's permanent rating, 0…10.
struct AniDBScoreDTO: Decodable {
  let id: Int
  let url: String?
  let score: Double?
  let votes: Int?
}

/// `anilibria` in the worker's answer.
struct AniLibriaReleaseDTO: Decodable {
  let id: Int
  let alias: String
  let url: String?
  let episodes: Int?
  let ongoing: Bool?
  /// Its viewers' average, 0…10, and how many voted.
  let score: Double?
  let votes: Int?

  enum CodingKeys: String, CodingKey { case id, alias, url, episodes, ongoing, score, votes }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(Int.self, forKey: .id)
    alias = try c.decode(String.self, forKey: .alias)
    url = try c.decodeIfPresent(String.self, forKey: .url)
    episodes = try c.decodeIfPresent(Int.self, forKey: .episodes)
    ongoing = try c.decodeIfPresent(Bool.self, forKey: .ongoing)
    // The score is extra: an odd shape drops only it, never the release.
    score = try? c.decodeIfPresent(Double.self, forKey: .score)
    votes = try? c.decodeIfPresent(Int.self, forKey: .votes)
  }
}

struct MALStatisticsDTO: Decodable {
  struct Status: Decodable {
    let watching: Int?
    let completed: Int?
    let onHold: Int?
    let dropped: Int?
    let planToWatch: Int?

    enum CodingKeys: String, CodingKey {
      case watching, completed, dropped
      case onHold = "on_hold"
      case planToWatch = "plan_to_watch"
    }

    init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      watching = Self.int(from: c, key: .watching)
      completed = Self.int(from: c, key: .completed)
      onHold = Self.int(from: c, key: .onHold)
      dropped = Self.int(from: c, key: .dropped)
      planToWatch = Self.int(from: c, key: .planToWatch)
    }

    /// MAL sometimes sends status counts as strings.
    private static func int(from c: KeyedDecodingContainer<CodingKeys>, key: CodingKeys) -> Int? {
      if let v = try? c.decodeIfPresent(Int.self, forKey: key) { return v }
      if let s = try? c.decodeIfPresent(String.self, forKey: key) { return Int(s) }
      return nil
    }
  }

  let status: Status?
  let numListUsers: Int?

  enum CodingKeys: String, CodingKey {
    case status
    case numListUsers = "num_list_users"
  }
}
