//
//  WatchStatsTests.swift
//  PiraticTests
//
//  The watch-time meter (what counts as watching, speed, skips, seeks) and the ledger
//  every device syncs (days, titles per year, totals, and reading what another build wrote).
//

import XCTest
@testable import Piratic

final class WatchStatsTests: XCTestCase {

  /// Ticks a second apart from `start`, the playhead moving `rate` seconds per tick.
  private func play(_ meter: inout WatchTimeMeter, from media: Double, seconds: Int,
                    rate: Float = 1, clock: Double = 100) -> (media: Double, clock: Double) {
    var media = media
    var clock = clock
    meter.tick(media: media, rate: rate, clock: clock)
    for _ in 0..<seconds {
      media += Double(rate)
      clock += 1
      meter.tick(media: media, rate: rate, clock: clock)
    }
    return (media, clock)
  }

  func testPlainPlaybackCountsWallTime() {
    var meter = WatchTimeMeter()
    _ = play(&meter, from: 0, seconds: 60)
    let bucket = meter.drain()
    XCTAssertEqual(bucket.watched, 60, accuracy: 0.01)
    XCTAssertEqual(bucket.content, 60, accuracy: 0.01)
    XCTAssertEqual(bucket.saved, 0, accuracy: 0.01)
    XCTAssertTrue(meter.drain().isEmpty, "drained once")
  }

  func testSpeedSavesTime() {
    var meter = WatchTimeMeter()
    _ = play(&meter, from: 0, seconds: 60, rate: 1.5)
    let bucket = meter.drain()
    XCTAssertEqual(bucket.watched, 60, accuracy: 0.01, "a minute on the clock")
    XCTAssertEqual(bucket.content, 90, accuracy: 0.01)
    XCTAssertEqual(bucket.savedBySpeed, 30, accuracy: 0.01)
  }

  func testPauseStallAndBackgroundCountNothing() {
    var meter = WatchTimeMeter()
    var end = play(&meter, from: 0, seconds: 10)
    // Paused for a minute.
    meter.tick(media: end.media, rate: 0, clock: end.clock + 60)
    // Stalled: rate stays 1, the playhead does not move.
    end = (end.media, end.clock + 61)
    meter.tick(media: end.media, rate: 1, clock: end.clock)
    meter.tick(media: end.media, rate: 1, clock: end.clock + 1)
    meter.tick(media: end.media, rate: 1, clock: end.clock + 2)
    // Suspended: the next tick comes ten minutes later.
    meter.tick(media: end.media + 600, rate: 1, clock: end.clock + 602)
    XCTAssertEqual(meter.drain().watched, 10, accuracy: 0.01)
  }

  func testSkipAndSeekForwardAreKeptApart() {
    var meter = WatchTimeMeter()
    var end = play(&meter, from: 0, seconds: 5)
    meter.noteSkip()
    meter.tick(media: end.media + 85, rate: 1, clock: end.clock + 0.2)
    end = (end.media + 85, end.clock + 0.2)
    end = play(&meter, from: end.media, seconds: 5, clock: end.clock)
    meter.tick(media: end.media + 600, rate: 1, clock: end.clock + 0.3)
    // Back is never counted.
    meter.tick(media: end.media + 100, rate: 1, clock: end.clock + 0.6)
    let bucket = meter.drain()
    XCTAssertEqual(bucket.watched, 10, accuracy: 0.5)
    XCTAssertEqual(bucket.savedBySkips, 85, accuracy: 0.01)
    XCTAssertEqual(bucket.seekedForward, 600, accuracy: 0.01)
    XCTAssertEqual(bucket.saved, 85, accuracy: 0.5, "a hand seek is not saved time")
  }

  func testResetBetweenStreams() {
    var meter = WatchTimeMeter()
    let end = play(&meter, from: 1200, seconds: 3)
    meter.reset()
    // The next episode opens at 0 a moment later: not a seek, not watching.
    meter.tick(media: 0, rate: 1, clock: end.clock + 0.5)
    let bucket = meter.drain()
    XCTAssertEqual(bucket.watched, 3, accuracy: 0.01)
    XCTAssertEqual(bucket.seekedForward, 0)
  }

  func testLedgerDaysTitlesAndTotals() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Dubai")!
    let night = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-01T21:30:00Z")) // 01:30 Dubai, Dec 2
    var ledger = WatchStatsLedger()
    ledger.add(WatchStatsBucket(watched: 600, content: 600, finished: 1), itemID: 7, at: night, calendar: calendar)
    ledger.add(WatchStatsBucket(watched: 300, content: 450, savedBySpeed: 150), itemID: 8, at: night, calendar: calendar)
    ledger.add(WatchStatsBucket(), itemID: 9, at: night, calendar: calendar)

    XCTAssertEqual(Array(ledger.days.keys), ["2026-12-02"], "the viewer's own calendar day")
    XCTAssertEqual(ledger.titles["2026"]?.count, 2, "nothing counted, nothing stored")
    XCTAssertEqual(ledger.total.watched, 900)
    XCTAssertEqual(ledger.total.saved, 150)
    XCTAssertEqual(ledger.total.finished, 1)
    XCTAssertEqual(ledger.titles["2026"]?[7]?.lastAt, night)
  }

  func testLedgerRoundTripsAndReadsUnknownFields() throws {
    var ledger = WatchStatsLedger()
    ledger.add(WatchStatsBucket(watched: 61.4, content: 61.4), itemID: 1, at: Date(timeIntervalSince1970: 0))
    let data = try JSONEncoder().encode(ledger)
    let back = try JSONDecoder().decode(WatchStatsLedger.self, from: data)
    XCTAssertEqual(back.total.watched, 61)

    // A newer build's ledger: an extra counter, a missing one.
    let newer = Data(#"{"version":2,"deviceName":"tvOS","days":{"2026-12-01":{"w":120,"zz":5}},"titles":{}}"#.utf8)
    let read = try JSONDecoder().decode(WatchStatsLedger.self, from: newer)
    XCTAssertEqual(read.total.watched, 120)
    XCTAssertEqual(read.total.content, 0)
  }

  func testLiveAndTrailersAreCountedApart() throws {
    var ledger = WatchStatsLedger()
    ledger.add(WatchStatsBucket(watched: 600, content: 600), itemID: 7, at: Date(timeIntervalSince1970: 0))
    ledger.addAside(WatchStatsBucket(watched: 3600, content: 3600), live: true, at: Date(timeIntervalSince1970: 10))
    ledger.addAside(WatchStatsBucket(watched: 120, content: 120), live: false, at: Date(timeIntervalSince1970: 20))

    XCTAssertEqual(ledger.total.watched, 600, "films and series only")
    XCTAssertEqual(ledger.live.watched, 3600)
    XCTAssertEqual(ledger.trailers.watched, 120)

    let back = try JSONDecoder().decode(WatchStatsLedger.self, from: JSONEncoder().encode(ledger))
    XCTAssertEqual(back.live.watched, 3600)
    XCTAssertEqual(back.trailers.watched, 120)
    XCTAssertEqual(back.total.watched, 600)
  }
}
