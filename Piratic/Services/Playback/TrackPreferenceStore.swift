//
//  TrackPreferenceStore.swift
//  Piratic
//

import Foundation
import KinoPubBackend
import Synchronization

/// **Owns what every scope has learned about dubs and subtitles.** One store, keyed by
/// `TrackMemoryScope.storageKey`; `TrackResolver` reads it and never writes.
///
/// This is the fifth thing that persists per item, and deliberately not part of
/// `MediaLibraryStore`: that one owns optimistic library state the server also knows
/// about (watchlist, watched, votes), and this is local-only knowledge the server has
/// no concept of.
///
/// **Other devices.** Each device keeps and sends only what it learned itself, under its
/// own iCloud key (`cloudKeyPrefix` + device id), and reads everyone else's; what the
/// resolver sees is the sum (`TrackPreferenceLedger.merged`). One writer per value, so
/// nothing is counted twice and nothing is overwritten. A "forget" travels as a dated
/// note, and every device drops what it learned before that date.
///
/// Rules: docs/product/playback-tracks.md
final class TrackPreferenceStore: Sendable {

  static let shared = TrackPreferenceStore(cloud: .default)

  private static let storageKey = "trackPreferenceLedgers.v1"
  private static let forgottenKey = "trackPreferenceForgotten.v1"
  static let cloudKeyPrefix = "trackMemory.v1."
  /// A forget of everything, in `forgotten`.
  static let everything = "*"

  /// What one device sends.
  struct CloudPayload: Codable, Equatable, Sendable {
    var ledgers: [String: TrackPreferenceLedger]
    /// Scope key (or `everything`) → when it was forgotten there.
    var forgotten: [String: Date] = [:]
  }

  private let suite: DefaultsSuite
  nonisolated(unsafe) private let cloud: NSUbiquitousKeyValueStore?
  private let deviceID: String

  private struct State {
    var ledgers: [String: TrackPreferenceLedger]
    var forgotten: [String: Date] = [:]
    /// Other devices' payloads by device id, as iCloud last delivered them.
    var others: [String: CloudPayload] = [:]
    var cloudEnabled = false
    var revision = 0
  }

  private let state: Mutex<State>

  /// Bumped on every write. A cached `PlaybackPlan` was decided from this history, so a
  /// change here is what makes it stale — cheaper and more honest than a time-based cache,
  /// which would go stale exactly when the viewer switched dub and expected it to stick.
  var revision: Int { state.withLock { $0.revision } }

  init(defaults suite: DefaultsSuite = .standard, cloud: NSUbiquitousKeyValueStore? = nil) {
    self.suite = suite
    self.cloud = cloud
    let defaults = suite.defaults
    deviceID = CloudDevice.id(in: defaults)
    var initial = State(ledgers: Self.load(from: defaults))
    initial.forgotten = (defaults.data(forKey: Self.forgottenKey))
      .flatMap { try? JSONDecoder().decode([String: Date].self, from: $0) } ?? [:]
    initial.cloudEnabled = cloud != nil && CloudDevice.isSyncEnabled(in: defaults)
    state = Mutex(initial)
    migrateLegacySubtitleChoicesIfNeeded()

    guard let cloud else { return }
    NotificationCenter.default.addObserver(
      forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: cloud, queue: nil
    ) { [weak self] _ in
      self?.reloadFromCloud()
    }
    if initial.cloudEnabled {
      reloadFromCloud()
      push()
    }
  }

  // MARK: - Reading

  /// One entry per step of the chain, empty where nothing was learned, so the resolver
  /// walks the same shape every time.
  func ledgers(for chain: [TrackMemoryScope]) -> [ScopedLedger] {
    let ledgers = all
    return chain.map { scope in
      ScopedLedger(scope: scope, ledger: ledgers[scope.storageKey] ?? TrackPreferenceLedger())
    }
  }

  func ledger(for scope: TrackMemoryScope) -> TrackPreferenceLedger? {
    all[scope.storageKey]
  }

  /// Everything known, this device's and the others', keyed by its raw storage key.
  var all: [String: TrackPreferenceLedger] {
    state.withLock { Self.combined($0) }
  }

  /// Everything stored, back as scopes — what Settings shows the viewer. A key that no
  /// longer parses is skipped rather than guessed at; it belongs to a scope shape this
  /// build does not have.
  var storedScopes: [TrackMemoryScope: TrackPreferenceLedger] {
    var parsed: [TrackMemoryScope: TrackPreferenceLedger] = [:]
    for (key, ledger) in all {
      guard let scope = TrackMemoryScope(storageKey: key) else { continue }
      parsed[scope] = ledger
    }
    return parsed
  }

  // MARK: - Writing

  /// What this episode offered. Recorded whether or not anything was chosen — "seen" is
  /// about the menu, and it is what lets a dub that arrives later be told apart from one
  /// the viewer has been declining all along.
  func noteMenu(_ tracks: [AudioTrackInfo], in chain: [TrackMemoryScope]) {
    guard !tracks.isEmpty else { return }
    mutate(chain) { $0.noteMenu(tracks) }
  }

  /// One play, worth one unit of weight in every scope that applies — once the episode has
  /// been watched far enough to count. `picked` is the viewer choosing it in the player's
  /// menu: recorded the moment it happens, and from then on what every scope opens with
  /// until they pick something else.
  func recordAudio(_ signature: AudioTrackSignature,
                   in chain: [TrackMemoryScope],
                   picked: Bool = false,
                   at date: Date = Date()) {
    mutate(chain) { $0.recordAudio(signature, at: date, picked: picked) }
  }

  func recordSubtitle(_ signature: SubtitleChoiceSignature,
                      in chain: [TrackMemoryScope],
                      picked: Bool = false,
                      at date: Date = Date()) {
    mutate(chain) { $0.recordSubtitle(signature, at: date, picked: picked) }
  }

  func forget(scope: TrackMemoryScope, at date: Date = Date()) {
    update(forgetting: scope.storageKey, at: date) { $0.removeValue(forKey: scope.storageKey) }
  }

  func forgetEverything(at date: Date = Date()) {
    update(forgetting: Self.everything, at: date) { $0 = [:] }
  }

  // MARK: - iCloud

  /// The switch in Settings › Account (`SettingsCloudSync`).
  func setCloudSyncEnabled(_ enabled: Bool) {
    guard cloud != nil else { return }
    state.withLock { state in
      state.cloudEnabled = enabled
      if !enabled { state.others = [:] }
      state.revision &+= 1
    }
    if enabled {
      reloadFromCloud()
      push()
    }
  }

  /// Other devices' payloads, as delivered. Also what the tests hand in directly.
  func receive(_ payloads: [String: CloudPayload]) {
    let others = payloads.filter { $0.key != deviceID }
    state.withLock { state in
      guard others != state.others else { return }
      state.others = others
      // A forget made elsewhere drops what this device learned before it, so it is not
      // sent straight back.
      let cutoffs = Self.forgotten(state)
      let kept = state.ledgers.filter { key, ledger in
        guard let cutoff = Self.cutoff(for: key, in: cutoffs) else { return true }
        return (ledger.lastActivity ?? .distantPast) > cutoff
      }
      if kept.count != state.ledgers.count {
        state.ledgers = kept
        persist(state)
      }
      state.revision &+= 1
    }
  }

  private func reloadFromCloud() {
    guard let cloud, state.withLock({ $0.cloudEnabled }) else { return }
    var payloads: [String: CloudPayload] = [:]
    for (key, value) in cloud.dictionaryRepresentation where key.hasPrefix(Self.cloudKeyPrefix) {
      guard let data = value as? Data,
            let payload = try? JSONDecoder().decode(CloudPayload.self, from: data) else { continue }
      payloads[String(key.dropFirst(Self.cloudKeyPrefix.count))] = payload
    }
    receive(payloads)
  }

  private func push() {
    guard let cloud else { return }
    let payload: CloudPayload? = state.withLock { state in
      state.cloudEnabled ? CloudPayload(ledgers: state.ledgers, forgotten: state.forgotten) : nil
    }
    guard let payload, let data = try? JSONEncoder().encode(payload) else { return }
    // The whole store is 1 MB for everything every device sends; a year of picks is tens
    // of KB. Past a quarter of it, stay local rather than crowd the rest out.
    guard data.count <= 256 * 1024 else { return }
    cloud.set(data, forKey: Self.cloudKeyPrefix + deviceID)
  }

  /// This device's ledgers plus every other device's, less what a forget anywhere covers.
  private static func combined(_ state: State) -> [String: TrackPreferenceLedger] {
    guard !state.others.isEmpty else { return state.ledgers }
    let cutoffs = forgotten(state)
    var result = state.ledgers
    for payload in state.others.values {
      for (key, ledger) in payload.ledgers {
        if let cutoff = cutoff(for: key, in: cutoffs),
           (ledger.lastActivity ?? .distantPast) <= cutoff { continue }
        result[key] = result[key].map { $0.merged(with: ledger) } ?? ledger
      }
    }
    return result
  }

  /// Every device's forgets, the latest per key.
  private static func forgotten(_ state: State) -> [String: Date] {
    var all = state.forgotten
    for payload in state.others.values {
      all.merge(payload.forgotten) { max($0, $1) }
    }
    return all
  }

  private static func cutoff(for key: String, in forgotten: [String: Date]) -> Date? {
    [forgotten[key], forgotten[everything]].compactMap { $0 }.max()
  }

  // MARK: - Private

  private func mutate(_ chain: [TrackMemoryScope],
                      _ body: (inout TrackPreferenceLedger) -> Void) {
    guard !chain.isEmpty else { return }
    update { ledgers in
      for scope in chain {
        body(&ledgers[scope.storageKey, default: TrackPreferenceLedger()])
      }
    }
  }

  /// One change, persisted before the lock is let go: the disk sees them in order.
  private func update(forgetting forgottenKey: String? = nil,
                      at date: Date = Date(),
                      _ change: (inout [String: TrackPreferenceLedger]) -> Void) {
    state.withLock { state in
      change(&state.ledgers)
      if let forgottenKey {
        state.forgotten[forgottenKey] = date
        if forgottenKey == Self.everything {
          state.forgotten = [Self.everything: date]
        }
        // A forget only needs to outlive the copies it is about; a year is plenty.
        state.forgotten = state.forgotten.filter { date.timeIntervalSince($0.value) < 365 * 86_400 }
        if let data = try? JSONEncoder().encode(state.forgotten) {
          suite.defaults.set(data, forKey: Self.forgottenKey)
        }
      }
      state.revision &+= 1
      persist(state)
    }
    push()
  }

  private func persist(_ state: State) {
    guard let data = try? JSONEncoder().encode(state.ledgers) else { return }
    suite.defaults.set(data, forKey: Self.storageKey)
  }

  /// Per-episode ledgers (`e:` keys) left by builds before the episode scope was dropped
  /// are removed here, and the slimmer container written back once.
  private static func load(from defaults: UserDefaults) -> [String: TrackPreferenceLedger] {
    guard let data = defaults.data(forKey: storageKey),
          let stored = try? JSONDecoder().decode([String: TrackPreferenceLedger].self, from: data)
    else { return [:] }
    let kept = stored.filter { key, _ in
      if case .episode = TrackMemoryScope(storageKey: key) { return false }
      return true
    }
    if kept.count != stored.count, let slim = try? JSONEncoder().encode(kept) {
      defaults.set(slim, forKey: storageKey)
    }
    return kept
  }

  /// `SubtitleTrackMemory` stored a real language code, so it converts cleanly and is
  /// worth keeping. The old audio memory stored a **rendition display name**, which is
  /// exactly the handle this design replaced — reversing a localized label back into a
  /// language code guesses, so those choices are dropped and re-learned on the next pick.
  private func migrateLegacySubtitleChoicesIfNeeded() {
    let defaults = suite.defaults
    let legacyKey = "subtitleTrackChoices"
    guard let data = defaults.data(forKey: legacyKey),
          let choices = try? JSONDecoder().decode([String: SubtitleChoice].self, from: data)
    else { return }

    let migratedAt = Date()
    update { ledgers in
      for (rawID, choice) in choices {
        guard let itemID = Int(rawID) else { continue }
        let scope = TrackMemoryScope.title(id: itemID)
        guard ledgers[scope.storageKey] == nil else { continue }
        let signature: SubtitleChoiceSignature
        if let primary = choice.primary {
          signature = SubtitleChoiceSignature(languageKey: primary.lang, isCC: primary.isCC)
        } else if choice.isEmpty {
          signature = .off
        } else {
          continue
        }
        var ledger = TrackPreferenceLedger()
        // They were made in the old picker, so they are picks.
        ledger.recordSubtitle(signature, at: migratedAt, picked: true)
        ledgers[scope.storageKey] = ledger
      }
    }
    defaults.removeObject(forKey: legacyKey)
  }
}
