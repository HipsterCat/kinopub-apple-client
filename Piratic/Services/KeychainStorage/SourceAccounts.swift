//
//  SourceAccounts.swift
//  Piratic
//
//  The viewer's own accounts at playback sources other than kino.pub, connected from
//  «Добавить источник» (`AddSourceSheet`, Sasha 2026-12-05): soap4.me with login and
//  password, sakh.tv and Filmix with their device codes. Tokens go to the Keychain on this device only:
//  a token shared through iCloud Keychain is one "device" seen from many addresses, a
//  suspect in the kino.pub ban (onboarding-without-kinopub, 2026-12-03).
//
//  Filmix's token is used for playback (720p signed in, more with PRO; 480p without it);
//  soap4.me still plays through the worker's account and sakh.tv not at all.
//

import Foundation
import Observation
import PiraticMetadata

// MARK: - soap4.me

/// soap4.me signs in as its own TVML app does (a-ignatov-parc/tvos-soap4.me, and our
/// worker's `soap4meauth.js`): `GET auth/check/` hands out an anonymous token and a
/// PHPSESSID cookie; `POST auth/ {login, password}` with both answers the account's token.
/// Later calls need that token AND the cookie (docs/providers/soap4me.md).
@Observable
@MainActor
final class Soap4meAccount {
  static let shared = Soap4meAccount()

  struct Session: Codable, Sendable {
    var token: String
    var cookies: [String: String]
    var login: String
    /// The subscription's end, when soap4.me says it.
    var till: Date?
  }

  enum SignInError: LocalizedError {
    case rejected(String)
    case unreachable

    var errorDescription: String? {
      switch self {
      case .rejected(let reason): reason
      case .unreachable: String(format: "Account_Error_Network".localized, "soap4.me")
      }
    }
  }

  private(set) var session: Session? = Soap4meAccount.storage.object(for: .soap4meSession)
  var isSignedIn: Bool { session != nil }

  nonisolated private static let storage = KeychainStorageImpl(service: "com.soda.kinopub.soap4me",
                                                               syncsAcrossDevices: false)
  nonisolated static let api = URL(string: "https://api.soap4uand.me/v2/")!
  nonisolated private static let userAgent = "ATV: soap4atv 1.0"

  func signIn(login: String, password: String) async throws {
    var jar: [String: String] = [:]
    do {
      let (checkData, _) = try await Self.call("auth/check/", jar: &jar)
      let anonymous = Self.json(checkData)?["token"] as? String
      let (data, status) = try await Self.call("auth/", method: "POST", token: anonymous, jar: &jar,
                                               form: ["login": login, "password": password])
      let answer = Self.json(data) ?? [:]
      guard Self.isTrue(answer["ok"]), let token = (answer["token"] as? String) ?? anonymous else {
        let reason = (answer["msg"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        throw SignInError.rejected(reason ?? (status == 403 ? "Source_Soap4me_Error_Credentials".localized
                                                          : String(format: "Account_Error_HTTP".localized, "soap4.me", status)))
      }
      let till = (answer["till"] as? NSNumber)?.doubleValue ?? Double(answer["till"] as? String ?? "")
      let session = Session(token: token, cookies: jar,
                            login: (answer["login"] as? String) ?? login,
                            till: till.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil })
      // The form closed while soap4.me answered: nothing is kept.
      try Task.checkCancellation()
      Self.storage.setObject(session, for: .soap4meSession)
      self.session = session
    } catch let error as SignInError {
      throw error
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      throw SignInError.unreachable
    }
  }

  func signOut() {
    if let session {
      let cookies = session.cookies
      let token = session.token
      Task.detached {
        var jar = cookies
        _ = try? await Self.call("auth/logout/", method: "POST", token: token, jar: &jar)
      }
    }
    Self.storage.setObject(nil as Session?, for: .soap4meSession)
    session = nil
  }

  // MARK: HTTP

  /// One call as the TVML app makes it; `jar` collects the Set-Cookie pairs.
  nonisolated private static func call(_ path: String, method: String = "GET", token: String? = nil,
                                       jar: inout [String: String],
                                       form: [String: String]? = nil) async throws -> (Data, Int) {
    var request = URLRequest(url: api.appending(path: path))
    request.httpMethod = method
    request.timeoutInterval = 20
    request.httpShouldHandleCookies = false
    request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
    request.setValue(userAgent, forHTTPHeaderField: "X-User-Agent")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    if let token { request.setValue(token, forHTTPHeaderField: "X-Api-Token") }
    if !jar.isEmpty {
      request.setValue(jar.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: "; "),
                       forHTTPHeaderField: "Cookie")
    }
    if let form {
      var components = URLComponents()
      components.queryItems = form.map { URLQueryItem(name: $0.key, value: $0.value) }
      // `+` and `&` inside a password must arrive as themselves.
      let body = components.percentEncodedQuery?
        .replacingOccurrences(of: "+", with: "%2B") ?? ""
      request.httpBody = Data(body.utf8)
      request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    }
    // The password never follows a redirect down to plain HTTP.
    let (data, response) = try await URLSession.shared.data(for: request, delegate: NoDowngradeRedirects.shared)
    let http = response as? HTTPURLResponse
    if let http, let url = http.url {
      let fields = http.allHeaderFields.reduce(into: [String: String]()) { result, pair in
        if let key = pair.key as? String, let value = pair.value as? String { result[key] = value }
      }
      for cookie in HTTPCookie.cookies(withResponseHeaderFields: fields, for: url) {
        jar[cookie.name] = cookie.value
      }
    }
    return (data, http?.statusCode ?? 0)
  }

  nonisolated private static func json(_ data: Data) -> [String: Any]? {
    (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
  }

  nonisolated private static func isTrue(_ value: Any?) -> Bool {
    switch value {
    case let flag as Bool: flag
    case let number as NSNumber: number.intValue != 0
    case let text as String: text == "1" || text.lowercased() == "true"
    default: false
    }
  }
}

private extension Key where Value == Soap4meAccount.Session {
  static var soap4meSession: Key<Soap4meAccount.Session> { .init(rawValue: "session") }
}

// MARK: - sakh.tv

private struct SakhTVStored: Codable, Sendable {
  var token: String
  var name: String
}

private extension Key where Value == SakhTVStored {
  static var sakhTVToken: Key<SakhTVStored> { .init(rawValue: "token") }
}

/// sakh.tv's device code, the flow without a captcha (docs/providers/sakhtv.md): a guest
/// token from `v1/users/get_token`, with it a five-character code from
/// `v1/users/get_device_code`; the viewer enters it at sakh.tv/user/devices and
/// `v1/users/get` turns into their account (id ≠ 0). The token then is theirs, long-lived.
@Observable
@MainActor
final class SakhTVAccount: AccountSigningIn {
  static let shared = SakhTVAccount()

  private(set) var signIn: AccountSignIn = .idle
  private(set) var username: String? = SakhTVAccount.storage.object(for: .sakhTVToken)?.name
  var isSignedIn: Bool { username != nil }

  nonisolated private static let storage = KeychainStorageImpl(service: "com.soda.kinopub.sakhtv",
                                                               syncsAcrossDevices: false)
  nonisolated static var storedToken: String? { storage.object(for: .sakhTVToken)?.token }

  private let api = URL(string: "https://sakh.tv/api/")!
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
    if let token = Self.storedToken {
      let request = self.request("v1/users/logout", token: token)
      Task.detached { _ = try? await URLSession.shared.data(for: request) }
    }
    Self.storage.setObject(nil as SakhTVStored?, for: .sakhTVToken)
    username = nil
  }

  private func runSignIn() async {
    guard !Task.isCancelled else { return }
    signIn = .requestingCode
    do {
      guard let guest = try await get("v1/users/get_token").flatMap({ Self.string($0, "token") }), !guest.isEmpty,
            let code = try await get("v1/users/get_device_code", token: guest).flatMap({ Self.string($0, "code") }),
            !code.isEmpty else {
        guard !Task.isCancelled else { return }
        signIn = .failed(String(format: "Account_Error_Network".localized, "sakh.tv"))
        return
      }
      var link = URLComponents(string: "https://sakh.tv/user/devices")!
      link.queryItems = [URLQueryItem(name: "code", value: code)]
      // The site names no lifetime for the code; ten minutes, then a new one.
      let expiresAt = Date().addingTimeInterval(600)
      // Cancelled while the code arrived: a stale code would stop the next open from asking.
      guard !Task.isCancelled else { return }
      signIn = .awaitingUser(code: code, url: link.url!, expiresAt: expiresAt)
      while Date() < expiresAt {
        try await Task.sleep(for: .seconds(3))
        guard let user = try? await get("v1/users/get", token: guest) else { continue }
        let id = Self.int(user, "id") ?? 0
        guard id != 0 else { continue }
        let name = ["login", "name", "username", "email"].lazy.compactMap { Self.string(user, $0) }
          .first { !$0.isEmpty } ?? "sakh.tv"
        // Cancelled or replaced while this poll was in flight: nothing is kept.
        guard !Task.isCancelled else { return }
        Self.storage.setObject(SakhTVStored(token: guest, name: name), for: .sakhTVToken)
        username = name
        signIn = .idle
        return
      }
      guard !Task.isCancelled else { return }
      signIn = .failed("Trakt_Error_CodeExpired".localized)
    } catch is CancellationError {
      // Cancelled by the viewer; `cancelSignIn` already reset the state.
    } catch {
      // A cancelled request throws URLError(.cancelled), not CancellationError.
      if Task.isCancelled { return }
      signIn = .failed(String(format: "Account_Error_Network".localized, "sakh.tv"))
    }
  }

  // MARK: HTTP

  private func request(_ path: String, token: String? = nil) -> URLRequest {
    var request = URLRequest(url: api.appending(path: path))
    request.timeoutInterval = 20
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    if let token { request.setValue(token, forHTTPHeaderField: "Authorization") }
    return request
  }

  /// The answer's object (unwrapped from `data` / `user` / `result` when it comes wrapped).
  private func get(_ path: String, token: String? = nil) async throws -> [String: Any]? {
    let (data, response) = try await URLSession.shared.data(for: request(path, token: token))
    guard (response as? HTTPURLResponse)?.statusCode == 200,
          let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
    for wrapper in ["data", "user", "result"] {
      if let inner = object[wrapper] as? [String: Any] { return inner.merging(object) { inner, _ in inner } }
    }
    return object
  }

  private static func string(_ object: [String: Any], _ key: String) -> String? {
    switch object[key] {
    case let text as String: text
    case let number as NSNumber: number.stringValue
    default: nil
    }
  }

  private static func int(_ object: [String: Any], _ key: String) -> Int? {
    switch object[key] {
    case let number as NSNumber: number.intValue
    case let text as String: Int(text)
    default: nil
    }
  }
}

// MARK: - Filmix

private struct FilmixStored: Codable, Sendable {
  var token: String
  var name: String
  var isPro: Bool
}

private extension Key where Value == FilmixStored {
  static var filmixToken: Key<FilmixStored> { .init(rawValue: "token") }
}

/// Filmix's device code (its Android app's flow, `FilmixClient`): `token_request` gives a
/// code and a four-character `user_code`; the viewer enters it at filmix.my/consoles and the
/// code becomes this device's token. `user_profile` answers `{}` until then. Without an
/// account Filmix plays 480p only; an account 720, PRO above (measured 2026-12-08).
@Observable
@MainActor
final class FilmixAccount: AccountSigningIn {
  static let shared = FilmixAccount()

  private(set) var signIn: AccountSignIn = .idle
  private(set) var username: String? = FilmixAccount.storage.object(for: .filmixToken)?.name
  private(set) var isPro: Bool = FilmixAccount.storage.object(for: .filmixToken)?.isPro ?? false
  var isSignedIn: Bool { username != nil }

  nonisolated private static let storage = KeychainStorageImpl(service: "com.soda.kinopub.filmix",
                                                               syncsAcrossDevices: false)
  nonisolated static var storedToken: String? { storage.object(for: .filmixToken)?.token }

  /// This install's device id for Filmix (its API ties a token to one), kept on this device.
  nonisolated static var deviceID: String {
    let key = "filmixDeviceID"
    if let kept = UserDefaults.standard.string(forKey: key), kept.count == 16 { return kept }
    let made = FilmixClient.newDeviceID()
    UserDefaults.standard.set(made, forKey: key)
    return made
  }

  /// The best quality this device plays now: 480 without an account.
  var qualityLimit: Int {
    guard isSignedIn else { return FilmixClient.guestQuality }
    return isPro ? FilmixClient.proQuality : FilmixClient.accountQuality
  }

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
    Self.storage.setObject(nil as FilmixStored?, for: .filmixToken)
    username = nil
    isPro = false
  }

  private func runSignIn() async {
    guard !Task.isCancelled else { return }
    signIn = .requestingCode
    let device = Self.deviceID
    do {
      let request = try await FilmixClient.tokenRequest(deviceID: device)
      guard !Task.isCancelled else { return }
      signIn = .awaitingUser(code: request.userCode, url: FilmixClient.consolesURL, expiresAt: request.expiresAt)
      while Date() < request.expiresAt {
        try await Task.sleep(for: .seconds(3))
        guard let profile = try? await FilmixClient.profile(token: request.code, deviceID: device) else { continue }
        // Cancelled or replaced while this poll was in flight: nothing is kept.
        guard !Task.isCancelled else { return }
        let name = profile.login ?? "Filmix"
        Self.storage.setObject(FilmixStored(token: request.code, name: name, isPro: profile.isPro), for: .filmixToken)
        username = name
        isPro = profile.isPro
        signIn = .idle
        return
      }
      guard !Task.isCancelled else { return }
      signIn = .failed("Trakt_Error_CodeExpired".localized)
    } catch is CancellationError {
      // Cancelled by the viewer; `cancelSignIn` already reset the state.
    } catch {
      if Task.isCancelled { return }
      signIn = .failed(String(format: "Account_Error_Network".localized, "Filmix"))
    }
  }
}

// MARK: - Lampac

private extension Key where Value == LampacServer {
  static var lampacServer: Key<LampacServer> { .init(rawValue: "server") }
}

/// The viewer's own Lampac server (lampac-nextgen/lampac): its address and the key its
/// `accsdb` knows them by (Sasha 2026-12-11: Rezka, Kodik, Collaps through his Lampac).
/// Lampac does each site's work; the app asks it which sources carry a title and plays what
/// they give (`LampacClient`). Kept on this device only, like the other sources.
@Observable
@MainActor
final class LampacAccount {
  static let shared = LampacAccount()

  enum ConnectError: LocalizedError {
    case badAddress
    case refused
    case unreachable

    var errorDescription: String? {
      switch self {
      case .badAddress: "Source_Lampac_Error_Address".localized
      case .refused: "Source_Lampac_Error_Key".localized
      case .unreachable: String(format: "Account_Error_Network".localized, "Lampac")
      }
    }
  }

  private(set) var server: LampacServer? = LampacAccount.storage.object(for: .lampacServer)
  var isSignedIn: Bool { server != nil }

  nonisolated private static let storage = KeychainStorageImpl(service: "com.soda.kinopub.lampac",
                                                               syncsAcrossDevices: false)
  nonisolated static var storedServer: LampacServer? { storage.object(for: .lampacServer) }

  /// «89.110.70.54:9118», «lampac.example.com», a full URL: http when no scheme is typed
  /// (Lampac listens on plain http unless put behind a proxy).
  nonisolated static func serverURL(from text: String) -> URL? {
    var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    while text.hasSuffix("/") { text.removeLast() }
    guard !text.isEmpty else { return nil }
    if !text.contains("://") { text = "http://" + text }
    guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
          scheme == "http" || scheme == "https", url.host?.isEmpty == false else { return nil }
    return url
  }

  /// Checks the server with a title every Lampac has sources for (Дюна, 2021) and keeps it
  /// once it lists some. A private server without the right key answers an object, not a list.
  func connect(address: String, key: String) async throws {
    guard let url = Self.serverURL(from: address) else { throw ConnectError.badAddress }
    let server = LampacServer(baseURL: url, uid: key)
    let probe = LampacQuery(kinopoiskID: 409424, imdbID: "tt1160419", title: "Дюна", originalTitle: "Dune",
                            year: 2021, isSeries: false)
    let balancers: [LampacBalancer]
    do {
      balancers = try await LampacClient.balancers(for: probe, server: server)
    } catch is CancellationError {
      throw CancellationError()
    } catch let error as URLError where error.code == .userAuthenticationRequired {
      throw ConnectError.refused
    } catch is DecodingError {
      throw ConnectError.refused
    } catch let error as NSError where error.domain == NSCocoaErrorDomain {
      // Not JSON at all: something else answers at this address.
      throw ConnectError.badAddress
    } catch {
      throw ConnectError.unreachable
    }
    guard !balancers.isEmpty else { throw ConnectError.refused }
    try Task.checkCancellation()
    Self.storage.setObject(server, for: .lampacServer)
    self.server = server
  }

  func signOut() {
    Self.storage.setObject(nil as LampacServer?, for: .lampacServer)
    server = nil
  }
}
