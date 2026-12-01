//
//  TrackLedgerMergeTests.swift
//
//  Two devices' memory of one scope, read as one (`TrackPreferenceLedger.merged`).
//

import XCTest
@testable import KinoPubBackend

final class TrackLedgerMergeTests: XCTestCase {

  private func day(_ n: Int) -> Date { Date(timeIntervalSince1970: 1_700_000_000 + Double(n) * 86_400) }

  private let syenduk = AudioTrackSignature(languageKey: "ru", kindRank: 2, studio: "Сыендук")
  private let lostfilm = AudioTrackSignature(languageKey: "ru", kindRank: 1, studio: "LostFilm")
  private let english = SubtitleChoiceSignature(languageKey: "en", isCC: false)

  /// Each device counts only its own plays, so the counts add up.
  func testPlaysOnTwoDevicesAddUp() {
    var tv = TrackPreferenceLedger()
    tv.recordAudio(syenduk, at: day(1), weight: 3)
    var phone = TrackPreferenceLedger()
    phone.recordAudio(syenduk, at: day(2), weight: 2)
    phone.recordAudio(lostfilm, at: day(2))

    let merged = tv.merged(with: phone)
    XCTAssertEqual(merged.audio.first { $0.signature == syenduk }?.weight, 5)
    XCTAssertEqual(merged.audio.first { $0.signature == syenduk }?.lastPlayedAt, day(2))
    XCTAssertEqual(merged.audio.count, 2)
    XCTAssertEqual(merged.seenAudio, [syenduk, lostfilm])
  }

  /// Subtitles turned on on the phone after they were turned off on the TV: the phone's
  /// pick is the latest, so the TV opens the next episode with them.
  func testTheLatestSubtitlePickOnAnyDeviceLeads() {
    var tv = TrackPreferenceLedger()
    tv.recordSubtitle(.off, at: day(1), picked: true)
    var phone = TrackPreferenceLedger()
    phone.recordSubtitle(english, at: day(2), picked: true)

    XCTAssertEqual(tv.merged(with: phone).subtitleLadder.first?.signature, english)
    XCTAssertEqual(phone.merged(with: tv).subtitleLadder.first?.signature, english)
  }

  func testLastActivityIsTheLatestPlayOrPick() {
    var ledger = TrackPreferenceLedger()
    XCTAssertNil(ledger.lastActivity)
    ledger.recordAudio(syenduk, at: day(1))
    ledger.recordSubtitle(english, at: day(4), picked: true)
    XCTAssertEqual(ledger.lastActivity, day(4))
  }

  /// A peer's count near the top of the range saturates instead of trapping.
  func testHugePeerWeightsDoNotOverflow() {
    var tv = TrackPreferenceLedger()
    tv.recordAudio(syenduk, at: day(1), weight: 2)
    var phone = TrackPreferenceLedger()
    phone.recordAudio(syenduk, at: day(2), weight: Int.max)
    XCTAssertEqual(tv.merged(with: phone).audio.first?.weight, Int.max)
  }
}
