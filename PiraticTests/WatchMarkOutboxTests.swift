//
//  WatchMarkOutboxTests.swift
//  PiraticTests
//
//  The marktime outbox keeps a position the server did not take and sends it later;
//  a newer position replaces an older one for the same item.
//

import XCTest
import KinoPubBackend
@testable import Piratic

final class WatchMarkOutboxTests: XCTestCase {
  private var fileURL: URL!

  override func setUp() {
    super.setUp()
    fileURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("watch-mark-outbox-\(UUID().uuidString).json")
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: fileURL)
    super.tearDown()
  }

  func testAFailedMarkIsKeptAndSentOnFlush() async {
    let service = RecordingActions()
    service.failing = true
    let outbox = WatchMarkOutbox(fileURL: fileURL)
    await outbox.send(id: 7, time: 120, video: 3, season: 1, using: service)
    let kept = await outbox.pendingMarks
    XCTAssertEqual(kept.map(\.time), [120])

    // A new outbox reads the file: the mark survives the app being killed.
    let relaunched = WatchMarkOutbox(fileURL: fileURL)
    service.failing = false
    // Past the first back-off (a minute).
    await relaunched.flush(using: service, now: Date().addingTimeInterval(120))
    let left = await relaunched.pendingMarks
    XCTAssertTrue(left.isEmpty)
    XCTAssertEqual(service.sent.last?.time, 120)
  }

  func testAFailedMarkBacksOffInsteadOfGoingOutAgainAtOnce() async {
    let service = RecordingActions()
    service.failing = true
    let start = Date()
    let outbox = WatchMarkOutbox(fileURL: fileURL, clock: { start })
    await outbox.send(id: 7, time: 120, video: 3, season: 1, using: service, now: start)
    // A newer position while backing off waits too, instead of starting over.
    await outbox.send(id: 7, time: 150, video: 3, season: 1, using: service, now: start.addingTimeInterval(5))
    XCTAssertEqual(service.sent.count, 1)
    await outbox.flush(using: service, now: start.addingTimeInterval(10))
    XCTAssertEqual(service.sent.count, 1, "within the back-off nothing is sent again")
    await outbox.flush(using: service, now: start.addingTimeInterval(61))
    XCTAssertEqual(service.sent.count, 2)
    XCTAssertEqual(WatchMarkOutbox.backoff(afterAttempts: 1), 60)
    XCTAssertEqual(WatchMarkOutbox.backoff(afterAttempts: 3), 240)
    XCTAssertEqual(WatchMarkOutbox.backoff(afterAttempts: 20), 6 * 3600)
  }

  func testANewerPositionReplacesTheOlderOne() async {
    let service = RecordingActions()
    service.failing = true
    let outbox = WatchMarkOutbox(fileURL: fileURL)
    await outbox.send(id: 7, time: 120, video: 3, season: 1, using: service)
    await outbox.send(id: 7, time: 150, video: 3, season: 1, using: service)
    await outbox.send(id: 7, time: 40, video: 4, season: 1, using: service)
    let kept = await outbox.pendingMarks
    XCTAssertEqual(Set(kept.map(\.time)), [150, 40])
  }

  func testOldMarksAreDropped() async {
    let service = RecordingActions()
    service.failing = true
    let outbox = WatchMarkOutbox(fileURL: fileURL)
    let longAgo = Date().addingTimeInterval(-WatchMarkOutbox.maxAge - 60)
    await outbox.send(id: 7, time: 120, video: 3, season: 1, using: service, now: longAgo)
    service.failing = false
    await outbox.flush(using: service)
    let left = await outbox.pendingMarks
    XCTAssertTrue(left.isEmpty)
    XCTAssertFalse(service.sent.contains { $0.time == 120 && !$0.failed })
  }
}

private final class RecordingActions: UserActionsService, @unchecked Sendable {
  struct Sent { let id: Int; let time: Int; let failed: Bool }
  var failing = false
  var sent: [Sent] = []

  func markWatch(id: Int, time: Int, video: Int?, season: Int?) async throws {
    sent.append(Sent(id: id, time: time, failed: failing))
    if failing { throw URLError(.notConnectedToInternet) }
  }
  func toggleWatching(id: Int, video: Int?, season: Int?) async throws -> Int? { nil }
  func toggleWatchlist(id: Int) async throws {}
  func createBookmarkFolder(title: String) async throws -> Int { 0 }
  func renameBookmarkFolder(id: Int, title: String) async throws {}
  func removeBookmarkFolder(id: Int) async throws {}
  func fetchWatchMark(id: Int, video: Int?, season: Int?) async throws -> WatchData {
    throw URLError(.unsupportedURL)
  }
  func clearHistoryForItem(id: Int) async throws {}
  func clearHistoryForMedia(id: Int) async throws {}
  func clearHistoryForSeason(id: Int) async throws {}
  func vote(id: Int, like: Int) async throws -> VoteData { throw URLError(.unsupportedURL) }
}
