//
//  FilmixClient.swift
//  PiraticMetadata
//
//  Filmix as a playback source, played with the viewer's own sign-in (Sasha 2026-12-08:
//  «и то и другое»). Filmix's Android app API (`http://filmixapp.cyou/api/v2`, plain http:
//  its https certificate is another host's; the app allows arbitrary loads) answers abroad,
//  the site itself is blocked in the UAE. Measured 2026-12-08 from Sasha's Mac:
//
//  - Which entry a title is: our worker's `GET /v1/filmix` (strict match by kind, year and
//    original name; Filmix keeps no Kinopoisk / IMDb ids).
//  - `post/{id}`: `player_links.movie[] {link, translation}` for a film, the link naming its
//    files `…_[,,1080,720,480,].mp4` (quality goes into the name); `player_links.playlist`
//    for a series: season → voice → episode → `{link: "…_%s.mp4", qualities: [Int]}` (the
//    episodes sometimes a list), season "-1" = a series without seasons. Each voice is its
//    own file: no audio tracks, no subtitles inside.
//  - Every `post` call issues new links (a fresh token in `/s/{token}/`); an older link still
//    plays for minutes. The device asks for its own links.
//  - Without an account only 480p is real: 720 and 1080 answer one shared placeholder file
//    for every title. A signed-in account gets 720, PRO above.
//  - Sign-in is a device code: `token_request` → `{code, user_code}`; the viewer enters
//    `user_code` at filmix.my/consoles and `code` becomes `user_dev_token`. `user_profile`
//    answers `{}` until the code is linked.
//

import Foundation

/// The Filmix entry of a title, as the worker matched it.
public struct FilmixEntry: Codable, Sendable, Equatable {
  public let id: Int
  public let title: String?
  public let original: String?
  public let year: Int?
  public let show: Bool
}

/// One voice-over (or original) of a film or an episode: a separate file per quality.
public struct FilmixFile: Sendable, Equatable, Hashable {
  /// Filmix's own label, e.g. «MVO [1080, ru, Синема УС, AD]» or «Дубляж [Rus]».
  public let translation: String
  /// Offered qualities, best first.
  public let qualities: [Int]
  /// The link with a `{q}` hole for the quality.
  let template: String

  public init(translation: String, qualities: [Int], template: String) {
    self.translation = translation
    self.qualities = qualities.sorted(by: >)
    self.template = template
  }

  /// The file in quality `quality`.
  public func url(quality: Int) -> URL? {
    URL(string: template.replacingOccurrences(of: "{q}", with: String(quality)))
  }

  /// The best quality not above `limit`, or nil when there is none.
  public func best(upTo limit: Int) -> Int? {
    qualities.first { $0 <= limit }
  }

  /// The voice's name without Filmix's bracket of quality and language:
  /// «MVO [1080, ru, Синема УС, AD]» → «Синема УС (MVO)».
  public var displayName: String {
    let text = translation.trimmingCharacters(in: .whitespaces)
    guard let open = text.firstIndex(of: "["), let close = text.lastIndex(of: "]"), open < close else { return text }
    let kind = text[..<open].trimmingCharacters(in: .whitespaces)
    let parts = text[text.index(after: open)..<close].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    let noise: Set<String> = ["ru", "rus", "ukr", "ua", "eng", "en", "ad", "sdr", "hdr", "hdr10", "4k", "uhd", "hevc"]
    let studios = parts.filter { part in
      !part.isEmpty && Int(part) == nil && !noise.contains(part.lowercased())
    }
    if studios.isEmpty { return kind.isEmpty ? text : kind }
    return kind.isEmpty ? studios.joined(separator: ", ") : "\(studios.joined(separator: ", ")) (\(kind))"
  }

  /// Whether the voice is Ukrainian (Filmix lists them beside Russian ones).
  public var isUkrainian: Bool {
    translation.range(of: #"\b(ukr|ua)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
  }
}

/// What `post/{id}` says about playing a title.
public struct FilmixPost: Sendable, Equatable {
  public let id: Int
  /// The page on Filmix's site, for Share.
  public let pageURL: URL?
  /// A film's files, one per voice; empty for a series.
  public let movie: [FilmixFile]
  /// A series' files: season → episode → one per voice (in Filmix's order).
  public let episodes: [Int: [Int: [FilmixFile]]]
  /// Files the right holder blocked («Заблокировано правообладателем!»): dropped above.
  public let blocked: Bool

  public var isEmpty: Bool { movie.isEmpty && episodes.isEmpty }

  public func files(season: Int, episode: Int) -> [FilmixFile] {
    episodes[season]?[episode] ?? []
  }
}

/// What a Filmix CDN file answered to `FilmixClient.check`.
public enum FilmixStreamCheck: Sendable, Equatable {
  case ok
  /// 429: the CDN limits this address; `retryAfter` seconds from its header.
  case rateLimited(retryAfter: TimeInterval?)
  case failed
}

public enum FilmixError: Error, Equatable {
  case unreachable
  case badAnswer
}

public enum FilmixClient {
  public static let api = URL(string: "http://filmixapp.cyou/api/v2/")!
  /// Where the viewer enters the device code.
  public static let consolesURL = URL(string: "https://filmix.my/consoles")!
  /// Quality ceilings: without an account only 480p is a real file.
  public static let guestQuality = 480
  public static let accountQuality = 720
  public static let proQuality = 2160

  // MARK: Stream check

  /// Whether a Filmix CDN file answers before the player gets it. The CDN answers a
  /// file it limits for this address with 429 and an empty HTML body; AVPlayer then waits
  /// until our watchdog fires «Стрим слишком долго не отвечает» (Sasha, 2026-12-10: some
  /// voices of Spider-Man 429 with Retry-After 1–10 h, others 206 on the same host). One
  /// request for two bytes; the body is never read.
  public static func check(_ url: URL, session: URLSession = .shared) async -> FilmixStreamCheck {
    var request = URLRequest(url: url, timeoutInterval: 8)
    request.setValue("bytes=0-1", forHTTPHeaderField: "Range")
    do {
      let (bytes, response) = try await session.bytes(for: request)
      bytes.task.cancel()
      guard let http = response as? HTTPURLResponse else { return .failed }
      if http.statusCode == 429 {
        return .rateLimited(retryAfter: http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init))
      }
      return (200..<300).contains(http.statusCode) ? .ok : .failed
    } catch {
      return .failed
    }
  }

  // MARK: Worker

  /// The Filmix entry of a title through our worker, nil when Filmix does not carry it
  /// surely (or the worker did not answer).
  public static func lookup(base: URL, imdb: String?, kinopoisk: Int?, nameRu: String?, nameOriginal: String?,
                            year: Int?, isSeries: Bool, runtime: Int?,
                            session: URLSession = .shared) async -> FilmixEntry? {
    guard let year, year > 0, nameRu?.isEmpty == false || nameOriginal?.isEmpty == false else { return nil }
    var components = URLComponents(url: base.appending(path: "v1/filmix"), resolvingAgainstBaseURL: false)
    var items = [URLQueryItem(name: "year", value: String(year)),
                 URLQueryItem(name: "type", value: isSeries ? "tv" : "movie")]
    if let imdb, imdb.hasPrefix("tt") { items.append(URLQueryItem(name: "imdb", value: imdb)) }
    if let kinopoisk, kinopoisk > 0 { items.append(URLQueryItem(name: "kp", value: String(kinopoisk))) }
    if let nameRu, !nameRu.isEmpty { items.append(URLQueryItem(name: "name_ru", value: nameRu)) }
    if let nameOriginal, !nameOriginal.isEmpty { items.append(URLQueryItem(name: "name_original", value: nameOriginal)) }
    if let runtime, runtime > 0 { items.append(URLQueryItem(name: "runtime", value: String(runtime))) }
    components?.queryItems = items
    guard let url = components?.url,
          let (data, response) = try? await session.data(from: url),
          (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
    return try? JSONDecoder().decode(FilmixEntry.self, from: data)
  }

  // MARK: Filmix's app API

  /// `post/{id}` as the device (its own links, its own account's qualities).
  public static func post(id: Int, token: String?, deviceID: String,
                          session: URLSession = .shared) async throws -> FilmixPost {
    let object = try await call("post/\(id)", token: token, deviceID: deviceID, session: session)
    guard let dictionary = object as? [String: Any] else { throw FilmixError.badAnswer }
    return parsePost(dictionary, id: id)
  }

  /// A new device code: `(code, userCode, expiresAt)`. `code` becomes the token once the
  /// viewer enters `userCode` at `consolesURL`.
  public static func tokenRequest(deviceID: String,
                                  session: URLSession = .shared) async throws -> (code: String, userCode: String, expiresAt: Date) {
    let object = try await call("token_request", token: nil, deviceID: deviceID, session: session)
    guard let answer = object as? [String: Any], let code = string(answer["code"]), !code.isEmpty,
          let userCode = string(answer["user_code"]), !userCode.isEmpty else { throw FilmixError.badAnswer }
    let expire = (answer["expire"] as? NSNumber)?.doubleValue ?? Double(string(answer["expire"]) ?? "")
    let expiresAt = expire.flatMap { $0 > Date().timeIntervalSince1970 ? Date(timeIntervalSince1970: $0) : nil }
      ?? Date().addingTimeInterval(600)
    return (code, userCode, expiresAt)
  }

  /// The account behind `token`, nil while the code is not linked (`user_profile` answers {}).
  public static func profile(token: String, deviceID: String,
                             session: URLSession = .shared) async throws -> FilmixProfile? {
    let object = try await call("user_profile", token: token, deviceID: deviceID, session: session)
    guard let answer = object as? [String: Any] else { return nil }
    return FilmixProfile(answer)
  }

  /// The app's device parameters; `deviceID` is 16 hex characters kept per install.
  static func call(_ path: String, token: String?, deviceID: String, session: URLSession) async throws -> Any {
    var components = URLComponents(url: api.appending(path: path), resolvingAgainstBaseURL: false)
    components?.queryItems = [
      URLQueryItem(name: "app_lang", value: "ru_RU"),
      URLQueryItem(name: "user_dev_apk", value: "2.2.13"),
      URLQueryItem(name: "user_dev_id", value: deviceID),
      URLQueryItem(name: "user_dev_name", value: "Xiaomi"),
      URLQueryItem(name: "user_dev_os", value: "12"),
      URLQueryItem(name: "user_dev_token", value: token ?? ""),
      URLQueryItem(name: "user_dev_vendor", value: "Xiaomi"),
    ]
    guard let url = components?.url else { throw FilmixError.badAnswer }
    var request = URLRequest(url: url)
    request.timeoutInterval = 15
    request.setValue("okhttp/4.9.0", forHTTPHeaderField: "User-Agent")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    let data: Data
    let response: URLResponse
    do {
      (data, response) = try await session.data(for: request)
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      throw FilmixError.unreachable
    }
    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw FilmixError.unreachable }
    guard let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
      throw FilmixError.badAnswer
    }
    return object
  }

  /// A random device id, 16 hex characters.
  public static func newDeviceID() -> String {
    (0..<16).map { _ in String("0123456789abcdef".randomElement()!) }.joined()
  }

  // MARK: Parsing

  static func parsePost(_ object: [String: Any], id: Int) -> FilmixPost {
    let links = object["player_links"] as? [String: Any] ?? [:]
    var blocked = false
    var movie: [FilmixFile] = []
    for item in links["movie"] as? [[String: Any]] ?? [] {
      guard let link = string(item["link"]), let translation = string(item["translation"]) else { continue }
      if translation.lowercased().hasPrefix("заблокировано") || link.contains("/abuse_") { blocked = true; continue }
      if let file = movieFile(link: link, translation: translation) { movie.append(file) }
    }
    var episodes: [Int: [Int: [FilmixFile]]] = [:]
    if let playlist = links["playlist"] as? [String: Any] {
      // Filmix keeps JSON object order; the voices' order is Filmix's own (dubbing first).
      for (seasonKey, voicesAny) in playlist {
        guard let rawSeason = Int(seasonKey) else { continue }
        // "-1": a series without seasons, numbered as season 1.
        let season = rawSeason <= 0 ? 1 : rawSeason
        for (voice, episodesAny) in orderedPairs(voicesAny) {
          for (episodeKey, fileAny) in orderedEpisodes(episodesAny) {
            guard let fileObject = fileAny as? [String: Any], let link = string(fileObject["link"]),
                  let episode = Int(episodeKey) ?? Int(episodeKey.filter(\.isNumber)) else { continue }
            if link.contains("/abuse_") { blocked = true; continue }
            let qualities = (fileObject["qualities"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.intValue ?? Int(string($0) ?? "") }
            guard link.contains("%s"), !qualities.isEmpty else { continue }
            let file = FilmixFile(translation: voice, qualities: qualities,
                                  template: link.replacingOccurrences(of: "%s", with: "{q}"))
            episodes[season, default: [:]][episode, default: []].append(file)
          }
        }
      }
    }
    return FilmixPost(id: id, pageURL: string(object["post_url"]).flatMap(URL.init(string:)),
                      movie: movie, episodes: episodes, blocked: blocked)
  }

  /// `…_[,,1080,720,480,].mp4` → qualities and a `{q}` template.
  static func movieFile(link: String, translation: String) -> FilmixFile? {
    guard let open = link.range(of: "_[", options: .backwards),
          let close = link.range(of: "].mp4", range: open.upperBound..<link.endIndex) else { return nil }
    let qualities = link[open.upperBound..<close.lowerBound].split(separator: ",").compactMap { Int($0) }
    guard !qualities.isEmpty else { return nil }
    let template = link[..<open.lowerBound] + "_{q}.mp4" + link[close.upperBound...]
    return FilmixFile(translation: translation, qualities: qualities, template: String(template))
  }

  private static func orderedPairs(_ value: Any) -> [(String, Any)] {
    if let dictionary = value as? [String: Any] { return dictionary.sorted { $0.key < $1.key }.map { ($0.key, $0.value) } }
    return []
  }

  /// Episodes come as an object keyed by number, or as a list (numbered from 1).
  private static func orderedEpisodes(_ value: Any) -> [(String, Any)] {
    if let dictionary = value as? [String: Any] { return dictionary.map { ($0.key, $0.value) } }
    if let list = value as? [Any] { return list.enumerated().map { (String($0.offset + 1), $0.element) } }
    return []
  }

  static func string(_ value: Any?) -> String? {
    switch value {
    case let text as String: text
    case let number as NSNumber: number.stringValue
    default: nil
    }
  }
}

/// The signed-in Filmix account, as far as `user_profile` says (field names guessed from
/// Filmix's app until a linked code shows them: login / is_pro / pro_date).
public struct FilmixProfile: Sendable, Equatable {
  public let login: String?
  public let isPro: Bool

  init?(_ object: [String: Any]) {
    let user = (object["user_data"] as? [String: Any]) ?? (object["user"] as? [String: Any]) ?? object
    guard !user.isEmpty else { return nil }
    login = ["login", "name", "username", "display_name", "email"].lazy
      .compactMap { FilmixClient.string(user[$0]) }.first { !$0.isEmpty }
    let pro = ["is_pro", "is_pro_plus", "pro"].contains { key in
      switch user[key] {
      case let flag as Bool: flag
      case let number as NSNumber: number.intValue != 0
      case let text as String: text == "1" || text.lowercased() == "true"
      default: false
      }
    }
    isPro = pro
  }

  /// The best quality this account plays.
  public var qualityLimit: Int { isPro ? FilmixClient.proQuality : FilmixClient.accountQuality }
}

public extension FilmixFile {
  /// A voice's identity across titles: Filmix's label without the bracket's quality numbers
  /// («MVO [1080, ru, Синема УС, AD]» and «MVO [720, ru, Синема УС]» are one voice).
  static func voiceKey(_ translation: String) -> String {
    translation.lowercased()
      .replacingOccurrences(of: #"\b(\d{3,4}p?|4k|uhd|sdr|hdr10?\+?|ad)\b"#, with: "", options: .regularExpression)
      .filter { $0.isLetter }
  }
}

public extension MediaIdentity {
  /// What decides which Filmix entry a title is.
  var filmixKey: String { "\(kinopubId)|\(imdb ?? "")|\(title)|\(originalTitle)|\(year)|\(isSeries)|\(runtimeMinutes ?? 0)" }
}
