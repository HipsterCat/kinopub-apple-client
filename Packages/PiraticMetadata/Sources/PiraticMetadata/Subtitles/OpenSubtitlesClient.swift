//
//  OpenSubtitlesClient.swift
//  PiraticMetadata
//
//  OpenSubtitles REST v1 (api.opensubtitles.com). The viewer's consumer key from
//  opensubtitles.com/consumers on every call; their account, when given, for the download
//  quota (5 a day without one, 20 with a free account). Searching costs nothing; only
//  `/download` is counted, so a file is asked for only once the viewer picks the track.
//

import Foundation

public final class OpenSubtitlesClient: ExternalSubtitleProvider {
  public let id = ExternalSubtitleProviderID.openSubtitles
  private let credentials: any ExternalSubtitleCredentialsProviding
  private let session: URLSession
  private let tokens = TokenStore()

  static let base = URL(string: "https://api.opensubtitles.com/api/v1")!

  public init(credentials: any ExternalSubtitleCredentialsProviding, session: URLSession = .shared) {
    self.credentials = credentials
    self.session = session
  }

  // MARK: Search

  public func search(_ query: ExternalSubtitleQuery) async throws -> [ExternalSubtitleCandidate] {
    guard let key = credentials.apiKey(for: id) else { throw ExternalSubtitleError.notConfigured }
    guard let url = Self.searchURL(for: query) else { return [] }
    let data = try await SubtitleHTTP.get(url, headers: headers(key: key), session: session)
    return try Self.candidates(from: data, query: query)
  }

  /// Parameters sorted and lower-case, as the API asks (otherwise it answers a redirect).
  static func searchURL(for query: ExternalSubtitleQuery) -> URL? {
    var items: [URLQueryItem] = [URLQueryItem(name: "languages", value: query.language)]
    if let season = query.season, let episode = query.episode {
      items.append(URLQueryItem(name: "parent_imdb_id", value: query.imdbNumber))
      items.append(URLQueryItem(name: "season_number", value: String(season)))
      items.append(URLQueryItem(name: "episode_number", value: String(episode)))
    } else {
      items.append(URLQueryItem(name: "imdb_id", value: query.imdbNumber))
    }
    var components = URLComponents(url: base.appendingPathComponent("subtitles"), resolvingAgainstBaseURL: false)
    components?.queryItems = items.sorted { $0.name < $1.name }
    return components?.url
  }

  struct SearchResponse: Decodable {
    struct Item: Decodable {
      struct Attributes: Decodable {
        struct File: Decodable {
          let fileID: Int
          let fileName: String?
          enum CodingKeys: String, CodingKey {
            case fileID = "file_id"
            case fileName = "file_name"
          }
        }
        struct Feature: Decodable {
          let seasonNumber: Int?
          let episodeNumber: Int?
          enum CodingKeys: String, CodingKey {
            case seasonNumber = "season_number"
            case episodeNumber = "episode_number"
          }
        }
        let language: String?
        let release: String?
        let hearingImpaired: Bool?
        let downloadCount: Int?
        let foreignPartsOnly: Bool?
        let aiTranslated: Bool?
        let machineTranslated: Bool?
        let files: [File]
        let featureDetails: Feature?
        enum CodingKeys: String, CodingKey {
          case language, release, files
          case hearingImpaired = "hearing_impaired"
          case downloadCount = "download_count"
          case foreignPartsOnly = "foreign_parts_only"
          case aiTranslated = "ai_translated"
          case machineTranslated = "machine_translated"
          case featureDetails = "feature_details"
        }
      }
      let attributes: Attributes
    }
    let data: [Item]
  }

  static func candidates(from data: Data, query: ExternalSubtitleQuery) throws -> [ExternalSubtitleCandidate] {
    let response: SearchResponse
    do {
      response = try JSONDecoder().decode(SearchResponse.self, from: data)
    } catch {
      throw MetadataError.decodingFailed
    }
    return response.data.compactMap { item in
      let a = item.attributes
      // Signage-only and machine-made tracks are not a stand-in for real subtitles.
      guard let file = a.files.first, a.foreignPartsOnly != true,
            a.machineTranslated != true, a.aiTranslated != true,
            (a.language ?? query.language).lowercased().hasPrefix(query.language) else { return nil }
      var exact = !query.isEpisode
      if let season = query.season, let episode = query.episode {
        if let s = a.featureDetails?.seasonNumber, let e = a.featureDetails?.episodeNumber {
          guard s == season, e == episode else { return nil }
          exact = true
        }
      }
      return ExternalSubtitleCandidate(provider: .openSubtitles, handle: String(file.fileID),
                                       language: query.language,
                                       release: a.release ?? file.fileName ?? "",
                                       hearingImpaired: a.hearingImpaired ?? false,
                                       downloads: a.downloadCount, isExactEpisode: exact)
    }
  }

  // MARK: Download

  public func download(_ candidate: ExternalSubtitleCandidate, for query: ExternalSubtitleQuery) async throws -> String {
    guard let key = credentials.apiKey(for: id) else { throw ExternalSubtitleError.notConfigured }
    guard let fileID = Int(candidate.handle) else { throw ExternalSubtitleError.noFile }
    var request = URLRequest(url: Self.base.appendingPathComponent("download"))
    request.httpMethod = "POST"
    for (name, value) in headers(key: key) { request.setValue(value, forHTTPHeaderField: name) }
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    if let token = try await token(key: key) {
      request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    }
    request.httpBody = try JSONSerialization.data(withJSONObject: ["file_id": fileID, "sub_format": "srt"])
    let data = try await SubtitleHTTP.data(request, session: session)

    struct Link: Decodable { let link: String? }
    guard let link = (try? JSONDecoder().decode(Link.self, from: data))?.link,
          let url = URL(string: link) else { throw ExternalSubtitleError.noFile }
    // The link is the file itself, on their CDN; nothing of ours is sent with it.
    let file = try await SubtitleHTTP.get(url, session: session)
    guard let text = SubtitleText.decode(file, language: query.language) else { throw ExternalSubtitleError.noFile }
    return text
  }

  /// Signs in to check a key and an account together (Settings). Nil account: the key alone.
  public func verify() async throws {
    guard let key = credentials.apiKey(for: id) else { throw ExternalSubtitleError.notConfigured }
    await tokens.clear()
    if credentials.openSubtitlesLogin() != nil {
      _ = try await token(key: key)
    } else {
      // Any keyed call that a bad key fails: the formats list is tiny.
      _ = try await SubtitleHTTP.get(Self.base.appendingPathComponent("infos/formats"),
                                     headers: headers(key: key), session: session)
    }
  }

  private func headers(key: String) -> [String: String] {
    ["Api-Key": key, "Accept": "application/json"]
  }

  /// The account's token, signed in on first use and kept for a day; nil without an account.
  private func token(key: String) async throws -> String? {
    guard let login = credentials.openSubtitlesLogin() else { return nil }
    if let cached = await tokens.token(for: login.username) { return cached }
    var request = URLRequest(url: Self.base.appendingPathComponent("login"))
    request.httpMethod = "POST"
    for (name, value) in headers(key: key) { request.setValue(value, forHTTPHeaderField: name) }
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONSerialization.data(withJSONObject: ["username": login.username,
                                                                   "password": login.password])
    let data = try await SubtitleHTTP.data(request, session: session)
    struct Login: Decodable { let token: String? }
    guard let token = (try? JSONDecoder().decode(Login.self, from: data))?.token else {
      throw ExternalSubtitleError.unauthorized
    }
    await tokens.store(token, for: login.username)
    return token
  }

  private actor TokenStore {
    private var value: (username: String, token: String, expires: Date)?

    func token(for username: String) -> String? {
      guard let value, value.username == username, value.expires > Date() else { return nil }
      return value.token
    }

    func store(_ token: String, for username: String) {
      value = (username, token, Date().addingTimeInterval(23 * 3600))
    }

    func clear() { value = nil }
  }
}
