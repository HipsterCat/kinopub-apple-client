import Foundation

/// One title the worker holds (`GET /v1/title?tmdb=movie/603,tv/1399`), with the kino.pub
/// cards it is watched on. Built for lists: an actor's TMDB credits → which are on kino.pub.
public struct CatalogTitle: Hashable, Sendable, Decodable {
  public struct Rating: Hashable, Sendable, Decodable {
    public let value: Double?
    public let votes: Int?
  }

  public struct Name: Hashable, Sendable, Decodable {
    public let ru: String?
    public let original: String?
  }

  /// The id it was asked by, `tmdb:movie/603`.
  public let query: String
  /// `movie` / `show`.
  public let kind: String?
  /// kino.pub's own type of the first card (`movie`, `serial`, `documovie`…).
  public let type: String?
  public let title: Name?
  public let year: Int?
  /// Our genre ids, primary first (genres.json).
  public let genres: [String]
  public let ratings: [String: Rating]
  /// kino.pub cards, first is the one the name and poster come from. Several for versions.
  public let kinopubIDs: [Int]

  public init(query: String, kind: String? = nil, type: String? = nil, title: Name? = nil, year: Int? = nil,
              genres: [String] = [], ratings: [String: Rating] = [:], kinopubIDs: [Int]) {
    self.query = query
    self.kind = kind
    self.type = type
    self.title = title
    self.year = year
    self.genres = genres
    self.ratings = ratings
    self.kinopubIDs = kinopubIDs
  }

  enum CodingKeys: String, CodingKey { case query, kind, type, title, year, genres, ratings, watch }

  struct Offer: Decodable {
    let provider: String
    let id: Int?
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    query = try c.decode(String.self, forKey: .query)
    kind = try? c.decodeIfPresent(String.self, forKey: .kind)
    type = try? c.decodeIfPresent(String.self, forKey: .type)
    title = try? c.decodeIfPresent(Name.self, forKey: .title)
    year = try? c.decodeIfPresent(Int.self, forKey: .year)
    genres = (try? c.decodeIfPresent([String].self, forKey: .genres)) ?? []
    ratings = (try? c.decodeIfPresent([String: Rating].self, forKey: .ratings)) ?? [:]
    let watch = (try? c.decodeIfPresent([Offer].self, forKey: .watch)) ?? []
    kinopubIDs = watch.filter { $0.provider == "kinopub" }.compactMap(\.id).filter { $0 > 0 }
  }
}

/// `GET /v1/title` by TMDB id, many at once (the worker takes 100 a request).
public final class CatalogTitlesClient: Sendable {
  private let configuration: MetadataConfiguration
  private let client: MetadataHTTPClient
  private let cache: MetadataCache

  static let batch = 100
  /// The catalogue moves a few titles a day; an evening's browsing asks once.
  private static let ttl: TimeInterval = 60 * 60 * 6

  public init(configuration: MetadataConfiguration,
              client: MetadataHTTPClient = MetadataHTTPClient(),
              cache: MetadataCache = MetadataCache()) {
    self.configuration = configuration
    self.client = client
    self.cache = cache
  }

  /// `movie/603`, `tv/1399` → the titles the worker holds, keyed the same way. Ids it holds
  /// nothing for are absent. Nil when the worker could not be asked at all.
  public func byTMDB(_ keys: [String]) async -> [String: CatalogTitle]? {
    let unique = Array(Set(keys.filter { !$0.isEmpty })).sorted()
    guard !unique.isEmpty, configuration.proxyBaseURL != nil else { return unique.isEmpty ? [:] : nil }
    let slices = stride(from: 0, to: unique.count, by: Self.batch).map {
      Array(unique[$0..<min($0 + Self.batch, unique.count)])
    }
    var out: [String: CatalogTitle] = [:]
    var answered = false
    await withTaskGroup(of: [CatalogTitle]?.self) { group in
      for slice in slices {
        group.addTask { [self] in await fetch(slice) }
      }
      for await titles in group {
        guard let titles else { continue }
        answered = true
        for title in titles where title.query.hasPrefix("tmdb:") {
          out[String(title.query.dropFirst(5))] = title
        }
      }
    }
    return answered ? out : nil
  }

  /// The title one kino.pub card belongs to — with every kino.pub card of it in
  /// `kinopubIDs` (a film's 3D copy is a second card). Nil when the worker holds nothing
  /// for it or could not be asked.
  public func byKinopub(_ id: Int) async -> CatalogTitle? {
    guard id > 0 else { return nil }
    return await fetch(["kinopub:\(id)"], parameter: "any")?.first
  }

  /// Which of TMDB's trending lists: everything, films only, series only.
  public enum TrendingKind: String, Sendable {
    case all, movie, tv
  }

  /// TMDB's trending of the week (`/3/trending/{kind}/week` through the worker, `pages`
  /// pages of 20) joined to the titles the worker holds, in TMDB's order, keeping only
  /// the ones watched on kino.pub. What the world is watching now, as kino.pub has it:
  /// the Home hero's pool (Sasha, 2026-11-30: a film he waited for sat deep in
  /// «Новинки»). Nil when the worker could not be asked at all.
  public func trendingOnKinopub(_ kind: TrendingKind, pages: Int = 2) async -> [CatalogTitle]? {
    guard let base = configuration.proxyBaseURL, pages > 0 else { return nil }
    let lists = await withTaskGroup(of: (Int, [String]?).self) { group in
      for page in 1...pages {
        group.addTask { [self] in (page, await trendingKeys(kind, page: page, base: base)) }
      }
      var out: [Int: [String]] = [:]
      for await (page, keys) in group {
        if let keys { out[page] = keys }
      }
      return out
    }
    guard !lists.isEmpty else { return nil }
    var seen = Set<String>()
    let keys = lists.keys.sorted().flatMap { lists[$0] ?? [] }.filter { seen.insert($0).inserted }
    guard let found = await byTMDB(keys) else { return nil }
    return keys.compactMap { found[$0] }.filter { !$0.kinopubIDs.isEmpty }
  }

  /// TMDB's own IMDb id for `movie/603` / `tv/1399` (`/3/{key}/external_ids`), as the
  /// number (`tt0133093` → 133093). The check behind the trending hero: the worker's
  /// TMDB ↔ kino.pub link can be a name match, and Nolan's «The Odyssey» (movie/1368337)
  /// came back as a 2025 British «Odyssey» (Sasha, 2026-11-30). Nil when TMDB has none
  /// or could not be asked.
  public func imdbNumber(tmdb key: String) async -> Int? {
    guard let base = configuration.proxyBaseURL, !key.isEmpty else { return nil }
    let url = base.appending(path: "3/\(key)/external_ids")
    let entry = await cache.deduped(key: "3/\(key)/external_ids", ttl: Self.idsTTL) { [client] in
      (try? await client.getData(url: url)).map { MetadataCache.Entry(payload: $0) }
    }
    guard let entry else { return nil }
    return Self.imdbNumber(externalIDs: entry.payload)
  }

  /// Ids do not move; a week keeps a launch from asking again.
  private static let idsTTL: TimeInterval = 60 * 60 * 24 * 7

  /// `{"imdb_id":"tt0133093"}` → 133093.
  public static func imdbNumber(externalIDs data: Data) -> Int? {
    struct Body: Decodable { let imdb_id: String? }
    guard let raw = (try? JSONDecoder().decode(Body.self, from: data))?.imdb_id,
          raw.hasPrefix("tt"), let number = Int(raw.dropFirst(2)), number > 0 else { return nil }
    return number
  }

  /// One page of `/3/trending/{kind}/week` as `movie/603`, `tv/1399` keys. People are
  /// left out. The worker's edge keeps TMDB answers six hours; so does this cache.
  private func trendingKeys(_ kind: TrendingKind, page: Int, base: URL) async -> [String]? {
    guard var components = URLComponents(url: base.appending(path: "3/trending/\(kind.rawValue)/week"),
                                         resolvingAgainstBaseURL: false) else { return nil }
    components.queryItems = [URLQueryItem(name: "language", value: "ru-RU"),
                             URLQueryItem(name: "page", value: String(page))]
    guard let url = components.url else { return nil }
    let entry = await cache.deduped(key: "3/trending/\(kind.rawValue)/week/\(page)", ttl: Self.ttl) { [client] in
      (try? await client.getData(url: url)).map { MetadataCache.Entry(payload: $0) }
    }
    guard let entry else { return nil }
    return Self.trendingKeys(entry.payload, kind: kind)
  }

  /// `movie/603`-style keys of a `/3/trending` answer, in its order. `media_type` is
  /// only sent on `all`; the typed lists take the kind asked for.
  public static func trendingKeys(_ data: Data, kind: TrendingKind) -> [String]? {
    guard let body = try? JSONDecoder().decode(TrendingBody.self, from: data) else { return nil }
    return body.results.compactMap { result in
      let type = result.media_type ?? (kind == .all ? nil : kind.rawValue)
      guard let type, type == "movie" || type == "tv", result.id > 0 else { return nil }
      return "\(type)/\(result.id)"
    }
  }

  struct TrendingBody: Decodable {
    struct Result: Decodable {
      let id: Int
      let media_type: String?
    }
    let results: [Result]
  }

  private func fetch(_ keys: [String], parameter: String = "tmdb") async -> [CatalogTitle]? {
    guard let base = configuration.proxyBaseURL,
          var components = URLComponents(url: base.appending(path: "v1/title"), resolvingAgainstBaseURL: false)
    else { return nil }
    let joined = keys.joined(separator: ",")
    components.queryItems = [URLQueryItem(name: parameter, value: joined)]
    guard let url = components.url else { return nil }
    let entry = await cache.deduped(key: "v1/title/\(parameter)/\(joined)", ttl: Self.ttl) { [client] in
      (try? await client.getData(url: url)).map { MetadataCache.Entry(payload: $0) }
    }
    guard let entry else { return nil }
    return Self.results(entry.payload)
  }

  /// The `results` of a `/v1/title` answer; nil when it is not one.
  public static func results(_ data: Data) -> [CatalogTitle]? {
    (try? JSONDecoder().decode(Body.self, from: data))?.results
  }

  struct Body: Decodable {
    let results: [CatalogTitle]
  }
}
