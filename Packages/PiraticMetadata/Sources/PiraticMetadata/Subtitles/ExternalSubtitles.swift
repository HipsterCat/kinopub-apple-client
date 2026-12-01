//
//  ExternalSubtitles.swift
//  PiraticMetadata
//
//  Subtitles from outside kino.pub — OpenSubtitles, SubDL, SubSource — for a language the
//  stream does not carry (Sasha, 2026-12-01). Each service is asked with the viewer's own
//  key, straight from the device: nothing goes through our worker.
//
//  API facts, as their working clients use them (2026-12-01; the services' own doc pages
//  could not be opened from the cloud):
//  - OpenSubtitles REST v1, `api.opensubtitles.com/api/v1`: `Api-Key` + a named
//    `User-Agent` on every call; `GET /subtitles` (ids without `tt`, params sorted, else a
//    redirect); `POST /download {file_id}` → a one-off `link` to the file. Downloads are
//    counted: 5 a day without an account, 20 with a free one (`POST /login` → Bearer).
//  - SubDL, `api.subdl.com/api/v1/subtitles?api_key=…` — `imdb_id` with `tt`, `type`,
//    `season_number`, `episode_number`, `languages` (upper-case two letters). Files are zips
//    at `dl.subdl.com` + the result's `url`.
//  - SubSource, `api.subsource.net/api/v1`, `X-API-Key`: `GET /movies/search?searchType=imdb`
//    (a series answers one row per season), `GET /subtitles?movieId=&language=russian`,
//    `GET /subtitles/{id}/download` → a zip.
//

import Foundation
import PiraticLogging

public enum ExternalSubtitleProviderID: String, Sendable, CaseIterable, Codable, Hashable {
  case openSubtitles
  case subDL
  case subSource

  /// As the services write their own names.
  public var displayName: String {
    switch self {
    case .openSubtitles: "OpenSubtitles"
    case .subDL: "SubDL"
    case .subSource: "SubSource"
    }
  }
}

/// What is being watched, in the official numbering (IMDb's / TMDB's, which all three
/// services use) — never kino.pub's season blocks.
public struct ExternalSubtitleQuery: Sendable, Hashable, Codable {
  /// `tt0111161`. For an episode, the series' id.
  public var imdb: String
  public var season: Int?
  public var episode: Int?
  /// ISO 639-1, `ru`.
  public var language: String

  public init(imdb: String, season: Int? = nil, episode: Int? = nil, language: String) {
    let digits = imdb.lowercased().hasPrefix("tt") ? String(imdb.dropFirst(2)) : imdb
    self.imdb = "tt" + String(repeating: "0", count: max(0, 7 - digits.count)) + digits
    self.season = season
    self.episode = episode
    self.language = language.lowercased()
  }

  public var isEpisode: Bool { season != nil && episode != nil }

  /// The id as a number, how OpenSubtitles wants it.
  var imdbNumber: String {
    let digits = imdb.dropFirst(2).drop { $0 == "0" }
    return digits.isEmpty ? "0" : String(digits)
  }
}

/// One subtitle a service offers.
public struct ExternalSubtitleCandidate: Sendable, Hashable, Codable {
  public var provider: ExternalSubtitleProviderID
  /// What the provider needs to download it: a file id, a zip path, a subtitle id.
  public var handle: String
  public var language: String
  public var release: String
  public var hearingImpaired: Bool
  public var downloads: Int?
  /// The service matched the file itself (OpenSubtitles' hash) or names this exact episode.
  public var isExactEpisode: Bool

  public init(provider: ExternalSubtitleProviderID, handle: String, language: String, release: String,
              hearingImpaired: Bool, downloads: Int?, isExactEpisode: Bool) {
    self.provider = provider
    self.handle = handle
    self.language = language
    self.release = release
    self.hearingImpaired = hearingImpaired
    self.downloads = downloads
    self.isExactEpisode = isExactEpisode
  }
}

public enum ExternalSubtitleError: Error, Sendable, Equatable {
  case notConfigured
  /// The key or the account was refused.
  case unauthorized
  /// Today's downloads are used up (OpenSubtitles 406) or the service asks to slow down.
  case quotaExceeded
  case noFile
  case httpStatus(Int)
}

/// The viewer's keys, read fresh on every call (the app keeps them in the Keychain).
public protocol ExternalSubtitleCredentialsProviding: Sendable {
  func apiKey(for provider: ExternalSubtitleProviderID) -> String?
  /// OpenSubtitles' account, when the viewer gave one: more downloads a day.
  func openSubtitlesLogin() -> (username: String, password: String)?
}

public protocol ExternalSubtitleProvider: Sendable {
  var id: ExternalSubtitleProviderID { get }
  func search(_ query: ExternalSubtitleQuery) async throws -> [ExternalSubtitleCandidate]
  /// The subtitle's text, decoded (SRT or WebVTT), ready for `SubtitleText.webVTT`.
  func download(_ candidate: ExternalSubtitleCandidate, for query: ExternalSubtitleQuery) async throws -> String
}

/// The three services in the order they are asked and preferred.
public struct ExternalSubtitleSources: Sendable {
  public let providers: [any ExternalSubtitleProvider]

  public init(credentials: any ExternalSubtitleCredentialsProviding, session: URLSession = .shared) {
    providers = [
      OpenSubtitlesClient(credentials: credentials, session: session),
      SubDLClient(credentials: credentials, session: session),
      SubSourceClient(credentials: credentials, session: session),
    ]
  }

  public init(providers: [any ExternalSubtitleProvider]) {
    self.providers = providers
  }

  /// Every configured service asked at once; the best candidate overall, or nil.
  /// A service that fails, is not set up or does not answer within `patience` seconds
  /// simply has nothing to offer: one slow service never hides another's find.
  public func best(for query: ExternalSubtitleQuery,
                   enabled: Set<ExternalSubtitleProviderID>,
                   patience: Double = 3.5) async -> ExternalSubtitleCandidate? {
    let asked = providers.filter { enabled.contains($0.id) }
    guard !asked.isEmpty else { return nil }
    let found = await withTaskGroup(of: [ExternalSubtitleCandidate].self) { group in
      for provider in asked {
        group.addTask {
          // URLSession's async calls stop on cancellation, so the loser ends promptly.
          await withTaskGroup(of: [ExternalSubtitleCandidate]?.self) { race in
            race.addTask { (try? await provider.search(query)) ?? [] }
            race.addTask {
              try? await Task.sleep(for: .seconds(patience))
              return nil
            }
            let first = await race.next() ?? nil
            race.cancelAll()
            return first ?? []
          }
        }
      }
      var all: [ExternalSubtitleCandidate] = []
      for await batch in group { all += batch }
      return all
    }
    let order = asked.map(\.id)
    return Self.rank(found, order: order).first
  }

  /// Exact episode first, then not hearing-impaired, then the service order, then the most
  /// downloaded.
  static func rank(_ candidates: [ExternalSubtitleCandidate],
                   order: [ExternalSubtitleProviderID]) -> [ExternalSubtitleCandidate] {
    candidates.sorted { a, b in
      if a.isExactEpisode != b.isExactEpisode { return a.isExactEpisode }
      if a.hearingImpaired != b.hearingImpaired { return !a.hearingImpaired }
      let ai = order.firstIndex(of: a.provider) ?? order.count
      let bi = order.firstIndex(of: b.provider) ?? order.count
      if ai != bi { return ai < bi }
      return (a.downloads ?? 0) > (b.downloads ?? 0)
    }
  }

  public func download(_ candidate: ExternalSubtitleCandidate, for query: ExternalSubtitleQuery) async throws -> String {
    guard let provider = providers.first(where: { $0.id == candidate.provider }) else {
      throw ExternalSubtitleError.notConfigured
    }
    return try await provider.download(candidate, for: query)
  }
}

/// Shared HTTP plumbing for the three clients.
enum SubtitleHTTP {
  static let userAgent = "Piratic v1.0"

  static func data(_ request: URLRequest, session: URLSession) async throws -> Data {
    var request = request
    request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
    request.timeoutInterval = 15
    let activity = NetworkActivity.begin(request)
    defer { NetworkActivity.end(activity) }
    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse else { throw ExternalSubtitleError.httpStatus(-1) }
    switch http.statusCode {
    case 200..<300: return data
    case 401, 403: throw ExternalSubtitleError.unauthorized
    case 406, 429: throw ExternalSubtitleError.quotaExceeded
    default: throw ExternalSubtitleError.httpStatus(http.statusCode)
    }
  }

  static func get(_ url: URL, headers: [String: String] = [:], session: URLSession) async throws -> Data {
    var request = URLRequest(url: url)
    for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
    return try await data(request, session: session)
  }
}

/// Season / episode markers in a release name: `S02E05`, `2x05`, `S02E05-E07`.
enum ReleaseEpisode {
  /// True when the name says this episode; false when it names another; nil when it is silent.
  static func matches(_ release: String, season: Int, episode: Int) -> Bool? {
    let text = release.lowercased()
    if let match = text.firstMatch(of: #/s(\d{1,2})[ ._-]?e(\d{1,4})(?:-e?(\d{1,4}))?/#) {
      guard let s = Int(match.1), let e = Int(match.2) else { return nil }
      if s != season { return false }
      if let endText = match.3, let end = Int(endText), end > e { return (e...end).contains(episode) }
      return e == episode
    }
    if let match = text.firstMatch(of: #/\b(\d{1,2})x(\d{1,3})\b/#) {
      guard let s = Int(match.1), let e = Int(match.2) else { return nil }
      return s == season && e == episode
    }
    return nil
  }
}
