import Foundation
import OSLog
import PiraticLogging

/// `GET /v2/title/by/kinopub/{id}` — one card instead of the app's own TMDB calls.
///
/// The body is the page's title: billing, images, seasons, episodes. Identity
/// hints (imdb, kinopoisk, names, year, runtime) go on the query so a cold id
/// can still match. A 404 means the worker has no card and could not match.
/// Not cached here: the comparison on the detail page is measuring this call,
/// and the worker already keeps the answer for 60 seconds.
public final class TitleCardSource: MetadataSource, Sendable {
  public let id: MetadataSourceID = .titleCard
  public var isConfigured: Bool { configuration.isConfigured }

  private let configuration: MetadataConfiguration
  private let client: MetadataHTTPClient

  public init(configuration: MetadataConfiguration, client: MetadataHTTPClient = MetadataHTTPClient()) {
    self.configuration = configuration
    self.client = client
  }

  public func titleMetadata(for identity: MediaIdentity) async throws -> TitleMetadata? {
    guard identity.kinopubId > 0 else { return nil }
    guard let url = makeURL(for: identity) else {
      return TitleMetadata()
    }
    let started = ContinuousClock().now
    do {
      let data = try await client.getData(url: url)
      let elapsed = MetadataTiming.milliseconds(since: started)
      let card = try client.decode(TitleCardDTO.self, from: data)
      var meta = Self.map(card, proxyBase: configuration.proxyBaseURL)
      let body = String(data: data.prefix(8_192), encoding: .utf8) ?? ""
      meta.debugLog = [SourceDebugEntry(
        source: .titleCard,
        endpoint: "v2/title",
        url: url.absoluteString,
        proxied: true,
        succeeded: true,
        responseBody: body,
        elapsedMilliseconds: elapsed
      )]
      return meta
    } catch MetadataError.httpStatus(404) {
      var meta = TitleMetadata()
      meta.attribution.insert(.titleCard)
      meta.debugLog = [SourceDebugEntry(
        source: .titleCard,
        endpoint: "v2/title",
        url: url.absoluteString,
        proxied: true,
        succeeded: false,
        responseBody: "404 — no card for kinopub \(identity.kinopubId)",
        elapsedMilliseconds: MetadataTiming.milliseconds(since: started)
      )]
      return meta
    } catch {
      Logger.metadata.error("Title card \(identity.kinopubId) failed: \(error.localizedDescription)")
      var meta = TitleMetadata()
      meta.debugLog = [SourceDebugEntry(
        source: .titleCard,
        endpoint: "v2/title",
        url: url.absoluteString,
        proxied: true,
        succeeded: false,
        responseBody: error.localizedDescription,
        elapsedMilliseconds: MetadataTiming.milliseconds(since: started)
      )]
      return meta
    }
  }

  /// The ids the worker stores for a title. By kino.pub id alone: no hints, so asking
  /// never makes the worker match a title it has not seen. Nil when it has no card.
  public func linkedIDs(kinopubID: Int) async -> (imdb: String?, tmdb: String?)? {
    guard let base = configuration.proxyBaseURL else { return nil }
    let url = base.appendingPathComponent("v2/title/by/kinopub/\(kinopubID)")
    do {
      return try Self.linkedIDs(from: try await client.getData(url: url), client: client)
    } catch MetadataError.httpStatus(404) {
      return nil
    } catch {
      Logger.metadata.error("Linked ids \(kinopubID) failed: \(error.localizedDescription)")
      return nil
    }
  }

  /// MyShows' id for the title, as the worker holds it. Nil when it has no card or none.
  public func linkedMyShowsID(kinopubID: Int) async -> Int? {
    guard let base = configuration.proxyBaseURL else { return nil }
    let url = base.appendingPathComponent("v2/title/by/kinopub/\(kinopubID)")
    guard let data = try? await client.getData(url: url),
          let card = try? client.decode(TitleCardIDsOnly.self, from: data) else { return nil }
    return card.ids?.myshows?.value.flatMap { $0 > 0 ? $0 : nil }
  }

  /// IMDb by each season's episodes, from the worker's card (its episodes carry the IMDb
  /// datasets' numbers) — for the season Info tab when the page is not drawn from the card.
  public func seasonIMDb(kinopubID: Int) async -> [Int: SeasonIMDb] {
    guard let base = configuration.proxyBaseURL else { return [:] }
    let url = base.appendingPathComponent("v2/title/by/kinopub/\(kinopubID)")
    guard let data = try? await client.getData(url: url),
          let card = try? client.decode(TitleCardSeasonsOnly.self, from: data) else { return [:] }
    return Self.seasonIMDb(card.seasons ?? [])
  }

  static func seasonIMDb(_ seasons: [TitleCardSeason]) -> [Int: SeasonIMDb] {
    var out: [Int: SeasonIMDb] = [:]
    for season in seasons {
      guard let number = season.number,
            case let (rating?, votes?) = imdbByEpisodes(season.episodes ?? []) else { continue }
      out[number] = SeasonIMDb(rating: rating, votes: votes)
    }
    return out
  }

  /// The ids alone: the rest of the card must not be able to fail this lookup.
  static func linkedIDs(from data: Data, client: MetadataHTTPClient) throws -> (imdb: String?, tmdb: String?) {
    let ids = try client.decode(TitleCardIDsOnly.self, from: data).ids
    return (nonEmpty(ids?.imdb), nonEmpty(ids?.tmdb))
  }

  func makeURL(for identity: MediaIdentity) -> URL? {
    guard let base = configuration.proxyBaseURL else { return nil }
    let root = base.absoluteString.hasSuffix("/")
      ? String(base.absoluteString.dropLast())
      : base.absoluteString
    guard var components = URLComponents(string: "\(root)/v2/title/by/kinopub/\(identity.kinopubId)") else {
      return nil
    }
    var items: [URLQueryItem] = []
    if let imdb = identity.imdb, !imdb.isEmpty {
      items.append(URLQueryItem(name: "imdb", value: imdb))
    }
    if let kinopoisk = identity.kinopoisk, kinopoisk > 0 {
      items.append(URLQueryItem(name: "kinopoisk", value: String(kinopoisk)))
    }
    if identity.year > 0 {
      items.append(URLQueryItem(name: "year", value: String(identity.year)))
    }
    if !identity.title.isEmpty {
      items.append(URLQueryItem(name: "name_ru", value: identity.title))
    }
    if !identity.originalTitle.isEmpty {
      items.append(URLQueryItem(name: "name_original", value: identity.originalTitle))
    }
    if let runtime = identity.runtimeMinutes, runtime > 0 {
      items.append(URLQueryItem(name: "runtime", value: String(runtime)))
    }
    items.append(URLQueryItem(name: "type", value: identity.isSeries ? "show" : "movie"))
    components.queryItems = items
    return components.url
  }

  static func map(_ card: TitleCardDTO, proxyBase: URL?) -> TitleMetadata {
    var meta = TitleMetadata()
    meta.attribution.insert(.titleCard)
    meta.language = "ru"
    meta.status = card.status
    meta.inProduction = card.status == "Returning Series"
    meta.tagline = nonEmpty(card.taglineRu)
    meta.overview = nonEmpty(card.synopsisRu)
    meta.tmdbId = tmdbNumericID(card.ids?.tmdb)
    meta.kinopoiskID = card.ids?.kinopoisk.flatMap(Int.init)
    if let rating = card.ratings?.tmdb, let value = rating.value?.value, value > 0 {
      meta.tmdbRating = value
      meta.tmdbVotes = (rating.votes ?? 0) > 0 ? rating.votes : nil
    }

    let images = card.images ?? []
    let logo = pick(images, kind: "logo", season: nil, languages: ["ru", "en", nil])
    meta.titleLogoLanguage = logo?.lang
    meta.pictureColors = card.colors?.byKind ?? [:]
    meta.artwork = Artwork(
      titleLogo: TMDBImageURL.proxied(logo?.url, proxyBase: proxyBase),
      poster: TMDBImageURL.proxied(
        pick(images, kind: "poster", season: nil, languages: ["ru", "en", nil])?.url,
        proxyBase: proxyBase
      ),
      backdrop: TMDBImageURL.proxied(
        pick(images, kind: "backdrop", season: nil, languages: [nil, "ru", "en"])?.url,
        proxyBase: proxyBase
      )
    )
    meta.stills = images.compactMap { image in
      guard image.kind == "still", image.personId == nil else { return nil }
      guard let url = TMDBImageURL.proxied(image.url, proxyBase: proxyBase) else { return nil }
      return StillImage(url: url, source: "TMDB")
    }

    meta.productionCompanies = (card.networks ?? []).compactMap { network in
      guard let name = nonEmpty(network.name) else { return nil }
      return ProductionCompany(
        name: name,
        logoURL: TMDBImageURL.proxied(network.logoUrl, proxyBase: proxyBase),
        originCountry: network.originCountry
      )
    }

    var cast: [CastMember] = []
    for section in ["star", "regular"] {
      for person in card.billing?[section] ?? [] {
        if let member = mapPerson(person, department: "Acting", order: cast.count,
                                  images: images, proxyBase: proxyBase) {
          cast.append(member)
        }
      }
    }
    meta.cast = cast

    var crew: [CastMember] = []
    for section in ["director", "writer"] {
      for person in card.billing?[section] ?? [] {
        let department = section == "director" ? "Directing" : "Writing"
        if let member = mapPerson(person, department: department, order: crew.count,
                                  images: images, proxyBase: proxyBase) {
          crew.append(member)
        }
      }
    }
    meta.crew = crew

    var summaries: [SeasonSummary] = []
    var schedule: [Int: [EpisodeSchedule]] = [:]
    var allEpisodes: [EpisodeSchedule] = []
    for season in card.seasons ?? [] {
      guard let number = season.number else { continue }
      let poster = season.poster
        ?? pick(images, kind: "poster", season: number, languages: ["ru", "en", nil])?.url
      summaries.append(SeasonSummary(
        seasonNumber: number,
        name: nonEmpty(season.name),
        episodeCount: season.episodeCount,
        airDate: TMDBSource.parseDate(season.airDate),
        poster: TMDBImageURL.proxied(poster, proxyBase: proxyBase)
      ))

      let episodes = (season.episodes ?? []).flatMap { episode in
        schedules(episode, season: number, proxyBase: proxyBase)
      }
      if !episodes.isEmpty {
        schedule[number] = episodes
        allEpisodes.append(contentsOf: episodes)
      }
    }
    meta.seasonSummaries = summaries
    meta.seasonIMDb = seasonIMDb(card.seasons ?? [])
    meta.schedule = schedule
    let numbered = summaries.filter { $0.seasonNumber > 0 }
    meta.numberOfSeasons = numbered.isEmpty ? nil : numbered.count
    let counted = numbered.compactMap(\.episodeCount).reduce(0, +)
    meta.numberOfEpisodes = counted > 0 ? counted : nil
    let aired = summaries.compactMap(\.airDate)
    let ended = (card.seasons ?? []).compactMap { TMDBSource.parseDate($0.endDate) }
    meta.firstAirDate = aired.min()
    meta.lastAirDate = (aired + ended).max()

    let unique = Dictionary(
      allEpisodes.map { ("\($0.seasonNumber):\($0.episodeNumber)", $0) },
      uniquingKeysWith: { first, _ in first }
    ).values
    let dated = unique.filter { $0.airDate != nil }.sorted { lhs, rhs in
      let left = lhs.airDate ?? .distantPast
      let right = rhs.airDate ?? .distantPast
      if left != right { return left < right }
      if lhs.seasonNumber != rhs.seasonNumber { return lhs.seasonNumber < rhs.seasonNumber }
      return lhs.episodeNumber < rhs.episodeNumber
    }
    if let next = dated.first(where: \.isUpcoming) {
      meta.nextEpisode = EpisodeRef(seasonNumber: next.seasonNumber, episodeNumber: next.episodeNumber,
                                    name: next.name, airDate: next.airDate)
    }
    if let last = dated.last(where: { !$0.isUpcoming }) {
      meta.lastEpisode = EpisodeRef(seasonNumber: last.seasonNumber, episodeNumber: last.episodeNumber,
                                   name: last.name, airDate: last.airDate)
    }
    return meta
  }

  /// IMDb rates no season, only episodes: the season's line is their average weighted by
  /// votes, with every episode's votes summed (Sasha, 2026-12-01). Nil without rated episodes.
  static func imdbByEpisodes(_ episodes: [TitleCardEpisode]) -> (Double?, Int?) {
    var votes = 0
    var weighted = 0.0
    for episode in episodes {
      guard let value = episode.imdbValue?.value, value > 0, value <= 10,
            let count = episode.imdbVotes?.int, count > 0 else { continue }
      votes += count
      weighted += value * Double(count)
    }
    guard votes > 0 else { return (nil, nil) }
    return ((weighted / Double(votes) * 10).rounded() / 10, votes)
  }

  /// Russian and English titles are two rows of the same slot, so the episode grid
  /// can match either language the way the per-season TMDB fetches did.
  private static func schedules(_ episode: TitleCardEpisode, season: Int, proxyBase: URL?) -> [EpisodeSchedule] {
    guard let number = episode.number else { return [] }
    let air = TMDBSource.parseDate(episode.airDate)
    let still = TMDBImageURL.proxied(episode.still, proxyBase: proxyBase)
    let votes = (episode.tmdbVotes ?? 0) > 0 ? episode.tmdbVotes : nil
    let rating = (episode.tmdbValue?.value ?? 0) > 0 ? episode.tmdbValue?.value : nil
    func positive(_ value: Double?) -> Double? { value.flatMap { $0 > 0 ? $0 : nil } }
    func positiveCount(_ value: Int?) -> Int? { value.flatMap { $0 > 0 ? $0 : nil } }
    func row(_ name: String?) -> EpisodeSchedule {
      var row = EpisodeSchedule(
        episodeNumber: number,
        seasonNumber: season,
        name: nonEmpty(name),
        airDate: air,
        runtime: episode.runtimeMin,
        still: still,
        voteAverage: rating,
        voteCount: votes,
        isSeasonFinale: episode.seasonFinale?.value == true
      )
      row.imdbRating = positive(episode.imdbValue?.value)
      row.imdbVotes = row.imdbRating == nil ? nil : positiveCount(episode.imdbVotes?.int)
      row.soapRating = positive(episode.soapValue?.value)
      row.soapVotes = row.soapRating == nil ? nil : positiveCount(episode.soapVotes?.int)
      row.soapComments = positiveCount(episode.soapComments?.int)
      return row
    }
    var rows = [row(episode.nameRu)]
    if let en = nonEmpty(episode.nameEn), en != nonEmpty(episode.nameRu) {
      rows.append(row(en))
    }
    return rows
  }

  private static func mapPerson(_ person: TitleCardPerson, department: String, order: Int,
                                images: [TitleCardImage], proxyBase: URL?) -> CastMember? {
    let ru = nonEmpty(person.nameRu)
    let en = nonEmpty(person.nameEn)
    guard let name = ru ?? en else { return nil }
    return CastMember(
      name: name,
      localizedName: ru == nil ? nil : en,
      character: nonEmpty(person.character) ?? nonEmpty(person.job),
      photo: personPhoto(person, images: images, proxyBase: proxyBase),
      department: department,
      tmdbPersonId: person.personId,
      episodeCount: person.episodeCount,
      order: order
    )
  }

  /// Billing `profile_url` first; when it is missing or a tiny Kinopoisk file, take
  /// the widest `images[]` face for that `person_id` (TMDB before Kinopoisk).
  private static func personPhoto(_ person: TitleCardPerson, images: [TitleCardImage],
                                  proxyBase: URL?) -> URL? {
    let billed = TMDBImageURL.proxied(person.profileUrl, proxyBase: proxyBase)
    guard PersonPhoto.needsUpgrade(billed), let personId = person.personId else {
      return billed
    }
    let faces = images.filter { $0.kind == "photo" && $0.personId == personId }
    guard !faces.isEmpty else { return billed }
    let rank = ["tmdb": 0, "tvoe": 1, "card": 2, "kinopoisk": 3]
    let best = faces.max { lhs, rhs in
      let left = rank[lhs.source ?? ""] ?? 9
      let right = rank[rhs.source ?? ""] ?? 9
      if left != right { return left > right }
      return (lhs.width ?? 0) < (rhs.width ?? 0)
    }
    let fromImages = TMDBImageURL.proxied(best?.url, proxyBase: proxyBase)
    return PersonPhoto.picking(existing: billed, candidate: fromImages)
  }

  /// Same language first. A wider file wins inside that language; `tvoe`, then
  /// Kinopoisk, then TMDB. Season posters stay off the hero (`season != nil`).
  private static func pick(_ images: [TitleCardImage], kind: String, season: Int?,
                           languages: [String?]) -> TitleCardImage? {
    let pool = images.filter { image in
      image.kind == kind && image.personId == nil && image.episode == nil && image.season == season
    }
    let rank = ["tvoe": 0, "kinopoisk": 1, "tmdb": 2, "card": 3]
    for language in languages {
      let group = pool.filter { $0.lang == language }
      if let best = group.max(by: { lhs, rhs in
        let left = rank[lhs.source ?? ""] ?? 9
        let right = rank[rhs.source ?? ""] ?? 9
        if left != right { return left > right }
        return (lhs.width ?? 0) < (rhs.width ?? 0)
      }) {
        return best
      }
    }
    return nil
  }

  static func tmdbNumericID(_ raw: String?) -> Int? {
    guard let raw, !raw.isEmpty else { return nil }
    let tail = raw.split(separator: "/").last.map(String.init) ?? raw
    return Int(tail)
  }

  private static func nonEmpty(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }
}

// MARK: - Wire

/// A JSON number that arrives as `9` or `8.356`. `JSONDecoder` will not coerce one into the other.
/// true / false, or 1 / 0 as D1 stores a flag.
struct FlexibleBool: Decodable, Sendable {
  let value: Bool

  init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if let bool = try? container.decode(Bool.self) {
      value = bool
      return
    }
    value = try container.decode(Int.self) != 0
  }
}

/// An optional score or count from the worker: a number, a numeric string, or anything
/// else as nil. Never throws, so one odd field cannot fail the whole title card.
struct LenientNumber: Decodable, Sendable {
  let double: Double?
  var int: Int? { double.flatMap { $0.isFinite ? Int(exactly: $0.rounded()) : nil } }
  var value: Double? { double }

  init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if let number = try? container.decode(Double.self) {
      double = number
    } else if let string = try? container.decode(String.self) {
      double = Double(string.trimmingCharacters(in: .whitespaces))
    } else {
      double = nil
    }
  }
}

struct FlexibleDouble: Decodable {
  let value: Double

  init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if let double = try? container.decode(Double.self) {
      value = double
      return
    }
    value = Double(try container.decode(Int.self))
  }
}

struct TitleCardDTO: Decodable, Sendable {
  var kinopubId: Int?
  var type: String?
  var title: TitleCardNames?
  var year: Int?
  var status: String?
  var taglineRu: String?
  var synopsisRu: String?
  var ids: TitleCardIDs?
  var ratings: TitleCardRatings?
  var billing: [String: [TitleCardPerson]]?
  var images: [TitleCardImage]?
  var networks: [TitleCardNetwork]?
  var seasons: [TitleCardSeason]?
  /// kind → language → `tl,tr,bl,br` (worker src/imagecolors.js).
  var colors: TitleCardColors?

  enum CodingKeys: String, CodingKey {
    case kinopubId = "kinopub_id"
    case type, title, year, status
    case taglineRu = "tagline_ru"
    case synopsisRu = "synopsis_ru"
    case ids, ratings, billing, images, networks, seasons, colors
  }
}

/// `colors` on the card, read leniently: a shape this build does not know is no colours,
/// never a card that fails to decode.
struct TitleCardColors: Decodable, Sendable {
  var byKind: [String: [String: String]]

  init(from decoder: Decoder) throws {
    byKind = (try? decoder.singleValueContainer().decode([String: [String: String]].self)) ?? [:]
  }
}

struct TitleCardNames: Decodable, Sendable {
  var ru: String?
  var original: String?
}

/// The seasons alone (with their episodes' scores), for `seasonIMDb(kinopubID:)`.
struct TitleCardSeasonsOnly: Decodable, Sendable {
  var seasons: [TitleCardSeason]?
}

struct TitleCardIDsOnly: Decodable, Sendable {
  var ids: TitleCardIDs?
}

struct TitleCardIDs: Decodable, Sendable {
  var imdb: String?
  var tmdb: String?
  var kinopoisk: String?
  /// MyShows' show id, `"101354"`: found for titles MyShows cannot look up by a
  /// Kinopoisk or IMDb id (an anime with neither).
  var myshows: FlexibleID?
}

/// An id that arrives as `101354` or `"101354"`; anything else reads as no id rather
/// than failing the card.
struct FlexibleID: Decodable, Sendable {
  let value: Int?

  init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if let number = try? container.decode(Int.self) {
      value = number
    } else if let text = try? container.decode(String.self) {
      value = Int(text.trimmingCharacters(in: .whitespaces))
    } else {
      value = nil
    }
  }
}

struct TitleCardRatings: Decodable, Sendable {
  var tmdb: TitleCardScore?
}

struct TitleCardScore: Decodable, Sendable {
  var value: FlexibleDouble?
  var votes: Int?
}

struct TitleCardPerson: Decodable, Sendable {
  var personId: Int?
  var nameRu: String?
  var nameEn: String?
  var character: String?
  var job: String?
  var episodeCount: Int?
  var profileUrl: String?

  enum CodingKeys: String, CodingKey {
    case personId = "person_id"
    case nameRu = "name_ru"
    case nameEn = "name_en"
    case character, job
    case episodeCount = "episode_count"
    case profileUrl = "profile_url"
  }
}

struct TitleCardImage: Decodable, Sendable {
  var kind: String?
  var lang: String?
  var url: String?
  var source: String?
  var width: Int?
  var personId: Int?
  var season: Int?
  var episode: Int?

  enum CodingKeys: String, CodingKey {
    case kind, lang, url, source, width
    case personId = "person_id"
    case season, episode
  }
}

struct TitleCardNetwork: Decodable, Sendable {
  var name: String?
  var logoUrl: String?
  var originCountry: String?

  enum CodingKeys: String, CodingKey {
    case name
    case logoUrl = "logo_url"
    case originCountry = "origin_country"
  }
}

struct TitleCardSeason: Decodable, Sendable {
  var number: Int?
  var name: String?
  var episodeCount: Int?
  var airDate: String?
  var endDate: String?
  var poster: String?
  var episodes: [TitleCardEpisode]?

  enum CodingKeys: String, CodingKey {
    case number, name, poster, episodes
    case episodeCount = "episode_count"
    case airDate = "air_date"
    case endDate = "end_date"
  }
}

struct TitleCardEpisode: Decodable, Sendable {
  var number: Int?
  var nameRu: String?
  var nameEn: String?
  var runtimeMin: Int?
  var airDate: String?
  var still: String?
  var tmdbValue: FlexibleDouble?
  var tmdbVotes: Int?
  /// IMDb's datasets in D1 (worker src/card.js `withScores`) and soap4.me's stored list
  /// (`soap4me_episode`). Lenient: a score of the wrong type is dropped, not the card.
  var imdbValue: LenientNumber?
  var imdbVotes: LenientNumber?
  var soapValue: LenientNumber?
  var soapVotes: LenientNumber?
  var soapComments: LenientNumber?
  /// The worker sends 0 / 1 (D1 integer), not a JSON bool: one strict field failed the card.
  var seasonFinale: FlexibleBool?

  enum CodingKeys: String, CodingKey {
    case number, still
    case nameRu = "name_ru"
    case nameEn = "name_en"
    case runtimeMin = "runtime_min"
    case airDate = "air_date"
    case tmdbValue = "tmdb_value"
    case tmdbVotes = "tmdb_votes"
    case imdbValue = "imdb_value"
    case imdbVotes = "imdb_votes"
    case soapValue = "soap_value"
    case soapVotes = "soap_votes"
    case soapComments = "soap_comments"
    case seasonFinale = "season_finale"
  }
}
