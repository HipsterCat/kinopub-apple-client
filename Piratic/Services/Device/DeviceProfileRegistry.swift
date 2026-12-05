//
//  DeviceProfileRegistry.swift
//  Piratic
//
//  Remembers that kino.pub already has this device's profile, so `/v1/device/notify`
//  and the streaming settings go out once per device record: after a device-code
//  activation (a new record — `AuthState` resets this) and again only if the device was
//  renamed or the install moved to different hardware, or the previous attempt failed.
//
//  OS and app versions are deliberately not part of it: every TestFlight build and iOS
//  update used to re-send the profile (notify + device info + settings), traffic kino.pub
//  doesn't need (Sasha, 2026-12-05). The list then shows the version from activation.
//

import Foundation

enum DeviceProfileRegistry {

  /// Bump when the fingerprint's shape changes. Older shapes are still honoured where
  /// they describe the same device (see `isRegistered`), so a bump costs no request.
  private static let schema = 3
  private static let storageKey = "com.soda.kinopub.deviceProfileFingerprint"
  /// The name the upstream app (leoru/kinopub-apple-client) used. Read once and moved, so
  /// an install that already registered does not push its profile again after the rename.
  private static let legacyStorageKey = "com.kunst.kinopub.deviceProfileFingerprint"

  private static var defaults: UserDefaults {
    let defaults = UserDefaults.standard
    if let legacy = defaults.string(forKey: legacyStorageKey) {
      if defaults.string(forKey: storageKey) == nil { defaults.set(legacy, forKey: storageKey) }
      defaults.removeObject(forKey: legacyStorageKey)
    }
    return defaults
  }

  static func fingerprint(identity: DeviceIdentity.NotifyPayload, supportsHevc: Bool) -> String {
    [
      "v\(schema)",
      identity.title,
      identity.hardware,
      supportsHevc ? "hevc" : "avc"
    ].joined(separator: "|")
  }

  static func isRegistered(_ fingerprint: String) -> Bool {
    let defaults = defaults
    guard let stored = defaults.string(forKey: storageKey) else { return false }
    if stored == fingerprint { return true }
    // v2 also carried the OS/app versions: "v2|title|hardware|software|hevc". The same
    // device under a newer build counts as registered and is rewritten as v3.
    let old = stored.components(separatedBy: "|")
    let new = fingerprint.components(separatedBy: "|")
    if old.count == 5, old[0] == "v2", new.count == 4,
       old[1] == new[1], old[2] == new[2], old[4] == new[3] {
      defaults.set(fingerprint, forKey: storageKey)
      return true
    }
    return false
  }

  static func markRegistered(_ fingerprint: String) {
    defaults.set(fingerprint, forKey: storageKey)
  }

  /// Signing out, or activating with a fresh device code, ends the tie between this
  /// install and a device record — the next session registers from scratch.
  static func reset() {
    defaults.removeObject(forKey: storageKey)
  }
}
