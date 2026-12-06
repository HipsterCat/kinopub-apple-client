//
//  JellyfinLiveTV.swift
//  Piratic
//
//  A viewer's Jellyfin server as a TV source: sign-in (name + password, or Quick Connect —
//  a code approved in another Jellyfin app), its Live TV channels, their guide, and a
//  playable stream for one channel.
//
//  The calls are Jellyfin's REST API as strimr, Swiftfin and Sodalite use it (studied
//  2026-12-04; GPL / MPL code, so this is our own): the `MediaBrowser` Authorization header
//  names the client and device, `/Users/AuthenticateByName` and `/QuickConnect/*` return an
//  `AccessToken`, `/LiveTv/Channels` and `/LiveTv/Programs` list the guide, and
//  `POST /Items/{id}/PlaybackInfo` with `AutoOpenLiveStream` opens a tuner and answers with
//  the HLS `TranscodingUrl` (or a direct HLS path). The token never leaves the server's host.
//

import Foundation

struct JellyfinClient: Sendable {
  let baseURL: URL
  var token: String?
  var userID: String?

  enum ClientError: LocalizedError {
    case http(Int)
    case wrongCredentials
    case quickConnectDisabled
    case noStream
    case notJellyfin
    /// `ErrorCode` in PlaybackInfo: `NotAllowed`, `NoCompatibleStream`, `RateLimitExceeded`.
    case playback(String)

    var errorDescription: String? {
      switch self {
      case .http(let code): String(format: "TVSource_Error_HTTP".localized, code)
      case .wrongCredentials: "TVSource_Error_Credentials".localized
      case .quickConnectDisabled: "TVSource_Error_QuickConnectOff".localized
      case .noStream: "TVSource_Error_NoStream".localized
      case .notJellyfin: "TVSource_Error_NotJellyfin".localized
      case .playback("NotAllowed"): "TVSource_Error_NotAllowed".localized
      case .playback(let code): String(format: "TVSource_Error_Playback".localized, code)
      }
    }
  }

  /// One per install: Jellyfin keys a session (and its token) to the device id.
  static var deviceID: String {
    let key = "jellyfinDeviceIdentifier"
    if let id = UserDefaults.standard.string(forKey: key) { return id }
    let id = UUID().uuidString
    UserDefaults.standard.set(id, forKey: key)
    return id
  }

  /// `jellyfin.local:8096` or a full URL: an address the way people type it.
  static func serverURL(from text: String) -> URL? {
    var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty else { return nil }
    if !value.contains("://") { value = "http://" + value }
    while value.hasSuffix("/") { value.removeLast() }
    guard let url = URL(string: value), url.hasPlausibleHost else { return nil }
    return url
  }

  // MARK: - Server

  struct PublicInfo: Decodable, Sendable {
    let serverName: String?
    let id: String?
    let version: String?
    private enum CodingKeys: String, CodingKey { case serverName = "ServerName", id = "Id", version = "Version" }
  }

  func publicInfo() async throws -> PublicInfo {
    let info: PublicInfo = try await get(["System", "Info", "Public"])
    guard info.id != nil else { throw ClientError.notJellyfin }
    return info
  }

  // MARK: - Sign in

  struct Session: Sendable {
    let token: String
    let userID: String
    let userName: String
  }

  private struct AuthenticationResult: Decodable {
    struct User: Decodable {
      let id: String
      let name: String?
      private enum CodingKeys: String, CodingKey { case id = "Id", name = "Name" }
    }
    let accessToken: String
    let user: User
    private enum CodingKeys: String, CodingKey { case accessToken = "AccessToken", user = "User" }
  }

  func signIn(user: String, password: String) async throws -> Session {
    struct Body: Encodable {
      let Username: String
      let Pw: String
    }
    do {
      let result: AuthenticationResult = try await send(["Users", "AuthenticateByName"], method: "POST",
                                                        body: Body(Username: user, Pw: password))
      return Session(token: result.accessToken, userID: result.user.id, userName: result.user.name ?? user)
    } catch ClientError.http(let code) where code == 401 || code == 400 {
      throw ClientError.wrongCredentials
    }
  }

  struct QuickConnect: Decodable, Sendable {
    let secret: String
    let code: String
    let authenticated: Bool?
    private enum CodingKeys: String, CodingKey { case secret = "Secret", code = "Code", authenticated = "Authenticated" }
  }

  func startQuickConnect() async throws -> QuickConnect {
    do {
      return try await send(["QuickConnect", "Initiate"], method: "POST", body: Optional<String>.none)
    } catch ClientError.http(let code) where code == 401 || code == 403 || code == 404 {
      throw ClientError.quickConnectDisabled
    }
  }

  func quickConnectState(secret: String) async throws -> QuickConnect {
    try await get(["QuickConnect", "Connect"], query: [URLQueryItem(name: "Secret", value: secret)])
  }

  func finishQuickConnect(secret: String) async throws -> Session {
    struct Body: Encodable { let Secret: String }
    let result: AuthenticationResult = try await send(["Users", "AuthenticateWithQuickConnect"], method: "POST",
                                                      body: Body(Secret: secret))
    return Session(token: result.accessToken, userID: result.user.id, userName: result.user.name ?? "Jellyfin")
  }

  func signOut() async {
    _ = try? await sendRaw(["Sessions", "Logout"], method: "POST", body: nil)
  }

  // MARK: - Live TV

  struct Channel: Decodable, Sendable {
    let id: String
    let name: String
    let number: String?
    let imageTags: [String: String]?
    let currentProgram: Program?
    private enum CodingKeys: String, CodingKey {
      case id = "Id", name = "Name", number = "ChannelNumber", imageTags = "ImageTags", currentProgram = "CurrentProgram"
    }
  }

  struct Program: Decodable, Sendable {
    let name: String?
    let channelID: String?
    let start: String?
    let end: String?
    let overview: String?
    let isLive: Bool?
    private enum CodingKeys: String, CodingKey {
      case name = "Name", channelID = "ChannelId", start = "StartDate", end = "EndDate", overview = "Overview", isLive = "IsLive"
    }
  }

  private struct Page<Item: Decodable>: Decodable {
    let items: [Item]
    private enum CodingKeys: String, CodingKey { case items = "Items" }
  }

  func channels() async throws -> [Channel] {
    var query = [URLQueryItem(name: "EnableImages", value: "true"),
                 URLQueryItem(name: "SortBy", value: "SortName")]
    if let userID { query.append(URLQueryItem(name: "UserId", value: userID)) }
    let page: Page<Channel> = try await get(["LiveTv", "Channels"], query: query)
    return page.items
  }

  func logoURL(for channel: Channel) -> URL? {
    guard let tag = channel.imageTags?["Primary"] else { return nil }
    var parts = URLComponents(url: baseURL.appending(path: "Items/\(channel.id)/Images/Primary"),
                              resolvingAgainstBaseURL: false)
    parts?.queryItems = [URLQueryItem(name: "tag", value: tag), URLQueryItem(name: "maxWidth", value: "480")]
    return parts?.url
  }

  /// Each channel's programmes around now, by Jellyfin channel id.
  func programmes(from: Date, to: Date) async throws -> [String: [EPGProgram]] {
    let iso = ISO8601DateFormatter()
    var query = [URLQueryItem(name: "MinEndDate", value: iso.string(from: from)),
                 URLQueryItem(name: "MaxStartDate", value: iso.string(from: to)),
                 URLQueryItem(name: "SortBy", value: "StartDate"),
                 URLQueryItem(name: "Fields", value: "Overview")]
    if let userID { query.append(URLQueryItem(name: "UserId", value: userID)) }
    let page: Page<Program> = try await get(["LiveTv", "Programs"], query: query)
    var result: [String: [EPGProgram]] = [:]
    for program in page.items {
      guard let channel = program.channelID, let title = program.name,
            let start = program.start.flatMap(Self.date), let stop = program.end.flatMap(Self.date),
            stop > start else { continue }
      result[channel, default: []].append(EPGProgram(title: title, start: start, stop: stop,
                                                     live: program.isLive, summary: program.overview))
    }
    return result
  }

  /// Jellyfin's dates carry seven fractional digits («2026-12-04T19:00:00.0000000Z»).
  static func date(_ text: String) -> Date? {
    let plain = ISO8601DateFormatter()
    if let date = plain.date(from: text) { return date }
    guard let dot = text.firstIndex(of: ".") else { return nil }
    let zone = text[dot...].drop { $0.isNumber || $0 == "." }
    return plain.date(from: String(text[..<dot]) + (zone.isEmpty ? "Z" : String(zone)))
  }

  /// An open tuner: the stream, and the ids the session reports and the close name.
  struct LiveStream: Sendable {
    let url: URL
    let itemID: String
    let playSessionID: String?
    let mediaSourceID: String?
    let liveStreamID: String?
    let isTranscoding: Bool
  }

  private struct DeviceProfile: Encodable {
    struct DirectPlay: Encodable { let Container: String; let AudioCodec: String; let VideoCodec: String; let `Type` = "Video" }
    struct Transcoding: Encodable {
      let Container = "ts"; let `Type` = "Video"; let VideoCodec = "hevc,h264"
      let AudioCodec = "aac,ac3,eac3,mp3"; let `Protocol` = "hls"; let Context = "Streaming"
      let BreakOnNonKeyFrames = true
    }
    let Name = "Piratic Live TV"
    let MaxStreamingBitrate = 120_000_000
    let DirectPlayProfiles = [DirectPlay(Container: "hls,mp4,m4v,mov,ts,mpegts", AudioCodec: "aac,ac3,eac3,mp3",
                                         VideoCodec: "h264,hevc")]
    let TranscodingProfiles = [Transcoding()]
  }

  private struct MediaSource: Decodable {
    let id: String?
    let path: String?
    let container: String?
    let transcodingURL: String?
    let liveStreamID: String?
    let requiresOpening: Bool?
    let openToken: String?
    private enum CodingKeys: String, CodingKey {
      case id = "Id", path = "Path", container = "Container", transcodingURL = "TranscodingUrl"
      case liveStreamID = "LiveStreamId", requiresOpening = "RequiresOpening", openToken = "OpenToken"
    }
  }

  /// Opens the channel's tuner (`PlaybackInfo` with `AutoOpenLiveStream`; a source that
  /// still `RequiresOpening` goes through `/LiveStreams/Open` with its token, as Plozz
  /// does) and answers with a stream AVPlayer plays: the server's HLS transcode (remuxed
  /// when the codecs allow), or the channel's own HLS when the server passes it through.
  func openStream(channelID: String) async throws -> LiveStream {
    struct Body: Encodable {
      let UserId: String?
      let IsPlayback = true
      let AutoOpenLiveStream = true
      let EnableDirectPlay = true
      let EnableDirectStream = true
      let EnableTranscoding = true
      let AllowVideoStreamCopy = true
      let AllowAudioStreamCopy = true
      let MaxStreamingBitrate = 120_000_000
      let DeviceProfile: JellyfinClient.DeviceProfile
    }
    struct Info: Decodable {
      let mediaSources: [MediaSource]?
      let playSessionID: String?
      let errorCode: String?
      private enum CodingKeys: String, CodingKey {
        case mediaSources = "MediaSources", playSessionID = "PlaySessionId", errorCode = "ErrorCode"
      }
    }
    struct OpenBody: Encodable {
      let OpenToken: String
      let UserId: String?
      let PlaySessionId: String?
      let ItemId: String
      let DeviceProfile: JellyfinClient.DeviceProfile
    }
    struct Opened: Decodable {
      let mediaSource: MediaSource?
      private enum CodingKeys: String, CodingKey { case mediaSource = "MediaSource" }
    }
    var query: [URLQueryItem] = []
    if let userID { query.append(URLQueryItem(name: "UserId", value: userID)) }
    let info: Info = try await send(["Items", channelID, "PlaybackInfo"], method: "POST",
                                    body: Body(UserId: userID, DeviceProfile: DeviceProfile()), query: query)
    if let code = info.errorCode, !code.isEmpty { throw ClientError.playback(code) }
    guard var source = info.mediaSources?.first else { throw ClientError.noStream }
    if source.requiresOpening == true, source.liveStreamID == nil, let token = source.openToken {
      let opened: Opened = try await send(["LiveStreams", "Open"], method: "POST",
                                          body: OpenBody(OpenToken: token, UserId: userID,
                                                         PlaySessionId: info.playSessionID, ItemId: channelID,
                                                         DeviceProfile: DeviceProfile()),
                                          query: query)
      if let fresh = opened.mediaSource { source = fresh }
    }
    func stream(_ url: URL, transcoding: Bool) -> LiveStream {
      LiveStream(url: url, itemID: channelID, playSessionID: info.playSessionID, mediaSourceID: source.id,
                 liveStreamID: source.liveStreamID, isTranscoding: transcoding)
    }
    if let transcoding = source.transcodingURL,
       let url = URL(string: transcoding, relativeTo: baseURL.appending(path: "/"))?.absoluteURL {
      return stream(withToken(url), transcoding: true)
    }
    if let path = source.path, let url = URL(string: path), ["http", "https"].contains(url.scheme?.lowercased()),
       source.container?.lowercased() == "hls" || url.pathExtension.lowercased() == "m3u8" {
      return stream(url, transcoding: false)
    }
    // Nothing playable, but a tuner may already be held: free it before giving up.
    if source.liveStreamID != nil { await close(stream(baseURL, transcoding: false), seconds: 0) }
    throw ClientError.noStream
  }

  private struct PlaybackReport: Encodable {
    let ItemId: String
    let MediaSourceId: String?
    let PlaySessionId: String?
    let LiveStreamId: String?
    let PositionTicks: Int64
    let IsPaused: Bool
    let PlayMethod: String
  }

  private func report(_ stream: LiveStream, seconds: TimeInterval) -> PlaybackReport {
    PlaybackReport(ItemId: stream.itemID, MediaSourceId: stream.mediaSourceID, PlaySessionId: stream.playSessionID,
                   LiveStreamId: stream.liveStreamID, PositionTicks: Int64(max(seconds, 0) * 10_000_000),
                   IsPaused: false, PlayMethod: stream.isTranscoding ? "Transcode" : "DirectStream")
  }

  /// `/Sessions/Playing` once, then `/Progress`: the server's dashboard shows the play,
  /// and the session is not reaped as idle.
  func reportPlaying(_ stream: LiveStream, seconds: TimeInterval, first: Bool) async {
    let path = first ? ["Sessions", "Playing"] : ["Sessions", "Playing", "Progress"]
    _ = try? await sendRaw(path, method: "POST", body: try? JSONEncoder().encode(report(stream, seconds: seconds)))
  }

  /// Stops the session and closes the tuner: `Stopped`, `LiveStreams/Close`, and the
  /// transcode's encoding (strimr and Plozz do the same; a tuner left open stays held).
  func close(_ stream: LiveStream, seconds: TimeInterval) async {
    _ = try? await sendRaw(["Sessions", "Playing", "Stopped"], method: "POST",
                           body: try? JSONEncoder().encode(report(stream, seconds: seconds)))
    if let liveStreamID = stream.liveStreamID {
      _ = try? await sendRaw(["LiveStreams", "Close"], method: "POST", body: nil,
                             query: [URLQueryItem(name: "LiveStreamId", value: liveStreamID)])
    }
    if stream.isTranscoding, let playSession = stream.playSessionID {
      _ = try? await sendRaw(["Videos", "ActiveEncodings"], method: "DELETE", body: nil,
                             query: [URLQueryItem(name: "DeviceId", value: Self.deviceID),
                                     URLQueryItem(name: "PlaySessionId", value: playSession)])
    }
  }

  /// AVPlayer sends no headers of ours, so a stream from the server carries `api_key`.
  private func withToken(_ url: URL) -> URL {
    guard let token, Self.sameOrigin(url, baseURL),
          var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
    var items = parts.queryItems ?? []
    if !items.contains(where: { $0.name.lowercased() == "api_key" }) {
      items.append(URLQueryItem(name: "api_key", value: token))
    }
    parts.queryItems = items
    return parts.url ?? url
  }

  /// Scheme, host and effective port all match: the token goes to this server only.
  private static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
    func port(_ url: URL) -> Int? { url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80) }
    return lhs.scheme?.lowercased() == rhs.scheme?.lowercased()
      && lhs.host?.lowercased() == rhs.host?.lowercased()
      && port(lhs) == port(rhs)
  }

  // MARK: - HTTP

  private var authorization: String {
#if os(tvOS)
    let device = "Apple TV"
#elseif os(macOS)
    let device = "Mac"
#else
    let device = "iPhone or iPad"
#endif
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    var value = "MediaBrowser Client=\"Piratic\", Device=\"\(device)\", DeviceId=\"\(Self.deviceID)\", Version=\"\(version)\""
    if let token { value += ", Token=\"\(token)\"" }
    return value
  }

  // MARK: Favourites (bookmarks mirrored from the device's «Закладки»)

  private struct ItemsPage: Decodable {
    struct Item: Decodable {
      let id: String
      let providerIDs: [String: String]?
      private enum CodingKeys: String, CodingKey { case id = "Id", providerIDs = "ProviderIds" }
    }
    let items: [Item]
    let total: Int?
    private enum CodingKeys: String, CodingKey { case items = "Items", total = "TotalRecordCount" }
  }

  /// The server's own item for a TMDB title, if its library has it. The answer is checked
  /// against the item's TMDB id: a server that ignores the filter lists anything.
  func libraryItemID(tmdbID: Int, isSeries: Bool) async throws -> String? {
    guard let userID else { return nil }
    // Some versions ignore `AnyProviderIdEquals` and list the whole library, so the pages
    // are read until the exact id turns up (capped, a huge library is not walked forever).
    let pageSize = 200
    var start = 0
    while start < 20_000 {
      let page: ItemsPage = try await get(["Items"], query: [
        URLQueryItem(name: "userId", value: userID),
        URLQueryItem(name: "Recursive", value: "true"),
        URLQueryItem(name: "IncludeItemTypes", value: isSeries ? "Series" : "Movie"),
        URLQueryItem(name: "AnyProviderIdEquals", value: "Tmdb.\(tmdbID)"),
        URLQueryItem(name: "HasTmdbId", value: "true"),
        URLQueryItem(name: "Fields", value: "ProviderIds"),
        URLQueryItem(name: "EnableImages", value: "false"),
        URLQueryItem(name: "StartIndex", value: String(start)),
        URLQueryItem(name: "Limit", value: String(pageSize)),
      ])
      if let match = page.items.first(where: { item in
        item.providerIDs?.first { $0.key.lowercased() == "tmdb" }?.value == String(tmdbID)
      }) { return match.id }
      start += pageSize
      if page.items.count < pageSize || start >= (page.total ?? 0) { return nil }
    }
    return nil
  }

  /// Marks or unmarks a favourite: `/UserFavoriteItems/{id}` (10.9+), else the older
  /// `/Users/{user}/FavoriteItems/{id}`.
  func setFavorite(_ itemID: String, _ favorite: Bool) async throws {
    guard let userID else { return }
    let method = favorite ? "POST" : "DELETE"
    do {
      try await sendRaw(["UserFavoriteItems", itemID], method: method, body: nil,
                        query: [URLQueryItem(name: "userId", value: userID)])
    } catch ClientError.http(404) {
      try await sendRaw(["Users", userID, "FavoriteItems", itemID], method: method, body: nil)
    }
  }

  private func get<Value: Decodable>(_ path: [String], query: [URLQueryItem] = []) async throws -> Value {
    let data = try await sendRaw(path, method: "GET", body: nil, query: query)
    return try JSONDecoder().decode(Value.self, from: data)
  }

  private func send<Value: Decodable, Body: Encodable>(_ path: [String], method: String, body: Body?,
                                                      query: [URLQueryItem] = []) async throws -> Value {
    let data = try await sendRaw(path, method: method, body: try body.map { try JSONEncoder().encode($0) }, query: query)
    return try JSONDecoder().decode(Value.self, from: data)
  }

  @discardableResult
  private func sendRaw(_ path: [String], method: String, body: Data?, query: [URLQueryItem] = []) async throws -> Data {
    var url = baseURL
    for component in path { url.append(path: component) }
    if !query.isEmpty, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
      parts.queryItems = query
      url = parts.url ?? url
    }
    var request = URLRequest(url: url)
    request.httpMethod = method
    request.timeoutInterval = 20
    request.setValue(authorization, forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    if let body {
      request.httpBody = body
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }
    let (data, response) = try await URLSession.shared.data(for: request, delegate: NoDowngradeRedirects.shared)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status) else { throw ClientError.http(status) }
    return data
  }
}

/// Refuses a redirect from HTTPS to plain HTTP (Jellyfin and Plex requests), so the password and token never leave a
/// secure address unencrypted behind the viewer's back (a 307/308 resends the body). The
/// 3xx then surfaces as an HTTP error. A plain-HTTP server the viewer typed is warned about
/// in the form instead.
final class NoDowngradeRedirects: NSObject, URLSessionTaskDelegate, Sendable {
  static let shared = NoDowngradeRedirects()

  func urlSession(_ session: URLSession, task: URLSessionTask,
                  willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest) async -> URLRequest? {
    let from = response.url?.scheme?.lowercased()
    let to = request.url?.scheme?.lowercased()
    return from == "https" && to != "https" ? nil : request
  }
}
