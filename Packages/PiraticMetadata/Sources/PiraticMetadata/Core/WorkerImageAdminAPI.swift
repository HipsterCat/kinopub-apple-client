import Foundation
import PiraticLogging

public enum WorkerImageAdminKind: String, Sendable, CaseIterable {
  case logo
  /// Textless wide frame (`iso_639_1 == null`).
  case backdrop
  /// Language-tagged TMDB backdrop (`images.backdrops` with `iso_639_1`).
  case cover
  case poster
}

public struct WorkerImageAdminCandidate: Sendable, Codable, Identifiable, Hashable {
  public let url: String
  /// TMDB iso bucket from the worker (`ru`, `en`, `de`, …).
  public let lang: String?
  public let from: String?
  public let width: Int?
  public let height: Int?
  public let vote: Double?
  public let pick: Bool?
  /// Where the file comes from (`tmdb`, `fanart`, `tvdb`, `tvoe`, `kinopoisk`,
  /// `wikidata`, `upload`, `admin`). Sent when the catalog was asked with sources.
  public let source: String?
  /// A small copy for the grid, when the source has one.
  public let preview: String?
  /// Likes / score for sources without TMDB's average vote.
  public let votes: Double?

  public var id: String { url }

  public init(url: String, lang: String?, from: String?, width: Int?, height: Int?,
              vote: Double?, pick: Bool?, source: String? = nil, preview: String? = nil,
              votes: Double? = nil) {
    self.url = url
    self.lang = lang
    self.from = from
    self.width = width
    self.height = height
    self.vote = vote
    self.pick = pick
    self.source = source
    self.preview = preview
    self.votes = votes
  }

  public var sizeLabel: String {
    guard let width, let height else { return "—" }
    return "\(width)×\(height)"
  }
}

public struct WorkerImageAdminStoredAsset: Sendable, Codable, Identifiable, Hashable {
  public let url: String
  public let lang: String?
  public let pinned: Bool?
  public let width: Int?
  public let height: Int?

  public var id: String { url }
}

/// What the worker sends a card now (`served` of the images answer).
public struct WorkerImageAdminServedAsset: Sendable, Codable, Hashable {
  public let url: String
  public let source: String?
  public let lang: String?
  public let pinned: Bool?

  public init(url: String, source: String?, lang: String?, pinned: Bool?) {
    self.url = url
    self.source = source
    self.lang = lang
    self.pinned = pinned
  }
}

/// One image source of a catalog asked with sources: how many files it gave and why
/// it gave none (`no_key`, `bad_key`, `no_id`, `failed`).
public struct WorkerImageSourceStatus: Sendable, Codable, Hashable, Identifiable {
  public let id: String
  public let count: Int
  public let status: String

  public init(id: String, count: Int, status: String) {
    self.id = id
    self.count = count
    self.status = status
  }

  /// A key the admin can add (`POST /admin/keys`) would bring this source in.
  public var needsKey: Bool { status == "no_key" || status == "bad_key" }
}

public struct WorkerImageAdminCatalog: Sendable, Codable {
  public let ok: Bool
  public let id: String
  public let kind: String
  public let tmdb: String?
  public let ru: [WorkerImageAdminCandidate]
  public let en: [WorkerImageAdminCandidate]
  public let und: [WorkerImageAdminCandidate]
  public let stored: [WorkerImageAdminStoredAsset]?
  /// TMDB files bucketed by other iso codes (`de`, `fr`, …) — not ru / en / und.
  public let extra: [String: [WorkerImageAdminCandidate]]
  /// Every source asked, in the worker's order; empty from a worker without sources.
  public let sources: [WorkerImageSourceStatus]
  /// Files an admin filed under another language (`POST …/language`): their bucket is the
  /// correction, not what the source said.
  public let overridden: Set<String>
  /// The poster / cover a card in the asked language is sent now, by the image route's
  /// own chain (kino.pub's file included); nil from an older worker.
  public let served: WorkerImageAdminServedAsset?

  public init(
    ok: Bool,
    id: String,
    kind: String,
    tmdb: String?,
    ru: [WorkerImageAdminCandidate],
    en: [WorkerImageAdminCandidate],
    und: [WorkerImageAdminCandidate],
    stored: [WorkerImageAdminStoredAsset]?,
    extra: [String: [WorkerImageAdminCandidate]] = [:],
    sources: [WorkerImageSourceStatus] = [],
    overridden: Set<String> = [],
    served: WorkerImageAdminServedAsset? = nil
  ) {
    self.ok = ok
    self.id = id
    self.kind = kind
    self.tmdb = tmdb
    self.ru = ru
    self.en = en
    self.und = und
    self.stored = stored
    self.extra = extra
    self.sources = sources
    self.overridden = overridden
    self.served = served
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: WorkerImageAdminJSONKey.self)
    ok = try container.decode(Bool.self, forKey: WorkerImageAdminJSONKey("ok"))
    if let idString = try? container.decode(String.self, forKey: WorkerImageAdminJSONKey("id")) {
      id = idString
    } else {
      id = String(try container.decode(Int.self, forKey: WorkerImageAdminJSONKey("id")))
    }
    kind = try container.decode(String.self, forKey: WorkerImageAdminJSONKey("kind"))
    tmdb = try container.decodeIfPresent(String.self, forKey: WorkerImageAdminJSONKey("tmdb"))
    ru = try container.decodeIfPresent([WorkerImageAdminCandidate].self, forKey: WorkerImageAdminJSONKey("ru")) ?? []
    en = try container.decodeIfPresent([WorkerImageAdminCandidate].self, forKey: WorkerImageAdminJSONKey("en")) ?? []
    und = try container.decodeIfPresent([WorkerImageAdminCandidate].self, forKey: WorkerImageAdminJSONKey("und")) ?? []
    stored = try container.decodeIfPresent([WorkerImageAdminStoredAsset].self, forKey: WorkerImageAdminJSONKey("stored"))
    sources = (try? container.decodeIfPresent([WorkerImageSourceStatus].self,
                                               forKey: WorkerImageAdminJSONKey("sources"))) ?? []
    overridden = Set((try? container.decodeIfPresent([String].self,
                                                     forKey: WorkerImageAdminJSONKey("overridden"))) ?? [])
    served = try? container.decodeIfPresent(WorkerImageAdminServedAsset.self,
                                            forKey: WorkerImageAdminJSONKey("served"))
    let known = Set(["ok", "id", "kind", "tmdb", "ru", "en", "und", "stored", "sources", "overridden", "served"])
    var extras: [String: [WorkerImageAdminCandidate]] = [:]
    for key in container.allKeys where !known.contains(key.stringValue) {
      if let files = try? container.decodeIfPresent([WorkerImageAdminCandidate].self, forKey: key) {
        extras[key.stringValue] = files
      }
    }
    extra = extras
  }

  public func bucket(_ tag: WorkerArtworkLanguageTag) -> [WorkerImageAdminCandidate] {
    switch tag {
    case .ru: return ru
    case .en: return en
    case .und: return und
    }
  }

  /// Extra TMDB language buckets sorted for stable UI (`de`, `fr`, …).
  public var extraLanguageSections: [(code: String, files: [WorkerImageAdminCandidate])] {
    extra.keys.sorted().map { ($0, extra[$0] ?? []) }
  }
}

private struct WorkerImageAdminJSONKey: CodingKey {
  var stringValue: String
  var intValue: Int?

  init(_ string: String) { stringValue = string }
  init?(stringValue: String) { self.stringValue = stringValue }
  init?(intValue: Int) {
    self.intValue = intValue
    stringValue = "\(intValue)"
  }
}

/// A title's external ids as the worker stores them (`GET /v1/title/by/kinopub/{id}`).
public struct WorkerTitleIDs: Sendable, Equatable {
  public struct Entry: Sendable, Equatable {
    public let value: String
    /// `manual` when an admin pinned it; otherwise how the worker found it.
    public let method: String?
  }

  /// imdb, tmdb (`tv/123` / `movie/123`), kinopoisk, myshows, … keyed by namespace.
  public let ids: [String: Entry]
  /// `show` / `movie`, when known.
  public let kind: String?

  public init(ids: [String: Entry], kind: String?) {
    self.ids = ids
    self.kind = kind
  }
}

public struct WorkerImageAdminActionResponse: Sendable, Codable {
  public let ok: Bool?
  public let id: String?
  public let kind: String?
  public let art_rev: Int?
  public let count: Int?
  public let picked: [String: String]?
  public let error: String?
  public let hint: String?
  /// `upload`: where the worker now serves the file.
  public let url: String?
  /// `keys`: the sources that have a key now.
  public let configured: [String]?
}

/// POST routes on the TMDB proxy (`/admin/…`). Without a valid `Authorization: Bearer`
/// token the worker answers 404 as if the route did not exist.
public struct WorkerImageAdminClient: Sendable {
  public let baseURL: URL
  private let token: String
  private let session: URLSession

  public init(baseURL: URL, token: String, session: URLSession = .shared) {
    self.baseURL = baseURL
    self.token = token
    self.session = session
  }

  public var isConfigured: Bool {
    !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  public func forget(kinopubID: Int, kind: WorkerImageAdminKind) async throws -> WorkerImageAdminActionResponse {
    try await post(
      path: "admin/kinopub/\(kinopubID)/forget",
      query: [URLQueryItem(name: "kind", value: kind.rawValue)]
    )
  }

  public func refresh(
    kinopubID: Int,
    kind: WorkerImageAdminKind,
    imdb: String?,
    kinopoisk: Int?
  ) async throws -> WorkerImageAdminActionResponse {
    var query = [URLQueryItem(name: "kind", value: kind.rawValue)]
    if let imdb, !imdb.isEmpty { query.append(URLQueryItem(name: "imdb", value: imdb)) }
    if let kinopoisk, kinopoisk > 0 {
      query.append(URLQueryItem(name: "kinopoisk", value: String(kinopoisk)))
    }
    return try await post(path: "admin/kinopub/\(kinopubID)/refresh", query: query)
  }

  /// `sources`: also fanart.tv, TheTVDB, tvoe, Kinopoisk, Wikidata and uploads, each
  /// file with its `source`; a title TMDB does not know then still answers.
  public func catalog(
    kinopubID: Int,
    kind: WorkerImageAdminKind,
    imdb: String?,
    sources: Bool = false,
    language: WorkerArtworkLanguageTag? = nil
  ) async throws -> WorkerImageAdminCatalog {
    var query = [URLQueryItem(name: "kind", value: kind.rawValue)]
    if let imdb, !imdb.isEmpty { query.append(URLQueryItem(name: "imdb", value: imdb)) }
    if sources { query.append(URLQueryItem(name: "sources", value: "1")) }
    // The language a card asks in: the worker answers `served` for it.
    if let language, language != .und { query.append(URLQueryItem(name: "lang", value: language.rawValue)) }
    let data = try await postData(path: "admin/kinopub/\(kinopubID)/images", query: query)
    return try JSONDecoder().decode(WorkerImageAdminCatalog.self, from: data)
  }

  public func pickLogo(kinopubID: Int, url: String, language: WorkerArtworkLanguageTag?) async throws
    -> WorkerImageAdminActionResponse {
    try await pick(kinopubID: kinopubID, kind: .logo, url: url, language: language)
  }

  public func pickBackdrop(kinopubID: Int, url: String) async throws -> WorkerImageAdminActionResponse {
    try await pick(kinopubID: kinopubID, kind: .backdrop, url: url, language: nil)
  }

  public func pickCover(kinopubID: Int, url: String, language: WorkerArtworkLanguageTag?) async throws
    -> WorkerImageAdminActionResponse {
    try await pick(kinopubID: kinopubID, kind: .cover, url: url, language: language)
  }

  /// Pins `url` for one kind. A logo, poster or cover replaces every file of its
  /// language (`nil` / `.und` = textless), a backdrop all backdrops; the worker also
  /// writes the pin to D1 `c2_image`. Cover pins live in `artwork.cover`; automatic
  /// covers still read language-tagged rows from `artwork.backdrop`. Any https URL
  /// is accepted. `width` / `height` are stored with the pin when known.
  public func pick(kinopubID: Int,
                   kind: WorkerImageAdminKind,
                   url: String,
                   language: WorkerArtworkLanguageTag?,
                   width: Int? = nil,
                   height: Int? = nil) async throws -> WorkerImageAdminActionResponse {
    var body: [String: Any] = [kind.rawValue: url]
    if let language, language != .und { body["\(kind.rawValue)_lang"] = language.rawValue }
    if let width, width > 0 { body["\(kind.rawValue)_width"] = width }
    if let height, height > 0 { body["\(kind.rawValue)_height"] = height }
    let data = try JSONSerialization.data(withJSONObject: body)
    return try await post(path: "admin/kinopub/\(kinopubID)/pick", body: data)
  }

  /// What language a picture really is in, whatever its source said (Kinopoisk's English
  /// one-sheet filed as Russian). The worker's ladders and the picker then read it so.
  public enum LanguageCorrection: Sendable, Equatable {
    case language(String)
    /// No lettering at all.
    case textless
    /// Forget the correction: the source's own tag counts again.
    case source

    var wireValue: String {
      switch self {
      case .language(let code): code
      case .textless: "none"
      case .source: "auto"
      }
    }
  }

  /// `POST /admin/kinopub/{id}/language`: files `url` under `correction` for this title.
  /// A pin of that file for another language is dropped.
  public func setLanguage(kinopubID: Int, url: String, correction: LanguageCorrection) async throws
    -> WorkerImageAdminActionResponse {
    let data = try JSONSerialization.data(withJSONObject: ["url": url, "lang": correction.wireValue])
    return try await post(path: "admin/kinopub/\(kinopubID)/language", body: data)
  }

  /// `POST /admin/kinopub/{id}/upload`: stores the bytes in the worker (KV) and pins
  /// them like `pick`. PNG, JPEG or WebP, up to 20 MB.
  public func upload(kinopubID: Int,
                     kind: WorkerImageAdminKind,
                     data: Data,
                     contentType: String,
                     language: WorkerArtworkLanguageTag?,
                     width: Int?,
                     height: Int?) async throws -> WorkerImageAdminActionResponse {
    var query = [URLQueryItem(name: "kind", value: kind.rawValue)]
    if let language, language != .und { query.append(URLQueryItem(name: "lang", value: language.rawValue)) }
    if let width, width > 0 { query.append(URLQueryItem(name: "width", value: String(width))) }
    if let height, height > 0 { query.append(URLQueryItem(name: "height", value: String(height))) }
    let response = try await postData(path: "admin/kinopub/\(kinopubID)/upload", query: query,
                                      body: data, contentType: contentType)
    return try JSONDecoder().decode(WorkerImageAdminActionResponse.self, from: response)
  }

  /// `POST /admin/keys`: saves source API keys in the worker. A `nil` key is left as
  /// it is, an empty one removed. Answers which sources have a key.
  public func saveSourceKeys(_ keys: [String: String]) async throws -> [String] {
    let data = try JSONSerialization.data(withJSONObject: keys)
    return try await post(path: "admin/keys", body: data).configured ?? []
  }

  /// What the worker stores for the title now. A public read, no token needed.
  public func titleIDs(kinopubID: Int) async throws -> WorkerTitleIDs {
    var request = URLRequest(url: baseURL.appendingPathComponent("v1/title/by/kinopub/\(kinopubID)"))
    request.cachePolicy = .reloadIgnoringLocalCacheData
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    let activity = NetworkActivity.begin(request)
    defer { NetworkActivity.end(activity) }
    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse else { throw WorkerImageAdminError.transport }
    guard (200...299).contains(http.statusCode) else { throw WorkerImageAdminError.http(http.statusCode) }
    let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    var entries: [String: WorkerTitleIDs.Entry] = [:]
    for (namespace, raw) in object["ids"] as? [String: Any] ?? [:] {
      guard let fields = raw as? [String: Any] else { continue }
      let value: String
      switch fields["value"] {
      case let string as String: value = string
      case let number as NSNumber: value = number.stringValue
      default: continue
      }
      entries[namespace] = .init(value: value, method: fields["method"] as? String)
    }
    // Our own title (`/v1/title`, D1 title_key) holds the ids the KV card never had:
    // TheTVDB, Wikidata, MAL, TVmaze… They fill the namespaces the card lacks.
    for (namespace, value) in await catalogTitleIDs(kinopubID: kinopubID) where entries[namespace] == nil {
      entries[namespace] = .init(value: value, method: nil)
    }
    return WorkerTitleIDs(ids: entries, kind: object["kind"] as? String)
  }

  /// `GET /v1/title?kinopub=`: every id the worker's title table holds for the title, by
  /// source (kino.pub's own left out). Empty on any failure.
  public func catalogTitleIDs(kinopubID: Int) async -> [String: String] {
    var components = URLComponents(url: baseURL.appendingPathComponent("v1/title"), resolvingAgainstBaseURL: false)
    components?.queryItems = [URLQueryItem(name: "kinopub", value: String(kinopubID))]
    guard let url = components?.url else { return [:] }
    var request = URLRequest(url: url)
    request.cachePolicy = .reloadIgnoringLocalCacheData
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    let activity = NetworkActivity.begin(request)
    defer { NetworkActivity.end(activity) }
    guard let (data, response) = try? await session.data(for: request),
          (response as? HTTPURLResponse).map({ (200...299).contains($0.statusCode) }) == true,
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let first = (object["results"] as? [[String: Any]])?.first,
          let ids = first["ids"] as? [String: Any] else { return [:] }
    var result: [String: String] = [:]
    for (source, raw) in ids where source != "kinopub" {
      switch raw {
      case let string as String where !string.isEmpty: result[source] = string
      case let number as NSNumber: result[source] = number.stringValue
      default: continue
      }
    }
    return result
  }

  /// `POST /admin/kinopub/{id}/link`: pins the given ids (empty ones are left as they
  /// are). `tmdb` takes `tv/123`, `movie/123`, or a number with `kind` show / movie.
  public func link(kinopubID: Int, ids: [String: String], kind: String?) async throws
    -> WorkerImageAdminActionResponse {
    var body: [String: String] = ids.filter { !$0.value.isEmpty }
    if let kind { body["kind"] = kind }
    let data = try JSONSerialization.data(withJSONObject: body)
    return try await post(path: "admin/kinopub/\(kinopubID)/link", body: data)
  }

  public func imageStats() async throws -> [String: Int] {
    let data = try await postData(path: "admin/stats")
    let envelope = try JSONDecoder().decode(WorkerImageAdminStatsEnvelope.self, from: data)
    var counts: [String: Int] = [:]
    if let timeout = envelope.timeout { counts["timeout"] = timeout }
    if let missing = envelope.missing { counts["missing"] = missing }
    if let waited = envelope.waited { counts["waited"] = waited }
    return counts
  }

  private func post(
    path: String,
    query: [URLQueryItem] = [],
    body: Data? = nil
  ) async throws -> WorkerImageAdminActionResponse {
    let data = try await postData(path: path, query: query, body: body)
    return try JSONDecoder().decode(WorkerImageAdminActionResponse.self, from: data)
  }

  private func postData(
    path: String,
    query: [URLQueryItem] = [],
    body: Data? = nil,
    contentType: String = "application/json"
  ) async throws -> Data {
    let trimmed = path.hasPrefix("/") ? String(path.dropFirst()) : path
    guard var components = URLComponents(
      url: baseURL.appendingPathComponent(trimmed),
      resolvingAgainstBaseURL: false
    ) else {
      throw WorkerImageAdminError.badURL
    }
    if !query.isEmpty { components.queryItems = query }
    guard let url = components.url else { throw WorkerImageAdminError.badURL }

    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    if let body {
      request.httpBody = body
      request.setValue(contentType, forHTTPHeaderField: "Content-Type")
    }

    let activity = NetworkActivity.begin(request)
    defer { NetworkActivity.end(activity) }
    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse else { throw WorkerImageAdminError.transport }
    if http.statusCode == 404 {
      throw WorkerImageAdminError.unauthorizedOrMissing
    }
    guard (200...299).contains(http.statusCode) else {
      if let action = try? JSONDecoder().decode(WorkerImageAdminActionResponse.self, from: data),
         let hint = action.hint ?? action.error {
        throw WorkerImageAdminError.server(hint)
      }
      throw WorkerImageAdminError.http(http.statusCode)
    }
    return data
  }
}

private struct WorkerImageAdminStatsEnvelope: Decodable {
  let ok: Bool?
  let timeout: Int?
  let missing: Int?
  let waited: Int?
}

public enum WorkerImageAdminError: Error, LocalizedError {
  case badURL
  case transport
  case unauthorizedOrMissing
  case http(Int)
  case server(String)

  public var errorDescription: String? {
    switch self {
    case .badURL: return "Bad worker URL"
    case .transport: return "Network error"
    case .unauthorizedOrMissing: return "404 — wrong token or route"
    case .http(let code): return "HTTP \(code)"
    case .server(let hint): return hint
    }
  }
}
