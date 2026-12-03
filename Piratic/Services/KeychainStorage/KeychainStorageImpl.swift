import Foundation
import KeychainAccess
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
    self.localStore = KeychainAccessStore(
      keychain: Keychain(service: service)
        .synchronizable(false)
        .accessibility(.afterFirstUnlock)
    )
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
