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
  /// Every source's id the title holds (`ids`), as strings.
  public var ids: [String: String] = [:]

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

  enum CodingKeys: String, CodingKey { case query, kind, type, title, year, genres, ratings, watch, ids }

  /// A value of `ids`: a string, or a number some sources are stored as.
  private struct IDValue: Decodable {
    let text: String
    init(from decoder: Decoder) throws {
      let c = try decoder.singleValueContainer()
      if let string = try? c.decode(String.self) { text = string }
      else if let number = try? c.decode(Int.self) { text = String(number) }
      else { text = "" }
    }
  }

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
    let raw = (try? c.decodeIfPresent([String: IDValue].self, forKey: .ids)) ?? [:]
    ids = raw.compactMapValues { $0.text.isEmpty ? nil : $0.text }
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

  /// Drops the kept answers for one title, so a Title IDs save reads its ids anew.
  public func forget(kinopub id: Int, tmdbKey: String?) async {
    await cache.remove(key: "v1/title/any/kinopub:\(id)")
    if let tmdbKey { await cache.remove(key: "v1/title/tmdb/\(tmdbKey)") }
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

  /// A title of a TMDB list, as much as the list itself says: enough for a card that
  /// opens the title's page (`ExternalTitle`) without a kino.pub account.
  public struct ListTitle: Hashable, Sendable {
    public let tmdbID: Int
    public let isSeries: Bool
    public let title: String
    public let originalTitle: String?
    public let year: Int?
    public let posterPath: String?
    public let voteAverage: Double?
    public let voteCount: Int?
    public let overview: String?
    /// TMDB's release day (a series' first air day), `yyyy-MM-dd`, when it has one.
    public var releaseDay: String? = nil
    /// The four colours (`tl,tr,bl,br`) of each picture of this title the worker has measured,
    /// by kind, in the list's language: `["poster": …, "cover": …, "backdrop": …]`. Our lists
    /// send them with each row (`colors`, piratic-watch src/rowcolors.js), so a card waits in
    /// its picture's colours before the picture comes (Sasha 2026-12-05).
    public var pictureColors: [String: String] = [:]
    /// Everything else our row says (`view=rows`, piratic-watch src/rows.js): our title id,
    /// where it is watched, logo or not, series facts. Nil from TMDB's own rows.
    public var row: CatalogRow? = nil

    /// The same title under another name (the English one where TMDB has no Russian).
    func renamed(_ name: String) -> ListTitle {
      var copy = ListTitle(tmdbID: tmdbID, isSeries: isSeries, title: name, originalTitle: originalTitle,
                           year: year, posterPath: posterPath, voteAverage: voteAverage,
                           voteCount: voteCount, overview: overview)
      copy.releaseDay = releaseDay
      copy.pictureColors = pictureColors
      copy.row = row
      return copy
    }

    /// `movie/603`, `tv/1399`.
    public var key: String { "\(isSeries ? "tv" : "movie")/\(tmdbID)" }

    /// The release day as a local calendar day (midnight here), for the card's date.
    public var releaseDate: Date? {
      guard let releaseDay else { return nil }
      return Self.dayFormatter.date(from: releaseDay)
    }

    /// Out already: a release day on or before today. A title with no day at all is
    /// not announced yet, so it is not out either.
    public func isReleased(today: Date = Date()) -> Bool {
      guard let releaseDay else { return false }
      return releaseDay <= Self.dayFormatter.string(from: today)
    }

    private static let dayFormatter: DateFormatter = {
      let formatter = DateFormatter()
      formatter.calendar = Calendar(identifier: .gregorian)
      formatter.locale = Locale(identifier: "en_US_POSIX")
      formatter.timeZone = .current
      formatter.dateFormat = "yyyy-MM-dd"
      return formatter
    }()
  }

  /// One page of a TMDB list through the worker's `/3/` relay, in Russian: `trending/all/week`,
  /// `movie/popular`, `tv/top_rated`, `search/multi` (with `query`). People are left out; a
  /// typed list (`movie/…`, `tv/…`) names its kind, `all` and `multi` lists carry
  /// `media_type`. Nil when the worker could not be asked.
  public func tmdbList(_ path: String, query: String? = nil, page: Int = 1) async -> [ListTitle]? {
    await tmdbListPage(path, query: query, page: page)?.titles
  }

  /// A list page with the counts the worker's own lists (`v1/lists/…`) send beside the rows:
  /// the whole list's size and, for kino.pub's, its subscribers and views — what a collection
  /// card says under its name («Всего 48», Sasha 2026-12-05). TMDB's own lists have none.
  public struct ListPage: Sendable {
    public let titles: [ListTitle]
    public let itemCount: Int?
    public let watchers: Int?
    public let views: Int?
  }

  public func tmdbListPage(_ path: String, query: String? = nil, page: Int = 1) async -> ListPage? {
    // A list may carry its own parameters: `discover/tv?with_genres=16&with_original_language=ja`.
    let parts = path.split(separator: "?", maxSplits: 1).map(String.init)
    let route = parts.first ?? path
    // `v1/lists/…` is the worker's own list in a TMDB page's shape («Подборки» without
    // kino.pub); everything else is TMDB's, through the relay.
    let workerPath = route.hasPrefix("v1/") ? route : "3/\(route)"
    guard let base = configuration.proxyBaseURL,
          let components = URLComponents(url: base.appending(path: workerPath), resolvingAgainstBaseURL: false)
    else { return nil }
    // Our hero-ready rows in place of TMDB's (piratic-watch src/rows.js); a worker that does not
    // know `view` yet answers TMDB's rows, which still read (`listTitles`).
    var items = [URLQueryItem(name: "page", value: String(page)), URLQueryItem(name: "view", value: "rows")]
    if parts.count == 2 { items += URLComponents(string: "?" + parts[1])?.queryItems ?? [] }
    if let query { items.append(URLQueryItem(name: "query", value: query)) }
    let kind: String? = route.hasPrefix("movie/") || route.hasSuffix("/movie/week") || route == "discover/movie" ? "movie"
      : route.hasPrefix("tv/") || route.hasSuffix("/tv/week") || route == "discover/tv" ? "tv" : nil
    let ttl = query == nil ? Self.ttl : 60 * 10
    let asked = items
    func fetch(_ language: String) async -> Data? {
      var request = components
      request.queryItems = [URLQueryItem(name: "language", value: language)] + asked
      guard let url = request.url else { return nil }
      let suffix = language == "ru-RU" ? "" : "/\(language)"
      // "#2" on the worker's own lists: pages kept before they carried `item_count` /
      // `watchers` / `views` would leave the collection cards without counts for six hours.
      let version = route.hasPrefix("v1/lists/") ? "#2" : ""
      let entry = await cache.deduped(key: "3/\(path)/\(page)/\(query ?? "")\(suffix)\(version)", ttl: ttl) { [client] in
        (try? await client.getData(url: url)).map { MetadataCache.Entry(payload: $0) }
      }
      return entry?.payload
    }
    guard let russian = await fetch("ru-RU"), var titles = Self.listTitles(russian, kind: kind) else { return nil }
    let counts = try? JSONDecoder().decode(ListCountsBody.self, from: russian)
    // No Russian name: TMDB answers with the original one, in Hindi or Japanese script.
    // The same page in English names those (Sasha, 2026-12-04).
    if titles.contains(where: Self.needsEnglishName),
       let english = await fetch("en-US"), let named = Self.listTitles(english, kind: kind) {
      let byKey = Dictionary(named.map { ($0.key, $0.title) }, uniquingKeysWith: { first, _ in first })
      titles = titles.map { title in
        guard Self.needsEnglishName(title), let name = byKey[title.key], !name.isEmpty else { return title }
        return title.renamed(name)
      }
    }
    return ListPage(titles: titles, itemCount: counts?.item_count, watchers: counts?.watchers, views: counts?.views)
  }

  private struct ListCountsBody: Decodable {
    let item_count: Int?
    let watchers: Int?
    let views: Int?
  }

  /// What our row (piratic-watch src/rows.js) says of a title beyond its name: enough to draw
  /// its card and the top of its page before the page asks for anything (Sasha 2026-12-05:
  /// pages do not jump; «Смотреть» or «Где смотреть», logo or title, «Новый сезон» known ahead).
  public struct CatalogRow: Hashable, Sendable, Decodable {
    public struct Rating: Hashable, Sendable, Decodable {
      public let value: Double?
      public let votes: Int?
    }

    public struct Age: Hashable, Sendable, Decodable {
      /// Russian age rating: 0, 6, 12, 16, 18.
      public let ru: Int?
      public let mpaa: String?
    }

    /// Places to watch: a key present means the title is there.
    public struct Sources: Hashable, Sendable {
      public var kinopub: Int?
      public var soap4me: String?
      public var sakhtv: String?
    }

    public struct NextEpisode: Hashable, Sendable, Decodable {
      public let season: Int?
      public let episode: Int?
      /// `yyyy-MM-dd`, the day it airs where it airs.
      public let airDate: String?

      enum CodingKeys: String, CodingKey { case season, episode, airDate = "air_date" }
    }

    /// Facts, not words: the app says «Новый сезон» / «Серии по воскресеньям» itself.
    public struct Series: Hashable, Sendable, Decodable {
      /// `returning`, `ended`, `canceled`, `in_production`, `planned`…
      public let status: String?
      public let seasons: Int?
      public let episodes: Int?
      public let next: NextEpisode?
      public let lastAir: String?
      /// `sun`…`sat` for a weekly series, empty otherwise.
      public let airDays: [String]

      enum CodingKeys: String, CodingKey { case status, seasons, episodes, next, lastAir = "last_air", airDays = "air_days" }

      public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try? c.decodeIfPresent(String.self, forKey: .status)
        seasons = try? c.decodeIfPresent(Int.self, forKey: .seasons)
        episodes = try? c.decodeIfPresent(Int.self, forKey: .episodes)
        next = try? c.decodeIfPresent(NextEpisode.self, forKey: .next)
        lastAir = try? c.decodeIfPresent(String.self, forKey: .lastAir)
        airDays = (try? c.decodeIfPresent([String].self, forKey: .airDays)) ?? []
      }
    }

    /// Our title id.
    public let id: Int?
    /// References by source: `tmdb` (`tv/1396`), `imdb`, `kinopoisk`, `tvdb`…
    public let ids: [String: String]
    public let sources: Sources
    /// Our genre ids (genres.json), primary first.
    public let genres: [String]
    /// ISO 3166 codes.
    public let countries: [String]
    public let age: Age?
    /// Minutes; a series' episode.
    public let runtime: Int?
    public let ratings: [String: Rating]
    public let hasLogo: Bool
    /// TMDB trailers; nil when TMDB has no record of the title.
    public let trailers: Int?
    public let series: Series?

    enum CodingKeys: String, CodingKey {
      case id, ids, sources, genres, countries, age, runtime, ratings, trailers
      case hasLogo = "has_logo", series = "tv"
    }

    private struct Source: Decodable {
      let id: Int?
      let text: String?

      init(from decoder: Decoder) throws {
        enum Keys: String, CodingKey { case id }
        let c = try decoder.container(keyedBy: Keys.self)
        id = try? c.decodeIfPresent(Int.self, forKey: .id)
        text = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? id.map(String.init)
      }
    }

    public init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      id = try? c.decodeIfPresent(Int.self, forKey: .id)
      ids = (try? c.decodeIfPresent([String: String].self, forKey: .ids)) ?? [:]
      let places = (try? c.decodeIfPresent([String: Source].self, forKey: .sources)) ?? [:]
      sources = Sources(kinopub: places["kinopub"]?.id, soap4me: places["soap4me"]?.text, sakhtv: places["sakhtv"]?.text)
      genres = (try? c.decodeIfPresent([String].self, forKey: .genres)) ?? []
      countries = (try? c.decodeIfPresent([String].self, forKey: .countries)) ?? []
      age = try? c.decodeIfPresent(Age.self, forKey: .age)
      runtime = try? c.decodeIfPresent(Int.self, forKey: .runtime)
      ratings = (try? c.decodeIfPresent([String: Rating].self, forKey: .ratings)) ?? [:]
      hasLogo = (try? c.decodeIfPresent(Bool.self, forKey: .hasLogo)) ?? false
      trailers = try? c.decodeIfPresent(Int.self, forKey: .trailers)
      series = try? c.decodeIfPresent(Series.self, forKey: .series)
    }
  }

  /// «Подборки» without kino.pub: the worker's `/v1/lists` — TMDB franchises, Trakt's lists,
  /// kino.pub's own collections — each list opening as a `tmdbList` path.
  public struct ListSection: Decodable, Hashable, Sendable, Identifiable {
    public let id: String
    public let lists: [ListEntry]
  }

  public struct ListEntry: Decodable, Hashable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let count: Int?
    /// A TMDB poster path (`/abc.jpg`) when the source has one.
    public let poster: String?
    public let path: String
    /// Trakt's chart the list is on: `popular` or `trending`.
    public let group: String?
    /// kino.pub's subscriber and view counts, for its own lists.
    public let watchers: Int?
    public let views: Int?
    /// `collection` (TMDB franchise), `trakt`, `kinopub`.
    public var source: String? = nil
    /// The list's group within its source (Trakt: `popular` / `trending`).
    public var subcategory: String? = nil
    /// Its first titles as TMDB keys (`movie/603`), for the card's posters.
    public var preview: [String] = []

    enum CodingKeys: String, CodingKey {
      case id, title, subtitle, count, poster, path, group, watchers, views, source, subcategory, preview
    }

    public init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      id = try c.decode(String.self, forKey: .id)
      title = try c.decode(String.self, forKey: .title)
      path = try c.decode(String.self, forKey: .path)
      subtitle = try? c.decodeIfPresent(String.self, forKey: .subtitle)
      count = try? c.decodeIfPresent(Int.self, forKey: .count)
      poster = try? c.decodeIfPresent(String.self, forKey: .poster)
      group = try? c.decodeIfPresent(String.self, forKey: .group)
      watchers = try? c.decodeIfPresent(Int.self, forKey: .watchers)
      views = try? c.decodeIfPresent(Int.self, forKey: .views)
      source = try? c.decodeIfPresent(String.self, forKey: .source)
      subcategory = try? c.decodeIfPresent(String.self, forKey: .subcategory)
      preview = (try? c.decodeIfPresent([String].self, forKey: .preview)) ?? []
    }

    public init(id: String, title: String, subtitle: String? = nil, count: Int? = nil,
                poster: String? = nil, path: String, group: String? = nil,
                watchers: Int? = nil, views: Int? = nil) {
      self.watchers = watchers
      self.views = views
      self.id = id
      self.title = title
      self.subtitle = subtitle
      self.count = count
      self.poster = poster
      self.path = path
      self.group = group
    }
  }

  public func listSections() async -> [ListSection]? {
    guard let base = configuration.proxyBaseURL else { return nil }
    let url = base.appending(path: "v1/lists")
    // "#2": an answer kept from before the Trakt lists carried `group` showed one Trakt row.
    let entry = await cache.deduped(key: "v1/lists#2", ttl: Self.ttl) { [client] in
      (try? await client.getData(url: url)).map { MetadataCache.Entry(payload: $0) }
    }
    struct Body: Decodable { let sections: [ListSection] }
    guard let data = entry?.payload, let body = try? JSONDecoder().decode(Body.self, from: data) else { return nil }
    return body.sections
  }

  /// A person a search found, or one of the people current right now.
  public struct SearchPerson: Hashable, Sendable, Identifiable {
    public let id: Int
    /// Russian where TMDB has the spelling, else as TMDB writes it.
    public let name: String
    public let profilePath: String?
    /// TMDB's `known_for_department`: `Acting`, `Directing`, `Writing`…
    public let department: String?
    /// Titles TMDB knows the person for, best known first.
    public let knownFor: [String]

    public init(id: Int, name: String, profilePath: String? = nil, department: String? = nil, knownFor: [String] = []) {
      self.id = id
      self.name = name
      self.profilePath = profilePath
      self.department = department
      self.knownFor = knownFor
    }
  }

  /// One page of the worker's search (`/v1/search`: TMDB's multi search with Trakt's hits added).
  public struct SearchPage: Sendable {
    public let titles: [ListTitle]
    public let people: [SearchPerson]
    public let totalPages: Int
  }

  /// Films, series and people for a typed query, page by page. Nil when the worker could
  /// not be asked. Kept ten minutes: the same letters typed again answer at once.
  public func search(_ query: String, page: Int = 1) async -> SearchPage? {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, let base = configuration.proxyBaseURL,
          var components = URLComponents(url: base.appending(path: "v1/search"), resolvingAgainstBaseURL: false)
    else { return nil }
    components.queryItems = [URLQueryItem(name: "query", value: trimmed),
                             URLQueryItem(name: "page", value: String(page)),
                             URLQueryItem(name: "language", value: "ru-RU")]
    guard let url = components.url else { return nil }
    let entry = await cache.deduped(key: "v1/search/\(page)/\(trimmed.lowercased())", ttl: 60 * 10) { [client] in
      (try? await client.getData(url: url)).map { MetadataCache.Entry(payload: $0) }
    }
    guard let data = entry?.payload, let titles = Self.listTitles(data, kind: nil) else { return nil }
    let body = try? JSONDecoder().decode(SearchBody.self, from: data)
    return SearchPage(titles: titles.map(Self.latinOrOriginal),
                      people: Self.people(body?.results ?? []),
                      totalPages: body?.total_pages ?? 1)
  }

  /// What is current right now for the empty search field (`/v1/search/trending`): people
  /// (TMDB's trending of the day with IMDb's STARmeter) and titles (TMDB, Trakt and IMDb's
  /// charts), the worker's merged order. Nil when the worker could not be asked.
  public func searchTrending() async -> (people: [SearchPerson], titles: [ListTitle])? {
    guard let base = configuration.proxyBaseURL else { return nil }
    let url = base.appending(path: "v1/search/trending")
    let entry = await cache.deduped(key: "v1/search/trending", ttl: 60 * 60) { [client] in
      (try? await client.getData(url: url)).map { MetadataCache.Entry(payload: $0) }
    }
    struct Body: Decodable {
      let people: [SearchBody.Result]
      let titles: [ListBody.Result]
    }
    guard let data = entry?.payload, let body = try? JSONDecoder().decode(Body.self, from: data) else { return nil }
    return (Self.people(body.people), Self.listTitles(body.titles, kind: nil).map(Self.latinOrOriginal))
  }

  /// A name in a script neither Latin nor Cyrillic gives way to the original title when
  /// that one reads (a search page is not asked again in English, as lists are).
  static func latinOrOriginal(_ title: ListTitle) -> ListTitle {
    guard needsEnglishName(title), let original = title.originalTitle, !original.isEmpty else { return title }
    let probe = title.renamed(original)
    return needsEnglishName(probe) ? title : probe
  }

  static func people(_ results: [SearchBody.Result]) -> [SearchPerson] {
    results.compactMap { result in
      guard (result.media_type ?? "person") == "person", result.id > 0 else { return nil }
      let name = [result.name_ru, result.name].compactMap { $0 }.first { !$0.isEmpty }
      guard let name else { return nil }
      return SearchPerson(id: result.id, name: name, profilePath: result.profile_path,
                          department: result.department ?? result.known_for_department,
                          knownFor: result.known_for ?? [])
    }
  }

  struct SearchBody: Decodable {
    struct Result: Decodable {
      let id: Int
      let media_type: String?
      let name: String?
      let name_ru: String?
      let profile_path: String?
      let department: String?
      let known_for_department: String?
      let known_for: [String]?

      enum CodingKeys: String, CodingKey {
        case id, media_type, name, name_ru, profile_path, department, known_for_department, known_for
      }

      init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        media_type = try? c.decodeIfPresent(String.self, forKey: .media_type)
        name = try? c.decodeIfPresent(String.self, forKey: .name)
        name_ru = try? c.decodeIfPresent(String.self, forKey: .name_ru)
        profile_path = try? c.decodeIfPresent(String.self, forKey: .profile_path)
        department = try? c.decodeIfPresent(String.self, forKey: .department)
        known_for_department = try? c.decodeIfPresent(String.self, forKey: .known_for_department)
        // The worker sends names; TMDB's own answer sends title objects.
        known_for = try? c.decodeIfPresent([String].self, forKey: .known_for)
      }
    }
    let results: [Result]
    let total_pages: Int?
  }

  /// A name TMDB left untranslated in a script neither Latin nor Cyrillic.
  static func needsEnglishName(_ title: ListTitle) -> Bool {
    title.title.unicodeScalars.contains { scalar in
      scalar.properties.isAlphabetic && !(scalar.value < 0x0250 || (0x0400...0x052F).contains(scalar.value))
    }
  }

  /// The movies and series of a list answer, in its order: our rows (`view: "rows"`) or TMDB's.
  public static func listTitles(_ data: Data, kind: String?) -> [ListTitle]? {
    struct View: Decodable { let view: String? }
    if (try? JSONDecoder().decode(View.self, from: data))?.view == "rows" {
      guard let body = try? JSONDecoder().decode(RowsBody.self, from: data) else { return nil }
      return body.results.compactMap(\.listTitle)
    }
    guard let body = try? JSONDecoder().decode(ListBody.self, from: data) else { return nil }
    return listTitles(body.results, kind: kind)
  }

  struct RowsBody: Decodable {
    let results: [RowResult]
  }

  /// One of our rows with the words a list card shows; the rest is `CatalogRow`.
  struct RowResult: Decodable {
    let type: String?
    let title: String?
    let original_title: String?
    let overview: String?
    let year: Int?
    let release_date: String?
    let colors: [String: String]?
    let row: CatalogRow

    enum CodingKeys: String, CodingKey { case type, title, original_title, overview, year, release_date, colors }

    init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      type = try? c.decodeIfPresent(String.self, forKey: .type)
      title = try? c.decodeIfPresent(String.self, forKey: .title)
      original_title = try? c.decodeIfPresent(String.self, forKey: .original_title)
      overview = try? c.decodeIfPresent(String.self, forKey: .overview)
      year = try? c.decodeIfPresent(Int.self, forKey: .year)
      release_date = try? c.decodeIfPresent(String.self, forKey: .release_date)
      colors = try? c.decodeIfPresent([String: String].self, forKey: .colors)
      row = try CatalogRow(from: decoder)
    }

    /// A list card needs a TMDB id (its page is `ExternalTitle`'s); a title only kino.pub has is
    /// left to kino.pub's own lists.
    var listTitle: ListTitle? {
      guard let key = row.ids["tmdb"], let slash = key.firstIndex(of: "/"),
            let id = Int(key[key.index(after: slash)...]), id > 0,
            let name = title, !name.isEmpty else { return nil }
      let isSeries = key.hasPrefix("tv/")
      let tmdb = row.ratings["tmdb"]
      var out = ListTitle(tmdbID: id, isSeries: isSeries, title: name, originalTitle: original_title,
                          year: year, posterPath: nil, voteAverage: tmdb?.value, voteCount: tmdb?.votes,
                          overview: overview)
      out.releaseDay = release_date?.count == 10 ? release_date : nil
      out.pictureColors = colors ?? [:]
      out.row = row
      return out
    }
  }

  static func listTitles(_ results: [ListBody.Result], kind: String?) -> [ListTitle] {
    results.compactMap { result in
      guard let type = result.media_type ?? kind, type == "movie" || type == "tv", result.id > 0 else { return nil }
      let name = (type == "tv" ? result.name : result.title) ?? result.title ?? result.name
      guard let name, !name.isEmpty else { return nil }
      let date = (type == "tv" ? result.first_air_date : result.release_date) ?? ""
      var title = ListTitle(tmdbID: result.id, isSeries: type == "tv", title: name,
                            originalTitle: type == "tv" ? result.original_name : result.original_title,
                            year: Int(date.prefix(4)), posterPath: result.poster_path,
                            voteAverage: result.vote_average, voteCount: result.vote_count,
                            overview: result.overview)
      title.releaseDay = date.count == 10 ? date : nil
      title.pictureColors = result.colors ?? [:]
      return title
    }
  }

  struct ListBody: Decodable {
    struct Result: Decodable {
      let id: Int
      let media_type: String?
      let title: String?
      let name: String?
      let original_title: String?
      let original_name: String?
      let release_date: String?
      let first_air_date: String?
      let poster_path: String?
      let vote_average: Double?
      let vote_count: Int?
      let overview: String?
      let colors: [String: String]?
    }
    let results: [Result]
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
