//
//  SettingsCloudSync.swift
//  Piratic
//
//  **The viewer's settings follow them to every device signed in to the same Apple
//  Account** — Apple TV, iPhone, iPad, Mac (Sasha, 2026-12-01: subtitle mode and languages
//  set on the TV were not there on the phone, so the phone opened every episode bare).
//
//  The iCloud key-value store (`NSUbiquitousKeyValueStore`) carries them: it works on
//  tvOS, needs no server and no identity of our own, and is already how watch stats
//  travel (`WatchStatsStore`). One cloud key per setting, so two devices changing two
//  different settings never overwrite each other.
//
//  Which settings travel is `SyncedSettings`: what the viewer chooses about how the app
//  looks and plays. Not caches, not navigation state, not account names (their tokens are
//  in this device's Keychain and do not travel), not things that are about the device
//  (stream quality, appearance, downloads).
//
//  What the app remembers per title (dub and subtitle picks) travels too, through
//  `TrackPreferenceStore`, under the same switch.
//

import Foundation
import KinoPubBackend
import Observation
import OSLog
import PiraticLogging
import PiraticUI

/// **This device, as the iCloud stores know it**, and the one switch every synced store
/// obeys. Not isolated: `TrackPreferenceStore` reads both from any thread.
enum CloudDevice {
  /// Shared with `WatchStatsStore`, which made the first one.
  static let idKey = "watchStats.deviceID"

  static func id(in defaults: UserDefaults) -> String {
    if let stored = defaults.string(forKey: idKey) { return stored }
    let made = UUID().uuidString
    defaults.set(made, forKey: idKey)
    return made
  }

  /// On by default: a viewer with two devices expects them to agree. Local to the device —
  /// turning sync off here must not turn it off everywhere.
  static let syncEnabledKey = "iCloudSync.enabled"

  static func isSyncEnabled(in defaults: UserDefaults) -> Bool {
    defaults.object(forKey: syncEnabledKey) as? Bool ?? true
  }
}

/// **Which `UserDefaults` keys are settings that follow the viewer.**
enum SyncedSettings {

  /// Per-device on purpose, never listed here (Sasha, 2026-12-01): the Mac menu and the
  /// iPad sidebar differ, like a per-platform icon badge. Sidebar and tab layout
  /// (`hiddenSectionIDs`, `orderedBrowseTabIDs`, `sidebarPlaceVisibility`,
  /// `padSidebarCustomization.v2`), the tvOS sidebar-or-tab-bar choice and the app-icon badge
  /// stay on the device that set them.
  static let perDevice: Set<String> = [
    "hiddenSectionIDs", "orderedBrowseTabIDs", "sidebarPlaceVisibility", "padSidebarCustomization.v2",
  ]


  static let keys: Set<String> = [
    // Playback languages and subtitles
    PlaybackLanguagePreferences.audioLanguagesKey,
    PlaybackLanguagePreferences.subtitleLanguagesKey,
    PlaybackLanguagePreferences.minimumDubKindKey,
    PlaybackLanguagePreferences.subtitleModeKey,
    PlaybackLanguagePreferences.animeOriginalAudioKey,
    SubtitlePreferences.preferNonCCKey,
    SubtitlePreferences.dualSubtitlesKey,
    SubtitlePreferences.secondSubtitleLanguageKey,
    // Playback behaviour
    PlaybackPreferences.autoPlayNextEpisodeKey,
    PlaybackPreferences.autoPlayNextSeasonKey,
    ContinueWatchingPreferences.weeksKey,
    ContinueWatchingPreferences.includesBookmarksKey,
    SkipChipPreferences.styleKey,
    SkipChipPreferences.delayKey,
    SkipChipPreferences.cancelKey,
    // Title page and lists
    MediaItemDisplayPreferences.showAgeRatingBadgeKey,
    MediaItemAboutLayout.storageKey,
    TitlePageBackdropPreference.storageKey,
    ArtworkColorBackdropPreference.storageKey,
    HistoryCardLayout.storageKey,
    HistoryGrouping.storageKey,
    HistorySectioning.storageKey,
    CoverArtworkPreferences.languageKey,
    // Data sources the viewer switched on or off. Keys themselves stay in the Keychain.
    TraktMetadataAccess.enabledDefaultsKey,
    MyAnimeListMetadataAccess.enabledDefaultsKey,
    DoubanMetadataAccess.enabledDefaultsKey,
    WikidataMetadataAccess.enabledDefaultsKey,
    MyShowsMetadataAccess.enabledDefaultsKey,
    MustMetadataAccess.enabledDefaultsKey,
    YandexMetadataAccess.enabledDefaultsKey,
    OkkoMetadataAccess.enabledDefaultsKey,
    IviMetadataAccess.enabledDefaultsKey,
    TVmazeMetadataAccess.enabledDefaultsKey,
    SkipTimesMetadataAccess.skipDBDefaultsKey,
    SkipTimesMetadataAccess.theIntroDBDefaultsKey,
    SkipTimesMetadataAccess.introDBAppDefaultsKey,
    SkipTimesMetadataAccess.aniSkipDefaultsKey,
    SkipTimesMetadataAccess.animeSkipDefaultsKey,
    SkipTimesMetadataAccess.aniLibriaDefaultsKey,
    NewEpisodesNotifier.enabledKey,
  ]

  /// Whole families: every card option, every title-page and where-to-watch option.
  /// A new setting under one of these names travels without being listed.
  static let prefixes = ["card.", "settings.details.", "settings.whereToWatch."]

  static func includes(_ key: String) -> Bool {
    !perDevice.contains(key) && (keys.contains(key) || prefixes.contains { key.hasPrefix($0) })
  }
}

/// **Three-way merge of settings**: this device, iCloud, and what both agreed on last time.
///
/// A side that still holds the agreed value did not change it, so the other side's value
/// wins. When both changed the same setting, iCloud wins — the other device said it
/// first, as far as this one can know. A device that has never synced has agreed on
/// nothing, so it takes everything iCloud has and contributes what iCloud lacks.
///
/// Missing (`nil`) is a value like any other: a setting reset on one device is reset on
/// the others.
enum SettingsMerge {

  struct Result {
    /// Write to this device's defaults; `nil` removes the key.
    var apply: [String: Any?] = [:]
    /// Write to iCloud; `nil` removes the key.
    var push: [String: Any?] = [:]
    /// What both sides hold now.
    var base: [String: Any] = [:]
  }

  static func merge(local: [String: Any], cloud: [String: Any], base: [String: Any]) -> Result {
    var result = Result()
    let keys = Set(local.keys).union(cloud.keys).union(base.keys)
    for key in keys {
      let localValue = local[key], cloudValue = cloud[key], baseValue = base[key]
      let agreed: Any?
      if same(localValue, cloudValue) {
        agreed = localValue
      } else if same(cloudValue, baseValue) {
        // Only this device changed it.
        result.push[key] = .some(localValue)
        agreed = localValue
      } else {
        // iCloud changed it (and maybe this device too): iCloud wins.
        result.apply[key] = .some(cloudValue)
        agreed = cloudValue
      }
      if let agreed { result.base[key] = agreed }
    }
    return result
  }

  /// Property-list equality, which is what both stores hold.
  static func same(_ lhs: Any?, _ rhs: Any?) -> Bool {
    switch (lhs, rhs) {
    case (nil, nil): return true
    case let (lhs?, rhs?): return (lhs as AnyObject).isEqual(rhs)
    default: return false
    }
  }
}

@Observable
@MainActor
final class SettingsCloudSync {
  static let shared = SettingsCloudSync()

  private static let baseKey = "iCloudSync.base"
  private static let lastSyncKey = "iCloudSync.lastSync"
  static let cloudPrefix = "settings.v1."

  enum Problem: Equatable {
    /// No Apple Account with iCloud on this device.
    case noAccount
    /// The 1 MB store is full.
    case quotaExceeded
  }

  private(set) var isEnabled: Bool
  private(set) var lastSync: Date?
  private(set) var problem: Problem?
  /// Settings iCloud carries for this viewer right now.
  private(set) var syncedCount = 0

  @ObservationIgnored private let defaults: UserDefaults
  /// The domain `defaults` saves to: the bundle id for `.standard`, the suite name in tests.
  @ObservationIgnored private let domain: String?
  /// The synced settings as the last sync left them. A defaults change that leaves them
  /// as they were (our own `base`/`lastSync` write, any unrelated key, another instance of
  /// the app writing the shared prefs file) is not news, so it does not send anything.
  @ObservationIgnored private var lastLocal: NSDictionary?
  @ObservationIgnored private let cloud: NSUbiquitousKeyValueStore
  @ObservationIgnored private var observers: [NSObjectProtocol] = []
  @ObservationIgnored private var pendingLocalSync: Task<Void, Never>?
  @ObservationIgnored private var isApplying = false
  @ObservationIgnored private var started = false

  init(defaults: UserDefaults = .standard, domain: String? = Bundle.main.bundleIdentifier,
       cloud: NSUbiquitousKeyValueStore = .default) {
    self.defaults = defaults
    self.domain = domain
    self.cloud = cloud
    isEnabled = CloudDevice.isSyncEnabled(in: defaults)
    lastSync = defaults.object(forKey: Self.lastSyncKey) as? Date
  }

  /// Once, at launch.
  func start() {
    guard !started else { return }
    started = true
    guard isEnabled else { return }
    observe()
    cloud.synchronize()
    sync()
  }

  func setEnabled(_ enabled: Bool) {
    guard enabled != isEnabled else { return }
    isEnabled = enabled
    defaults.set(enabled, forKey: CloudDevice.syncEnabledKey)
    TrackPreferenceStore.shared.setCloudSyncEnabled(enabled)
    LocalBookmarkStore.shared.setCloudSyncEnabled(enabled)
    if enabled {
      started = true
      observe()
      cloud.synchronize()
      sync()
    } else {
      stopObserving()
      problem = nil
    }
  }

  /// What the switch does, then where it stands — under the switch on every platform.
  var statusText: String {
    "Settings_ICloudSync_About".localized + "\n" + stateText
  }

  var stateText: String {
    guard isEnabled else { return "Settings_ICloudSync_Off".localized }
    switch problem {
    case .noAccount: return "Settings_ICloudSync_NoAccount".localized
    case .quotaExceeded: return "Settings_ICloudSync_Quota".localized
    case nil: break
    }
    guard let lastSync else { return "Settings_ICloudSync_Waiting".localized }
    let when = lastSync.formatted(.relative(presentation: .named).locale(AppLanguage.lookupLocale))
    return String(format: "Settings_ICloudSync_Synced %@".localized, when)
  }

  /// Sends what changed here and takes what changed elsewhere.
  func sync() {
    guard isEnabled else { return }
    pendingLocalSync?.cancel()
    pendingLocalSync = nil
    guard FileManager.default.ubiquityIdentityToken != nil else {
      if problem != .noAccount { problem = .noAccount }
      return
    }
    if problem == .noAccount { problem = nil }

    let local = savedSettings()
    var remote: [String: Any] = [:]
    for (key, value) in cloud.dictionaryRepresentation where key.hasPrefix(Self.cloudPrefix) {
      let setting = String(key.dropFirst(Self.cloudPrefix.count))
      guard SyncedSettings.includes(setting) else { continue }
      remote[setting] = value
    }
    let base = (defaults.dictionary(forKey: Self.baseKey) ?? [:]).filter { SyncedSettings.includes($0.key) }

    var result = SettingsMerge.merge(local: local, cloud: remote, base: base)

    // Our own writes post the same change notification a setting does; they are not news.
    isApplying = true
    defer { isApplying = false }
    for (key, value) in result.apply {
      if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
    if !result.apply.isEmpty {
      Logger.app.info("iCloud settings: took \(result.apply.count) from other devices")
    }
    // The Continue Watching row refetches with its rules only when told, as the local
    // setters do (`ContinueWatchingPreferences`).
    if result.apply.keys.contains(ContinueWatchingPreferences.weeksKey)
        || result.apply.keys.contains(ContinueWatchingPreferences.includesBookmarksKey) {
      NotificationCenter.default.post(name: .contentStoreDidInvalidateWatch, object: nil)
    }
    var droppedWrite = false
    for (key, value) in result.push {
      let cloudKey = Self.cloudPrefix + key
      if let value { cloud.set(value, forKey: cloudKey) } else { cloud.removeObject(forKey: cloudKey) }
      // A full store drops a write without an error. Read it back: a write that did not
      // land is not agreed on, so its key keeps the old base and goes again next time —
      // otherwise the missing cloud value would later read as "removed elsewhere".
      if !SettingsMerge.same(cloud.object(forKey: cloudKey), value) {
        result.base[key] = base[key]
        droppedWrite = true
      }
    }
    // Every write landed: the store has room again.
    if !result.push.isEmpty, !droppedWrite, problem == .quotaExceeded { problem = nil }
    if !result.push.isEmpty {
      Logger.app.info("iCloud settings: sent \(result.push.count)")
    }
    let changed = !result.apply.isEmpty || !result.push.isEmpty
    if changed || !SettingsMerge.same(result.base as NSDictionary, base as NSDictionary) {
      defaults.set(result.base, forKey: Self.baseKey)
    }
    lastLocal = savedSettings() as NSDictionary
    if syncedCount != result.base.count { syncedCount = result.base.count }
    // When something last moved. Not touched by a look that found nothing: it is
    // observed (the tvOS row rebuilds on it), and a defaults write wakes every
    // `@AppStorage` view.
    if changed || lastSync == nil {
      lastSync = Date()
      defaults.set(lastSync, forKey: Self.lastSyncKey)
    }
  }

  // MARK: - Private

  /// The synced settings as saved on this device. Not `dictionaryRepresentation()`: that
  /// also holds launch arguments (`-artwork.colorBackdrop NO` for a screenshot run). With a
  /// second instance started that way, the two fought over the shared prefs file and
  /// iCloud copy — each re-sent its own value a second after the other's write, forever
  /// («iCloud settings: sent 1» every second, Sasha's Mac, 2026-12-05).
  private func savedSettings() -> [String: Any] {
    let saved = domain.map { defaults.persistentDomain(forName: $0) ?? [:] }
      ?? defaults.dictionaryRepresentation()
    return saved.filter { SyncedSettings.includes($0.key) }
  }

  /// Whether a local look is worth it: some synced setting changed since the last sync.
  private var localSettingsChanged: Bool {
    guard let lastLocal else { return true }
    return !lastLocal.isEqual(to: savedSettings())
  }

  private func observe() {
    guard observers.isEmpty else { return }
    // Any write to defaults posts this — most are not settings, so it only schedules a
    // look a moment later, and several writes in a row cost one look.
    observers.append(NotificationCenter.default.addObserver(
      forName: UserDefaults.didChangeNotification, object: defaults, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.scheduleLocalSync() }
    })
    observers.append(NotificationCenter.default.addObserver(
      forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: cloud, queue: .main
    ) { [weak self] note in
      let reason = note.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
      MainActor.assumeIsolated { self?.cloudChanged(reason: reason) }
    })
  }

  private func stopObserving() {
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
    observers = []
    pendingLocalSync?.cancel()
    pendingLocalSync = nil
  }

  private func scheduleLocalSync() {
    guard isEnabled, !isApplying, pendingLocalSync == nil else { return }
    pendingLocalSync = Task { [weak self] in
      try? await Task.sleep(for: .seconds(1))
      guard !Task.isCancelled else { return }
      guard let self else { return }
      self.pendingLocalSync = nil
      if self.localSettingsChanged { self.sync() }
    }
  }

  private func cloudChanged(reason: Int?) {
    switch reason {
    case NSUbiquitousKeyValueStoreQuotaViolationChange:
      problem = .quotaExceeded
    case NSUbiquitousKeyValueStoreAccountChange:
      // Another account's settings: nothing was agreed with it yet.
      defaults.removeObject(forKey: Self.baseKey)
      sync()
    default:
      sync()
    }
  }
}
