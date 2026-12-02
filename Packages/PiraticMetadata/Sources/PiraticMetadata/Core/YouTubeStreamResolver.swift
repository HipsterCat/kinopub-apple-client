import Foundation
import PiraticLogging
import OSLog

/// A YouTube video as AVPlayer can open it: an HLS master on `manifest.googlevideo.com`,
/// and the User-Agent its segments expect.
public struct YouTubeStream: Sendable, Hashable {
  public let videoID: String
  public let masterURL: URL
  /// The client identity the master was issued to. AVPlayer sends it with every playlist
  /// and segment request (`AVURLAssetHTTPUserAgentKey`).
  public let userAgent: String
  /// Which InnerTube client answered — for the log.
  public let client: String
  /// googlevideo URLs are signed for a few hours and for the address that asked.
  public let expiresAt: Date

  public var isFresh: Bool { expiresAt.timeIntervalSinceNow > 60 }
}

public enum YouTubeStreamError: Error, Sendable, Equatable {
  /// The video itself will not play here (removed, private, age gate, region).
  case unplayable(String)
  /// Every client answered, none with an HLS master.
  case noStream
}

/// Resolves a YouTube video id to an HLS master AVPlayer plays natively, on the device,
/// with nothing but `URLSession`: no WebView, no JavaScript, no proof-of-origin token.
///
/// **How** (ported from SmartTubeIOS `InnerTubeAPI+Player.fetchPlayerInfoVisionOS` /
/// `seedVisionOSSession`, which mirror yt-dlp's `visionos` client; Unwatched ships the
/// same layer): load the watch page once for an anonymous session (`visitorData` +
/// cookies), then ask `youtubei/v1/player` as YouTube's visionOS app. That client gets
/// `streamingData.hlsManifestUrl` with H.264 variants up to 1080p and separate audio
/// renditions — the one combination tvOS can play without composing streams. The iOS
/// client is asked next; it still returns HLS for many videos.
///
/// **Limits:** client names and versions are YouTube's private API and move; when this
/// starts answering `noStream`, compare `InnerTubeClients.swift` in SmartTubeIOS or
/// yt-dlp's `_base.py`. The master is bound to the address that resolved it, so the
/// resolve and the playback must leave through the same network (see
/// docs/engineering/youtube-playback.md › Russia).
public actor YouTubeStreamResolver {

  public static let shared = YouTubeStreamResolver()

  private let session: URLSession
  private var visitorData: String?
  /// When `visitorData` was seeded. tvOS apps live for days; the anonymous session is
  /// re-seeded after `sessionLifetime` and whenever a client answers LOGIN_REQUIRED.
  private var seededAt: Date?
  private var cache: [String: YouTubeStream] = [:]
  private var inFlight: [String: Task<YouTubeStream, Error>] = [:]

  public init(configuration: URLSessionConfiguration = YouTubeStreamResolver.defaultConfiguration) {
    session = URLSession(configuration: configuration)
  }

  public static var defaultConfiguration: URLSessionConfiguration {
    let configuration = URLSessionConfiguration.default
    configuration.timeoutIntervalForRequest = 8
    configuration.timeoutIntervalForResource = 15
    configuration.httpCookieStorage = HTTPCookieStorage()
    return configuration
  }

  /// A fresh stream from memory, or a new resolve. Concurrent asks for one video share
  /// the request — a hover prefetch and the press that follows it.
  public func stream(for videoID: String) async throws -> YouTubeStream {
    if let cached = cache[videoID], cached.isFresh { return cached }
    if let running = inFlight[videoID] { return try await running.value }
    let task = Task { try await resolve(videoID) }
    inFlight[videoID] = task
    defer { inFlight[videoID] = nil }
    let stream = try await task.value
    cache[videoID] = stream
    return stream
  }

  /// Forgets a resolved stream — the player calls this when the master failed (an address
  /// change, an expired signature), before asking `stream(for:)` again.
  public func invalidate(_ videoID: String) {
    cache[videoID] = nil
  }

  /// Warms the cache without waiting or failing — hover / focus.
  public nonisolated func prefetch(_ videoID: String) {
    Task { _ = try? await stream(for: videoID) }
  }

  // MARK: - Resolve

  /// Each client's own budget. The press waits 10 s in all (`SeasonsRailView.resolveDeadline`);
  /// five clients one after another on the URLSession's 8 s each let one slow client spend
  /// it all, so the one that would have answered was never asked (scout finding #82).
  static let clientBudget: TimeInterval = 4
  static let sessionLifetime: TimeInterval = 6 * 3600

  enum Outcome: Sendable {
    case stream(YouTubeStream)
    case unplayable(YouTubeStreamError)
    case loginRequired
    case failed(String)
  }

  private func resolve(_ videoID: String) async throws -> YouTubeStream {
    let started = Date()
    if let seededAt, Date().timeIntervalSince(seededAt) > Self.sessionLifetime {
      visitorData = nil
      self.seededAt = nil
    }
    var firstUnplayable: YouTubeStreamError?
    func note(_ outcome: Outcome, _ client: Client) -> YouTubeStream? {
      switch outcome {
      case .stream(let stream):
        Logger.app.info("YouTube \(videoID, privacy: .public): \(client.name, privacy: .public) HLS in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        return stream
      case .unplayable(let error):
        Logger.app.info("YouTube \(videoID, privacy: .public): \(client.name, privacy: .public) → \(String(describing: error), privacy: .public)")
        if firstUnplayable == nil { firstUnplayable = error }
      case .loginRequired:
        Logger.app.info("YouTube \(videoID, privacy: .public): \(client.name, privacy: .public) → LOGIN_REQUIRED")
      case .failed(let reason):
        Logger.app.info("YouTube \(videoID, privacy: .public): \(client.name, privacy: .public) failed: \(reason, privacy: .public)")
      }
      return nil
    }

    // The first two clients race: whichever has HLS for this video wins, and a client
    // without it no longer delays the one that has.
    let leaders = Array(Client.order.prefix(2))
    if leaders.contains(where: \.needsSession), visitorData == nil { await seedSession(videoID: videoID) }
    // Outcomes come back in arrival order and are noted after the group: `note` writes
    // `firstUnplayable`, which the group's closure may not capture under region isolation.
    let raced = await withTaskGroup(of: (Client, Outcome).self) { group -> [(Client, Outcome)] in
      for client in leaders {
        group.addTask { (client, await self.attempt(videoID, client: client)) }
      }
      var arrived: [(Client, Outcome)] = []
      for await result in group {
        arrived.append(result)
        if case .stream = result.1 {
          group.cancelAll()
          break
        }
      }
      return arrived
    }
    var loginRequired = false
    for (client, outcome) in raced {
      if case .loginRequired = outcome { loginRequired = true }
      if let stream = note(outcome, client) { return stream }
    }

    // LOGIN_REQUIRED on a public video is a stale anonymous session: seed again once.
    if loginRequired {
      await seedSession(videoID: videoID)
      for client in leaders where client.needsSession {
        if let stream = note(await attempt(videoID, client: client), client) { return stream }
      }
    }

    for client in Client.order.dropFirst(2) {
      if client.needsSession, visitorData == nil { await seedSession(videoID: videoID) }
      if let stream = note(await attempt(videoID, client: client), client) { return stream }
    }
    Logger.app.info("YouTube \(videoID, privacy: .public): no client in \(Int(Date().timeIntervalSince(started) * 1000)) ms, session \(self.visitorData == nil ? "missing" : "ok", privacy: .public)")
    throw firstUnplayable ?? YouTubeStreamError.noStream
  }

  private func attempt(_ videoID: String, client: Client) async -> Outcome {
    do {
      let json = try await player(videoID: videoID, client: client)
      switch Self.parse(json, videoID: videoID, client: client) {
      case .success(let stream): return .stream(stream)
      case .failure(let error):
        if case .unplayable(let reason) = error, reason.hasPrefix("LOGIN_REQUIRED") { return .loginRequired }
        return .unplayable(error)
      }
    } catch {
      return .failed(error.localizedDescription)
    }
  }

  /// The anonymous web session the visionOS client needs: without `visitorData` YouTube
  /// answers LOGIN_REQUIRED ("confirm you're not a bot") for public videos.
  private func seedSession(videoID: String) async {
    var components = URLComponents(string: "https://www.youtube.com/watch")!
    components.queryItems = [URLQueryItem(name: "v", value: videoID),
                             URLQueryItem(name: "bpctr", value: "9999999999"),
                             URLQueryItem(name: "has_verified", value: "1")]
    guard let url = components.url else { return }
    if let consent = HTTPCookie(properties: [.domain: ".youtube.com", .path: "/", .name: "SOCS",
                                             .value: "CAI", .secure: true,
                                             .expires: Date(timeIntervalSinceNow: 365 * 86_400)]) {
      session.configuration.httpCookieStorage?.setCookie(consent)
    }
    var request = URLRequest(url: url, timeoutInterval: Self.clientBudget)
    request.setValue(Client.webSafariUserAgent, forHTTPHeaderField: "User-Agent")
    request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
    guard let (data, response) = try? await session.data(for: request),
          (response as? HTTPURLResponse)?.statusCode == 200,
          let html = String(data: data, encoding: .utf8) else { return }
    visitorData = Self.visitorData(in: html)
    seededAt = visitorData == nil ? nil : Date()
    Logger.app.info("YouTube session seeded: visitorData \(self.visitorData == nil ? "missing" : "ok", privacy: .public)")
  }

  static func visitorData(in html: String) -> String? {
    guard let range = html.range(of: #""VISITOR_DATA":"([^"]+)""#, options: .regularExpression) else {
      return nil
    }
    let match = html[range]
    return match.split(separator: "\"").dropFirst(2).first.map(String.init)
  }

  private func player(videoID: String, client: Client) async throws -> [String: Any] {
    var components = URLComponents(string: client.endpoint)!
    components.queryItems = [URLQueryItem(name: "prettyPrint", value: "false")]
    var request = URLRequest(url: components.url!, timeoutInterval: Self.clientBudget)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue(client.userAgent, forHTTPHeaderField: "User-Agent")
    request.setValue(client.nameID, forHTTPHeaderField: "X-YouTube-Client-Name")
    request.setValue(client.version, forHTTPHeaderField: "X-YouTube-Client-Version")
    if client.needsSession {
      request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
      if let visitorData { request.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id") }
    }
    var context = client.context
    if client.needsSession, let visitorData { context["visitorData"] = visitorData }
    var playback: [String: Any] = ["html5Preference": "HTML5_PREF_WANTS"]
    var body: [String: Any] = [
      "context": ["client": context],
      "videoId": videoID,
      "racyCheckOk": true,
      "contentCheckOk": true
    ]
    if client.isEmbedded {
      // WEB_EMBEDDED_PLAYER answers "no longer supported" without a third-party embedder,
      // and UNPLAYABLE when that embedder is youtube.com itself (yt-dlp, SmartTubeIOS).
      body["context"] = ["client": context, "thirdParty": ["embedUrl": "https://www.reddit.com/"]]
      playback["referer"] = "https://www.youtube.com/watch?v=\(videoID)"
    }
    body["playbackContext"] = ["contentPlaybackContext": playback]
    request.httpBody = try JSONSerialization.data(withJSONObject: body)
    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
      throw URLError(.badServerResponse)
    }
    guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw URLError(.cannotParseResponse)
    }
    return json
  }

  static func parse(_ json: [String: Any], videoID: String,
                    client: Client) -> Result<YouTubeStream, YouTubeStreamError> {
    let playability = json["playabilityStatus"] as? [String: Any]
    let status = playability?["status"] as? String ?? "UNKNOWN"
    guard status == "OK" else {
      return .failure(.unplayable("\(status): \(playability?["reason"] as? String ?? "-")"))
    }
    guard let streaming = json["streamingData"] as? [String: Any],
          let master = (streaming["hlsManifestUrl"] as? String).flatMap(URL.init(string:)) else {
      return .failure(.noStream)
    }
    let lifetime = (streaming["expiresInSeconds"] as? String).flatMap(TimeInterval.init) ?? 6 * 3600
    return .success(YouTubeStream(videoID: videoID, masterURL: master, userAgent: client.userAgent,
                                  client: client.name, expiresAt: Date(timeIntervalSinceNow: lifetime)))
  }

  // MARK: - Clients

  /// InnerTube identities, from SmartTubeIOS `InnerTubeClients.swift` (yt-dlp, 2026-07).
  struct Client: Sendable {
    let name: String
    let nameID: String
    let version: String
    let userAgent: String
    let endpoint: String
    let needsSession: Bool
    var isEmbedded = false
    let context: [String: any Sendable]

    static let webSafariUserAgent =
      "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.5 Safari/605.1.15,gzip(gfe)"

    static let visionOS: Client = {
      let ua = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
      return Client(name: "VISIONOS", nameID: "101", version: "1.02", userAgent: ua,
                    endpoint: "https://www.youtube.com/youtubei/v1/player",
                    needsSession: true,
                    context: ["clientName": "VISIONOS", "clientVersion": "1.02",
                              "deviceMake": "Apple", "deviceModel": "RealityDevice17,1",
                              "userAgent": ua, "osName": "visionOS", "osVersion": "26.5.23O471",
                              "hl": "ru", "gl": "US"])
    }()

    static let iOS: Client = {
      let ua = "com.google.ios.youtube/21.26.4 (iPhone16,2; U; CPU iOS 18_1_0 like Mac OS X;)"
      return Client(name: "IOS", nameID: "5", version: "21.26.4", userAgent: ua,
                    endpoint: "https://youtubei.googleapis.com/youtubei/v1/player",
                    needsSession: false,
                    context: ["clientName": "IOS", "clientVersion": "21.26.4",
                              "deviceMake": "Apple", "deviceModel": "iPhone16,2",
                              "osName": "iPhone", "osVersion": "18.1.0.22B83",
                              "hl": "ru", "gl": "US"])
    }()

    /// yt-dlp `web_safari`: the WEB client with a Safari UA gets `hlsManifestUrl` where
    /// the Chrome UA gets SABR only; HLS from manifest.googlevideo.com needs no `pot=`.
    /// Answers for uploads the visionOS client calls «Видео недоступно» (PhgY8cOJiQA,
    /// Sasha 2026-11-29).
    static let webSafari: Client = {
      let version = "2.20260708.00.00"
      return Client(name: "WEB_SAFARI", nameID: "1", version: version, userAgent: webSafariUserAgent,
                    endpoint: "https://www.youtube.com/youtubei/v1/player",
                    needsSession: true,
                    context: ["clientName": "WEB", "clientVersion": version,
                              "userAgent": webSafariUserAgent, "hl": "ru", "gl": "US"])
    }()

    /// The iframe player's client; HLS for most embeddable videos without a token.
    static let webEmbedded: Client = {
      let version = "2.20260708.00.00"
      var client = Client(name: "WEB_EMBEDDED_PLAYER", nameID: "56", version: version,
                          userAgent: webSafariUserAgent,
                          endpoint: "https://www.youtube.com/youtubei/v1/player",
                          needsSession: true,
                          context: ["clientName": "WEB_EMBEDDED_PLAYER", "clientVersion": version,
                                    "clientScreen": "EMBED", "hl": "ru", "gl": "US"])
      client.isEmbedded = true
      return client
    }()

    /// m.youtube.com on an iPad; per yt-dlp no PO token for HLS.
    static let mobileWeb: Client = {
      let ua = "Mozilla/5.0 (iPad; CPU OS 16_7_10 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.6 Mobile/15E148 Safari/604.1,gzip(gfe)"
      let version = "2.20260708.05.00"
      return Client(name: "MWEB", nameID: "2", version: version, userAgent: ua,
                    endpoint: "https://www.youtube.com/youtubei/v1/player",
                    needsSession: true,
                    context: ["clientName": "MWEB", "clientVersion": version,
                              "userAgent": ua, "hl": "ru", "gl": "US"])
    }()

    static let order: [Client] = [.visionOS, .webSafari, .webEmbedded, .mobileWeb, .iOS]
  }
}

/// YouTube's HLS master, made safe for AVFoundation.
///
/// The visionOS master mixes H.264 with VP9 (and AV1) variants; tvOS can pick a VP9 one
/// it then fails to decode even with resolution hints set (SmartTubeIOS
/// `filterHLSMasterManifest`). Filtering the master — not loading one variant — keeps
/// ABR and the `EXT-X-MEDIA` audio renditions. Relative URIs are made absolute, because the
/// filtered master is served from a custom scheme.
public enum YouTubeHLSMaster {

  public static func filtered(_ manifest: String, baseURL: URL,
                              maximumHeight: Int = 1080, codec: String = "avc1") -> String {
    var output: [String] = []
    var dropNextURI = false
    for line in manifest.components(separatedBy: .newlines) {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if trimmed.isEmpty { continue }
      if trimmed.hasPrefix("#EXT-X-STREAM-INF:") {
        let keeps = trimmed.localizedCaseInsensitiveContains(codec)
          && (height(in: trimmed).map { $0 <= maximumHeight } ?? false)
        dropNextURI = !keeps
        if keeps { output.append(line) }
        continue
      }
      if trimmed.hasPrefix("#") {
        output.append(absolutized(tag: line, baseURL: baseURL))
        continue
      }
      // A URI line: the variant the last STREAM-INF described.
      if dropNextURI {
        dropNextURI = false
        continue
      }
      output.append(URL(string: trimmed, relativeTo: baseURL)?.absoluteString ?? trimmed)
    }
    return output.joined(separator: "\n") + "\n"
  }

  /// True when at least one variant survives — otherwise play the master as it came.
  public static func hasVariants(_ manifest: String) -> Bool {
    manifest.contains("#EXT-X-STREAM-INF:")
  }

  static func height(in streamInf: String) -> Int? {
    guard let range = streamInf.range(of: #"RESOLUTION=\d+x\d+"#, options: .regularExpression) else {
      return nil
    }
    return streamInf[range].split(separator: "x").last.flatMap { Int($0) }
  }

  /// `URI="…"` in an `EXT-X-MEDIA` (audio rendition) tag, made absolute.
  static func absolutized(tag: String, baseURL: URL) -> String {
    guard let start = tag.range(of: "URI=\"") else { return tag }
    guard let end = tag[start.upperBound...].firstIndex(of: "\"") else { return tag }
    let uri = String(tag[start.upperBound..<end])
    guard let absolute = URL(string: uri, relativeTo: baseURL)?.absoluteString, absolute != uri else {
      return tag
    }
    return tag.replacingCharacters(in: start.upperBound..<end, with: absolute)
  }
}
