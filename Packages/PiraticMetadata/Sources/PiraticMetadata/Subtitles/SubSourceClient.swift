//
//  SubSourceClient.swift
//  PiraticMetadata
//
//  SubSource (subsource.net, Subscene's successor) with the viewer's key. A title is found
//  by IMDb id first — a series answers one row per season — then its subtitles are listed
//  by language. Each file is a zip, sometimes a season pack.
//

import Foundation

public final class SubSourceClient: ExternalSubtitleProvider {
  public let id = ExternalSubtitleProviderID.subSource
  private let credentials: any ExternalSubtitleCredentialsProviding
  private let session: URLSession

  static let base = URL(string: "https://api.subsource.net/api/v1")!

  public init(credentials: any ExternalSubtitleCredentialsProviding, session: URLSession = .shared) {
    self.credentials = credentials
    self.session = session
  }

  public func search(_ query: ExternalSubtitleQuery) async throws -> [ExternalSubtitleCandidate] {
    guard let key = credentials.apiKey(for: id) else { throw ExternalSubtitleError.notConfigured }
    guard let language = Self.languageName(query.language) else { return [] }
    let titles = try await get("movies/search", ["searchType": "imdb", "imdb": query.imdb], key: key)
    guard let movieID = try Self.movieID(from: titles, season: query.season) else { return [] }
    let list = try await get("subtitles", ["movieId": String(movieID), "language": language, "limit": "100"], key: key)
    return try Self.candidates(from: list, query: query)
  }

  private func get(_ path: String, _ params: [String: String], key: String) async throws -> Data {
    var components = URLComponents(url: Self.base.appendingPathComponent(path), resolvingAgainstBaseURL: false)
    components?.queryItems = params.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
    guard let url = components?.url else { throw MetadataError.badURL }
    return try await SubtitleHTTP.get(url, headers: ["X-API-Key": key, "Accept": "application/json"], session: session)
  }

  struct TitlesResponse: Decodable {
    struct Title: Decodable {
      let movieId: Int
      let type: String?
      let season: FlexibleInt?
    }
    let success: Bool?
    let data: [Title]?
  }

  static func movieID(from data: Data, season: Int?) throws -> Int? {
    let response: TitlesResponse
    do {
      response = try JSONDecoder().decode(TitlesResponse.self, from: data)
    } catch {
      throw MetadataError.decodingFailed
    }
    let titles = response.data ?? []
    guard let season else { return titles.first?.movieId }
    return titles.first { $0.season?.value == season }?.movieId
  }

  struct SubtitlesResponse: Decodable {
    struct Subtitle: Decodable {
      let subtitleId: Int
      let language: String?
      let releaseInfo: ReleaseInfo?
      let hearingImpaired: Bool?
      let downloads: Int?
    }
    /// A string, or a list of release names.
    struct ReleaseInfo: Decodable {
      let text: String
      init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let list = try? container.decode([String].self) {
          text = list.joined(separator: " | ")
        } else {
          text = (try? container.decode(String.self)) ?? ""
        }
      }
    }
    let success: Bool?
    let data: [Subtitle]?
  }

  static func candidates(from data: Data, query: ExternalSubtitleQuery) throws -> [ExternalSubtitleCandidate] {
    let response: SubtitlesResponse
    do {
      response = try JSONDecoder().decode(SubtitlesResponse.self, from: data)
    } catch {
      throw MetadataError.decodingFailed
    }
    return (response.data ?? []).compactMap { sub in
      let release = sub.releaseInfo?.text ?? ""
      var exact = !query.isEpisode
      if let season = query.season, let episode = query.episode {
        switch ReleaseEpisode.matches(release, season: season, episode: episode) {
        case true?: exact = true
        case false?: return nil
        case nil: exact = false  // a season pack, or silent: the zip decides
        }
      }
      return ExternalSubtitleCandidate(provider: .subSource, handle: String(sub.subtitleId),
                                       language: query.language, release: release,
                                       hearingImpaired: sub.hearingImpaired ?? false,
                                       downloads: sub.downloads, isExactEpisode: exact)
    }
  }

  public func download(_ candidate: ExternalSubtitleCandidate, for query: ExternalSubtitleQuery) async throws -> String {
    guard let key = credentials.apiKey(for: id) else { throw ExternalSubtitleError.notConfigured }
    let url = Self.base.appendingPathComponent("subtitles/\(candidate.handle)/download")
    let zip = try await SubtitleHTTP.get(url, headers: ["X-API-Key": key, "Accept": "application/zip"], session: session)
    let entries = SubtitleArchive.subtitleEntries(zip)
    guard let entry = SubtitleArchive.pick(entries, season: query.season, episode: query.episode),
          let text = SubtitleText.decode(entry.data, language: query.language) else {
      throw ExternalSubtitleError.noFile
    }
    return text
  }

  public func verify() async throws {
    guard let key = credentials.apiKey(for: id) else { throw ExternalSubtitleError.notConfigured }
    _ = try await get("movies/search", ["searchType": "imdb", "imdb": "tt0111161"], key: key)
  }

  /// SubSource names languages in full, lower-case English.
  static func languageName(_ code: String) -> String? {
    let names: [String: String] = [
      "en": "english", "ru": "russian", "uk": "ukrainian", "de": "german", "fr": "french",
      "es": "spanish", "it": "italian", "pt": "portuguese", "pl": "polish", "fi": "finnish",
      "sv": "swedish", "no": "norwegian", "da": "danish", "ro": "romanian", "tr": "turkish",
      "he": "hebrew", "hi": "hindi", "zh": "chinese", "ja": "japanese", "ko": "korean",
      "nl": "dutch", "cs": "czech", "hu": "hungarian", "el": "greek", "ar": "arabic",
      "fa": "farsi_persian", "bg": "bulgarian", "sr": "serbian", "hr": "croatian",
      "id": "indonesian", "vi": "vietnamese", "th": "thai", "ms": "malay",
    ]
    return names[code.lowercased()]
  }
}
