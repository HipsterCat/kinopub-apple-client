//
//  KinopoiskKeyStorage.swift
//  Piratic
//
//  The viewer's own API keys for Settings › Integrations (Kinopoisk Unofficial, TMDB, OMDb).
//

import Foundation
import PiraticMetadata

extension Key where Value == String {
  static var integrationAPIKey: Key<String> { .init(rawValue: "apiKey") }
  /// OpenSubtitles' account, beside its key in the same Keychain service.
  static var integrationUsername: Key<String> { .init(rawValue: "username") }
  static var integrationPassword: Key<String> { .init(rawValue: "password") }
}

/// One source's key: the Keychain item, whether it passed a check, and whether the
/// viewer has it switched on.
///
/// Each source has its own Keychain service, apart from `"com.soda.kinopub"` — these keys
/// are not kino.pub-session-scoped, so `KeychainStorageImpl.clear()` on logout must not
/// wipe them. The two flags are not secrets: plain UserDefaults, and "validated" is
/// cleared whenever the key text changes.
final class IntegrationKeyProvider: Sendable {
  /// UserDefaults: the stored key passed a check.
  let validatedDefaultsKey: String
  /// UserDefaults: the viewer's switch beside the key. A key switched off stays stored.
  let enabledDefaultsKey: String
  private let storage: KeychainStorage

  init(service: String, validatedDefaultsKey: String, enabledDefaultsKey: String) {
    self.storage = KeychainStorageImpl(service: service)
    self.validatedDefaultsKey = validatedDefaultsKey
    self.enabledDefaultsKey = enabledDefaultsKey
  }

  /// Kinopoisk Unofficial (kinopoiskapiunofficial.tech). The defaults keys predate the
  /// other sources and keep their names.
  static let kinopoisk = IntegrationKeyProvider(
    service: "com.soda.kinopub.kinopoisk",
    validatedDefaultsKey: "kinopoiskAPIKeyValidated",
    enabledDefaultsKey: "kinopoiskAPIKeyEnabled"
  )

  /// The viewer's own TMDB key. Switched on, TMDB is asked directly with it instead of
  /// through KinoPub's server (the "KinoPub proxy" switch is its inverse).
  static let tmdb = IntegrationKeyProvider(
    service: "com.soda.kinopub.tmdb",
    validatedDefaultsKey: "tmdbAPIKeyValidated",
    enabledDefaultsKey: "tmdbAPIKeyEnabled"
  )

  /// The viewer's own OMDb key: OMDb works with nothing else.
  static let omdb = IntegrationKeyProvider(
    service: "com.soda.kinopub.omdb",
    validatedDefaultsKey: "omdbAPIKeyValidated",
    enabledDefaultsKey: "omdbAPIKeyEnabled"
  )

  /// OpenSubtitles: the viewer's consumer key (opensubtitles.com/consumers), and their
  /// account when given, for the daily download quota.
  static let openSubtitles = IntegrationKeyProvider(
    service: "com.soda.kinopub.opensubtitles",
    validatedDefaultsKey: "openSubtitlesAPIKeyValidated",
    enabledDefaultsKey: "openSubtitlesAPIKeyEnabled"
  )

  /// SubDL: the key from subdl.com/panel/api.
  static let subDL = IntegrationKeyProvider(
    service: "com.soda.kinopub.subdl",
    validatedDefaultsKey: "subDLAPIKeyValidated",
    enabledDefaultsKey: "subDLAPIKeyEnabled"
  )

  /// SubSource: the key from the account page on subsource.net.
  static let subSource = IntegrationKeyProvider(
    service: "com.soda.kinopub.subsource",
    validatedDefaultsKey: "subSourceAPIKeyValidated",
    enabledDefaultsKey: "subSourceAPIKeyEnabled"
  )

  var isValidated: Bool {
    get { UserDefaults.standard.bool(forKey: validatedDefaultsKey) }
    set { UserDefaults.standard.set(newValue, forKey: validatedDefaultsKey) }
  }

  /// On until switched off.
  var isEnabled: Bool {
    get { UserDefaults.standard.object(forKey: enabledDefaultsKey) as? Bool ?? true }
    set { UserDefaults.standard.set(newValue, forKey: enabledDefaultsKey) }
  }

  var isConnected: Bool { isValidated }

  /// The key the sources use: stored, checked, switched on.
  func activeKey() -> String? {
    guard isValidated, isEnabled else { return nil }
    let key: String? = storage.object(for: .integrationAPIKey)
    return (key?.isEmpty ?? true) ? nil : key
  }

  /// The stored key whether or not it passed — Settings needs it to know what to check.
  func rawKey() -> String? {
    storage.object(for: .integrationAPIKey)
  }

  func save(key: String?) {
    storage.setObject(key, for: .integrationAPIKey)
    isValidated = false
  }

  /// A key that just passed its check is switched on.
  func markValidated() {
    isValidated = true
    isEnabled = true
  }

  /// Settings' "Disconnect": the key leaves the Keychain, and an account beside it.
  func removeKey() {
    storage.setObject(nil as String?, for: .integrationAPIKey)
    saveLogin(username: nil, password: nil)
    isValidated = false
  }

  /// The account stored beside the key (OpenSubtitles), whether or not the key is checked.
  func storedLogin() -> (username: String, password: String)? {
    let username: String? = storage.object(for: .integrationUsername)
    let password: String? = storage.object(for: .integrationPassword)
    guard let username, !username.isEmpty, let password, !password.isEmpty else { return nil }
    return (username, password)
  }

  /// An empty username removes the account: the key then works on its own. An empty
  /// password with the same username keeps the stored one — Change Key never shows it.
  func saveLogin(username: String?, password: String?) {
    let name = username?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    var secret = password ?? ""
    if secret.isEmpty, let stored = storedLogin(), stored.username == name { secret = stored.password }
    let keep = !name.isEmpty && !secret.isEmpty
    storage.setObject(keep ? name : nil, for: .integrationUsername)
    storage.setObject(keep ? secret : nil, for: .integrationPassword)
  }
}

/// `KinopoiskSource` reads the key fresh on every request; nil means "not configured",
/// including a stored key that has not passed its check or is switched off.
extension IntegrationKeyProvider: KinopoiskKeyProviding {
  func currentAPIKey() -> String? { activeKey() }
}

/// `TMDBSource` goes to api.themoviedb.org itself while this returns a key.
extension IntegrationKeyProvider: TMDBDirectAccessProviding {
  func directAPIKey() -> String? { activeKey() }
}

/// `OMDbSource` is configured while this returns a key.
extension IntegrationKeyProvider: OMDbKeyProviding {
  func omdbAPIKey() -> String? { activeKey() }
}

/// Kept for the screens that only ever meant Kinopoisk's flags.
enum KinopoiskKeyValidation {
  static var defaultsKey: String { IntegrationKeyProvider.kinopoisk.validatedDefaultsKey }
  static var enabledKey: String { IntegrationKeyProvider.kinopoisk.enabledDefaultsKey }

  static var isValidated: Bool {
    get { IntegrationKeyProvider.kinopoisk.isValidated }
    set { IntegrationKeyProvider.kinopoisk.isValidated = newValue }
  }

  static var isEnabled: Bool {
    get { IntegrationKeyProvider.kinopoisk.isEnabled }
    set { IntegrationKeyProvider.kinopoisk.isEnabled = newValue }
  }
}
