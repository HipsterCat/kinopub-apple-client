import Foundation

/// What the title page's «Награды и фестивали» row and «Подробности» cards read, through
/// our worker (Sasha, 2026-11-29):
///   - `GET /v1/awards/by/imdb/{tt}?kinopoisk={id}` — IMDb's and Kinopoisk's awards glued
///     without doubles (Wikidata when IMDb is down); `/by/kinopoisk/{id}` without an IMDb id;
///   - `GET /v1/parents/by/imdb/{tt}` — IMDb's Parents Guide and age certificates;
///   - `GET /v1/dtdd/by/imdb/{tt}` — Does the Dog Die?'s topics (503 until the worker has
///     its key: then simply nothing);
///   - `GET /v1/commonsense/by/imdb/{tt}` — Common Sense Media's age and 0…5 scales from
///     its own site, so the age card has them without a Plex sign-in (Plex's copy, when
///     there is one, merges in as the richer of the two);
///   - `GET /v1/boxoffice?imdb=…&kinopoisk=…` — budget and grosses for the «Кассовые сборы»
///     card (IMDb / Box Office Mojo, Kinopoisk). Films only.
/// Each kept a day here; the worker keeps them 30 days.
public final class AdvisorySource: MetadataSource, Sendable {
  public let id: MetadataSourceID = .advisory

  public var isConfigured: Bool { configuration.proxyBaseURL != nil }

  private let configuration: MetadataConfiguration
  private let client: MetadataHTTPClient
  private let cache: MetadataCache

  private static let ttl: TimeInterval = 60 * 60 * 24

  public init(configuration: MetadataConfiguration,
              client: MetadataHTTPClient = MetadataHTTPClient(),
              cache: MetadataCache = MetadataCache()) {
    self.configuration = configuration
    self.client = client
    self.cache = cache
  }

  public func titleMetadata(for identity: MediaIdentity) async throws -> TitleMetadata? {
    guard let base = configuration.proxyBaseURL else { throw MetadataError.notConfigured }
    let imdb = identity.imdb.flatMap { $0.hasPrefix("tt") ? $0 : nil }
    let kinopoisk = identity.kinopoisk.flatMap { $0 > 0 ? $0 : nil }
    async let awards = load(base, Self.awardsPath(imdb: imdb, kinopoisk: kinopoisk), endpoint: "awards")
    async let guide = load(base, imdb.map { "v1/parents/by/imdb/\($0)" }, endpoint: "parents")
    async let dtdd = load(base, imdb.map { "v1/dtdd/by/imdb/\($0)" }, endpoint: "dtdd")
    async let csm = load(base, imdb.map { "v1/commonsense/by/imdb/\($0)" }, endpoint: "commonsense")
    async let money = load(base, identity.isSeries ? nil : Self.boxOfficePath(imdb: imdb, kinopoisk: kinopoisk),
                           endpoint: "boxoffice")
    let (a, g, d, c, m) = await (awards, guide, dtdd, csm, money)
    let answers = [a, g, d, c, m]

    var meta = TitleMetadata()
    meta.attribution.insert(.advisory)
    meta.debugLog = answers.compactMap { $0?.debug }
    if let data = answers[0]?.data, let dto = try? client.decode(AwardsDTO.self, from: data) {
      meta.awards = Self.awards(dto)
    }
    if let data = answers[1]?.data, let dto = try? client.decode(ParentsGuideDTO.self, from: data) {
      let guide = Self.parentsGuide(dto)
      meta.parentsGuide = guide.isEmpty ? nil : guide
    }
    if let data = answers[2]?.data, let dto = try? client.decode(DTDDDTO.self, from: data) {
      let warnings = Self.contentWarnings(dto)
      meta.contentWarnings = warnings.topics.isEmpty ? nil : warnings
    }
    if let data = answers[3]?.data, let dto = try? client.decode(CommonSenseDTO.self, from: data) {
      meta.commonSense = Self.commonSense(dto)
    }
    if let data = answers[4]?.data, let dto = try? client.decode(BoxOfficeDTO.self, from: data) {
      meta.boxOffice = Self.boxOffice(dto)
    }
    return meta
  }

  /// Kinopoisk's and IMDb's awards glued by the worker (IMDb first when there is an id:
  /// Kinopoisk lists only ~15 big prizes; Sasha, 2026-11-30).
  static func awardsPath(imdb: String?, kinopoisk: Int?) -> String? {
    if let imdb { return "v1/awards/by/imdb/\(imdb)" + (kinopoisk.map { "?kinopoisk=\($0)" } ?? "") }
    return kinopoisk.map { "v1/awards/by/kinopoisk/\($0)" }
  }

  static func boxOfficePath(imdb: String?, kinopoisk: Int?) -> String? {
    let query = [imdb.map { "imdb=\($0)" }, kinopoisk.map { "kinopoisk=\($0)" }].compactMap { $0 }
    return query.isEmpty ? nil : "v1/boxoffice?" + query.joined(separator: "&")
  }

  /// `base` + `path`, with anything after `?` kept as the query: `appending(path:)` alone
  /// percent-encodes the `?` into the path (`/v1/boxoffice%3Fimdb=…`, a 404).
  static func url(_ base: URL, _ path: String) -> URL {
    let parts = path.split(separator: "?", maxSplits: 1)
    let url = base.appending(path: String(parts[0]))
    guard parts.count == 2, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
    components.percentEncodedQuery = String(parts[1])
    return components.url ?? url
  }

  private struct Answer: Sendable {
    let data: Data?
    let debug: SourceDebugEntry
  }

  private func load(_ base: URL, _ path: String?, endpoint: String) async -> Answer? {
    guard let path else { return nil }
    let url = Self.url(base, path)
    let start = ContinuousClock().now
    // advisory3: builds before the query fix kept /v1/boxoffice's 404 as a day-long miss.
    let entry = await cache.deduped(key: "advisory3/\(path)", ttl: Self.ttl, serveStale: true) { [client] in
      do {
        return MetadataCache.Entry(payload: try await client.getData(url: url))
      } catch MetadataError.httpStatus(404) {
        return MetadataCache.Entry(payload: Data(), isNegative: true)
      } catch {
        // 503 (no key yet), 429, 502: not kept, asked again next time.
        return nil
      }
    }
    let ok = entry.map { !$0.isNegative } ?? false
    let debug = SourceDebugEntry(
      source: .advisory, endpoint: endpoint, url: url.absoluteString, proxied: true, succeeded: ok,
      responseBody: ok ? String(data: entry!.payload, encoding: .utf8) ?? "" :
        (entry == nil ? "No answer (network, quota or no key on the worker)." : "Nothing for this title."),
      elapsedMilliseconds: MetadataTiming.milliseconds(since: start))
    return Answer(data: ok ? entry?.payload : nil, debug: debug)
  }

  // MARK: - Mapping

  static func awards(_ dto: AwardsDTO) -> [Award] {
    dto.items.map {
      Award(name: $0.name, nominationName: $0.category, year: $0.year, won: $0.won,
            logo: $0.logo.flatMap(URL.init(string:)), persons: $0.persons ?? [], major: $0.major ?? true)
    }
  }

  static func parentsGuide(_ dto: ParentsGuideDTO) -> ParentsGuide {
    let categories = dto.categories.compactMap { entry -> ParentsGuide.Category? in
      guard let kind = ParentsGuide.Kind(rawValue: entry.id) else { return nil }
      let severity = entry.severity.map { min(max($0, 0), ParentsGuide.maxSeverity) }
      return ParentsGuide.Category(kind: kind, severity: entry.votes > 0 ? severity : nil, votes: entry.votes)
    }
    return ParentsGuide(categories: categories, certificates: dto.certificates ?? [:])
  }

  static func contentWarnings(_ dto: DTDDDTO) -> ContentWarnings {
    let topics = dto.topics.map {
      ContentWarnings.Topic(id: $0.id, name: $0.name, nameRu: $0.nameRu, yes: $0.yes, no: $0.no, comments: $0.comments ?? 0,
                            severity: $0.severity?.level, severityLevels: $0.severity?.of,
                            severityLabel: $0.severity?.label, group: $0.group, category: $0.category)
    }
    return ContentWarnings(topics: topics, url: dto.url.flatMap(URL.init(string:)))
  }

  static func boxOffice(_ dto: BoxOfficeDTO) -> BoxOffice? {
    func money(_ m: BoxOfficeDTO.Money?) -> BoxOffice.Money? {
      guard let m, m.amount > 0 else { return nil }
      return BoxOffice.Money(m.amount, m.currency ?? "USD")
    }
    let result = BoxOffice(budget: money(dto.budget), worldwide: money(dto.worldwide), domestic: money(dto.domestic),
                           international: money(dto.international), opening: money(dto.opening),
                           openingDate: dto.openingDate, russia: money(dto.russia), marketing: money(dto.marketing),
                           sources: dto.sources ?? [])
    return result.hasGross || result.budget != nil ? result : nil
  }

  static func commonSense(_ dto: CommonSenseDTO) -> CommonSenseMedia? {
    let topics = (dto.topics ?? []).map {
      CommonSenseMedia.Topic(label: $0.label, rating: Double(min(max($0.rating, 0), 5)),
                             isPositive: $0.positive ?? false, text: $0.text)
    }
    let review = CommonSenseMedia(age: dto.age, stars: dto.stars.map(Double.init), parentsAge: nil, kidsAge: nil,
                                  oneLiner: dto.oneLiner, parentsNeedToKnow: dto.parentsNeedToKnow, anyGood: nil,
                                  topics: topics, talkingPoints: dto.talkingPoints ?? [])
    return review.isEmpty ? nil : review
  }
}

struct BoxOfficeDTO: Decodable, Sendable {
  struct Money: Decodable, Sendable {
    let amount: Int
    let currency: String?
  }
  let budget: Money?
  let worldwide: Money?
  let domestic: Money?
  let international: Money?
  let opening: Money?
  let openingDate: String?
  let russia: Money?
  let marketing: Money?
  let sources: [String]?
}

struct CommonSenseDTO: Decodable, Sendable {
  struct Topic: Decodable, Sendable {
    let id: String
    let label: String
    let rating: Int
    let positive: Bool?
    let text: String?
  }
  let age: Int?
  let stars: Int?
  let oneLiner: String?
  let parentsNeedToKnow: String?
  let topics: [Topic]?
  let talkingPoints: [String]?
}

struct AwardsDTO: Decodable, Sendable {
  struct Item: Decodable, Sendable {
    let name: String
    let logo: String?
    let won: Bool
    let category: String?
    let year: Int?
    let persons: [String]?
    let major: Bool?
  }
  let items: [Item]
}

struct ParentsGuideDTO: Decodable, Sendable {
  struct Category: Decodable, Sendable {
    let id: String
    let severity: Int?
    let votes: Int
  }
  let categories: [Category]
  let certificates: [String: String]?
}

struct DTDDDTO: Decodable, Sendable {
  struct Topic: Decodable, Sendable {
    struct Severity: Decodable, Sendable {
      let level: Int
      let of: Int
      let label: String?
    }
    let id: Int
    let name: String
    let nameRu: String?
    let yes: Int
    let no: Int
    let comments: Int?
    let severity: Severity?
    let category: String?
    let group: String?

    enum CodingKeys: String, CodingKey {
      case id, name, yes, no, comments, severity, category, group
      case nameRu = "name_ru"
    }
  }
  let topics: [Topic]
  let url: String?
}

// MARK: - Does the Dog Die? topic list

/// One of Does the Dog Die?'s topics as Settings lists it, for «Темы, которые меня волнуют».
public struct ContentTopic: Sendable, Hashable, Identifiable {
  public let id: Int
  public let name: String
  public let nameRu: String?
  /// DTDD's super-category ("Disturbing", "Violence"…), how Settings groups the list.
  public let group: String?
  public let category: String?

  public init(id: Int, name: String, nameRu: String?, group: String?, category: String?) {
    self.id = id
    self.name = name
    self.nameRu = nameRu
    self.group = group
    self.category = category
  }

  public func displayName(language: String?) -> String {
    if language?.hasPrefix("ru") == true, let nameRu { return nameRu }
    return name.prefix(1).uppercased() + name.dropFirst()
  }
}

/// `GET /v1/dtdd/topics` — every topic with its Russian name and group. Kept a day here.
public final class ContentTopicsClient: Sendable {
  private let configuration: MetadataConfiguration
  private let client: MetadataHTTPClient
  private let cache: MetadataCache
  private static let ttl: TimeInterval = 60 * 60 * 24

  public init(configuration: MetadataConfiguration,
              client: MetadataHTTPClient = MetadataHTTPClient(),
              cache: MetadataCache = MetadataCache()) {
    self.configuration = configuration
    self.client = client
    self.cache = cache
  }

  /// Nil when the worker could not be asked.
  public func topics() async -> [ContentTopic]? {
    guard let base = configuration.proxyBaseURL else { return nil }
    let url = base.appending(path: "v1/dtdd/topics")
    let entry = await cache.deduped(key: "dtdd/topics/2", ttl: Self.ttl, serveStale: true) { [client] in
      (try? await client.getData(url: url)).map { MetadataCache.Entry(payload: $0) }
    }
    guard let data = entry?.payload,
          let index = try? JSONDecoder().decode([String: ContentTopicDTO].self, from: data) else { return nil }
    return Self.topics(index)
  }

  static func topics(_ index: [String: ContentTopicDTO]) -> [ContentTopic] {
    index.compactMap { key, value -> ContentTopic? in
      guard let id = Int(key), let name = value.name, !name.isEmpty else { return nil }
      return ContentTopic(id: id, name: name, nameRu: value.nameRu, group: value.group, category: value.category)
    }
    .sorted { $0.id < $1.id }
  }
}

struct ContentTopicDTO: Decodable, Sendable {
  let name: String?
  let nameRu: String?
  let group: String?
  let category: String?

  enum CodingKeys: String, CodingKey {
    case name, group, category
    case nameRu = "name_ru"
  }
}
