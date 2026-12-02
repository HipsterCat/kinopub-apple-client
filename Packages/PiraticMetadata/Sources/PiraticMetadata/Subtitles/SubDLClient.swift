//
//  SubDLClient.swift
//  PiraticMetadata
//
//  SubDL (subdl.com) with the viewer's key from subdl.com/panel/api. One search call by
//  IMDb id; each result is a zip on dl.subdl.com, a season pack for some series.
//

import Foundation

public final class SubDLClient: ExternalSubtitleProvider {
  public let id = ExternalSubtitleProviderID.subDL
  private let credentials: any ExternalSubtitleCredentialsProviding
  private let session: URLSession

  static let base = URL(string: "https://api.subdl.com/api/v1/subtitles")!
  static let downloads = URL(string: "https://dl.subdl.com")!

  public init(credentials: any ExternalSubtitleCredentialsProviding, session: URLSession = .shared) {
    self.credentials = credentials
    self.session = session
  }

  public func search(_ query: ExternalSubtitleQuery) async throws -> [ExternalSubtitleCandidate] {
    guard let key = credentials.apiKey(for: id) else { throw ExternalSubtitleError.notConfigured }
    guard let url = Self.searchURL(for: query, key: key) else { return [] }
    let data = try await SubtitleHTTP.get(url, headers: ["Accept": "application/json"], session: session)
    return try Self.candidates(from: data, query: query)
  }

  static func searchURL(for query: ExternalSubtitleQuery, key: String, perPage: Int = 30) -> URL? {
    var items = [
      URLQueryItem(name: "api_key", value: key),
      URLQueryItem(name: "imdb_id", value: query.imdb),
      URLQueryItem(name: "languages", value: query.language.uppercased()),
      URLQueryItem(name: "subs_per_page", value: String(perPage)),
    ]
    if let season = query.season {
      items.append(URLQueryItem(name: "type", value: "tv"))
      items.append(URLQueryItem(name: "season_number", value: String(season)))
      if let episode = query.episode {
        items.append(URLQueryItem(name: "episode_number", value: String(episode)))
      }
    } else {
      items.append(URLQueryItem(name: "type", value: "movie"))
    }
    var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
    components?.queryItems = items
    return components?.url
  }

  struct SearchResponse: Decodable {
    struct Subtitle: Decodable {
      let releaseName: String?
      let name: String?
      let language: String?
      let lang: String?
      let url: String?
      let hi: Bool?
      let fullSeason: Bool?
      let episode: FlexibleInt?
      let episodeFrom: FlexibleInt?
      let episodeEnd: FlexibleInt?
      let season: FlexibleInt?
      enum CodingKeys: String, CodingKey {
        case name, language, lang, url, hi, episode, season
        case releaseName = "release_name"
        case fullSeason = "full_season"
        case episodeFrom = "episode_from"
        case episodeEnd = "episode_end"
      }
    }
    let status: Bool?
    let subtitles: [Subtitle]?
  }

  static func candidates(from data: Data, query: ExternalSubtitleQuery) throws -> [ExternalSubtitleCandidate] {
    let response: SearchResponse
    do {
      response = try JSONDecoder().decode(SearchResponse.self, from: data)
    } catch {
      throw MetadataError.decodingFailed
    }
    guard response.status != false else { return [] }
    return (response.subtitles ?? []).compactMap { sub in
      guard let path = sub.url, !path.isEmpty else { return nil }
      if let code = sub.language, !code.isEmpty, code.lowercased() != query.language { return nil }
      let release = sub.releaseName ?? sub.name ?? ""
      var exact = !query.isEpisode
      if let season = query.season, let episode = query.episode {
        guard let match = matchesEpisode(sub, release: release, season: season, episode: episode) else {
          return nil
        }
        exact = match
      }
      return ExternalSubtitleCandidate(provider: .subDL, handle: path, language: query.language,
                                       release: release, hearingImpaired: sub.hi ?? false,
                                       downloads: nil, isExactEpisode: exact)
    }
  }

  /// True: this very episode. False: a pack that covers it. Nil: another episode.
  private static func matchesEpisode(_ sub: SearchResponse.Subtitle, release: String,
                                     season: Int, episode: Int) -> Bool? {
    if let s = sub.season?.value, s > 0, s != season { return nil }
    // A pack first: SubDL fills `episode` with the pack's first one too.
    if let from = sub.episodeFrom?.value, let end = sub.episodeEnd?.value, end > from {
      return (from...end).contains(episode) ? false : nil
    }
    if sub.fullSeason == true { return false }
    if let e = sub.episode?.value, e > 0 { return e == episode ? true : nil }
    switch ReleaseEpisode.matches(release, season: season, episode: episode) {
    case true?: return true
    case false?: return nil
    case nil: return false
    }
  }

  public func download(_ candidate: ExternalSubtitleCandidate, for query: ExternalSubtitleQuery) async throws -> String {
    let path = candidate.handle.hasPrefix("/") ? candidate.handle : "/" + candidate.handle
    guard let url = URL(string: Self.downloads.absoluteString + path) else { throw ExternalSubtitleError.noFile }
    let zip = try await SubtitleHTTP.get(url, session: session)
    let entries = SubtitleArchive.subtitleEntries(zip)
    guard let entry = SubtitleArchive.pick(entries, season: query.season, episode: query.episode),
          let text = SubtitleText.decode(entry.data, language: query.language) else {
      throw ExternalSubtitleError.noFile
    }
    return text
  }

  public func verify() async throws {
    guard let key = credentials.apiKey(for: id) else { throw ExternalSubtitleError.notConfigured }
    let probe = ExternalSubtitleQuery(imdb: "tt0111161", language: "en")
    guard let url = Self.searchURL(for: probe, key: key, perPage: 1) else { return }
    let data = try await SubtitleHTTP.get(url, headers: ["Accept": "application/json"], session: session)
    // A bad key answers 200 with `status: false` too; anything but `status: true` is no proof.
    struct Status: Decodable { let status: Bool? }
    guard let status = (try? JSONDecoder().decode(Status.self, from: data))?.status else {
      throw MetadataError.decodingFailed
    }
    if !status { throw ExternalSubtitleError.unauthorized }
  }
}

/// A number the API sends as `5`, `"5"` or `""`.
struct FlexibleInt: Decodable, Hashable {
  let value: Int?

  init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if let int = try? container.decode(Int.self) {
      value = int
    } else if let string = try? container.decode(String.self) {
      value = Int(string)
    } else {
      value = nil
    }
  }
}
