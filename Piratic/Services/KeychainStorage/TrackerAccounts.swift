//
//  TrackerAccounts.swift
//  Piratic
//
//  The viewer's Simkl and Shikimori accounts: a code on screen, sign-in on a phone, the
//  token in the Keychain (Sasha, 2026-11-29). Same screen as Trakt and Plex
//  (`AccountSignInView`).
//
//  Simkl: its PIN flow for TV apps (`GET api.simkl.com/oauth/pin?client_id=`, the viewer
//  enters the code at simkl.com/pin, polling `/oauth/pin/{code}` returns the token). The
//  app is registered as "TV, devices & command line": the Client ID alone, public by
//  design (`SimklClientID` in Info.plist). Simkl tokens do not expire.
//
//  Shikimori: no device code of its own, and its token call needs the app secret, so our
//  worker plays that part (workers/tmdb-proxy/src/shikimoriauth.js): it hands out a code
//  and a link, takes Shikimori's redirect, and the app polls it for the tokens. Access
//  tokens last a day; the worker renews them. Every Shikimori call says `User-Agent: Piratic`.
//
//  Marking what is watched builds on `validAccessToken()`; it is not here yet.
//

import Foundation
import Observation
import PiraticMetadata

private struct TrackerToken: Codable, Sendable {
  var accessToken: String
  var refreshToken: String?
  /// Nil: never expires (Simkl).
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

  nonisolated static var storedToken: String? {
    guard storedUsername != nil else { return nil }
    let token: TrackerToken? = storage.object(for: .trackerToken)
    return token?.accessToken
  }

  private let baseURL = URL(string: "https://api.simkl.com")!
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

  private struct Pin: Decodable {
    let result: String?
    let userCode: String?
    let verificationURL: String?
    let expiresIn: Double?
    let interval: Double?
    let accessToken: String?

    enum CodingKeys: String, CodingKey {
      case result
      case userCode = "user_code"
      case verificationURL = "verification_url"
      case expiresIn = "expires_in"
      case interval
      case accessToken = "access_token"
    }
  }

  private func runSignIn() async {
    guard let clientID = Self.clientID else {
      signIn = .failed(String(format: "Account_Error_Network".localized, "Simkl"))
      return
    }
    signIn = .requestingCode
    do {
      let (data, status) = try await send("oauth/pin", query: ["client_id": clientID])
      guard status == 200, let pin = try? JSONDecoder().decode(Pin.self, from: data),
            let code = pin.userCode, !code.isEmpty else {
        signIn = .failed(String(format: "Account_Error_HTTP".localized, "Simkl", status))
        return
      }
      let expiresAt = Date().addingTimeInterval(pin.expiresIn ?? 900)
      let page = pin.verificationURL.flatMap(URL.init(string:)) ?? URL(string: "https://simkl.com/pin")!
      signIn = .awaitingUser(code: code, url: page, expiresAt: expiresAt)
      let interval = max(pin.interval ?? 5, 2)
      while Date() < expiresAt {
        try await Task.sleep(for: .seconds(interval))
        let (data, status) = try await send("oauth/pin/\(code)", query: ["client_id": clientID])
        guard status == 200, let answer = try? JSONDecoder().decode(Pin.self, from: data) else { continue }
        // {"result":"KO","message":"Authorization pending"} until the code is entered.
        guard answer.result == "OK", let token = answer.accessToken, !token.isEmpty else { continue }
        Self.storage.setObject(TrackerToken(accessToken: token, refreshToken: nil, expiresAt: nil), for: .trackerToken)
        await loadUsername(token: token, clientID: clientID)
        signIn = .idle
        return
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
    if let (data, status) = try? await send("users/settings", method: "POST", token: token, clientID: clientID),
       status == 200, let found = (try? JSONDecoder().decode(Settings.self, from: data))?.user?.name, !found.isEmpty {
      name = found
    }
    UserDefaults.standard.set(name, forKey: Self.usernameDefaultsKey)
    username = name
  }

  private func send(_ path: String, method: String = "GET", query: [String: String] = [:],
                    token: String? = nil, clientID: String? = nil) async throws -> (Data, Int) {
    var components = URLComponents(url: baseURL.appending(path: path), resolvingAgainstBaseURL: false)!
    if !query.isEmpty { components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
    var request = URLRequest(url: components.url!)
    request.httpMethod = method
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    if let clientID { request.setValue(clientID, forHTTPHeaderField: "simkl-api-key") }
    if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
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

  private func loadUsername(token: String) async {
    struct WhoAmI: Decodable { let nickname: String? }
    var name = "Shikimori"
    var request = URLRequest(url: ShikimoriOAuth.apiBaseURL.appending(path: "users/whoami"))
    for (key, value) in ShikimoriOAuth.headers(accessToken: token) { request.setValue(value, forHTTPHeaderField: key) }
    if let (data, response) = try? await URLSession.shared.data(for: request),
       (response as? HTTPURLResponse)?.statusCode == 200,
       let found = (try? JSONDecoder().decode(WhoAmI.self, from: data))?.nickname, !found.isEmpty {
      name = found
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
