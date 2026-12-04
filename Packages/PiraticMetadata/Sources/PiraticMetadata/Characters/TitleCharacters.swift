import Foundation

/// One character of an animated title: its own art and who voices it (Sasha, 2026-11-29:
/// «красиво у твдб есть чарактерс у мультиков (аниме) и их голоса снизу показывает кто
/// озвучивал»). From the worker's `GET /v1/characters` — MyAnimeList (Jikan) with
/// Shikimori's Russian names for anime, TheTVDB for the rest — or, when it has none, from
/// TMDB's voice cast. Provider sheet: docs/providers/characters.md.
public struct TitleCharacter: Sendable, Hashable, Identifiable {
  public let id: String
  /// The character's name as its source spells it (romaji / English).
  public let name: String
  /// The Russian name (Shikimori), when known.
  public var localizedName: String?
  /// The character's own art; nil where the source has none.
  public let image: URL?
  public let isMain: Bool
  /// Who voices it, the original-language voice first.
  public var voices: [VoiceCredit]

  public init(id: String, name: String, localizedName: String? = nil, image: URL? = nil,
              isMain: Bool = false, voices: [VoiceCredit] = []) {
    self.id = id
    self.name = name
    self.localizedName = localizedName
    self.image = image
    self.isMain = isMain
    self.voices = voices
  }

  public var voice: VoiceCredit? { voices.first }
}

/// A voice actor on a character.
public struct VoiceCredit: Sendable, Hashable {
  /// Latin spelling, as the character source writes it.
  public let name: String
  /// Russian name (Shikimori, or the TMDB credit it matched).
  public var localizedName: String?
  public var photo: URL?
  /// ISO 639-1 of the dub this voice is in, when the source says.
  public let language: String?
  /// The TMDB person this voice matched in the title's cast: opens the same person page.
  public var tmdbPersonId: Int?

  public init(name: String, localizedName: String? = nil, photo: URL? = nil,
              language: String? = nil, tmdbPersonId: Int? = nil) {
    self.name = name
    self.localizedName = localizedName
    self.photo = photo
    self.language = language
    self.tmdbPersonId = tmdbPersonId
  }
}

public extension TitleCharacter {
  /// Each voice matched to the title's cast by name (`TitleMetadata.normalize`, then
  /// `soundKey`): the Russian name, TMDB id and photo kino.pub's page already has.
  static func matched(_ characters: [TitleCharacter], cast: [CastMember]) -> [TitleCharacter] {
    guard !cast.isEmpty else { return characters }
    var byName: [String: CastMember] = [:]
    var bySound: [String: CastMember] = [:]
    for member in cast {
      for spelling in [member.name, member.localizedName].compactMap({ $0 }) {
        byName[TitleMetadata.normalize(spelling)] = byName[TitleMetadata.normalize(spelling)] ?? member
        let sound = TitleMetadata.soundKey(spelling)
        if !sound.isEmpty { bySound[sound] = bySound[sound] ?? member }
      }
    }
    return characters.map { character in
      var character = character
      character.voices = character.voices.map { voice in
        let spellings = [voice.name, voice.localizedName].compactMap { $0 }
        let hit = spellings.lazy.compactMap { byName[TitleMetadata.normalize($0)] }.first
          ?? spellings.lazy.compactMap { bySound[TitleMetadata.soundKey($0)] }.first
        guard let hit else { return voice }
        var voice = voice
        voice.tmdbPersonId = voice.tmdbPersonId ?? hit.tmdbPersonId
        voice.photo = voice.photo ?? hit.photo
        // `CastMember.name` is Russian where the card has a Russian name.
        if voice.localizedName == nil, hit.localizedName != nil { voice.localizedName = hit.name }
        return voice
      }
      return character
    }
  }

  /// TMDB's voice cast where no character source has the title: «Woody (voice)» → Woody,
  /// voiced by Tom Hanks, with his photo (no character art: TMDB has none).
  static func fromVoiceCast(_ cast: [CastMember]) -> [TitleCharacter] {
    var seen = Set<String>()
    return cast.compactMap { member -> TitleCharacter? in
      guard member.department == nil || member.department == "Acting",
            let raw = member.character, let name = characterName(raw), !name.isEmpty else { return nil }
      guard seen.insert("\(TitleMetadata.normalize(name))|\(member.name)").inserted else { return nil }
      let voice = VoiceCredit(name: member.localizedName ?? member.name,
                              localizedName: member.localizedName == nil ? nil : member.name,
                              photo: member.photo, tmdbPersonId: member.tmdbPersonId)
      return TitleCharacter(id: "tmdb.\(member.tmdbPersonId.map(String.init) ?? member.name).\(name)",
                            name: name, voices: [voice])
    }
  }

  /// Whether a cast is voices more than faces: at least three, and half of the billed
  /// actors (the first 20), credited «(voice)» / «(голос)» (Sasha, 2026-12-04: «если там
  /// так много войсов то это не актерский состав а персонажи»).
  public static func isMostlyVoices(_ cast: [CastMember]) -> Bool {
    let actors = cast.filter { $0.department == nil || $0.department == "Acting" }
      .sorted { ($0.order ?? .max) < ($1.order ?? .max) }
      .prefix(20)
    let voices = actors.filter { isVoiceRole($0.character) }.count
    return voices >= 3 && voices * 2 >= actors.count
  }

  /// «Tanjiro Kamado (voice)», «(голос)», «(озвучка)».
  static func isVoiceRole(_ raw: String?) -> Bool {
    guard let raw else { return false }
    return raw.range(of: #"\((voice|голос|озвучка)[^)]*\)"#, options: [.regularExpression, .caseInsensitive]) != nil
  }

  /// TMDB's character credit without its «(voice)» / «(голос)» tag; several roles keep
  /// the first («Mr. Burns / Smithers (voice)» → «Mr. Burns»).
  internal static func characterName(_ raw: String) -> String? {
    var text = raw.replacingOccurrences(of: #"\s*\((voice|голос|озвучка|uncredited)[^)]*\)"#,
                                        with: "", options: [.regularExpression, .caseInsensitive])
    if let slash = text.range(of: " / ") { text = String(text[..<slash.lowerBound]) }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }
}

/// What `GET /v1/characters` is asked with: the worker reads the TVDB and MAL ids it holds
/// for the kino.pub id itself, so the app sends what it knows.
public struct CharactersQuery: Hashable, Sendable {
  public var kinopub: Int?
  public var imdb: String?
  public var mal: Int?
  public var isSeries: Bool

  public init(kinopub: Int?, imdb: String?, mal: Int?, isSeries: Bool) {
    self.kinopub = kinopub
    self.imdb = imdb
    self.mal = mal
    self.isSeries = isSeries
  }

  var items: [URLQueryItem] {
    var items: [URLQueryItem] = []
    if let kinopub, kinopub > 0 { items.append(URLQueryItem(name: "kinopub", value: String(kinopub))) }
    if let imdb, !imdb.isEmpty { items.append(URLQueryItem(name: "imdb", value: imdb)) }
    if let mal, mal > 0 { items.append(URLQueryItem(name: "mal", value: String(mal))) }
    items.append(URLQueryItem(name: "series", value: isSeries ? "1" : "0"))
    return items
  }
}

/// The worker's `/v1/characters`.
public final class CharactersClient: Sendable {
  private let configuration: MetadataConfiguration
  private let client: MetadataHTTPClient
  private let cache: MetadataCache

  /// The worker keeps two weeks; a day here.
  private static let ttl: TimeInterval = 60 * 60 * 24

  public init(configuration: MetadataConfiguration,
              client: MetadataHTTPClient = MetadataHTTPClient(),
              cache: MetadataCache = MetadataCache()) {
    self.configuration = configuration
    self.client = client
    self.cache = cache
  }

  /// Nil when the worker could not be asked; empty when no source has the title's characters.
  public func characters(_ query: CharactersQuery) async -> [TitleCharacter]? {
    await answer(query)?.characters
  }

  /// Characters and the trailers the same sources carry (MAL's PV, TheTVDB's YouTube links).
  /// Nil when the worker could not be asked.
  public func answer(_ query: CharactersQuery) async -> CharactersAnswer? {
    guard let base = configuration.proxyBaseURL,
          var components = URLComponents(url: base.appending(path: "v1/characters"), resolvingAgainstBaseURL: false)
    else { return nil }
    let items = query.items
    guard items.count > 1 else { return CharactersAnswer(characters: [], trailers: []) }
    components.queryItems = items
    guard let url = components.url else { return nil }
    let key = "characters/2/" + items.map { "\($0.name)=\($0.value ?? "")" }.joined(separator: "&")
    let entry = await cache.deduped(key: key, ttl: Self.ttl) { [client] in
      (try? await client.getData(url: url)).map { MetadataCache.Entry(payload: $0) }
    }
    guard let entry, let body = try? client.decode(CharactersDTO.self, from: entry.payload) else { return nil }
    return CharactersAnswer(characters: body.titleCharacters, trailers: body.trailerRefs)
  }
}

/// `/v1/characters`: the characters, and the trailers its sources hold.
public struct CharactersAnswer: Sendable, Hashable {
  public let characters: [TitleCharacter]
  /// YouTube only; `language` nil where the source does not say (MAL's PV).
  public let trailers: [TrailerRef]
}

/// `{ source, characters: [{ name, name_ru, image, main, mal|tvdb, voices: [{ name, name_ru, image, lang }] }] }`.
struct CharactersDTO: Decodable {
  struct Voice: Decodable {
    let name: String
    let name_ru: String?
    let image: String?
    let lang: String?
  }
  struct Character: Decodable {
    let name: String
    let name_ru: String?
    let image: String?
    let main: Bool?
    let mal: Int?
    let tvdb: Int?
    let voices: [Voice]?
  }
  struct Trailer: Decodable {
    let site: String?
    let key: String
    let name: String?
    let lang: String?
    let source: String?
  }
  let source: String?
  let characters: [Character]
  let trailers: [Trailer]?

  var trailerRefs: [TrailerRef] {
    (trailers ?? []).map {
      TrailerRef(site: $0.site ?? "YouTube", key: $0.key, type: "Trailer", official: true,
                 language: $0.lang, name: $0.name)
    }
  }

  var titleCharacters: [TitleCharacter] {
    characters.enumerated().map { index, item in
      let id = item.mal.map { "mal.\($0)" } ?? item.tvdb.map { "tvdb.\($0)" } ?? "\(source ?? "c").\(index)"
      return TitleCharacter(
        id: id, name: item.name, localizedName: item.name_ru,
        image: item.image.flatMap(URL.init(string:)), isMain: item.main ?? false,
        voices: (item.voices ?? []).map {
          VoiceCredit(name: $0.name, localizedName: $0.name_ru,
                      photo: $0.image.flatMap(URL.init(string:)), language: $0.lang)
        })
    }
  }
}
