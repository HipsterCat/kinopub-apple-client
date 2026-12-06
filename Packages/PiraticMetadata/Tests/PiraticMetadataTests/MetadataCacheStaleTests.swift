//
//  MetadataCacheStaleTests.swift
//
//  `MetadataCache.deduped(serveStale:)`: an answer past its TTL comes back at once and is
//  replaced in the background (Sasha, 2026-12-05: slow rating sources held title pages).
//

import XCTest
@testable import PiraticMetadata

final class MetadataCacheStaleTests: XCTestCase {
  private func temporaryCache() -> MetadataCache {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("MetadataCacheStaleTests-\(UUID().uuidString)", isDirectory: true)
    return MetadataCache(directory: directory)
  }

  func testStaleEntryIsServedAtOnceAndRefreshedInTheBackground() async throws {
    let cache = temporaryCache()
    let old = MetadataCache.Entry(storedAt: Date(timeIntervalSinceNow: -7200), payload: Data("old".utf8))
    await cache.store(old, for: "k")

    let served = await cache.deduped(key: "k", ttl: 60, serveStale: true) {
      MetadataCache.Entry(payload: Data("new".utf8))
    }
    XCTAssertEqual(served.map { String(decoding: $0.payload, as: UTF8.self) }, "old")

    // The refresh lands for the next look.
    var refreshed: String?
    for _ in 0..<50 {
      if let entry = await cache.entry(for: "k", ttl: 60) {
        refreshed = String(decoding: entry.payload, as: UTF8.self)
        break
      }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertEqual(refreshed, "new")
  }

  func testFailedOrEmptyRefreshKeepsTheStoredHit() async throws {
    let cache = temporaryCache()
    let old = MetadataCache.Entry(storedAt: Date(timeIntervalSinceNow: -7200), payload: Data("old".utf8))
    await cache.store(old, for: "k")

    _ = await cache.deduped(key: "k", ttl: 60, serveStale: true) {
      MetadataCache.Entry(payload: Data(), isNegative: true)
    }
    try await Task.sleep(for: .milliseconds(100))
    let kept = await cache.entry(for: "k", ttl: .infinity)
    XCTAssertEqual(kept.map { String(decoding: $0.payload, as: UTF8.self) }, "old")
  }

  func testWithoutServeStaleAnExpiredEntryWaitsForTheSource() async {
    let cache = temporaryCache()
    let old = MetadataCache.Entry(storedAt: Date(timeIntervalSinceNow: -7200), payload: Data("old".utf8))
    await cache.store(old, for: "k")

    let served = await cache.deduped(key: "k", ttl: 60) {
      MetadataCache.Entry(payload: Data("new".utf8))
    }
    XCTAssertEqual(served.map { String(decoding: $0.payload, as: UTF8.self) }, "new")
  }
}
