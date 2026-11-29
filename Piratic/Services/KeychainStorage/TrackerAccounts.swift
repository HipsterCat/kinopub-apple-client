//
//  TrackerAccounts.swift
//  Piratic
//
//  The viewer's Simkl and Shikimori accounts: a code on screen, sign-in on a phone, the
//  token in the Keychain (Sasha, 2026-11-29). Same screen as Trakt and Plex
//  (`AccountSignInView`).
//
//  Simkl: its OAuth 2.0 device flow (`POST api.simkl.com/oauth2/device`, the viewer enters
//  the code at simkl.com/pin or scans the QR, `POST /oauth2/token` is polled). The app is
//  registered as "TV, devices & command line": the Client ID alone, public by design
//  (`SimklClientID` in Info.plist). Access tokens last 7 days, refresh tokens 180. The
//  older /oauth/pin refuses this client id (measured on Sasha's Mac, 2026-11-29).
//
//  Shikimori: no device code of its own, and its token call needs the app secret, so our
//  worker plays that part (workers/tmdb-proxy/src/shikimoriauth.js): it hands out a code
//  and a link, takes Shikimori's redirect, and the app polls it for the tokens. Access
//  tokens last a day; the worker renews them. Every Shikimori call says `User-Agent: Piratic`.
//
//  `TrackerSync` (below) marks a finished film or episode on both, the moment the player
//  reports it finished to kino.pub.
//

import Foundation
import Observation
import OSLog
import PiraticLogging
import PiraticMetadata

private struct TrackerToken: Codable, Sendable {
  var accessToken: String
  var refreshToken: String?
  var expiresAt: Date?
}

private extension Key where Value == TrackerToken {
  static var trackerToken: Key<TrackerToken> { .init(rawValue: "token") }
}

// MARK: - Simkl

@Observable
@MainActor
final class SimklAccount: AccountSigningIn {
  static let shared = SimklAccount()

  private(set) var signIn: AccountSignIn = .idle
  private(set) var username: String? = SimklAccount.storedUsername
  var isSignedIn: Bool { username != nil }

  nonisolated static let usernameDefaultsKey = "simklUsername"
  nonisolated static var storedUsername: String? { UserDefaults.standard.string(forKey: usernameDefaultsKey) }

  /// `SimklClientID` in Info.plist: Simkl's public app id, also its `simkl-api-key`.
  nonisolated static var clientID: String? {
    guard let raw = Bundle.main.object(forInfoDictionaryKey: "SimklClientID") as? String else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty || trimmed.contains("$(") ? nil : trimmed
  }

  nonisolated private static let storage = KeychainStorageImpl(service: "com.soda.kinopub.simkl")

  private let baseURL = URL(string: "https://api.simkl.com")!
  /// Watched marks need `media:write`; without a scope Simkl grants read only.
  private let scope = "media:read media:write"
  private var signInTask: Task<Void, Never>?

  func startSignIn() {
    signInTask?.cancel()
    signInTask = Task { await runSignIn() }
  }

  func cancelSignIn() {
    signInTask?.cancel()
    signInTask = nil
    signIn = .idle
  }

  func signOut() {
    cancelSignIn()
    Self.storage.setObject(nil as TrackerToken?, for: .trackerToken)
    UserDefaults.standard.removeObject(forKey: Self.usernameDefaultsKey)
    username = nil
  }

  /// A token good for a while yet: access tokens last 7 days, refresh tokens 180 (sliding).
  func validAccessToken() async -> String? {
    guard isSignedIn, let clientID = Self.clientID,
          let token: TrackerToken = Self.storage.object(for: .trackerToken) else { return nil }
    guard let expiresAt = token.expiresAt, expiresAt.timeIntervalSinceNow < 60 * 60 else { return token.accessToken }
    guard let refresh = token.refreshToken,
          let (data, status) = try? await post("oauth2/token", ["grant_type": "refresh_token",
                                                                "refresh_token": refresh, "client_id": clientID]),
          status == 200, let renewed = (try? JSONDecoder().decode(TokenAnswer.self, from: data))?.token
    else { return nil }
    Self.storage.setObject(renewed, for: .trackerToken)
    return renewed.accessToken
  }

  private struct DeviceCode: Decodable {
    let deviceCode: String
    let userCode: String
    let verificationURI: String?
    let verificationURIComplete: String?
    let expiresIn: Double?
    let interval: Double?

    enum CodingKeys: String, CodingKey {
      case deviceCode = "device_code"
      case userCode = "user_code"
      case verificationURI = "verification_uri"
      case verificationURIComplete = "verification_uri_complete"
      case expiresIn = "expires_in"
      case interval
    }
  }

  private struct TokenAnswer: Decodable {
    let accessToken: String?
    let refreshToken: String?
    let expiresIn: Double?
    let error: String?

    enum CodingKeys: String, CodingKey {
      case accessToken = "access_token"
      case refreshToken = "refresh_token"
      case expiresIn = "expires_in"
      case error
    }

    var token: TrackerToken? {
      guard let accessToken, !accessToken.isEmpty else { return nil }
      return TrackerToken(accessToken: accessToken, refreshToken: refreshToken,
                          expiresAt: Date().addingTimeInterval(expiresIn ?? 7 * 86_400))
    }
  }

  /// Simkl's OAuth 2.0 device flow (api.simkl.org, «Device / PIN flow (AUTH V2)»): no
  /// secret for a "TV, devices" app. A declined code also reads `authorization_pending`,
  /// so the code's own expiry is the only end.
  private func runSignIn() async {
    guard let clientID = Self.clientID else {
      signIn = .failed(String(format: "Account_Error_Network".localized, "Simkl"))
      return
    }
    signIn = .requestingCode
    do {
      let (data, status) = try await post("oauth2/device", ["client_id": clientID, "scope": scope])
      guard status == 200, let device = try? JSONDecoder().decode(DeviceCode.self, from: data) else {
        signIn = .failed(String(format: "Account_Error_HTTP".localized, "Simkl", status))
        return
      }
      let expiresAt = Date().addingTimeInterval(device.expiresIn ?? 900)
      // The QR carries the code already (`verification_uri_complete`); the code stays on screen.
      let page = (device.verificationURIComplete ?? device.verificationURI).flatMap(URL.init(string:))
        ?? URL(string: "https://simkl.com/pin")!
      signIn = .awaitingUser(code: device.userCode, url: page, expiresAt: expiresAt)
      var interval = max(device.interval ?? 5, 2)
      while Date() < expiresAt {
        try await Task.sleep(for: .seconds(interval))
        let (data, _) = try await post("oauth2/token", [
          "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
          "device_code": device.deviceCode,
          "client_id": clientID,
        ])
        let answer = try? JSONDecoder().decode(TokenAnswer.self, from: data)
        if let token = answer?.token {
          Self.storage.setObject(token, for: .trackerToken)
          await loadUsername(token: token.accessToken, clientID: clientID)
          signIn = .idle
          return
        }
        switch answer?.error {
        case "slow_down": interval += 5
        case "expired_token":
          signIn = .failed("Trakt_Error_CodeExpired".localized)
          return
        default: continue // authorization_pending
        }
      }
      signIn = .failed("Trakt_Error_CodeExpired".localized)
    } catch is CancellationError {
      // Cancelled by the viewer; `cancelSignIn` already reset the state.
    } catch {
      signIn = .failed(String(format: "Account_Error_Network".localized, "Simkl"))
    }
  }

  private func loadUsername(token: String, clientID: String) async {
    struct Settings: Decodable {
      struct User: Decodable { let name: String? }
      let user: User?
    }
    var name = "Simkl"
    var components = URLComponents(url: baseURL.appending(path: "users/settings"), resolvingAgainstBaseURL: false)!
    components.queryItems = Self.appParameters(clientID: clientID)
    var request = URLRequest(url: components.url!)
    request.httpMethod = "POST"
    Self.headers(clientID: clientID).forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    if let result = try? await URLSession.shared.data(for: request),
       (result.1 as? HTTPURLResponse)?.statusCode == 200,
       let found = (try? JSONDecoder().decode(Settings.self, from: result.0))?.user?.name, !found.isEmpty {
      name = found
    }
    UserDefaults.standard.set(name, forKey: Self.usernameDefaultsKey)
    username = name
  }

  /// Simkl asks every call for the app's id, name and version (api.simkl.org conventions).
  nonisolated static func appParameters(clientID: String) -> [URLQueryItem] {
    [URLQueryItem(name: "client_id", value: clientID),
     URLQueryItem(name: "app-name", value: "piratic"),
     URLQueryItem(name: "app-version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")]
  }

  nonisolated static func headers(clientID: String) -> [String: String] {
    ["Accept": "application/json", "Content-Type": "application/json",
     "simkl-api-key": clientID, "User-Agent": "Piratic"]
  }

  private func post(_ path: String, _ body: [String: String]) async throws -> (Data, Int) {
    var request = URLRequest(url: baseURL.appending(path: path))
    request.httpMethod = "POST"
    Self.headers(clientID: body["client_id"] ?? "").forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
    request.httpBody = try JSONSerialization.data(withJSONObject: body)
    let (data, response) = try await URLSession.shared.data(for: request)
    return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
  }
}

// MARK: - Shikimori

@Observable
@MainActor
final class ShikimoriAccount: AccountSigningIn {
  static let shared = ShikimoriAccount()

  private(set) var signIn: AccountSignIn = .idle
  private(set) var username: String? = ShikimoriAccount.storedUsername
  var isSignedIn: Bool { username != nil }

  nonisolated static let usernameDefaultsKey = "shikimoriUsername"
  nonisolated static var storedUsername: String? { UserDefaults.standard.string(forKey: usernameDefaultsKey) }

  /// Our worker, which holds Shikimori's app secret.
  nonisolated static var workerURL: URL? {
    guard let raw = Bundle.main.object(forInfoDictionaryKey: "TMDBProxyBaseURL") as? String else { return nil }
    return URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines))
  }

  nonisolated private static let storage = KeychainStorageImpl(service: "com.soda.kinopub.shikimori")

  private var signInTask: Task<Void, Never>?

  func startSignIn() {
    signInTask?.cancel()
    signInTask = Task { await runSignIn() }
  }

  func cancelSignIn() {
    signInTask?.cancel()
    signInTask = nil
    signIn = .idle
  }

  func signOut() {
    cancelSignIn()
    Self.storage.setObject(nil as TrackerToken?, for: .trackerToken)
    UserDefaults.standard.removeObject(forKey: Self.usernameDefaultsKey)
    UserDefaults.standard.removeObject(forKey: Self.userIDDefaultsKey)
    username = nil
  }

  /// A token good for a while yet, renewed through the worker when it is about to lapse.
  func validAccessToken() async -> String? {
    guard isSignedIn, let token: TrackerToken = Self.storage.object(for: .trackerToken) else { return nil }
    if let expiresAt = token.expiresAt, expiresAt.timeIntervalSinceNow < 60 * 10 {
      guard let refresh = token.refreshToken, let base = Self.workerURL,
            let renewed = try? await tokens(base.appending(path: "oauth/shikimori/refresh"), method: "POST",
                                            body: ["refresh_token": refresh]) else { return nil }
      Self.storage.setObject(renewed, for: .trackerToken)
      return renewed.accessToken
    }
    return token.accessToken
  }

  private struct Pin: Decodable {
    let code: String
    let url: String
    let expiresIn: Double?
    enum CodingKeys: String, CodingKey {
      case code, url
      case expiresIn = "expires_in"
    }
  }

  private struct TokenAnswer: Decodable {
    let accessToken: String
    let refreshToken: String?
    let expiresIn: Double?
    let createdAt: Double?
    enum CodingKeys: String, CodingKey {
      case accessToken = "access_token"
      case refreshToken = "refresh_token"
      case expiresIn = "expires_in"
      case createdAt = "created_at"
    }

    var token: TrackerToken {
      let start = createdAt.map(Date.init(timeIntervalSince1970:)) ?? Date()
      return TrackerToken(accessToken: accessToken, refreshToken: refreshToken,
                          expiresAt: start.addingTimeInterval(expiresIn ?? 86_400))
    }
  }

  private func runSignIn() async {
    guard let base = Self.workerURL else {
      signIn = .failed(String(format: "Account_Error_Network".localized, "Shikimori"))
      return
    }
    signIn = .requestingCode
    do {
      let (data, status) = try await send(base.appending(path: "oauth/shikimori/pin"), method: "POST")
      guard status == 200, let pin = try? JSONDecoder().decode(Pin.self, from: data),
            let page = URL(string: pin.url) else {
        signIn = .failed(String(format: "Account_Error_HTTP".localized, "Shikimori", status))
        return
      }
      let expiresAt = Date().addingTimeInterval(pin.expiresIn ?? 600)
      signIn = .awaitingUser(code: pin.code, url: page, expiresAt: expiresAt)
      while Date() < expiresAt {
        try await Task.sleep(for: .seconds(3))
        let (data, status) = try await send(base.appending(path: "oauth/shikimori/pin/\(pin.code)"), method: "GET")
        switch status {
        case 200:
          guard let answer = try? JSONDecoder().decode(TokenAnswer.self, from: data) else { continue }
          Self.storage.setObject(answer.token, for: .trackerToken)
          await loadUsername(token: answer.accessToken)
          signIn = .idle
          return
        case 202:
          continue
        case 404:
          signIn = .failed("Trakt_Error_CodeExpired".localized)
          return
        default:
          signIn = .failed(String(format: "Account_Error_HTTP".localized, "Shikimori", status))
          return
        }
      }
      signIn = .failed("Trakt_Error_CodeExpired".localized)
    } catch is CancellationError {
      // Cancelled by the viewer.
    } catch {
      signIn = .failed(String(format: "Account_Error_Network".localized, "Shikimori"))
    }
  }

  nonisolated static let userIDDefaultsKey = "shikimoriUserID"
  /// The viewer's Shikimori user id: `user_rates` are filed under it.
  nonisolated static var storedUserID: Int? {
    let id = UserDefaults.standard.integer(forKey: userIDDefaultsKey)
    return id > 0 ? id : nil
  }

  private func loadUsername(token: String) async {
    struct WhoAmI: Decodable { let id: Int?; let nickname: String? }
    var name = "Shikimori"
    var request = URLRequest(url: ShikimoriOAuth.apiBaseURL.appending(path: "users/whoami"))
    for (key, value) in ShikimoriOAuth.headers(accessToken: token) { request.setValue(value, forHTTPHeaderField: key) }
    if let (data, response) = try? await URLSession.shared.data(for: request),
       (response as? HTTPURLResponse)?.statusCode == 200,
       let me = try? JSONDecoder().decode(WhoAmI.self, from: data) {
      if let found = me.nickname, !found.isEmpty { name = found }
      if let id = me.id { UserDefaults.standard.set(id, forKey: Self.userIDDefaultsKey) }
    }
    UserDefaults.standard.set(name, forKey: Self.usernameDefaultsKey)
    username = name
  }

  private func tokens(_ url: URL, method: String, body: [String: String]) async throws -> TrackerToken? {
    let (data, status) = try await send(url, method: method, body: body)
    guard status == 200 else { return nil }
    return (try? JSONDecoder().decode(TokenAnswer.self, from: data))?.token
  }

  private func send(_ url: URL, method: String, body: [String: String]? = nil) async throws -> (Data, Int) {
    var request = URLRequest(url: url)
    request.httpMethod = method
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    if let body {
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = try JSONSerialization.data(withJSONObject: body)
    }
    let (data, response) = try await URLSession.shared.data(for: request)
    return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
  }
}

// MARK: - Watched marks

/// A film or episode the player has just reported finished to kino.pub, marked on Simkl
/// and Shikimori too when the viewer is signed in there (Sasha, 2026-11-29). Ids come from
/// our worker's title (`/v1/title?any=kinopub:{id}`: imdb, tmdb, mal…), so Shikimori marks
/// only what the anime route has matched to a MyAnimeList id. Best effort: a failure is
/// logged and dropped, kino.pub's own mark is never held up.
@MainActor
enum TrackerSync {
  private static let seasons = AnimeSeasonIDs()

  static func markWatched(kinopubID: Int, season: Int?, episode: Int?, isSeries: Bool) async {
    let simkl = await SimklAccount.shared.validAccessToken()
    let shikimori = await ShikimoriAccount.shared.validAccessToken()
    guard simkl != nil || shikimori != nil, let ids = await titleIDs(kinopubID: kinopubID) else { return }
    if let simkl, let clientID = SimklAccount.clientID {
      await markOnSimkl(token: simkl, clientID: clientID, ids: ids, season: season, episode: episode, isSeries: isSeries)
    }
    if let shikimori, let userID = ShikimoriAccount.storedUserID, let mal = ids["mal"].flatMap(Int.init) {
      await markOnShikimori(token: shikimori, userID: userID, mal: mal, season: season,
                            episode: isSeries ? episode : 1)
    }
  }

  // MARK: Our ids

  private static func titleIDs(kinopubID: Int) async -> [String: String]? {
    struct Answer: Decodable {
      struct Result: Decodable { let ids: [String: String]? }
      let results: [Result]?
    }
    guard let base = ShikimoriAccount.workerURL,
          var components = URLComponents(url: base.appending(path: "v1/title"), resolvingAgainstBaseURL: false)
    else { return nil }
    components.queryItems = [URLQueryItem(name: "any", value: "kinopub:\(kinopubID)")]
    guard let url = components.url,
          let (data, response) = try? await URLSession.shared.data(from: url),
          (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
    return (try? JSONDecoder().decode(Answer.self, from: data))?.results?.first?.ids
  }

  // MARK: Simkl

  /// `POST /sync/history`: a film by its ids, an episode by its show's ids, season and number.
  static func simklHistory(ids: [String: String], season: Int?, episode: Int?, isSeries: Bool,
                           watchedAt: Date = Date()) -> [String: Any]? {
    var known: [String: Any] = [:]
    if let imdb = ids["imdb"], imdb.hasPrefix("tt") { known["imdb"] = imdb }
    // Our tmdb keys read movie/603 or tv/1399.
    if let tmdb = ids["tmdb"], let number = tmdb.split(separator: "/").last.flatMap({ Int($0) }) { known["tmdb"] = number }
    if let mal = ids["mal"].flatMap(Int.init) { known["mal"] = mal }
    if let kp = ids["kinopoisk"].flatMap(Int.init) { known["kinopoisk"] = kp }
    guard !known.isEmpty else { return nil }
    let when = ISO8601DateFormatter().string(from: watchedAt)
    guard isSeries else { return ["movies": [["ids": known, "watched_at": when]]] }
    guard let episode else { return nil }
    return ["shows": [["ids": known,
                       "seasons": [["number": season ?? 1,
                                    "episodes": [["number": episode, "watched_at": when]]]]]]]
  }

  private static func markOnSimkl(token: String, clientID: String, ids: [String: String],
                                  season: Int?, episode: Int?, isSeries: Bool) async {
    guard let body = simklHistory(ids: ids, season: season, episode: episode, isSeries: isSeries),
          var components = URLComponents(string: "https://api.simkl.com/sync/history") else { return }
    components.queryItems = SimklAccount.appParameters(clientID: clientID)
    var request = URLRequest(url: components.url!)
    request.httpMethod = "POST"
    SimklAccount.headers(clientID: clientID).forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.httpBody = try? JSONSerialization.data(withJSONObject: body)
    let status = (try? await URLSession.shared.data(for: request)).flatMap { ($0.1 as? HTTPURLResponse)?.statusCode }
    if status.map({ !(200..<300).contains($0) }) ?? true {
      Logger.app.error("Simkl history: HTTP \(status ?? -1)")
    }
  }

  // MARK: Shikimori

  /// The viewer's rate for the anime (season N is its own MAL entry, found along AniList's
  /// sequels): created as «watching», its episode count raised to this one, never lowered.
  private static func markOnShikimori(token: String, userID: Int, mal: Int, season: Int?, episode: Int?) async {
    guard let episode, episode > 0 else { return }
    var target: Int? = mal
    if (season ?? 1) > 1 { target = await seasons.ids(mal: mal, season: season)?.mal }
    guard let target else { return }
    struct Rate: Decodable { let id: Int; let episodes: Int?; let status: String? }
    let api = ShikimoriOAuth.apiBaseURL.appending(path: "v2/user_rates")
    var list = URLComponents(url: api, resolvingAgainstBaseURL: false)!
    list.queryItems = [URLQueryItem(name: "user_id", value: String(userID)),
                       URLQueryItem(name: "target_id", value: String(target)),
                       URLQueryItem(name: "target_type", value: "Anime")]
    guard let (data, _) = try? await shikimori(list.url!, method: "GET", token: token, body: nil) else { return }
    let existing = (try? JSONDecoder().decode([Rate].self, from: data))?.first
    if let existing {
      guard (existing.episodes ?? 0) < episode else { return }
      var fields: [String: Any] = ["episodes": episode]
      if existing.status == "planned" { fields["status"] = "watching" }
      _ = try? await shikimori(api.appending(path: String(existing.id)), method: "PATCH", token: token,
                               body: ["user_rate": fields])
    } else {
      _ = try? await shikimori(api, method: "POST", token: token, body: ["user_rate": [
        "user_id": userID, "target_id": target, "target_type": "Anime", "episodes": episode, "status": "watching",
      ]])
    }
  }

  private static func shikimori(_ url: URL, method: String, token: String, body: [String: Any]?) async throws -> (Data, Int) {
    var request = URLRequest(url: url)
    request.httpMethod = method
    ShikimoriOAuth.headers(accessToken: token).forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
    if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
    let (data, response) = try await URLSession.shared.data(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    if !(200..<300).contains(status) { Logger.app.error("Shikimori user_rates \(method): HTTP \(status)") }
    return (data, status)
  }
}
