//
//  SettingsCloudSyncTests.swift
//  PiraticTests
//
//  Settings and track memory across devices: the merge rules, without iCloud.
//

import XCTest
import KinoPubBackend
@testable import Piratic

final class SettingsCloudSyncTests: XCTestCase {

  // MARK: - Which settings travel

  func testPlaybackLanguagesAndSubtitleModeTravel() {
    XCTAssertTrue(SyncedSettings.includes(PlaybackLanguagePreferences.subtitleModeKey))
    XCTAssertTrue(SyncedSettings.includes(PlaybackLanguagePreferences.audioLanguagesKey))
    XCTAssertTrue(SyncedSettings.includes(PlaybackLanguagePreferences.subtitleLanguagesKey))
    XCTAssertTrue(SyncedSettings.includes("card.showYear"), "a whole family travels by prefix")
  }

  func testDeviceStateDoesNotTravel() {
    XCTAssertFalse(SyncedSettings.includes("trackPreferenceLedgers.v1"))
    XCTAssertFalse(SyncedSettings.includes(CloudDevice.idKey))
    XCTAssertFalse(SyncedSettings.includes(CloudDevice.syncEnabledKey))
    XCTAssertFalse(SyncedSettings.includes("preferredStreamQuality"))
  }

  /// The Mac menu and the iPad sidebar are laid out separately on each device.
  func testSidebarAndTabLayoutStayOnTheDevice() {
    for key in SyncedSettings.perDevice {
      XCTAssertFalse(SyncedSettings.includes(key), key)
    }
  }

  // MARK: - Three-way merge

  /// A device that never synced takes what iCloud has and sends what iCloud lacks.
  func testFirstSyncTakesTheCloudAndSendsTheRest() {
    let result = SettingsMerge.merge(local: ["subtitleMode": "manual", "card.showYear": true],
                                     cloud: ["subtitleMode": "always"],
                                     base: [:])
    XCTAssertEqual(result.apply["subtitleMode"] as? String, "always")
    XCTAssertEqual(result.push["card.showYear"] as? Bool, true)
    XCTAssertEqual(result.base["subtitleMode"] as? String, "always")
    XCTAssertEqual(result.base.count, 2)
  }

  func testAChangeHereIsSent() {
    let result = SettingsMerge.merge(local: ["subtitleMode": "always"],
                                     cloud: ["subtitleMode": "foreignAudio"],
                                     base: ["subtitleMode": "foreignAudio"])
    XCTAssertTrue(result.apply.isEmpty)
    XCTAssertEqual(result.push["subtitleMode"] as? String, "always")
  }

  func testAChangeElsewhereIsTaken() {
    let result = SettingsMerge.merge(local: ["subtitleMode": "foreignAudio"],
                                     cloud: ["subtitleMode": "always"],
                                     base: ["subtitleMode": "foreignAudio"])
    XCTAssertTrue(result.push.isEmpty)
    XCTAssertEqual(result.apply["subtitleMode"] as? String, "always")
  }

  /// A setting reset to its default on one device is reset on the others.
  func testARemovalTravelsBothWays() {
    let removedHere = SettingsMerge.merge(local: [:], cloud: ["minimumDubKind": 2], base: ["minimumDubKind": 2])
    XCTAssertTrue(removedHere.push.keys.contains("minimumDubKind"))
    XCTAssertNil(removedHere.push["minimumDubKind"] ?? nil)

    let removedThere = SettingsMerge.merge(local: ["minimumDubKind": 2], cloud: [:], base: ["minimumDubKind": 2])
    XCTAssertTrue(removedThere.apply.keys.contains("minimumDubKind"))
    XCTAssertNil(removedThere.apply["minimumDubKind"] ?? nil)
    XCTAssertTrue(removedThere.base.isEmpty)
  }

  func testInStepMeansNothingToDo() {
    let result = SettingsMerge.merge(local: ["preferredAudioLanguages": ["ru"]],
                                     cloud: ["preferredAudioLanguages": ["ru"]],
                                     base: [:])
    XCTAssertTrue(result.apply.isEmpty)
    XCTAssertTrue(result.push.isEmpty)
  }

  // MARK: - Track memory from another device

  private var suiteName: String!

  override func setUp() {
    suiteName = "SettingsCloudSyncTests.\(UUID().uuidString)"
  }

  override func tearDown() {
    UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
  }

  private let english = SubtitleChoiceSignature(languageKey: "en", isCC: false)

  /// Subtitles turned on in the phone's player are what the TV opens the next episode with.
  func testASubtitlePickOnAnotherDeviceIsUsedHere() {
    let store = TrackPreferenceStore(defaults: .suite(suiteName))
    let chain = TrackMemoryScope.chain(titleID: 126352, season: 1)
    store.recordSubtitle(.off, in: chain, picked: true, at: Date(timeIntervalSince1970: 1_000))

    var phone = TrackPreferenceLedger()
    phone.recordSubtitle(english, at: Date(timeIntervalSince1970: 2_000), picked: true)
    store.receive(["phone": .init(ledgers: ["s:126352:1": phone])])

    XCTAssertEqual(store.ledger(for: .season(titleID: 126352, season: 1))?.subtitleLadder.first?.signature,
                   english)
  }

  /// Forgetting a title on one device forgets what every device learned before then.
  func testAForgetElsewhereDropsWhatWasLearnedBefore() {
    let store = TrackPreferenceStore(defaults: .suite(suiteName))
    let chain = TrackMemoryScope.chain(titleID: 7, season: 1)
    store.recordSubtitle(english, in: chain, picked: true, at: Date(timeIntervalSince1970: 1_000))

    store.receive(["tv": .init(ledgers: [:], forgotten: ["t:7": Date(timeIntervalSince1970: 2_000)])])
    XCTAssertNil(store.ledger(for: .title(id: 7)))
    XCTAssertNotNil(store.ledger(for: .season(titleID: 7, season: 1)), "only the scope that was forgotten")
  }

  /// This device's own id is never read back as "another device".
  func testOwnPayloadIsNotCountedTwice() {
    let defaults = UserDefaults(suiteName: suiteName)!
    let store = TrackPreferenceStore(defaults: .suite(suiteName))
    let chain = TrackMemoryScope.chain(titleID: 9)
    store.recordSubtitle(english, in: chain, picked: true)
    let own = TrackPreferenceStore.CloudPayload(ledgers: store.all)
    store.receive([CloudDevice.id(in: defaults): own])
    XCTAssertEqual(store.ledger(for: .title(id: 9))?.subtitles.first?.weight, 1)
  }
}
