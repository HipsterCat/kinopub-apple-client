import Foundation

/// «Где смотреть»: where a title streams, rents and sells, by country (Sasha, 2026-11-29).
/// One call to our worker's `GET /v1/watch`, which merges TMDB's watch providers (JustWatch's
/// data), JustWatch's own links and prices, Kinopoisk's Russian services (poiskkino) and our
/// catalog's Кинопоиск HD and TVOE ids. `GET /v1/watch/providers` lists the services a viewer
/// can tick in Settings, under the same ids.
public struct WatchOffer: Hashable, Sendable, Identifiable, Decodable {
  public enum Kind: String, Hashable, Sendable, Decodable {
    case flatrate, free, ads, rent, buy
    /// Not a known offer: a search for the title on the service (Rutube, VK Видео), which
    /// often has it uploaded (Sasha, 2026-11-29).
    case search
  }

  public let provider: WatchProvider
  /// Best first: subscription, free, with ads, rent, buy.
  public let kinds: [Kind]
  /// ISO codes where the service has the title; one for a single country.
  public let countries: [String]
  /// As the service writes it («AED 18.99», «299 ₽»). Only where renting or buying is the
  /// way in: a subscription service shows none.
  public let price: String?
  public let url: URL?
  /// The service's own app link on Apple TV, when JustWatch has one.
  public let tvos: URL?

  public var id: String { provider.id }

  public init(provider: WatchProvider, kinds: [Kind], countries: [String], price: String? = nil,
              url: URL? = nil, tvos: URL? = nil) {
    self.provider = provider
    self.kinds = kinds
    self.countries = countries
    self.price = price
    self.url = url
    self.tvos = tvos
  }

  enum CodingKeys: String, CodingKey { case provider, kinds, countries, price, url, tvos }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    provider = try c.decode(WatchProvider.self, forKey: .provider)
    // A kind a newer worker adds is dropped, not a failed title.
    let said = ((try? c.decode([String].self, forKey: .kinds)) ?? []).compactMap(Kind.init(rawValue:))
    // TVOE is a subscription like the others (Sasha, 2026-11-30: «на твое нифига не
    // бесплатно»); the worker has called it free since it was added.
    kinds = provider.id == "tvoe" ? said.map { $0 == .free ? .flatrate : $0 } : said
    countries = (try? c.decode([String].self, forKey: .countries)) ?? []
    price = try? c.decodeIfPresent(String.self, forKey: .price)
    url = (try? c.decodeIfPresent(String.self, forKey: .url)).flatMap { $0 }.flatMap(URL.init(string:))
    tvos = (try? c.decodeIfPresent(String.self, forKey: .tvos)).flatMap { $0 }.flatMap(URL.init(string:))
  }
}

public struct WatchProvider: Hashable, Sendable, Identifiable, Decodable {
  /// TMDB's provider id (`8` Netflix, `117` Кинопоиск), or ours: `tvoe`, `kp:START`.
  public let id: String
  public let name: String
  public let logo: URL?

  public init(id: String, name: String, logo: URL? = nil) {
    self.id = id
    self.name = name
    self.logo = logo
  }

  enum CodingKeys: String, CodingKey { case id, name, logo }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    name = try c.decode(String.self, forKey: .name)
    logo = (try? c.decodeIfPresent(String.self, forKey: .logo)).flatMap { $0 }.flatMap(URL.init(string:))
  }
}

/// What to ask `/v1/watch` with: every id the page has, so each source finds the title.
public struct WatchQuery: Hashable, Sendable {
  /// `movie/278` or `tv/1399`.
  public var tmdb: String?
  public var imdb: String?
  public var kinopoisk: Int?
  public var kinopub: Int?
  /// The original title, which JustWatch's search knows.
  public var title: String
  /// The title in Russian (kino.pub's own), for Russia's catalogues that know no ids (TVOE).
  public var ru: String?
  public var year: Int?
  /// ISO code, or `ALL`.
  public var country: String
  /// With `ALL`: the country the viewer is in, whose services lead.
  public var near: String?

  public init(tmdb: String?, imdb: String?, kinopoisk: Int?, kinopub: Int?, title: String, ru: String? = nil,
              year: Int?, country: String, near: String? = nil) {
    self.tmdb = tmdb
    self.imdb = imdb
    self.kinopoisk = kinopoisk
    self.kinopub = kinopub
    self.title = title
    self.ru = ru
    self.year = year
    self.country = country
    self.near = near
  }

  /// The worker needs a TMDB or an IMDb id.
  public var isAskable: Bool { tmdb != nil || imdb != nil }

  func items() -> [URLQueryItem] {
    var items: [URLQueryItem] = []
    if let tmdb { items.append(URLQueryItem(name: "tmdb", value: tmdb)) }
    if let imdb { items.append(URLQueryItem(name: "imdb", value: imdb)) }
    if let kinopoisk, kinopoisk > 0 { items.append(URLQueryItem(name: "kp", value: String(kinopoisk))) }
    if let kinopub, kinopub > 0 { items.append(URLQueryItem(name: "kinopub", value: String(kinopub))) }
    if !title.isEmpty { items.append(URLQueryItem(name: "title", value: title)) }
    if let ru, !ru.isEmpty, ru != title { items.append(URLQueryItem(name: "ru", value: ru)) }
    if let year, year > 0 { items.append(URLQueryItem(name: "year", value: String(year))) }
    items.append(URLQueryItem(name: "country", value: country))
    if let near { items.append(URLQueryItem(name: "near", value: near)) }
    return items
  }
}

public final class WhereToWatchClient: Sendable {
  private let configuration: MetadataConfiguration
  private let client: MetadataHTTPClient
  private let cache: MetadataCache

  /// The worker keeps a day; an hour here is enough not to ask twice on one evening.
  private static let ttl: TimeInterval = 60 * 60
  private static let providersTTL: TimeInterval = 60 * 60 * 24
  /// Bumped when the worker's answer changes shape or order, so neither this cache, URLCache
  /// nor the worker's edge cache serves the old one (2: Russian services first, own logos;
  /// 3: Sasha's marks for every Russian service, Rutube and VK Видео in the list;
  /// 4: TVOE by name and year for titles newer than our cards).
  private static let version = URLQueryItem(name: "v", value: "4")

  public init(configuration: MetadataConfiguration,
              client: MetadataHTTPClient = MetadataHTTPClient(),
              cache: MetadataCache = MetadataCache()) {
    self.configuration = configuration
    self.client = client
    self.cache = cache
  }

  public var isConfigured: Bool { configuration.isConfigured }

  /// Nil when the worker could not be asked; empty when nobody has the title there.
  public func offers(_ query: WatchQuery) async -> [WatchOffer]? {
    guard query.isAskable, let url = url("v1/watch", query.items() + [Self.version]) else { return nil }
    let key = "watch/\(Self.version.value ?? "")/" + query.items().map { "\($0.name)=\($0.value ?? "")" }.joined(separator: "&")
    let entry = await cache.deduped(key: key, ttl: Self.ttl) { [client] in
      (try? await client.getData(url: url)).map { MetadataCache.Entry(payload: $0) }
    }
    guard let entry, let body = try? client.decode(OffersDTO.self, from: entry.payload) else { return nil }
    return body.offers
  }

  /// The services to tick in Settings for `country` (`ALL`: the viewer's own country,
  /// Russia, the US, Britain, Germany).
  public func providers(country: String, near: String?) async -> [WatchProvider] {
    var items = [URLQueryItem(name: "country", value: country)]
    if let near { items.append(URLQueryItem(name: "near", value: near)) }
    guard let url = url("v1/watch/providers", items + [Self.version]) else { return [] }
    let entry = await cache.deduped(key: "watch-providers/\(Self.version.value ?? "")/\(country)/\(near ?? "")", ttl: Self.providersTTL) { [client] in
      (try? await client.getData(url: url)).map { MetadataCache.Entry(payload: $0) }
    }
    guard let entry, let body = try? client.decode(ProvidersDTO.self, from: entry.payload) else { return [] }
    return body.providers
  }

  /// Search buttons for services whose uploads no catalogue lists: Rutube and VK Видео,
  /// searched by the title as the viewer knows it (Sasha, 2026-11-29). Ids match the
  /// worker's provider list, so unticking them in Settings hides them.
  public func searchOffers(title: String, year: Int?) -> [WatchOffer] {
    let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return [] }
    let query = year.map { "\(text) \($0)" } ?? text
    func link(_ base: String, _ name: String) -> URL? {
      guard var components = URLComponents(string: base) else { return nil }
      components.queryItems = [URLQueryItem(name: name, value: query)]
      return components.url
    }
    func logo(_ key: String) -> URL? { url("v1/watch/logo/\(key).png", []) }
    return [
      WatchOffer(provider: WatchProvider(id: "rutube", name: "Rutube", logo: logo("rutube")),
                 kinds: [.search], countries: ["RU"], url: link("https://rutube.ru/search/", "query")),
      WatchOffer(provider: WatchProvider(id: "vkvideo", name: "VK Видео", logo: logo("vkvideo")),
                 kinds: [.search], countries: ["RU"], url: link("https://vk.com/video", "q")),
    ]
  }

  private func url(_ path: String, _ items: [URLQueryItem]) -> URL? {
    guard let base = configuration.proxyBaseURL,
          var components = URLComponents(url: base.appending(path: path), resolvingAgainstBaseURL: false) else {
      return nil
    }
    components.queryItems = items.isEmpty ? nil : items
    return components.url
  }

  struct OffersDTO: Decodable {
    let offers: [WatchOffer]
  }

  struct ProvidersDTO: Decodable {
    let providers: [WatchProvider]
  }
}

public extension Array where Element == WatchOffer {
  /// Without the services the viewer unticked. A service not in their list stays: a new one
  /// is on until they say otherwise (Sasha: «по умолчанию все выбраны»).
  func excluding(_ hidden: Set<String>) -> [WatchOffer] {
    hidden.isEmpty ? self : filter { !hidden.contains($0.provider.id) }
  }
}
