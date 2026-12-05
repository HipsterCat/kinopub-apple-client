import Foundation
import KeychainAccess
import Security
import PiraticLogging
import OSLog
import Synchronization

/// Underlying Keychain store abstraction so `KeychainStorageImpl` can pair an iCloud-synced
/// (`kSecAttrSynchronizable = kCFBooleanTrue`) store with a local fallback store and be
/// deterministically unit-tested.
protocol KeychainDataStore: Sendable {
  func getData(_ key: String) throws -> Data?
  func set(_ value: Data, key: String) throws
  func remove(_ key: String) throws
  func removeAll() throws
}

private final class KeychainAccessStore: KeychainDataStore {
  private let keychain: Mutex<Keychain>

  init(keychain: sending Keychain) {
    self.keychain = Mutex(keychain)
  }

  func getData(_ key: String) throws -> Data? {
    try keychain.withLock { try $0.getData(key, ignoringAttributeSynchronizable: false) }
  }

  func set(_ value: Data, key: String) throws {
    try keychain.withLock { try $0.set(value, key: key, ignoringAttributeSynchronizable: false) }
  }

  func remove(_ key: String) throws {
    try keychain.withLock { try $0.remove(key, ignoringAttributeSynchronizable: false) }
  }

  func removeAll() throws {
    try keychain.withLock { try $0.removeAll() }
  }
}

#if os(macOS)
/// Device-only items in the macOS data protection keychain, taking over an item left in the
/// file-based keychain once (that read may prompt one last time). A build without the
/// entitlements for it (unsigned local builds) keeps using the file-based keychain.
private final class DataProtectionLocalStore: KeychainDataStore {
  private let service: String
  private let legacy: KeychainDataStore

  init(service: String, legacy: KeychainDataStore) {
    self.service = service
    self.legacy = legacy
  }

  private func baseQuery(_ key: String? = nil) -> [String: Any] {
    var query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
      kSecUseDataProtectionKeychain as String: true,
    ]
    if let key { query[kSecAttrAccount as String] = key }
    return query
  }

  private struct Unavailable: Error {}
  private struct Failure: Error { let status: OSStatus }

  private static func isUnavailable(_ status: OSStatus) -> Bool {
    status == errSecMissingEntitlement || status == errSecNotAvailable
  }

  /// nil = not found; throws Unavailable when this build can't use the store.
  private func read(_ key: String) throws -> Data? {
    var query = baseQuery(key)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    switch status {
    case errSecSuccess: return result as? Data
    case errSecItemNotFound: return nil
    case _ where Self.isUnavailable(status): throw Unavailable()
    default: throw Failure(status: status)
    }
  }

  private func write(_ value: Data, key: String) throws {
    let update = SecItemUpdate(baseQuery(key) as CFDictionary,
                               [kSecValueData as String: value] as CFDictionary)
    if update == errSecSuccess { return }
    if Self.isUnavailable(update) { throw Unavailable() }
    guard update == errSecItemNotFound else { throw Failure(status: update) }
    var status = insert(value, key: key)
    if status == errSecDuplicateItem {
      // A takeover inserted the old copy in between: this newer value replaces it.
      status = SecItemUpdate(baseQuery(key) as CFDictionary,
                             [kSecValueData as String: value] as CFDictionary)
    }
    if status == errSecSuccess { return }
    if Self.isUnavailable(status) { throw Unavailable() }
    throw Failure(status: status)
  }

  func getData(_ key: String) throws -> Data? {
    do {
      if let data = try read(key) { return data }
    } catch is Unavailable {
      return try legacy.getData(key)
    }
    guard let old = try legacy.getData(key) else { return nil }
    // Add-only: a `set` that landed since the read above wins over the old copy.
    switch insert(old, key: key) {
    case errSecSuccess:
      try? legacy.remove(key)
      return old
    case errSecDuplicateItem:
      try? legacy.remove(key)
      return (try? read(key)) ?? old
    default:
      return old
    }
  }

  private func insert(_ value: Data, key: String) -> OSStatus {
    var add = baseQuery(key)
    add[kSecValueData as String] = value
    add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
    return SecItemAdd(add as CFDictionary, nil)
  }

  func set(_ value: Data, key: String) throws {
    do {
      // A stale file-keychain copy is left alone: touching it could prompt, and the data
      // protection item is always read first.
      try write(value, key: key)
    } catch is Unavailable {
      try legacy.set(value, key: key)
    }
  }

  func remove(_ key: String) throws {
    _ = SecItemDelete(baseQuery(key) as CFDictionary)
    try? legacy.remove(key)
  }

  func removeAll() throws {
    _ = SecItemDelete(baseQuery() as CFDictionary)
    try? legacy.removeAll()
  }
}
#endif

final class KeychainStorageImpl: KeychainStorage {

  private let synchronizableStore: KeychainDataStore
  private let localStore: KeychainDataStore
  /// `false` keeps items on this device only. The kino.pub session uses it: kino.pub rotates
  /// the refresh token, and one token shared over iCloud Keychain made every Apple device one
  /// kino.pub "device" seen at many addresses at once (Sasha's account was banned 2026-12-03).
  /// Each device now activates on its own.
  private let syncsAcrossDevices: Bool

  init(service: String = "com.soda.kinopub", syncsAcrossDevices: Bool = true) {
    self.syncsAcrossDevices = syncsAcrossDevices
    self.synchronizableStore = KeychainAccessStore(
      keychain: Keychain(service: service)
        .synchronizable(true)
        .accessibility(.afterFirstUnlock)
    )
    let legacyLocal = KeychainAccessStore(
      keychain: Keychain(service: service)
        .synchronizable(false)
        .accessibility(.afterFirstUnlock)
    )
    #if os(macOS)
    // On the Mac a plain local item lands in the file-based login keychain, whose access list
    // is tied to the app's code signature: «Всегда разрешать» kept being lost and the password
    // prompt came back on launch. The data protection keychain (the iOS one) decides access by
    // signature + access group and never prompts.
    self.localStore = DataProtectionLocalStore(service: service, legacy: legacyLocal)
    #else
    self.localStore = legacyLocal
    #endif
  }

  init(synchronizableStore: KeychainDataStore, localStore: KeychainDataStore, syncsAcrossDevices: Bool = true) {
    self.syncsAcrossDevices = syncsAcrossDevices
    self.synchronizableStore = synchronizableStore
    self.localStore = localStore
  }

  public func object<Value>(for key: Key<Value>) -> Value? where Value: Decodable, Value: Encodable {
    let decoder = JSONDecoder()
    if !syncsAcrossDevices { return deviceOnlyObject(for: key, decoder: decoder) }

    // 1. Prefer the iCloud-synchronizable Keychain item so signing in or refreshing on
    //    any Apple device propagates across iPhone, iPad, Mac, Apple TV, and Vision Pro.
    if let syncedData = try? synchronizableStore.getData(key.rawValue),
       let decoded = try? decoder.decode(Value.self, from: syncedData) {
      return decoded
    }

    // 2. Fall back to the local-only Keychain item and automatically migrate it into
    //    the synchronizable Keychain so pre-existing local sessions are preserved and
    //    promoted to iCloud Keychain without asking the user to re-authenticate.
    do {
      guard let localData = try localStore.getData(key.rawValue) else { return nil }
      let decoded = try decoder.decode(Value.self, from: localData)
      if (try? synchronizableStore.set(localData, key: key.rawValue)) != nil {
        try? localStore.remove(key.rawValue)
      }
      return decoded
    } catch {
      Logger.app.debug("Keychain read failed for \(key.rawValue): \(String(describing: error))")
      return nil
    }
  }

  public func setObject<Value>(_ object: Value?, for key: Key<Value>) where Value: Decodable, Value: Encodable {
    guard let object else {
      try? synchronizableStore.remove(key.rawValue)
      try? localStore.remove(key.rawValue)
      return
    }

    do {
      let data = try JSONEncoder().encode(object)
      if !syncsAcrossDevices {
        try localStore.set(data, key: key.rawValue)
        try? synchronizableStore.remove(key.rawValue)
        return
      }
      do {
        try synchronizableStore.set(data, key: key.rawValue)
        // Remove any legacy local-only duplicate once the synchronizable write succeeds
        // so an older local entry can never shadow future iCloud Keychain updates.
        try? localStore.remove(key.rawValue)
      } catch {
        // Unsigned simulator/test environments without keychain-sync entitlements fall
        // back to the local store transparently.
        try localStore.set(data, key: key.rawValue)
      }
    } catch {
      Logger.app.debug("Keychain write failed for \(key.rawValue): \(String(describing: error))")
    }
  }
  
  /// Device-only read: the local item; else a legacy iCloud item is taken over once — copied
  /// here and removed from iCloud, so the first device to update keeps the session and the
  /// others activate their own.
  private func deviceOnlyObject<Value: Codable>(for key: Key<Value>, decoder: JSONDecoder) -> Value? {
    if let data = try? localStore.getData(key.rawValue) {
      return try? decoder.decode(Value.self, from: data)
    }
    guard let synced = try? synchronizableStore.getData(key.rawValue),
          let decoded = try? decoder.decode(Value.self, from: synced) else { return nil }
    if (try? localStore.set(synced, key: key.rawValue)) != nil {
      try? synchronizableStore.remove(key.rawValue)
    }
    return decoded
  }

  func clear() {
    try? synchronizableStore.removeAll()
    try? localStore.removeAll()
  }
}
