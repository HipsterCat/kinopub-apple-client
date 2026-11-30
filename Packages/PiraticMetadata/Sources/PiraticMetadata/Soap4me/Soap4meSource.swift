import Foundation

/// Whether the viewer has soap4.me switched on in Settings › Integrations.
public protocol Soap4meAccessProviding: Sendable {
  var isSoap4meEnabled: Bool { get }
}

/// soap4.me, the series service (Sasha, 2026-11-29: «Оценки оттуда, как провайдера»), through
/// our worker's `GET /v1/soap4me`: its viewers' score with votes, their reviews (Russian), and
/// per-episode scores (`/v1/soap4me/{sid}/episodes`). soap4.me's catalogue carries real
/// IMDb / Kinopoisk ids, so the worker finds a series by id, never by name. Series only.
/// Provider sheet: docs/providers/soap4me.md.
public final class Soap4meSource: MetadataSource, Sendable {
  public let id: MetadataSourceID = .soap4me

  public var isConfigured: Bool { configuration.isConfigured && access.isSoap4meEnabled }

  private let configuration: MetadataConfiguration
  private let access: Soap4meAccessProviding
  private let client: MetadataHTTPClient
  private let cache: MetadataCache

  private static let ttl: TimeInterval = 60 * 60 * 12
  /// The episode list goes sooner: a new episode on soap4.me should show within hours (the
  /// worker reads the catalogue every 3 h and drops a changed series' list).
  private static let episodesTTL: TimeInterval = 60 * 60 * 3

  public init(configuration: MetadataConfiguration,
              access: Soap4meAccessProviding,
              client: MetadataHTTPClient = MetadataHTTPClient(),
              cache: MetadataCache = MetadataCache()) {
    self.configuration = configuration
    self.access = access
    self.client = client
    self.cache = cache
  }

  public func titleMetadata(for identity: MediaIdentity) async throws -> TitleMetadata? {
    guard isConfigured, let base = configuration.proxyBaseURL else { throw MetadataError.notConfigured }
    var meta = TitleMetadata()
    // soap4.me carries series only; a film would only ever miss.
    guard identity.isSeries else { return meta }
    var items: [URLQueryItem] = []
    if identity.kinopubId > 0 { items.append(URLQueryItem(name: "kinopub", value: String(identity.kinopubId))) }
    if let imdb = identity.imdb, imdb.hasPrefix("tt") { items.append(URLQueryItem(name: "imdb", value: imdb)) }
    if let kp = identity.kinopoisk, kp > 0 { items.append(URLQueryItem(name: "kp", value: String(kp))) }
    guard items.count > (identity.kinopubId > 0 ? 1 : 0) else { return meta }
    meta.attribution.insert(.soap4me)
    var components = URLComponents(url: base.appending(path: "v1/soap4me"), resolvingAgainstBaseURL: false)
    components?.queryItems = items
    guard let url = components?.url else { return meta }
    let start = ContinuousClock().now
    let entry = await cache.deduped(key: "soap4me/\(identity.kinopubId)/\(identity.imdb ?? "")/\(identity.kinopoisk ?? 0)",
                                    ttl: Self.ttl) { [client] in
      do {
        return MetadataCache.Entry(payload: try await client.getData(url: url))
      } catch MetadataError.httpStatus(404) {
        return MetadataCache.Entry(payload: Data(), isNegative: true)
      } catch {
        return nil
      }
    }
    let elapsed = MetadataTiming.milliseconds(since: start)
    guard let entry, !entry.isNegative, let dto = try? client.decode(Soap4meTitleDTO.self, from: entry.payload) else {
      meta.debugLog = [SourceDebugEntry(
        source: .soap4me, endpoint: "soap4me", url: url.absoluteString, proxied: true, succeeded: false,
        responseBody: entry == nil ? "No response — network error." : "soap4.me does not carry this series.",
        elapsedMilliseconds: elapsed)]
      return meta
    }
    meta.debugLog = [SourceDebugEntry(
      source: .soap4me, endpoint: "soap4me", url: url.absoluteString, proxied: true, succeeded: true,
      responseBody: String(data: entry.payload, encoding: .utf8) ?? "", elapsedMilliseconds: elapsed)]
    Self.apply(dto, to: &meta)
    return meta
  }

  static func apply(_ dto: Soap4meTitleDTO, to meta: inout TitleMetadata) {
    meta.soap4meID = dto.sid
    let page = dto.url.flatMap(URL.init(string:))
    if let value = dto.rating?.soap, value > 0 {
      meta.externalRatings = [ExternalRating(kind: .soap4me, value: value, votes: dto.rating?.soapVotes, url: page)]
    }
    let parser = ISO8601DateFormatter()
    parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let total = dto.reviewsCount, total > 0 { meta.reviewTotals[.soap4me] = total }
    meta.reviews = (dto.reviews ?? []).map { review in
      Review(
        author: review.user ?? "soap4.me",
        title: "",
        body: review.text,
        date: review.date,
        postedAt: review.date.flatMap { parser.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) },
        helpfulVotes: review.likes ?? 0,
        unhelpfulVotes: review.dislikes ?? 0,
        source: .soap4me,
        language: review.text.range(of: "[а-яёА-ЯЁ]", options: .regularExpression) != nil ? "ru" : nil)
    }
  }

  /// soap4.me's score for one episode of the series `sid` (`TitleMetadata.soap4meID`), read
  /// when the episode's Info opens and kept 12 h (worker and here). Season and episode as
  /// TMDB / TVmaze number them; soap4.me numbers the same way for nearly every series.
  public func episodeInfo(sid: Int, season: Int, episode: Int) async -> Soap4meEpisodeInfo? {
    guard let base = configuration.proxyBaseURL,
          let row = await episodeList(sid: sid)?.first(where: { $0.season == season && $0.episode == episode })
    else { return nil }
    let count = row.comments ?? 0
    // Comments only when the episode has some (the list counts them when the worker is signed in).
    let comments = count > 0 ? await comments(sid: sid, season: season, episode: episode, base: base) : []
    let info = Soap4meEpisodeInfo(sid: sid, season: season, episode: episode,
                                  rating: row.rating.flatMap { $0 > 0 ? $0 : nil },
                                  votes: row.votes.flatMap { $0 > 0 ? $0 : nil },
                                  commentsCount: max(count, comments.count), comments: comments)
    return info.isEmpty ? nil : info
  }

  /// The series' episode list (`/v1/soap4me/{sid}/episodes`), kept 12 h here and on the worker.
  private func episodeList(sid: Int) async -> [Soap4meEpisodesDTO.Episode]? {
    guard isConfigured, let base = configuration.proxyBaseURL else { return nil }
    let url = base.appending(path: "v1/soap4me/\(sid)/episodes")
    let entry = await cache.deduped(key: "soap4me/\(sid)/episodes", ttl: Self.episodesTTL) { [client] in
      do {
        return MetadataCache.Entry(payload: try await client.getData(url: url))
      } catch MetadataError.httpStatus(404) {
        return MetadataCache.Entry(payload: Data(), isNegative: true)
      } catch {
        return nil
      }
    }
    guard let entry, !entry.isNegative else { return nil }
    return (try? client.decode(Soap4meEpisodesDTO.self, from: entry.payload))?.episodes
  }

  /// Every episode's files (audio × quality), keyed `Soap4meSource.episodeKey`, for the
  /// voice / quality picker in the episode's menu. Empty when the worker is not signed in.
  public func files(sid: Int) async -> [String: [Soap4mePlayback.File]] {
    var out: [String: [Soap4mePlayback.File]] = [:]
    for row in await episodeList(sid: sid) ?? [] {
      let files = (row.files ?? []).map(Soap4mePlayback.File.init)
      if !files.isEmpty { out[Self.episodeKey(season: row.season, episode: row.episode)] = files }
    }
    return out
  }

  public static func episodeKey(season: Int, episode: Int) -> String { "\(season)x\(episode)" }

  /// The file to open when the viewer did not pick one: the remembered audio kind when the
  /// episode has it (else Russian voice-over first), then the highest quality not above the
  /// remembered one (else the highest).
  public static func pick(_ files: [Soap4mePlayback.File], translate: Int?, quality: Int?) -> Soap4mePlayback.File? {
    let kinds = files.map(\.translate)
    let kind = translate.flatMap { kinds.contains($0) ? $0 : nil } ?? kinds.max()
    let same = files.filter { $0.translate == kind }
    let capped = quality.map { cap in same.filter { $0.quality <= cap } } ?? same
    return (capped.isEmpty ? same : capped).max { $0.quality < $1.quality }
  }

  /// One episode's comments, read with the worker's own soap4.me account; the best rated
  /// first, replies left out, as reviews from soap4.me.
  private func comments(sid: Int, season: Int, episode: Int, base: URL) async -> [Review] {
    let url = base.appending(path: "v1/soap4me/\(sid)/comments/\(season)/\(episode)")
    let entry = await cache.deduped(key: "soap4me/\(sid)/comments/\(season)/\(episode)", ttl: Self.ttl) { [client] in
      (try? await client.getData(url: url)).map { MetadataCache.Entry(payload: $0) }
    }
    guard let entry, let dto = try? client.decode(Soap4meCommentsDTO.self, from: entry.payload) else { return [] }
    return Self.reviews(dto.comments)
  }

  static func reviews(_ comments: [Soap4meCommentsDTO.Comment]) -> [Review] {
    let parser = ISO8601DateFormatter()
    parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return comments
      .filter { $0.parent == nil && !$0.text.isEmpty }
      .sorted { $0.rating > $1.rating }
      .prefix(commentLimit)
      .map { comment in
        Review(
          author: comment.user ?? "soap4.me",
          title: "",
          body: comment.text,
          date: comment.date,
          postedAt: comment.date.flatMap { parser.date(from: $0) },
          helpfulVotes: max(comment.rating, 0),
          unhelpfulVotes: max(-comment.rating, 0),
          sourceId: comment.id,
          source: .soap4me,
          language: comment.text.range(of: "[а-яёА-ЯЁ]", options: .regularExpression) != nil ? "ru" : nil,
          replyCount: comments.filter { $0.parent == comment.id }.count)
      }
  }

  static let commentLimit = 30

  /// One episode's stream through the worker's soap4.me account: the chosen file (`eid`) or the
  /// best (highest quality, then Russian voice). The worker answers it only to the owner's
  /// devices, so `adminToken` is the worker's ADMIN_TOKEN. Never cached: the link is per play.
  public func playback(sid: Int, season: Int, episode: Int, eid: Int? = nil,
                       adminToken: String) async -> Soap4mePlayback? {
    guard isConfigured, let base = configuration.proxyBaseURL else { return nil }
    var components = URLComponents(url: base.appending(path: "v1/soap4me/\(sid)/play/\(season)/\(episode)"),
                                   resolvingAgainstBaseURL: false)
    if let eid { components?.queryItems = [URLQueryItem(name: "eid", value: String(eid))] }
    guard let url = components?.url,
          let data = try? await client.getData(url: url, headers: ["Authorization": "Bearer \(adminToken)"]),
          let dto = try? client.decode(Soap4mePlayDTO.self, from: data) else { return nil }
    return Self.playback(dto)
  }

  /// Where the viewer stopped in `eid` — and, with `watched`, the episode seen — saved to the
  /// worker's soap4.me account, so soap4.me (and our next open) resumes there.
  @discardableResult
  public func saveProgress(sid: Int, season: Int, episode: Int, eid: Int, time: TimeInterval,
                           watched: Bool, adminToken: String) async -> Bool {
    guard isConfigured, let base = configuration.proxyBaseURL else { return false }
    var request = URLRequest(url: base.appending(path: "v1/soap4me/\(sid)/progress/\(season)/\(episode)"))
    request.httpMethod = "POST"
    request.setValue("Bearer \(adminToken)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try? JSONSerialization.data(withJSONObject: ["eid": eid, "time": Int(time), "watched": watched])
    guard let (_, response) = try? await URLSession.shared.data(for: request) else { return false }
    return (response as? HTTPURLResponse)?.statusCode == 200
  }

  /// A film's stream through the worker's account (owner only), found by its IMDb or
  /// Kinopoisk id in the worker's soap4.me film list.
  public func moviePlayback(imdb: String?, kp: Int?, adminToken: String) async -> Soap4meMoviePlayback? {
    guard isConfigured, let base = configuration.proxyBaseURL else { return nil }
    var items: [URLQueryItem] = []
    if let imdb, imdb.hasPrefix("tt") { items.append(URLQueryItem(name: "imdb", value: imdb)) }
    if let kp, kp > 0 { items.append(URLQueryItem(name: "kp", value: String(kp))) }
    guard !items.isEmpty else { return nil }
    var components = URLComponents(url: base.appending(path: "v1/soap4me/movie/play"), resolvingAgainstBaseURL: false)
    components?.queryItems = items
    guard let url = components?.url,
          let data = try? await client.getData(url: url, headers: ["Authorization": "Bearer \(adminToken)"]),
          let dto = try? client.decode(Soap4meMoviePlayDTO.self, from: data),
          let stream = URL(string: dto.stream) else { return nil }
    return Soap4meMoviePlayback(id: dto.id, streamURL: stream, startFrom: dto.startFrom ?? 0, title: dto.title)
  }

  /// Where the viewer stopped in a film — and, with `watched`, the film seen — on soap4.me.
  @discardableResult
  public func saveMovieProgress(id: Int, time: TimeInterval, watched: Bool, adminToken: String) async -> Bool {
    guard isConfigured, let base = configuration.proxyBaseURL else { return false }
    var request = URLRequest(url: base.appending(path: "v1/soap4me/movie/\(id)/progress"))
    request.httpMethod = "POST"
    request.setValue("Bearer \(adminToken)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try? JSONSerialization.data(withJSONObject: ["time": Int(time), "watched": watched])
    guard let (_, response) = try? await URLSession.shared.data(for: request) else { return false }
    return (response as? HTTPURLResponse)?.statusCode == 200
  }

  /// `ExternalVideo.progressKey` of a soap4.me film, and back.
  public static func movieProgressKey(id: Int) -> String { "soap4me-movie/\(id)" }

  public static func parseMovieProgressKey(_ key: String) -> Int? {
    guard key.hasPrefix("soap4me-movie/") else { return nil }
    return Int(key.dropFirst("soap4me-movie/".count))
  }

  /// `ExternalVideo.progressKey` of a soap4.me episode, and back.
  public static func progressKey(sid: Int, season: Int, episode: Int, eid: Int) -> String {
    "soap4me/\(sid)/\(season)/\(episode)/\(eid)"
  }

  public static func parseProgressKey(_ key: String) -> (sid: Int, season: Int, episode: Int, eid: Int)? {
    let parts = key.split(separator: "/")
    guard parts.count == 5, parts[0] == "soap4me" else { return nil }
    let n = parts.dropFirst().compactMap { Int($0) }
    guard n.count == 4 else { return nil }
    return (n[0], n[1], n[2], n[3])
  }

  static func playback(_ dto: Soap4mePlayDTO) -> Soap4mePlayback? {
    guard let eid = dto.eid, let stream = dto.stream.flatMap(URL.init(string:)) else { return nil }
    return Soap4mePlayback(
      sid: dto.sid, season: dto.season, episode: dto.episode, eid: eid, streamURL: stream,
      files: (dto.files ?? []).map(Soap4mePlayback.File.init),
      startFrom: dto.startFrom ?? 0, title: dto.title)
  }
}

/// A soap4.me film ready to play (its description's `stream_url`).
public struct Soap4meMoviePlayback: Sendable, Equatable {
  public let id: Int
  public let streamURL: URL
  /// Where the account stopped watching, seconds.
  public let startFrom: Double
  public let title: String?
}

/// The worker's `/v1/soap4me/movie/play`.
struct Soap4meMoviePlayDTO: Decodable {
  let id: Int
  let stream: String
  let startFrom: Double?
  let title: String?
}

/// A soap4.me episode ready to play: a progressive MP4 that AVPlayer opens as is.
public struct Soap4mePlayback: Sendable, Equatable {
  public struct File: Sendable, Equatable, Identifiable {
    public let eid: Int
    /// 1 SD · 2 HD · 3 Full HD · 4 4K.
    public let quality: Int
    public let qualityName: String?
    /// 1 original · 2 original with subtitles · 3 voice-over with subtitles · 4 voice-over.
    public let translate: Int
    public var id: Int { eid }

    public init(eid: Int, quality: Int, qualityName: String?, translate: Int) {
      self.eid = eid
      self.quality = quality
      self.qualityName = qualityName
      self.translate = translate
    }

    init(_ dto: Soap4meFileDTO) {
      self.init(eid: dto.eid, quality: dto.quality, qualityName: dto.qualityName, translate: dto.translate)
    }
  }

  public let sid: Int
  public let season: Int
  public let episode: Int
  public let eid: Int
  public let streamURL: URL
  public let files: [File]
  /// Where the account stopped watching, seconds.
  public let startFrom: Int
  /// The episode's name on soap4.me (Russian when it has one).
  public let title: String?
}

/// soap4.me on one episode: its score, 0…10, with voters, and its viewers' comments.
public struct Soap4meEpisodeInfo: Sendable, Equatable {
  public let sid: Int
  public let season: Int
  public let episode: Int
  public let rating: Double?
  public let votes: Int?
  public let commentsCount: Int
  public let comments: [Review]

  public init(sid: Int, season: Int, episode: Int, rating: Double?, votes: Int?,
              commentsCount: Int = 0, comments: [Review] = []) {
    self.sid = sid
    self.season = season
    self.episode = episode
    self.rating = rating
    self.votes = votes
    self.commentsCount = commentsCount
    self.comments = comments
  }

  public var isEmpty: Bool { rating == nil && comments.isEmpty }
}

/// The worker's answer (`workers/tmdb-proxy/src/soap4me.js`, `compactTitle`).
struct Soap4meTitleDTO: Decodable {
  struct Rating: Decodable {
    let soap: Double?
    let soapVotes: Int?
  }
  struct Review: Decodable {
    let text: String
    let date: String?
    let likes: Int?
    let dislikes: Int?
    let user: String?
  }
  let sid: Int
  let url: String?
  let rating: Rating?
  let reviewsCount: Int?
  let reviews: [Review]?
}

/// `compactEpisodes` in the worker.
struct Soap4meEpisodesDTO: Decodable {
  struct Episode: Decodable {
    let season: Int
    let episode: Int
    let rating: Double?
    let votes: Int?
    let comments: Int?
    let files: [Soap4meFileDTO]?
  }
  let episodes: [Episode]
}

/// One file of an episode as the worker lists it (`compactFiles`): no hash.
struct Soap4meFileDTO: Decodable {
  let eid: Int
  let quality: Int
  let qualityName: String?
  let translate: Int
}

/// The worker's `/v1/soap4me/{sid}/play/{s}/{e}` (`soapPlay`).
struct Soap4mePlayDTO: Decodable {
  let sid: Int
  let season: Int
  let episode: Int
  let eid: Int?
  let files: [Soap4meFileDTO]?
  let stream: String?
  let startFrom: Int?
  let title: String?
}

/// The worker's `/v1/soap4me/{sid}/comments/{s}/{e}` (`compactComments`).
struct Soap4meCommentsDTO: Decodable {
  struct Comment: Decodable {
    let id: Int?
    let parent: Int?
    let date: String?
    let text: String
    let rating: Int
    let user: String?
  }
  let comments: [Comment]
}
