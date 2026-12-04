//
//  PlexLiveTV.swift
//  Piratic
//
//  A viewer's Plex Media Server as a TV source: the servers their Plex account reaches
//  (signed in with Plex's PIN, `PlexAccount`), the server's DVRs (Live TV & DVR: a tuner
//  or an M3U tuner such as Threadfin), their channels and guide, and a playable stream.
//
//  The calls are Plex's as Plozz, strimr and Rivulet make them (studied 2026-12-04; GPL /
//  PolyForm code, so this is our own): `plex.tv/api/v2/resources` lists servers with their
//  connections (local, remote, relay) and a server token; `/livetv/dvrs` names each DVR's
//  lineup; `/{lineup}/lineups/dvr/channels` lists channels and `/{lineup}/grid` the guide;
//  `POST /livetv/dvrs/{dvr}/channels/{channel}/tune` opens a session, which the universal
//  transcoder serves as HLS (`/video/:/transcode/universal/start.m3u8?path=…`).
//  Plex JSON is loose (numbers as strings and back), so it is read as plain dictionaries.
//

import Foundation

struct PlexServerClient: Sendable {
  let baseURL: URL
  let token: String

  enum ClientError: LocalizedError {
    case noServer
    case unreachable
    case noLiveTV
    case noStream
    case http(Int)

    var errorDescription: String? {
      switch self {
      case .noServer: "TVSource_Error_PlexNoServer".localized
      case .unreachable: "TVSource_Error_Unreachable".localized
      case .noLiveTV: "TVSource_Error_PlexNoLiveTV".localized
      case .noStream: "TVSource_Error_NoStream".localized
      case .http(let code): String(format: "TVSource_Error_HTTP".localized, code)
      }
    }
  }

  // MARK: - Servers of the account

  struct Server: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let token: String
    /// Local first, then remote, relay last.
    let addresses: [URL]
    let owned: Bool
  }

  static func servers(accountToken: String) async throws -> [Server] {
    var parts = URLComponents(string: "https://plex.tv/api/v2/resources")!
    parts.queryItems = [URLQueryItem(name: "includeHttps", value: "1"), URLQueryItem(name: "includeRelay", value: "1")]
    let data = try await request(parts.url!, token: accountToken)
    guard let list = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
    return list.compactMap { device in
      guard (device["provides"] as? String)?.contains("server") == true,
            let id = device["clientIdentifier"] as? String else { return nil }
      let connections = (device["connections"] as? [[String: Any]] ?? []).sorted { lhs, rhs in
        func rank(_ c: [String: Any]) -> Int {
          if (c["relay"] as? Bool) == true { return 2 }
          return (c["local"] as? Bool) == true ? 0 : 1
        }
        return rank(lhs) < rank(rhs)
      }
      return Server(id: id,
                    name: device["name"] as? String ?? "Plex",
                    token: device["accessToken"] as? String ?? accountToken,
                    addresses: connections.compactMap { ($0["uri"] as? String).flatMap(URL.init(string:)) },
                    owned: (device["owned"] as? Bool) ?? false)
    }
  }

  /// The first address of `server` that answers, tried in its order.
  static func reachableAddress(of server: Server) async -> URL? {
    for address in server.addresses {
      if (try? await request(address.appending(path: "identity"), token: server.token, timeout: 5)) != nil {
        return address
      }
    }
    return nil
  }

  // MARK: - Live TV

  struct Lineup: Sendable {
    let dvrKey: String
    let identifier: String
  }

  func lineups() async throws -> [Lineup] {
    let container = try await json("livetv/dvrs")
    let dvrs = Self.dictionaries(container["Dvr"])
    return dvrs.compactMap { dvr in
      guard let key = Self.string(dvr["key"]), let lineup = Self.string(dvr["lineup"]) else { return nil }
      return Lineup(dvrKey: key, identifier: lineup)
    }
  }

  struct Channel: Sendable {
    let identifier: String
    let dvrKey: String
    let lineup: String
    let title: String
    let number: String?
    let thumb: URL?
  }

  func channels() async throws -> [Channel] {
    let lineups = try await lineups()
    guard !lineups.isEmpty else { throw ClientError.noLiveTV }
    var result: [Channel] = []
    var seen = Set<String>()
    for lineup in lineups {
      guard let container = try? await json("\(lineup.identifier)/lineups/dvr/channels") else { continue }
      for item in Self.dictionaries(container["Channel"] ?? container["Metadata"]) {
        let key = Self.string(item["identifier"])
          ?? Self.string(item["key"]).map { ($0 as NSString).lastPathComponent }
        guard let identifier = key, !identifier.isEmpty, seen.insert(identifier).inserted else { continue }
        let thumb = Self.string(item["thumb"]).flatMap { thumb -> URL? in
          if thumb.hasPrefix("http") { return URL(string: thumb) }
          return transcodedImage(thumb)
        }
        result.append(Channel(identifier: identifier, dvrKey: lineup.dvrKey, lineup: lineup.identifier,
                              title: Self.string(item["title"] ?? item["callSign"]) ?? identifier,
                              number: Self.string(item["channelVcn"] ?? item["number"]),
                              thumb: thumb))
      }
    }
    return result
  }

  /// Each channel's programmes around now, by Plex channel identifier.
  func programmes(lineups: [String], from: Date, to: Date) async throws -> [String: [EPGProgram]] {
    var result: [String: [EPGProgram]] = [:]
    for lineup in lineups {
      let query = [URLQueryItem(name: "type", value: "1,4"),
                   URLQueryItem(name: "endsAt>", value: String(Int(from.timeIntervalSince1970))),
                   URLQueryItem(name: "beginsAt<", value: String(Int(to.timeIntervalSince1970)))]
      guard let container = try? await json("\(lineup)/grid", query: query) else { continue }
      var metadata = Self.dictionaries(container["Metadata"])
      for hub in Self.dictionaries(container["Hub"]) { metadata += Self.dictionaries(hub["Metadata"]) }
      for item in metadata {
        let show = Self.string(item["grandparentTitle"])
        let name = Self.string(item["title"]) ?? ""
        let title = [show, name].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
        guard !title.isEmpty else { continue }
        for media in Self.dictionaries(item["Media"]) {
          guard let channel = Self.string(media["channelIdentifier"]),
                let begins = Self.double(media["beginsAt"]), let ends = Self.double(media["endsAt"]),
                ends > begins else { continue }
          result[channel, default: []].append(EPGProgram(
            title: title,
            start: Date(timeIntervalSince1970: begins),
            stop: Date(timeIntervalSince1970: ends),
            live: Self.string(media["premiere"]) == "1" ? true : nil,
            summary: Self.string(item["summary"])))
        }
      }
    }
    return result.mapValues { $0.sorted { $0.start < $1.start } }
  }

  /// Tunes the channel and answers with the session as HLS. Plex keeps a tuner per session
  /// id; a new play tunes again.
  func streamURL(dvrKey: String, channel: String) async throws -> URL {
    let session = UUID().uuidString
    let container = try await json("livetv/dvrs/\(dvrKey)/channels/\(channel)/tune",
                                   query: [URLQueryItem(name: "X-Plex-Session-Identifier", value: session)],
                                   method: "POST")
    var metadata = Self.dictionaries(container["Metadata"]).first
    if metadata == nil {
      metadata = Self.dictionaries(container["MediaSubscription"])
        .flatMap { Self.dictionaries($0["MediaGrabOperation"]) }
        .compactMap { ($0["Metadata"] as? [String: Any]) ?? Self.dictionaries($0["Metadata"]).first }
        .first
    }
    guard let path = metadata.flatMap({ Self.string($0["key"]) }) else { throw ClientError.noStream }
    var parts = URLComponents(url: baseURL.appending(path: "video/:/transcode/universal/start.m3u8"),
                              resolvingAgainstBaseURL: false)
    parts?.queryItems = [
      URLQueryItem(name: "path", value: path),
      URLQueryItem(name: "protocol", value: "hls"),
      URLQueryItem(name: "mediaIndex", value: "0"),
      URLQueryItem(name: "partIndex", value: "0"),
      URLQueryItem(name: "fastSeek", value: "1"),
      URLQueryItem(name: "directPlay", value: "0"),
      URLQueryItem(name: "directStream", value: "1"),
      URLQueryItem(name: "directStreamAudio", value: "1"),
      URLQueryItem(name: "subtitles", value: "none"),
      URLQueryItem(name: "session", value: UUID().uuidString),
      URLQueryItem(name: "X-Plex-Session-Identifier", value: session),
      URLQueryItem(name: "X-Plex-Client-Identifier", value: PlexAccount.clientIdentifier),
      URLQueryItem(name: "X-Plex-Product", value: "Piratic"),
      URLQueryItem(name: "X-Plex-Platform", value: "iOS"),
      URLQueryItem(name: "X-Plex-Incomplete-Segments", value: "1"),
      URLQueryItem(name: "X-Plex-Token", value: token)
    ]
    guard let url = parts?.url else { throw ClientError.noStream }
    return url
  }

  private func transcodedImage(_ path: String) -> URL? {
    var parts = URLComponents(url: baseURL.appending(path: "photo/:/transcode"), resolvingAgainstBaseURL: false)
    parts?.queryItems = [URLQueryItem(name: "url", value: path), URLQueryItem(name: "width", value: "480"),
                         URLQueryItem(name: "height", value: "270"), URLQueryItem(name: "X-Plex-Token", value: token)]
    return parts?.url
  }

  // MARK: - HTTP

  private func json(_ path: String, query: [URLQueryItem] = [], method: String = "GET") async throws -> [String: Any] {
    var url = baseURL.appending(path: path)
    if !query.isEmpty, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
      parts.queryItems = query
      // `endsAt>` keeps its `>`: Plex reads it as the operator.
      parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "%3E", with: ">")
        .replacingOccurrences(of: "%3C", with: "<")
      url = parts.url ?? url
    }
    let data = try await Self.request(url, token: token, method: method)
    let root = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    return root?["MediaContainer"] as? [String: Any] ?? [:]
  }

  private static func request(_ url: URL, token: String, method: String = "GET",
                              timeout: TimeInterval = 20) async throws -> Data {
    var request = URLRequest(url: url)
    request.httpMethod = method
    request.timeoutInterval = timeout
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue(token, forHTTPHeaderField: "X-Plex-Token")
    request.setValue("Piratic", forHTTPHeaderField: "X-Plex-Product")
    request.setValue(PlexAccount.clientIdentifier, forHTTPHeaderField: "X-Plex-Client-Identifier")
    let (data, response) = try await URLSession.shared.data(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status) else { throw ClientError.http(status) }
    return data
  }

  private static func dictionaries(_ value: Any?) -> [[String: Any]] {
    if let list = value as? [[String: Any]] { return list }
    if let one = value as? [String: Any] { return [one] }
    return []
  }

  private static func string(_ value: Any?) -> String? {
    switch value {
    case let text as String: text.isEmpty ? nil : text
    case let number as NSNumber: number.stringValue
    default: nil
    }
  }

  private static func double(_ value: Any?) -> Double? {
    switch value {
    case let number as NSNumber: number.doubleValue
    case let text as String: Double(text)
    default: nil
    }
  }
}
