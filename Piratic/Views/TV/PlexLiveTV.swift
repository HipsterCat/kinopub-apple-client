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
        // Every HTTPS address (local, remote, relay) before any plain HTTP one, so the token
        // goes in the clear only to a server that publishes nothing secure.
        func rank(_ c: [String: Any]) -> Int {
          let secure = (c["protocol"] as? String) == "https" ? 0 : 3
          if (c["relay"] as? Bool) == true { return secure + 2 }
          return secure + ((c["local"] as? Bool) == true ? 0 : 1)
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

  /// The first address of `server` that answers, tried in its order. Plain HTTP ones
  /// (the token would travel in the clear) only when `allowsInsecure`: the viewer agreed.
  static func reachableAddress(of server: Server, allowsInsecure: Bool = false) async -> URL? {
    for address in server.addresses where allowsInsecure || address.scheme?.lowercased() == "https" {
      if (try? await request(address.appending(path: "identity"), token: server.token, timeout: 5)) != nil {
        return address
      }
    }
    return nil
  }

  // MARK: - Live TV

  struct Lineup: Sendable {
    let dvrKey: String
    /// The EPG provider's identifier, `tv.plex.providers.epg.cloud:157`: channels are under
    /// `/{identifier}/lineups/dvr/channels`.
    let identifier: String
    /// The provider's `grid` feature, `/tv.plex.providers.epg.cloud:157/grid`.
    let gridPath: String
  }

  /// Each DVR's EPG provider. A DVR's own `lineup` is a `lineup://…` URI, not a path:
  /// the provider comes from `/media/providers` (an `tv.plex.providers.epg.*` identifier
  /// ending in `:{dvrKey}`, with a `grid` feature), else from the URI's host plus the
  /// DVR key, as Rivulet falls back to.
  func lineups() async throws -> [Lineup] {
    let container = try await json("livetv/dvrs")
    let dvrs = Self.dictionaries(container["Dvr"])
    guard !dvrs.isEmpty else { return [] }
    var providers: [(identifier: String, grid: String?)] = []
    var providersError: Error?
    let providersRoot: [String: Any]?
    do { providersRoot = try await json("media/providers") } catch {
      providersRoot = nil
      providersError = error
    }
    if let root = providersRoot {
      for provider in Self.dictionaries(root["MediaProvider"]) {
        guard let identifier = Self.string(provider["identifier"]),
              identifier.hasPrefix("tv.plex.providers.epg") else { continue }
        let grid = Self.dictionaries(provider["Feature"])
          .first { Self.string($0["type"]) == "grid" }
          .flatMap { Self.string($0["key"]) }
        providers.append((identifier, grid))
      }
    }
    // A DVR known only through the providers list is lost when that list failed: an
    // error keeps the cached channels instead of a list without that DVR's.
    if let providersError, dvrs.contains(where: { Self.string($0["lineup"]) == nil }) { throw providersError }
    return dvrs.compactMap { dvr in
      guard let key = Self.string(dvr["key"]) else { return nil }
      if let match = providers.first(where: { $0.identifier.hasSuffix(":\(key)") }) {
        return Lineup(dvrKey: key, identifier: match.identifier,
                      gridPath: match.grid ?? "/\(match.identifier)/grid")
      }
      guard let uri = Self.string(dvr["lineup"]) else { return nil }
      var base = uri.replacingOccurrences(of: "lineup://", with: "")
      if let cut = base.firstIndex(where: { $0 == "/" || $0 == "#" }) { base = String(base[..<cut]) }
      guard !base.isEmpty else { return nil }
      let identifier = base.contains(":") ? base : "\(base):\(key)"
      return Lineup(dvrKey: key, identifier: identifier, gridPath: "/\(identifier)/grid")
    }
  }

  struct Channel: Sendable {
    let identifier: String
    let dvrKey: String
    /// The lineup's guide path (`Lineup.gridPath`).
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
    var lastError: Error?
    for lineup in lineups {
      let container: [String: Any]
      do {
        container = try await json("\(lineup.identifier)/lineups/dvr/channels")
      } catch {
        lastError = error
        continue
      }
      for item in Self.dictionaries(container["Channel"] ?? container["Metadata"]) {
        let key = Self.string(item["identifier"])
          ?? Self.string(item["key"]).map { ($0 as NSString).lastPathComponent }
        guard let identifier = key, !identifier.isEmpty, seen.insert(identifier).inserted else { continue }
        let thumb = Self.string(item["thumb"]).flatMap { thumb -> URL? in
          if thumb.hasPrefix("http") { return URL(string: thumb) }
          return transcodedImage(thumb)
        }
        result.append(Channel(identifier: identifier, dvrKey: lineup.dvrKey, lineup: lineup.gridPath,
                              title: Self.string(item["title"] ?? item["callSign"]) ?? identifier,
                              number: Self.string(item["channelVcn"] ?? item["number"]),
                              thumb: thumb))
      }
    }
    // Any lineup failed: an error keeps the channels already cached; a partial list would
    // drop the failed lineup's channels until the next refresh.
    if let lastError { throw lastError }
    return result
  }

  /// Each channel's programmes around now, by Plex channel identifier, from each
  /// lineup's guide (`gridPaths`), read in pages as Plozz does — a big guide is cut
  /// otherwise.
  func programmes(gridPaths: [String], from: Date, to: Date) async throws -> [String: [EPGProgram]] {
    var result: [String: [EPGProgram]] = [:]
    let pageSize = 500
    for gridPath in gridPaths {
      var start = 0
      for _ in 0..<20 {
        let query = [URLQueryItem(name: "type", value: "1,4"),
                     URLQueryItem(name: "endsAt>", value: String(Int(from.timeIntervalSince1970))),
                     URLQueryItem(name: "beginsAt<", value: String(Int(to.timeIntervalSince1970))),
                     URLQueryItem(name: "X-Plex-Container-Start", value: String(start)),
                     URLQueryItem(name: "X-Plex-Container-Size", value: String(pageSize))]
        let path = gridPath.hasPrefix("/") ? String(gridPath.dropFirst()) : gridPath
        // A failed page fails the guide: the store keeps the schedule it had instead of a
        // shorter one.
        let container = try await json(path, query: query)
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
        let total = Self.double(container["totalSize"]).map(Int.init) ?? 0
        start += pageSize
        if metadata.count < pageSize || (total > 0 && start >= total) { break }
      }
    }
    return result.mapValues { Array(Set($0)).sorted { $0.start < $1.start } }
  }

  /// A tuned channel: the HLS address, and what the keepalive and the stop name.
  struct LiveStream: Sendable {
    let url: URL
    let sessionPath: String
    let ratingKey: String
    let sessionIdentifier: String
    let transcodeSession: String
  }

  /// Tunes the channel and answers with the session as HLS. The session path is
  /// `/livetv/sessions/{uuid}` (the grab's `key`, else its `Media.uuid`, as Plozz reads
  /// it). The client profile asks for H.264/AAC in MPEG-TS segments, so an MPEG-2
  /// broadcast arrives in a form AVPlayer plays.
  func tune(dvrKey: String, channel: String) async throws -> LiveStream {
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
    guard let metadata else { throw ClientError.noStream }
    var path = Self.string(metadata["key"])
    if path?.hasPrefix("/livetv/sessions/") != true,
       let uuid = Self.dictionaries(metadata["Media"]).compactMap({ Self.string($0["uuid"]) }).first {
      path = "/livetv/sessions/\(uuid)"
    }
    guard let path else { throw ClientError.noStream }
    let ratingKey = Self.string(metadata["ratingKey"]) ?? channel
    let transcodeSession = UUID().uuidString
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
      URLQueryItem(name: "session", value: transcodeSession),
      URLQueryItem(name: "X-Plex-Session-Identifier", value: session),
      URLQueryItem(name: "X-Plex-Client-Identifier", value: PlexAccount.clientIdentifier),
      URLQueryItem(name: "X-Plex-Product", value: "Piratic"),
      URLQueryItem(name: "X-Plex-Platform", value: "iOS"),
      URLQueryItem(name: "X-Plex-Client-Profile-Extra",
                   value: "add-transcode-target(type=videoProfile&context=streaming&protocol=hls&container=mpegts&videoCodec=h264&audioCodec=aac)"),
      URLQueryItem(name: "X-Plex-Incomplete-Segments", value: "1"),
      URLQueryItem(name: "X-Plex-Token", value: token)
    ]
    guard let url = parts?.url else { throw ClientError.noStream }
    return LiveStream(url: url, sessionPath: path, ratingKey: ratingKey,
                      sessionIdentifier: session, transcodeSession: transcodeSession)
  }

  /// The timeline Plex expects every ~10 s from a live player; without it the server ends
  /// the stream after about a minute and the tuner stays held. `stopped` releases it.
  func timeline(_ stream: LiveStream, state: String, seconds: TimeInterval) async {
    let millis = String(Int(max(seconds, 0) * 1000))
    _ = try? await json(":/timeline", query: [
      URLQueryItem(name: "ratingKey", value: stream.ratingKey),
      URLQueryItem(name: "key", value: stream.sessionPath),
      URLQueryItem(name: "state", value: state),
      URLQueryItem(name: "time", value: millis),
      URLQueryItem(name: "duration", value: String(max(Int(seconds * 1000), 1))),
      URLQueryItem(name: "playbackTime", value: millis),
      URLQueryItem(name: "X-Plex-Session-Identifier", value: stream.sessionIdentifier)
    ])
  }

  /// Stops the transcode and frees the tuner.
  func stop(_ stream: LiveStream, seconds: TimeInterval) async {
    await timeline(stream, state: "stopped", seconds: seconds)
    _ = try? await json("video/:/transcode/universal/stop",
                        query: [URLQueryItem(name: "session", value: stream.transcodeSession)])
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
      // `endsAt>` goes as `endsAt%3E`: the server decodes the name back to its operator.
      parts.queryItems = query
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
    let (data, response) = try await URLSession.shared.data(for: request, delegate: NoDowngradeRedirects.shared)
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
