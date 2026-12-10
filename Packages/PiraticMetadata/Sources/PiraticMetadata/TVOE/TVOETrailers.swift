import Foundation

/// TVOE's trailers for a kino.pub title, from the worker (`/v1/trailers/tvoe?kinopub=`).
///
/// TVOE serves them as plain VOD HLS on its CDN (`hls.cdn.tvoe.live/videos/{id}/hls/0/
/// master.m3u8`): no token, H.264 + AAC, Russian audio, and it plays outside Russia —
/// so they play in our player like kino.pub's own trailer, with no YouTube resolve. The
/// worker finds them by id (kino.pub → TVOE card), never by a name search (scout finding #90).
public final class TVOETrailersClient: Sendable {
  private let configuration: MetadataConfiguration
  private let client: MetadataHTTPClient
  private let cache: MetadataCache

  /// The worker keeps an hour at the edge; trailers rarely change — a day here.
  private static let ttl: TimeInterval = 60 * 60 * 24

  public init(configuration: MetadataConfiguration,
              client: MetadataHTTPClient = MetadataHTTPClient(),
              cache: MetadataCache = MetadataCache()) {
    self.configuration = configuration
    self.client = client
    self.cache = cache
  }

  /// The title's TVOE trailers, best first; empty when TVOE has none or the worker is away.
  public func trailers(kinopub: Int) async -> [TrailerRef] {
    guard kinopub > 0 else { return [] }
    return await trailers(query: URLQueryItem(name: "kinopub", value: String(kinopub)),
                          cacheKey: "tvoe-trailers/\(kinopub)")
  }

  /// The same for a TMDB title (`movie/603`, `tv/1399`), a guest's: the worker goes through
  /// its kino.pub card, so a title we have no card for has none. No account is involved —
  /// TVOE's streams are open.
  public func trailers(tmdb key: String) async -> [TrailerRef] {
    guard !key.isEmpty else { return [] }
    return await trailers(query: URLQueryItem(name: "tmdb", value: key), cacheKey: "tvoe-trailers/tmdb/\(key)")
  }

  /// Every trailer the worker can give for a title, best first (`/v1/trailers`: TVOE → ivi →
  /// START → Kinopoisk HD → Apple TV), none of them needing an account. Kept half an hour:
  /// ivi's and Kinopoisk's links expire within hours.
  public func heroTrailers(kinopub: Int) async -> [HeroTrailerRef] {
    guard kinopub > 0 else { return [] }
    return await heroTrailers(query: URLQueryItem(name: "kinopub", value: String(kinopub)),
                              cacheKey: "hero-trailers/\(kinopub)")
  }

  /// The same for a guest's TMDB title (`movie/603`).
  public func heroTrailers(tmdb key: String) async -> [HeroTrailerRef] {
    guard !key.isEmpty else { return [] }
    return await heroTrailers(query: URLQueryItem(name: "tmdb", value: key), cacheKey: "hero-trailers/tmdb/\(key)")
  }

  private func heroTrailers(query: URLQueryItem, cacheKey: String) async -> [HeroTrailerRef] {
    guard let base = configuration.proxyBaseURL,
          var components = URLComponents(url: base.appending(path: "v1/trailers"),
                                         resolvingAgainstBaseURL: false) else { return [] }
    components.queryItems = [query]
    guard let url = components.url else { return [] }
    let entry = await cache.deduped(key: cacheKey, ttl: Self.iviTTL) { [client] in
      (try? await client.getData(url: url)).map { MetadataCache.Entry(payload: $0) }
    }
    guard let entry, let body = try? client.decode(HeroTrailersDTO.self, from: entry.payload) else { return [] }
    let now = Date()
    return body.trailers.compactMap { trailer in
      guard let link = trailer.url.flatMap(URL.init(string:)), link.scheme == "https" else { return nil }
      let expires = trailer.expires.map { Date(timeIntervalSince1970: $0) }
      if let expires, expires <= now { return nil }
      return HeroTrailerRef(source: trailer.source ?? "", url: link, hasSound: trailer.sound ?? true,
                            startSeconds: trailer.start ?? 0, expires: expires, language: trailer.language)
    }
  }

  /// Where a trailer's own picture begins past its opening logo, as the hero measured it
  /// (`POST /v1/trailers/intro`): the worker gives it as that stream's `start` to everyone.
  /// The open trailer hosts whose measured intros are kept and shared (never kino.pub's
  /// own, signed in its path).
  public static func sharesIntro(of url: URL) -> Bool {
    let host = url.host()?.lowercased() ?? ""
    return url.scheme == "https" && introHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) })
  }

  private static let introHosts = ["tvoe.live", "servicecdn.ru", "cdnvideo.ru", "start.ru", "start.film",
                                    "yandex.ru", "yandex.net", "apple.com"]

  public func reportIntro(url trailer: URL, seconds: Double) async {
    guard seconds > 0, seconds <= 30, let base = configuration.proxyBaseURL else { return }
    var request = URLRequest(url: base.appending(path: "v1/trailers/intro"))
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    // The stream's host and path only: a signed link's query is a credential, and the
    // worker keys by host and path anyway.
    guard var components = URLComponents(url: trailer, resolvingAgainstBaseURL: false),
          components.scheme == "https" else { return }
    // Only the open sources the worker hands out (never kino.pub's own, signed in its path).
    guard Self.sharesIntro(of: trailer) else { return }
    components.query = nil
    components.fragment = nil
    components.user = nil
    components.password = nil
    guard let stream = components.url else { return }
    let body: [String: Any] = ["url": stream.absoluteString, "start": (seconds * 10).rounded() / 10]
    request.httpBody = try? JSONSerialization.data(withJSONObject: body)
    request.timeoutInterval = 10
    _ = try? await URLSession.shared.data(for: request)
  }

  /// ivi's free trailers (`/v1/trailers/ivi`): plain MP4s that play without an account, best
  /// first; ivi's own muted background cut where it has one (Sasha, 2026-12-10: «фоновый
  /// ролик то что надо»), else the full trailer. Their links expire (~14 h), so they are kept here half an hour.
  public func iviStreams(kinopub: Int) async -> [IviTrailerStream] {
    guard kinopub > 0 else { return [] }
    return await iviStreams(query: URLQueryItem(name: "kinopub", value: String(kinopub)),
                            cacheKey: "ivi-trailers/\(kinopub)")
  }

  /// The same for a guest's TMDB title (`movie/603`).
  public func iviStreams(tmdb key: String) async -> [IviTrailerStream] {
    guard !key.isEmpty else { return [] }
    return await iviStreams(query: URLQueryItem(name: "tmdb", value: key), cacheKey: "ivi-trailers/tmdb/\(key)")
  }

  private static let iviTTL: TimeInterval = 30 * 60

  private func iviStreams(query: URLQueryItem, cacheKey: String) async -> [IviTrailerStream] {
    guard let base = configuration.proxyBaseURL,
          var components = URLComponents(url: base.appending(path: "v1/trailers/ivi"),
                                         resolvingAgainstBaseURL: false) else { return [] }
    components.queryItems = [query]
    guard let url = components.url else { return [] }
    let entry = await cache.deduped(key: cacheKey, ttl: Self.iviTTL) { [client] in
      (try? await client.getData(url: url)).map { MetadataCache.Entry(payload: $0) }
    }
    guard let entry, let body = try? client.decode(IviTrailersDTO.self, from: entry.payload) else { return [] }
    return body.trailers.compactMap { trailer in
      let full = trailer.mp4.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil }
      let background = trailer.background.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil }
      if let background { return IviTrailerStream(url: background, hasSound: false, fullTrailer: full) }
      return full.map { IviTrailerStream(url: $0, hasSound: true, fullTrailer: nil) }
    }
  }

  private func trailers(query: URLQueryItem, cacheKey: String) async -> [TrailerRef] {
    guard let base = configuration.proxyBaseURL,
          var components = URLComponents(url: base.appending(path: "v1/trailers/tvoe"),
                                         resolvingAgainstBaseURL: false) else { return [] }
    components.queryItems = [query]
    guard let url = components.url else { return [] }
    let entry = await cache.deduped(key: cacheKey, ttl: Self.ttl) { [client] in
      (try? await client.getData(url: url)).map { MetadataCache.Entry(payload: $0) }
    }
    guard let entry, let body = try? client.decode(TVOETrailersDTO.self, from: entry.payload) else { return [] }
    return body.trailerRefs
  }
}

/// One trailer a hero can play (`/v1/trailers`): where its link goes, whether the file has a
/// sound track at all, the second a preview starts at (past a channel's card), and when
/// the link stops working (nil = it does not).
public struct HeroTrailerRef: Sendable, Hashable {
  public let source: String
  public let url: URL
  public let hasSound: Bool
  public let startSeconds: Double
  public let expires: Date?
  public let language: String?
}

/// `{ trailers: [{ source, url, sound, start, expires, language, name }] }`, each field lenient.
struct HeroTrailersDTO: Decodable {
  struct Trailer: Decodable {
    let source: String?
    let url: String?
    let sound: Bool?
    let start: Double?
    let expires: Double?
    let language: String?

    private enum CodingKeys: String, CodingKey { case source, url, sound, start, expires, language }

    init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      source = try? c.decodeIfPresent(String.self, forKey: .source)
      url = try? c.decodeIfPresent(String.self, forKey: .url)
      sound = try? c.decodeIfPresent(Bool.self, forKey: .sound)
      start = try? c.decodeIfPresent(Double.self, forKey: .start)
      expires = try? c.decodeIfPresent(Double.self, forKey: .expires)
      language = try? c.decodeIfPresent(String.self, forKey: .language)
    }
  }
  let trailers: [Trailer]
}

/// One ivi trailer for a hero: ivi's background cut has no sound track at all, so the hero
/// offers neither the speaker nor full screen for it; `fullTrailer` is the one with sound.
public struct IviTrailerStream: Sendable, Hashable {
  public let url: URL
  public let hasSound: Bool
  public let fullTrailer: URL?
}

/// `{ ivi, trailers: [{ id, name, duration, mp4, background, thumbnail, expires, language }] }`.
struct IviTrailersDTO: Decodable {
  struct Trailer: Decodable {
    let mp4: String?
    let background: String?

    private enum CodingKeys: String, CodingKey { case mp4, background }

    init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      mp4 = try? c.decodeIfPresent(String.self, forKey: .mp4)
      background = try? c.decodeIfPresent(String.self, forKey: .background)
    }
  }
  let trailers: [Trailer]
}

/// `{ tvoe, trailers: [{ id, name, duration, hls, thumbnail, published, language }] }`.
struct TVOETrailersDTO: Decodable {
  struct Trailer: Decodable {
    let id: String
    let name: String?
    let duration: Double?
    let hls: String
    let thumbnail: String?
    let published: String?
    let language: String?

    private enum CodingKeys: String, CodingKey { case id, name, duration, hls, thumbnail, published, language }

    /// Lenient past `id` and `hls`: a field of another type (TVOE's `published` came as
    /// `true`, 2026-12-10) is left out rather than failing every trailer of the answer.
    init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      id = try c.decode(String.self, forKey: .id)
      hls = try c.decode(String.self, forKey: .hls)
      name = try? c.decodeIfPresent(String.self, forKey: .name)
      duration = try? c.decodeIfPresent(Double.self, forKey: .duration)
      thumbnail = try? c.decodeIfPresent(String.self, forKey: .thumbnail)
      published = try? c.decodeIfPresent(String.self, forKey: .published)
      language = try? c.decodeIfPresent(String.self, forKey: .language)
    }
  }
  let trailers: [Trailer]

  var trailerRefs: [TrailerRef] {
    trailers.compactMap { trailer in
      guard let stream = URL(string: trailer.hls), stream.scheme == "https" else { return nil }
      return TrailerRef(site: TrailerRef.tvoeSite, key: trailer.id, type: "Trailer", official: true,
                        language: trailer.language, name: trailer.name,
                        publishedAt: trailer.published.flatMap(Self.date),
                        streamURL: stream, stillURL: trailer.thumbnail.flatMap(URL.init(string:)))
    }
  }

  static func date(_ text: String) -> Date? {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withFullDate]
    if let day = formatter.date(from: String(text.prefix(10))) { return day }
    return nil
  }
}
